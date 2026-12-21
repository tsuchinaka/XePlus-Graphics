// XePlus Tahoe VP9 VA adapter.
// Routes VP9 sessions to a twin accelerator built by Tahoe's system ICL VA
// driver and converts its Gen11 HCP commands to Gen12 before submission; all
// other sessions stay on the original TGL VA driver. The stock TGL driver,
// TGLVA and P are linked into __TEXT sections and mapped from memory so
// WebKit.GPU's sandbox never needs to mmap additional bundle files.
//
// Portions of the VP9 twin, Gen11->Gen12 command conversion and ICL build
// offsets derive from NootedYellow tools/nyva (umeow0716), licensed under the
// Thou Shalt Not Profit License 1.0; see THIRD_PARTY.md and docs/SOURCES.md.
#include <dlfcn.h>
#include <os/log.h>
#include <pthread.h>
#include <sys/mman.h>
#include <unistd.h>
#include <algorithm>
#include <atomic>
#include <cerrno>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <memory>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <string>
#include <vector>
#include <mutex>
#include <utility>

extern "C" int AVD_CreateAVDAccelerator(void **, const void *, void *);
extern "C" int AVD_DestroyAVDAccelerator(void *);

namespace {

using Create = int (*)(void **accelerator, const void *input, void *metadata);
using Destroy = int (*)(void *accelerator);
using GetParameter = int (*)(void *self, void *parameters);
using Submit = long (*)(void *, void *, void *, void *, void *, void *);
using StructMethod = int (*)(unsigned, uint32_t, const void *, size_t, void *, size_t *);
using HcpCommand = long (*)(void *, uint8_t *, void *);

os_log_t g_log;
std::mutex g_logLock;
void logmsg(const char *fmt, ...) __attribute__((format(printf, 1, 2)));
void logmsg(const char *fmt, ...) {
	char buf[700];
	va_list ap; va_start(ap, fmt); vsnprintf(buf, sizeof(buf), fmt, ap); va_end(ap);
	std::lock_guard<std::mutex> guard(g_logLock);
	if (!g_log) g_log = os_log_create("com.tsuchinaka.tglva", "vp9");
	os_log_info(g_log, "%{public}s", buf);
}

// The converted description and ICL patch offsets target Tahoe's AppleGVA
// 113.56. Other builds fall back to the untouched stock driver path.
bool appleGvaTested() {
	for (uint32_t i = 0; i < _dyld_image_count(); i++) {
		const char *name = _dyld_get_image_name(i);
		static const char suffix[] = "/AppleGVA.framework/Versions/A/AppleGVA";
		const size_t length = sizeof(suffix) - 1;
		if (!name || strlen(name) < length || strcmp(name + strlen(name) - length, suffix)) continue;
		auto *header = reinterpret_cast<const mach_header_64 *>(_dyld_get_image_header(i));
		auto *command = reinterpret_cast<const load_command *>(header + 1);
		const uint64_t tested = 113ULL << 40 | 56ULL << 30;
		for (uint32_t c = 0; c < header->ncmds; c++) {
			if (command->cmd == LC_SOURCE_VERSION) {
				const uint64_t version = reinterpret_cast<const source_version_command *>(command)->version;
				return version == tested;
			}
			command = reinterpret_cast<const load_command *>(reinterpret_cast<const uint8_t *>(command) + command->cmdsize);
		}
	}
	return false;
}

template <typename T> T &at(uint8_t *p, size_t o) { return *reinterpret_cast<T *>(p + o); }

struct Description {
	uint8_t head[0x10];
	uint32_t count;
	uint32_t pad;
	uint8_t **slot;
};

Create driverCreate;
Destroy driverDestroy;
uintptr_t driverBase;
GetParameter driverGetParameter;

// ---- embedded donor loader ----
// WebKit.GPU's sandbox permits reading /Library/GPUBundles but refuses to
// mmap() any file in the bundle except the plugin AppleGVA itself loaded.
// The stock TGL driver, TGLVA and P are therefore linked into this image
// (__TEXT,__xe_donor/__xe_tglva/__xe_p) and mapped from those sections.
// TGLVA/P also walk the dyld image list and call dladdr/dlopen on their own
// image, so the embedded graph is exposed through local wrappers below.

struct EmbeddedImage;

struct EmbeddedSection {
	std::string segname;
	std::string sectname;
	uint64_t addr = 0;
	uint64_t size = 0;
	uint32_t offset = 0;
};

struct EmbeddedDep {
	EmbeddedImage *image = nullptr;
	void *handle = nullptr;
};

struct EmbeddedImage {
	std::string path;
	const uint8_t *source = nullptr;
	size_t sourceSize = 0;
	uintptr_t base = 0;
	intptr_t slide = 0;
	size_t span = 0;
	std::vector<segment_command_64> segments;
	std::vector<EmbeddedSection> sections;
	std::vector<std::string> depNames;
	std::vector<EmbeddedDep> deps;
	std::map<std::string, void *> exports;
	dyld_info_command dyldInfo {};
	symtab_command symtab {};
	bool hasDyldInfo = false;
	bool hasSymtab = false;
	uint32_t tlsSlot = 0;
	int initState = 0;
};

struct BlobSource {
	std::string path;
	const uint8_t *data = nullptr;
	size_t size = 0;
};

struct TlsSlotInfo {
	pthread_key_t key {};
	size_t size = 0;
	bool ready = false;
};

static std::vector<std::unique_ptr<EmbeddedImage>> gImages;
static std::vector<EmbeddedImage *> gImageOrder;
static std::map<std::string, EmbeddedImage *> gImageByPath;
static std::map<std::string, BlobSource> gBlobs;
static TlsSlotInfo gTlsSlots[32];
static uint32_t gTlsUsed = 0;
static size_t gUnresolved = 0;
static int gUnresolvedLogs = 0;

using RealImageCount = uint32_t (*)();
using RealGetImageHeader = const mach_header *(*)(uint32_t);
using RealGetImageSlide = intptr_t (*)(uint32_t);
using RealGetImageName = const char *(*)(uint32_t);
using RealDlopen = void *(*)(const char *, int);
using RealDlsym = void *(*)(void *, const char *);
using RealDlclose = int (*)(void *);
using RealDladdr = int (*)(const void *, Dl_info *);

static RealImageCount gRealImageCount;
static RealGetImageHeader gRealGetImageHeader;
static RealGetImageSlide gRealGetImageSlide;
static RealGetImageName gRealGetImageName;
static RealDlopen gRealDlopen;
static RealDlsym gRealDlsym;
static RealDlclose gRealDlclose;
static RealDladdr gRealDladdr;

static bool readUleb128(const uint8_t *&p, const uint8_t *end, uint64_t &value) {
	value = 0;
	unsigned shift = 0;
	while (p < end) {
		const uint8_t byte = *p++;
		if (shift < 64) value |= uint64_t(byte & 0x7f) << shift;
		if (!(byte & 0x80)) return true;
		shift += 7;
		if (shift > 70) return false;
	}
	return false;
}

static bool readSleb128(const uint8_t *&p, const uint8_t *end, int64_t &value) {
	uint64_t raw = 0;
	unsigned shift = 0;
	uint8_t byte = 0;
	while (p < end) {
		byte = *p++;
		if (shift < 64) raw |= uint64_t(byte & 0x7f) << shift;
		shift += 7;
		if (!(byte & 0x80)) {
			if (shift < 64 && (byte & 0x40)) raw |= ~uint64_t(0) << shift;
			value = static_cast<int64_t>(raw);
			return true;
		}
		if (shift > 70) return false;
	}
	return false;
}

extern "C" __attribute__((visibility("hidden"))) void *xeTlvBootstrap(void *raw) {
	auto *descriptor = static_cast<uintptr_t *>(raw);
	if (!descriptor) return nullptr;
	const uintptr_t slot = descriptor[1];
	const uintptr_t offset = descriptor[2];
	if (slot == 0 || slot > gTlsUsed) return nullptr;
	TlsSlotInfo &info = gTlsSlots[slot - 1];
	if (!info.ready) return nullptr;
	void *block = pthread_getspecific(info.key);
	if (!block) {
		block = calloc(1, info.size);
		if (!block) return nullptr;
		pthread_setspecific(info.key, block);
	}
	return static_cast<uint8_t *>(block) + offset;
}

extern "C" __attribute__((visibility("hidden"))) void xeUnexpectedStubBinder() {
	logmsg("dyld_stub_binder reached with unresolved lazy symbol");
	abort();
}

extern "C" __attribute__((visibility("hidden"))) uint32_t xeDyldImageCount() {
	const uint32_t real = gRealImageCount ? gRealImageCount() : 0;
	return real + static_cast<uint32_t>(gImageOrder.size());
}

extern "C" __attribute__((visibility("hidden"))) const mach_header *xeDyldGetImageHeader(uint32_t index) {
	const uint32_t real = gRealImageCount ? gRealImageCount() : 0;
	if (index < real) return gRealGetImageHeader ? gRealGetImageHeader(index) : nullptr;
	const size_t i = index - real;
	if (i >= gImageOrder.size()) return nullptr;
	return reinterpret_cast<const mach_header *>(gImageOrder[i]->base);
}

extern "C" __attribute__((visibility("hidden"))) intptr_t xeDyldGetImageSlide(uint32_t index) {
	const uint32_t real = gRealImageCount ? gRealImageCount() : 0;
	if (index < real) return gRealGetImageSlide ? gRealGetImageSlide(index) : 0;
	const size_t i = index - real;
	if (i >= gImageOrder.size()) return 0;
	return gImageOrder[i]->slide;
}

extern "C" __attribute__((visibility("hidden"))) const char *xeDyldGetImageName(uint32_t index) {
	const uint32_t real = gRealImageCount ? gRealImageCount() : 0;
	if (index < real) return gRealGetImageName ? gRealGetImageName(index) : nullptr;
	const size_t i = index - real;
	if (i >= gImageOrder.size()) return nullptr;
	return gImageOrder[i]->path.c_str();
}

static EmbeddedImage *embeddedImageForHandle(void *handle) {
	for (EmbeddedImage *image : gImageOrder)
		if (reinterpret_cast<void *>(image) == handle) return image;
	return nullptr;
}

static EmbeddedImage *embeddedImageForAddress(const void *address, uintptr_t &offset) {
	const uintptr_t a = reinterpret_cast<uintptr_t>(address);
	for (EmbeddedImage *image : gImageOrder) {
		if (a >= image->base && a < image->base + image->span) {
			offset = a - image->base;
			return image;
		}
	}
	return nullptr;
}

extern "C" __attribute__((visibility("hidden"))) int xeDladdr(const void *address, Dl_info *info) {
	uintptr_t offset = 0;
	EmbeddedImage *image = address && info ? embeddedImageForAddress(address, offset) : nullptr;
	if (!image) return gRealDladdr ? gRealDladdr(address, info) : 0;
	memset(info, 0, sizeof(*info));
	info->dli_fname = image->path.c_str();
	info->dli_fbase = reinterpret_cast<void *>(image->base);
	const uintptr_t a = reinterpret_cast<uintptr_t>(address);
	const std::pair<const std::string, void *> *best = nullptr;
	uintptr_t bestAddr = 0;
	for (const auto &entry : image->exports) {
		const uintptr_t value = reinterpret_cast<uintptr_t>(entry.second);
		if (value <= a && (!best || value > bestAddr)) {
			best = &entry;
			bestAddr = value;
		}
	}
	if (best) {
		info->dli_sname = best->first.c_str();
		info->dli_saddr = reinterpret_cast<void *>(bestAddr);
	}
	return 1;
}

extern "C" __attribute__((visibility("hidden"))) void *xeDlopen(const char *path, int flags) {
	if (path) {
		auto it = gImageByPath.find(path);
		if (it != gImageByPath.end()) return reinterpret_cast<void *>(it->second);
	}
	return gRealDlopen ? gRealDlopen(path, flags) : nullptr;
}

extern "C" __attribute__((visibility("hidden"))) void *xeDlsym(void *handle, const char *symbol) {
	if (symbol) {
		if (EmbeddedImage *image = embeddedImageForHandle(handle)) {
			auto it = image->exports.find(symbol);
			if (it == image->exports.end()) {
				const std::string machName = std::string("_") + symbol;
				it = image->exports.find(machName);
			}
			if (it != image->exports.end()) return it->second;
			return nullptr;
		}
	}
	return gRealDlsym ? gRealDlsym(handle, symbol) : nullptr;
}

extern "C" __attribute__((visibility("hidden"))) int xeDlclose(void *handle) {
	if (embeddedImageForHandle(handle)) return 0;
	return gRealDlclose ? gRealDlclose(handle) : 0;
}

static const EmbeddedSection *findSection(const EmbeddedImage *image, const char *name) {
	for (const auto &section : image->sections)
		if (section.sectname == name) return &section;
	return nullptr;
}

static bool findOwnSection(const char *name, const uint8_t **data, size_t *size) {
	Dl_info self {};
	if (!dladdr(reinterpret_cast<void *>(&AVD_CreateAVDAccelerator), &self) || !self.dli_fbase) return false;
	const auto *header = reinterpret_cast<const mach_header_64 *>(self.dli_fbase);
	if (header->magic != MH_MAGIC_64) return false;
	const auto *base = reinterpret_cast<const uint8_t *>(self.dli_fbase);
	const load_command *command = reinterpret_cast<const load_command *>(header + 1);
	uint64_t textVmaddr = 0;
	for (uint32_t c = 0; c < header->ncmds; c++) {
		if (command->cmd == LC_SEGMENT_64) {
			const auto *segment = reinterpret_cast<const segment_command_64 *>(command);
			if (!strcmp(segment->segname, "__TEXT")) textVmaddr = segment->vmaddr;
			const auto *sections = reinterpret_cast<const section_64 *>(segment + 1);
			for (uint32_t s = 0; s < segment->nsects; s++) {
				if (strcmp(sections[s].sectname, name) == 0) {
					*data = base + (sections[s].addr - textVmaddr);
					*size = static_cast<size_t>(sections[s].size);
					return true;
				}
			}
		}
		command = reinterpret_cast<const load_command *>(reinterpret_cast<const uint8_t *>(command) + command->cmdsize);
	}
	return false;
}

static EmbeddedImage *mapEmbedded(const std::string &path, const uint8_t *bytes, size_t size) {
	if (!bytes || size < sizeof(mach_header_64)) { logmsg("embedded %s too small", path.c_str()); return nullptr; }
	mach_header_64 header {};
	memcpy(&header, bytes, sizeof(header));
	if (header.magic != MH_MAGIC_64 || header.cputype != CPU_TYPE_X86_64) {
		logmsg("embedded %s bad header", path.c_str());
		return nullptr;
	}
	auto image = std::make_unique<EmbeddedImage>();
	image->path = path;
	image->source = bytes;
	image->sourceSize = size;
	uint64_t minAddr = ~uint64_t(0), maxAddr = 0;
	size_t offset = sizeof(mach_header_64);
	for (uint32_t c = 0; c < header.ncmds; c++) {
		if (offset + sizeof(load_command) > size) { logmsg("embedded %s truncated load commands", path.c_str()); return nullptr; }
		load_command command {};
		memcpy(&command, bytes + offset, sizeof(command));
		if (command.cmdsize < sizeof(load_command) || offset + command.cmdsize > size) {
			logmsg("embedded %s bad load command", path.c_str());
			return nullptr;
		}
		if (command.cmd == LC_SEGMENT_64) {
			if (command.cmdsize < sizeof(segment_command_64)) { logmsg("embedded %s short segment", path.c_str()); return nullptr; }
			segment_command_64 segment {};
			memcpy(&segment, bytes + offset, sizeof(segment));
			if (segment.nsects > (command.cmdsize - sizeof(segment_command_64)) / sizeof(section_64)) {
				logmsg("embedded %s bad section count", path.c_str());
				return nullptr;
			}
			image->segments.push_back(segment);
			if (segment.vmsize) {
				minAddr = std::min(minAddr, segment.vmaddr);
				maxAddr = std::max(maxAddr, segment.vmaddr + segment.vmsize);
			}
			// The section records follow the segment command in the source file.
			const auto *fileSections = reinterpret_cast<const section_64 *>(bytes + offset + sizeof(segment_command_64));
			for (uint32_t s = 0; s < segment.nsects; s++) {
				EmbeddedSection section;
				section.segname = std::string(segment.segname, strnlen(segment.segname, sizeof(segment.segname)));
				section.sectname = std::string(fileSections[s].sectname, strnlen(fileSections[s].sectname, sizeof(fileSections[s].sectname)));
				section.addr = fileSections[s].addr;
				section.size = fileSections[s].size;
				section.offset = fileSections[s].offset;
				image->sections.push_back(section);
			}
		} else if (command.cmd == LC_DYLD_INFO_ONLY || command.cmd == LC_DYLD_INFO) {
			if (command.cmdsize >= sizeof(dyld_info_command)) {
				memcpy(&image->dyldInfo, bytes + offset, sizeof(image->dyldInfo));
				image->hasDyldInfo = true;
			}
		} else if (command.cmd == LC_SYMTAB) {
			if (command.cmdsize >= sizeof(symtab_command)) {
				memcpy(&image->symtab, bytes + offset, sizeof(image->symtab));
				image->hasSymtab = true;
			}
		} else if (command.cmd == LC_LOAD_DYLIB || command.cmd == LC_LOAD_WEAK_DYLIB || command.cmd == LC_REEXPORT_DYLIB) {
			if (command.cmdsize >= sizeof(dylib_command)) {
				dylib_command dylib {};
				memcpy(&dylib, bytes + offset, sizeof(dylib));
				const uint32_t nameOffset = dylib.dylib.name.offset;
				if (nameOffset < command.cmdsize) {
					const char *name = reinterpret_cast<const char *>(bytes + offset + nameOffset);
					const size_t maxName = command.cmdsize - nameOffset;
					if (strnlen(name, maxName) < maxName) image->depNames.emplace_back(name);
				}
			}
		}
		offset += command.cmdsize;
	}
	if (!image->hasDyldInfo || !image->hasSymtab || minAddr != 0 || maxAddr == 0) {
		logmsg("embedded %s missing dyld info/symtab or nonzero base %#llx", path.c_str(), (unsigned long long)minAddr);
		return nullptr;
	}
	const size_t page = static_cast<size_t>(getpagesize());
	const size_t mapSize = (maxAddr + page - 1) & ~(page - 1);
	void *memory = mmap(nullptr, mapSize, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON, -1, 0);
	if (memory == MAP_FAILED)
		memory = mmap(nullptr, mapSize, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0);
	if (memory == MAP_FAILED) {
		logmsg("embedded %s mmap failed errno=%d", path.c_str(), errno);
		return nullptr;
	}
	image->base = reinterpret_cast<uintptr_t>(memory);
	image->slide = static_cast<intptr_t>(image->base);
	image->span = mapSize;
	for (const auto &segment : image->segments) {
		if (!segment.filesize) continue;
		if (segment.fileoff + segment.filesize > size || segment.filesize > segment.vmsize) {
			logmsg("embedded %s segment file range invalid", path.c_str());
			return nullptr;
		}
		memcpy(reinterpret_cast<void *>(image->base + segment.vmaddr), bytes + segment.fileoff, segment.filesize);
	}
	EmbeddedImage *result = image.get();
	gImages.push_back(std::move(image));
	gImageOrder.push_back(result);
	return result;
}

static EmbeddedImage *mapEmbeddedGraph(const std::string &path, int depth = 0) {
	auto existing = gImageByPath.find(path);
	if (existing != gImageByPath.end()) return existing->second;
	if (depth > 8) { logmsg("embedded graph too deep at %s", path.c_str()); return nullptr; }
	auto blob = gBlobs.find(path);
	if (blob == gBlobs.end()) return nullptr;
	EmbeddedImage *image = mapEmbedded(path, blob->second.data, blob->second.size);
	if (!image) return nullptr;
	gImageByPath[path] = image;
	for (const std::string &dependency : image->depNames) {
		std::string resolved = dependency;
		const std::string loader = "@loader_path/";
		if (resolved.compare(0, loader.size(), loader) == 0) {
			const auto slash = path.find_last_of('/');
			resolved = path.substr(0, slash + 1) + resolved.substr(loader.size());
		}
		if (gBlobs.count(resolved)) {
			EmbeddedImage *child = mapEmbeddedGraph(resolved, depth + 1);
			if (!child) { logmsg("embedded dependency failed %s", resolved.c_str()); return nullptr; }
			image->deps.push_back({child, nullptr});
		} else {
			void *handle = gRealDlopen ? gRealDlopen(resolved.c_str(), RTLD_NOW | RTLD_LOCAL) : nullptr;
			if (!handle) logmsg("dependency dlopen failed %s: %s", resolved.c_str(), dlerror());
			image->deps.push_back({nullptr, handle});
		}
	}
	return image;
}

static void populateExports(EmbeddedImage *image) {
	const symtab_command &symtab = image->symtab;
	if (!image->hasSymtab || !symtab.nsyms) return;
	if (symtab.symoff + uint64_t(symtab.nsyms) * sizeof(nlist_64) > image->sourceSize ||
	    symtab.stroff + symtab.strsize > image->sourceSize) {
		logmsg("embedded %s symtab range invalid", image->path.c_str());
		return;
	}
	const auto *symbols = reinterpret_cast<const nlist_64 *>(image->source + symtab.symoff);
	const char *strings = reinterpret_cast<const char *>(image->source + symtab.stroff);
	for (uint32_t i = 0; i < symtab.nsyms; i++) {
		const nlist_64 &symbol = symbols[i];
		if ((symbol.n_type & N_STAB) || (symbol.n_type & N_TYPE) != N_SECT || !(symbol.n_type & N_EXT)) continue;
		if (symbol.n_un.n_strx == 0 || symbol.n_un.n_strx >= symtab.strsize) continue;
		const char *name = strings + symbol.n_un.n_strx;
		if (!*name || strnlen(name, symtab.strsize - symbol.n_un.n_strx) == symtab.strsize - symbol.n_un.n_strx) continue;
		image->exports.emplace(name, reinterpret_cast<void *>(image->slide + symbol.n_value));
	}
}

static bool applyRebase(EmbeddedImage *image) {
	if (!image->hasDyldInfo) return false;
	const dyld_info_command &info = image->dyldInfo;
	if (info.rebase_off + info.rebase_size > image->sourceSize) return false;
	const uint8_t *p = image->source + info.rebase_off;
	const uint8_t *end = p + info.rebase_size;
	uint32_t segmentIndex = 0;
	uint64_t segmentOffset = 0;
	auto rebaseOne = [&]() -> bool {
		if (segmentIndex >= image->segments.size()) return false;
		const segment_command_64 &segment = image->segments[segmentIndex];
		if (segmentOffset + sizeof(uintptr_t) > segment.vmsize) return false;
		auto *slot = reinterpret_cast<uintptr_t *>(image->base + segment.vmaddr + segmentOffset);
		*slot += static_cast<uintptr_t>(image->slide);
		segmentOffset += sizeof(uintptr_t);
		return true;
	};
	while (p < end) {
		const uint8_t byte = *p++;
		const uint8_t opcode = byte & 0xF0;
		const uint8_t immediate = byte & 0x0F;
		if (opcode == 0x00) return true;
		if (opcode == 0x10) continue; // rebase type
		if (opcode == 0x20) {
			uint64_t value = 0;
			if (!readUleb128(p, end, value)) return false;
			segmentIndex = immediate;
			segmentOffset = value;
		} else if (opcode == 0x30) {
			uint64_t value = 0;
			if (!readUleb128(p, end, value)) return false;
			segmentOffset += value;
		} else if (opcode == 0x40) {
			segmentOffset += immediate * sizeof(uintptr_t);
		} else if (opcode == 0x50) {
			for (unsigned i = 0; i < immediate; i++) if (!rebaseOne()) return false;
		} else if (opcode == 0x60) {
			uint64_t count = 0;
			if (!readUleb128(p, end, count)) return false;
			for (uint64_t i = 0; i < count; i++) if (!rebaseOne()) return false;
		} else if (opcode == 0x70) {
			if (!rebaseOne()) return false;
			uint64_t skip = 0;
			if (!readUleb128(p, end, skip)) return false;
			segmentOffset += skip;
		} else if (opcode == 0x80) {
			uint64_t count = 0, skip = 0;
			if (!readUleb128(p, end, count) || !readUleb128(p, end, skip)) return false;
			for (uint64_t i = 0; i < count; i++) {
				if (!rebaseOne()) return false;
				segmentOffset += skip;
			}
		} else {
			logmsg("embedded %s unsupported rebase opcode %#x", image->path.c_str(), opcode);
			return false;
		}
	}
	return true;
}

static void *lookupEmbeddedExport(const EmbeddedImage *image, const char *symbol) {
	auto it = image->exports.find(symbol);
	return it == image->exports.end() ? nullptr : it->second;
}

static void *resolveSymbol(EmbeddedImage *image, int ordinal, const char *symbol, bool weakStream) {
	if (!symbol || !*symbol) return nullptr;
	if (!strcmp(symbol, "__tlv_bootstrap")) return reinterpret_cast<void *>(&xeTlvBootstrap);
	if (!strcmp(symbol, "dyld_stub_binder")) return reinterpret_cast<void *>(&xeUnexpectedStubBinder);
	if (!strcmp(symbol, "__dyld_image_count")) return reinterpret_cast<void *>(&xeDyldImageCount);
	if (!strcmp(symbol, "__dyld_get_image_header")) return reinterpret_cast<void *>(&xeDyldGetImageHeader);
	if (!strcmp(symbol, "__dyld_get_image_vmaddr_slide")) return reinterpret_cast<void *>(&xeDyldGetImageSlide);
	if (!strcmp(symbol, "__dyld_get_image_name")) return reinterpret_cast<void *>(&xeDyldGetImageName);
	if (!strcmp(symbol, "_dladdr")) return reinterpret_cast<void *>(&xeDladdr);
	if (!strcmp(symbol, "_dlopen")) return reinterpret_cast<void *>(&xeDlopen);
	if (!strcmp(symbol, "_dlsym")) return reinterpret_cast<void *>(&xeDlsym);
	if (!strcmp(symbol, "_dlclose")) return reinterpret_cast<void *>(&xeDlclose);
	const char *cName = symbol[0] == '_' ? symbol + 1 : symbol;
	void *value = nullptr;
	if (ordinal == 0) {
		value = lookupEmbeddedExport(image, symbol);
	} else if (ordinal > 0 && static_cast<size_t>(ordinal) <= image->deps.size()) {
		const EmbeddedDep &dep = image->deps[ordinal - 1];
		if (dep.image) value = lookupEmbeddedExport(dep.image, symbol);
		else if (dep.handle && gRealDlsym) value = gRealDlsym(dep.handle, cName);
	} else if (ordinal < 0) {
		// main executable (-1), flat lookup (-2), weak lookup (-3)
		if (gRealDlsym) value = gRealDlsym(RTLD_DEFAULT, cName);
	}
	if (!value && gRealDlsym) value = gRealDlsym(RTLD_DEFAULT, cName);
	if (!value && !weakStream) {
		gUnresolved++;
		if (gUnresolvedLogs++ < 24)
			logmsg("embedded %s unresolved symbol %s ordinal=%d", image->path.c_str(), symbol, ordinal);
	}
	return value;
}

static bool applyBind(EmbeddedImage *image, uint32_t bindOffset, uint32_t bindSize, bool weakStream, bool lazyStream) {
	if (!bindSize) return true;
	if (uint64_t(bindOffset) + bindSize > image->sourceSize) return false;
	const uint8_t *p = image->source + bindOffset;
	const uint8_t *end = p + bindSize;
	int ordinal = 0;
	const char *symbol = nullptr;
	int64_t addend = 0;
	uint32_t segmentIndex = 0;
	uint64_t segmentOffset = 0;
	auto bindOne = [&]() -> bool {
		if (segmentIndex >= image->segments.size()) return false;
		const segment_command_64 &segment = image->segments[segmentIndex];
		if (segmentOffset + sizeof(uintptr_t) > segment.vmsize) return false;
		void **slot = reinterpret_cast<void **>(image->base + segment.vmaddr + segmentOffset);
		void *value = resolveSymbol(image, ordinal, symbol, weakStream);
		if (!value) *slot = nullptr;
		else *slot = reinterpret_cast<void *>(reinterpret_cast<uintptr_t>(value) + static_cast<uintptr_t>(addend));
		segmentOffset += sizeof(uintptr_t);
		return true;
	};
	auto resetState = [&]() {
		ordinal = 0;
		symbol = nullptr;
		addend = 0;
		segmentIndex = 0;
		segmentOffset = 0;
	};
	while (p < end) {
		const uint8_t byte = *p++;
		const uint8_t opcode = byte & 0xF0;
		const uint8_t immediate = byte & 0x0F;
		if (opcode == 0x00) {
			if (lazyStream) { resetState(); continue; }
			return true;
		}
		if (opcode == 0x10) {
			ordinal = immediate;
		} else if (opcode == 0x20) {
			uint64_t value = 0;
			if (!readUleb128(p, end, value)) return false;
			ordinal = static_cast<int>(value);
		} else if (opcode == 0x30) {
			ordinal = immediate == 0 ? 0 : static_cast<int>(static_cast<int8_t>(0xF0 | immediate));
		} else if (opcode == 0x40) {
			symbol = reinterpret_cast<const char *>(p);
			const size_t maxLength = static_cast<size_t>(end - p);
			if (strnlen(symbol, maxLength) == maxLength) return false;
			p += strnlen(symbol, maxLength) + 1;
		} else if (opcode == 0x50) {
			// bind type; all x86_64 binds are pointer-sized
		} else if (opcode == 0x60) {
			int64_t value = 0;
			if (!readSleb128(p, end, value)) return false;
			addend = value;
		} else if (opcode == 0x70) {
			uint64_t value = 0;
			if (!readUleb128(p, end, value)) return false;
			segmentIndex = immediate;
			segmentOffset = value;
		} else if (opcode == 0x80) {
			uint64_t value = 0;
			if (!readUleb128(p, end, value)) return false;
			segmentOffset += value;
		} else if (opcode == 0x90) {
			if (!bindOne()) return false;
		} else if (opcode == 0xA0) {
			if (!bindOne()) return false;
			uint64_t value = 0;
			if (!readUleb128(p, end, value)) return false;
			segmentOffset += value;
		} else if (opcode == 0xB0) {
			if (!bindOne()) return false;
			segmentOffset += static_cast<uint64_t>(immediate) * sizeof(uintptr_t);
		} else if (opcode == 0xC0) {
			uint64_t count = 0, skip = 0;
			if (!readUleb128(p, end, count) || !readUleb128(p, end, skip)) return false;
			for (uint64_t i = 0; i < count; i++) {
				if (!bindOne()) return false;
				segmentOffset += skip;
			}
		} else {
			logmsg("embedded %s unsupported bind opcode %#x", image->path.c_str(), opcode);
			return false;
		}
	}
	return true;
}

static bool setupTls(EmbeddedImage *image) {
	const EmbeddedSection *vars = findSection(image, "__thread_vars");
	if (!vars || vars->size < 3 * sizeof(uintptr_t)) return true;
	if (gTlsUsed >= sizeof(gTlsSlots) / sizeof(gTlsSlots[0])) return false;
	const uint32_t slot = ++gTlsUsed;
	const size_t count = static_cast<size_t>(vars->size / (3 * sizeof(uintptr_t)));
	size_t maxOffset = 0;
	for (size_t i = 0; i < count; i++) {
		auto *descriptor = reinterpret_cast<uintptr_t *>(image->base + vars->addr + i * 3 * sizeof(uintptr_t));
		maxOffset = std::max(maxOffset, static_cast<size_t>(descriptor[2]));
		descriptor[1] = slot;
	}
	size_t blockSize = maxOffset + 16;
	for (const auto &section : image->sections) {
		if (section.sectname == "__thread_bss" || section.sectname == "__thread_data")
			blockSize = std::max(blockSize, static_cast<size_t>(section.size));
	}
	blockSize = (blockSize + 15) & ~size_t(15);
	TlsSlotInfo &info = gTlsSlots[slot - 1];
	if (pthread_key_create(&info.key, [](void *pointer) { free(pointer); }) != 0) {
		logmsg("embedded %s TLS key failed", image->path.c_str());
		return false;
	}
	info.size = blockSize;
	info.ready = true;
	image->tlsSlot = slot;
	return true;
}

static void runInitializers(EmbeddedImage *image) {
	if (!image || image->initState) return;
	image->initState = 1;
	for (const auto &dep : image->deps)
		if (dep.image) runInitializers(dep.image);
	image->initState = 2;
	for (const auto &section : image->sections) {
		if (section.sectname != "__mod_init_func" || section.size < sizeof(uintptr_t)) continue;
		const size_t count = static_cast<size_t>(section.size / sizeof(uintptr_t));
		auto *functions = reinterpret_cast<uintptr_t *>(image->base + section.addr);
		for (size_t i = 0; i < count; i++) {
			if (functions[i]) reinterpret_cast<void (*)()>(functions[i])();
		}
	}
}

static bool loadEmbeddedDriver() {
	Dl_info self {};
	if (!dladdr(reinterpret_cast<void *>(&AVD_CreateAVDAccelerator), &self) || !self.dli_fname) return false;
	gRealImageCount = reinterpret_cast<RealImageCount>(dlsym(RTLD_DEFAULT, "_dyld_image_count"));
	gRealGetImageHeader = reinterpret_cast<RealGetImageHeader>(dlsym(RTLD_DEFAULT, "_dyld_get_image_header"));
	gRealGetImageSlide = reinterpret_cast<RealGetImageSlide>(dlsym(RTLD_DEFAULT, "_dyld_get_image_vmaddr_slide"));
	gRealGetImageName = reinterpret_cast<RealGetImageName>(dlsym(RTLD_DEFAULT, "_dyld_get_image_name"));
	gRealDlopen = reinterpret_cast<RealDlopen>(dlsym(RTLD_DEFAULT, "dlopen"));
	gRealDlsym = reinterpret_cast<RealDlsym>(dlsym(RTLD_DEFAULT, "dlsym"));
	gRealDlclose = reinterpret_cast<RealDlclose>(dlsym(RTLD_DEFAULT, "dlclose"));
	gRealDladdr = reinterpret_cast<RealDladdr>(dlsym(RTLD_DEFAULT, "dladdr"));
	if (!gRealImageCount || !gRealGetImageHeader || !gRealGetImageSlide || !gRealDlopen || !gRealDlsym || !gRealDlclose || !gRealDladdr) {
		logmsg("embedded loader could not resolve dyld/libdl functions");
		return false;
	}
	const char *donorData = nullptr, *tglvaData = nullptr, *pData = nullptr;
	size_t donorSize = 0, tglvaSize = 0, pSize = 0;
	const uint8_t *data = nullptr;
	if (!findOwnSection("__xe_donor", &data, &donorSize)) { logmsg("missing __xe_donor section"); return false; }
	donorData = reinterpret_cast<const char *>(data);
	if (!findOwnSection("__xe_tglva", &data, &tglvaSize)) { logmsg("missing __xe_tglva section"); return false; }
	tglvaData = reinterpret_cast<const char *>(data);
	if (!findOwnSection("__xe_p", &data, &pSize)) { logmsg("missing __xe_p section"); return false; }
	pData = reinterpret_cast<const char *>(data);
	std::string directory = self.dli_fname;
	const auto slash = directory.find_last_of('/');
	if (slash == std::string::npos) return false;
	directory.resize(slash + 1);
	const std::string donorDir = directory + "../Resources/Donor/";
	const std::string donorPath = donorDir + "AppleIntelTGLGraphicsVADriver.orig";
	const std::string tglvaPath = donorDir + "TGLVA";
	const std::string pPath = donorDir + "P";
	gBlobs[donorPath] = {donorPath, reinterpret_cast<const uint8_t *>(donorData), donorSize};
	gBlobs[tglvaPath] = {tglvaPath, reinterpret_cast<const uint8_t *>(tglvaData), tglvaSize};
	gBlobs[pPath] = {pPath, reinterpret_cast<const uint8_t *>(pData), pSize};
	EmbeddedImage *donor = mapEmbeddedGraph(donorPath);
	if (!donor) { logmsg("embedded donor map failed"); return false; }
	for (EmbeddedImage *image : gImageOrder) populateExports(image);
	for (EmbeddedImage *image : gImageOrder) {
		const auto &info = image->dyldInfo;
		if (!applyRebase(image) ||
		    !applyBind(image, info.bind_off, info.bind_size, false, false) ||
		    !applyBind(image, info.weak_bind_off, info.weak_bind_size, true, false) ||
		    !applyBind(image, info.lazy_bind_off, info.lazy_bind_size, false, true)) {
			logmsg("embedded relocation failed %s", image->path.c_str());
			return false;
		}
		if (!setupTls(image)) { logmsg("embedded TLS setup failed %s", image->path.c_str()); return false; }
	}
	for (EmbeddedImage *image : gImageOrder) runInitializers(image);
	driverCreate = reinterpret_cast<Create>(lookupEmbeddedExport(donor, "_AVD_CreateAVDAccelerator"));
	driverDestroy = reinterpret_cast<Destroy>(lookupEmbeddedExport(donor, "_AVD_DestroyAVDAccelerator"));
	driverBase = donor->base;
	logmsg("embedded donor mapped base=%#lx donor=%zu tglva=%zu p=%zu unresolved=%zu create=%p destroy=%p",
	       (unsigned long)driverBase, donorSize, tglvaSize, pSize, gUnresolved, (void *)driverCreate, (void *)driverDestroy);
	return driverCreate && driverDestroy;
}

// Load the embedded stock TGL VA driver graph once.
bool loadDriver() {
	static std::once_flag once;
	static bool ok = false;
	std::call_once(once, [] { ok = loadEmbeddedDriver(); });
	return ok;
}

constexpr size_t slots = 0x23, oldEntry = 0x428, newEntry = 0x438;

// Convert TGL driver's old 0x428-entry description to Tahoe's 0x438 layout,
// optionally appending one entry already in the new layout (ICL VP9 template).
uint8_t *convert(const Description *old, const uint8_t *extra = nullptr) {
	if (!old || old->count != slots || !old->slot) return nullptr;
	size_t entries = 0;
	for (size_t i = 0; i < slots; i++)
		for (auto *e = old->slot[i]; e; e = *reinterpret_cast<uint8_t **>(e + oldEntry))
			entries++;
	const size_t total = slots + (extra ? 1 : 0);
	auto *out = static_cast<uint8_t *>(calloc(1, 0x20 + total * 8 + (entries + (extra ? 1 : 0)) * newEntry));
	if (!out) return nullptr;
	memcpy(out, old, 0x20);
	auto *slot = reinterpret_cast<uint8_t **>(out + 0x20);
	reinterpret_cast<Description *>(out)->slot = slot;
	reinterpret_cast<Description *>(out)->count = static_cast<uint32_t>(total);
	auto *next = out + 0x20 + total * 8;
	if (extra) {
		slot[slots] = next + entries * newEntry;
		memcpy(slot[slots], extra, newEntry);
		*reinterpret_cast<uint8_t **>(slot[slots] + 0x430) = nullptr;
	}
	for (size_t i = 0; i < slots; i++) {
		uint8_t **link = &slot[i];
		for (auto *e = old->slot[i]; e; e = *reinterpret_cast<uint8_t **>(e + oldEntry)) {
			*link = next;
			memcpy(next, e, 0x20);
			memcpy(next + 0x20, e + 0x18, 8);
			memcpy(next + 0x28, e + 0x20, oldEntry - 0x20);
			link = reinterpret_cast<uint8_t **>(next + 0x430);
			next += newEntry;
		}
		*link = nullptr;
	}
	return out;
}

struct Entry { uint32_t tag; uint32_t pad; void *value; };
struct Parameters { uint32_t count; uint32_t pad; Entry *entry; };

std::map<void *, void *> descriptions;
std::mutex lock;

int getParameter(void *self, void *raw) {
	auto *parameters = static_cast<Parameters *>(raw);
	void *description = nullptr;
	{
		std::lock_guard<std::mutex> guard(lock);
		auto it = descriptions.find(*static_cast<void **>(self));
		if (it != descriptions.end()) description = it->second;
	}
	uint32_t forwarded = 0;
	for (uint32_t i = 0; i < parameters->count; i++) {
		if (parameters->entry[i].tag == 0xe) {
			if (!description) return 0xb;
			parameters->entry[i].value = description;
		} else {
			forwarded++;
		}
	}
	if (!forwarded) return 0;
	if (forwarded == parameters->count) return driverGetParameter(self, raw);
	std::vector<Entry> rest(forwarded);
	uint32_t n = 0;
	for (uint32_t i = 0; i < parameters->count; i++)
		if (parameters->entry[i].tag != 0xe) rest[n++] = parameters->entry[i];
	Parameters sub {forwarded, 0, rest.data()};
	int result = driverGetParameter(self, &sub);
	n = 0;
	for (uint32_t i = 0; i < parameters->count; i++)
		if (parameters->entry[i].tag != 0xe) parameters->entry[i] = rest[n++];
	return result;
}

template <typename T> bool replacePointer(uintptr_t offset, T replacement, T &original, uintptr_t base = 0) {
	const long page = getpagesize();
	auto *slot = reinterpret_cast<T *>((base ? base : driverBase) + offset);
	auto start = reinterpret_cast<uintptr_t>(slot) & ~(page - 1);
	if (mprotect(reinterpret_cast<void *>(start), page, PROT_READ | PROT_WRITE)) return false;
	original = *slot;
	*slot = replacement;
	return true;
}

// ---- ICL VA driver twin for VP9 ----
constexpr const char *iclPath = "/System/Library/Extensions/AppleIntelICLGraphicsVADriver.bundle/Contents/MacOS/AppleIntelICLGraphicsVADriver";
constexpr uintptr_t iclHcpVtable = 0x792250, iclAddCommand = 0x3dbb0, iclStructMethodSlot = 0x78a0c0, iclPoolInit = 0x8b26,
	iclPoolWrap = 0x8b43;
Create iclCreate;
Destroy iclDestroy;
uintptr_t iclBase;
int iclAdd(uint8_t *buffer, const void *words, uint32_t bytes) {
	return reinterpret_cast<int (*)(uint8_t *, const void *, uint32_t)>(iclBase + iclAddCommand)(buffer, words, bytes);
}
HcpCommand iclPipeMode, iclSurface, iclBsd, iclVp9Bsd;
std::atomic<Submit> iclSubmitOriginal {nullptr};
std::map<void *, void *> twins; // TGL accelerator -> ICL twin
struct Session {
	void *icl {};
	bool vp9 {};
	uint8_t pool[0x20] {};
	void *tglBuffer {};
};
thread_local std::shared_ptr<Session> vp9Session;
std::map<void *, std::shared_ptr<Session>> sessions;
long (*tglFn[16])(void *, void *, void *, void *, void *, void *);
long (*iclFn[16])(void *, void *, void *, void *, void *, void *);

// HCP Gen11->Gen12 command fixes from NootedYellow nyva.
void hookSubmit(uint8_t *os);

long appendGen12Words(void *self, uint8_t *buffer, uint32_t header, const uint32_t *words, uint32_t n) {
	if (!buffer) return 0;
	hookSubmit(at<uint8_t *>(static_cast<uint8_t *>(self), 8));
	const uint32_t length = (header & 0xfff) + 2;
	auto *end = at<uint32_t *>(buffer, 0x150);
	const bool wait = end[-1] == 0x68000100;
	uint32_t *command = end - wait - length;
	if (command[0] != header || n > 4) return 0;
	const uint32_t tail[5] = {0, 0, 0, 0, 0};
	const int result = iclAdd(buffer, tail, n * 4);
	if (result) return result;
	command[0] = header + n;
	memcpy(command + length, words, n * 4);
	if (wait) command[length + n] = 0x68000100;
	return 0;
}
long appendGen12Dword(void *self, uint8_t *buffer, uint32_t header) {
	const uint32_t zero = 0;
	return appendGen12Words(self, buffer, header, &zero, 1);
}
long hcpPipeModeGen12(void *self, uint8_t *buffer, void *params) {
	const uint32_t init[3] = {0x738a0001, 1, 0};
	if (buffer && iclAdd(buffer, init, sizeof(init))) return 1;
	const long result = iclPipeMode(self, buffer, params);
	return result ? result : appendGen12Dword(self, buffer, 0x73800004);
}
long bsdFlush(long result, void *self, uint8_t *buffer) {
	hookSubmit(at<uint8_t *>(static_cast<uint8_t *>(self), 8));
	const uint32_t flush[3] = {0x738a0001, 0, 4};
	return result || !buffer ? result : iclAdd(buffer, flush, sizeof(flush));
}
long hcpBsdGen12(void *self, uint8_t *buffer, void *params) { return bsdFlush(iclBsd(self, buffer, params), self, buffer); }
long hcpVp9BsdGen12(void *self, uint8_t *buffer, void *params) { return bsdFlush(iclVp9Bsd(self, buffer, params), self, buffer); }
long hcpSurfaceGen12(void *self, uint8_t *buffer, void *params) {
	long result = iclSurface(self, buffer, params);
	if (!result) result = appendGen12Dword(self, buffer, 0x73810002);
	return result;
}

bool iclMain() { return false; }

struct Submission { const uint32_t *batch, *batchEnd; uint32_t words; uint32_t *record; uint32_t length; uint32_t **cursor; };
bool findSubmission(void *os, void *cmd, Submission &s) {
	auto *o = static_cast<uint8_t *>(os);
	auto *ctx = o ? at<uint8_t *>(o, 0) : nullptr;
	if (!ctx || !cmd) return false;
	ctx += 8 + at<uint32_t>(o, 8) * 0x15c0;
	auto **sb = at<uint32_t **>(ctx, 0x20);
	s.batch = at<uint32_t *>(static_cast<uint8_t *>(cmd), 0x148);
	s.batchEnd = at<uint32_t *>(static_cast<uint8_t *>(cmd), 0x150);
	s.record = nullptr;
	if (sb && sb[0] && s.batch && s.batchEnd > s.batch)
		for (uint32_t *w = sb[0] - 1, n = 0; n < 4096; n++, w--)
			if ((*w & 0xffff) == 0x8200 && w + (*w >> 16) == sb[0]) { s.record = w; break; }
	s.words = s.batch && s.batchEnd > s.batch ? static_cast<uint32_t>(s.batchEnd - s.batch) : 0;
	s.length = s.record ? s.record[0] >> 16 : 0;
	s.cursor = s.record ? sb : nullptr;
	return true;
}
void syncRecordCursor(const Submission &s) {
	if (!s.cursor || !s.record) return;
	uint32_t k = 3;
	while (k + 5 <= s.length && s.record[k] & 1) k += 5;
	if (s.cursor[1] >= s.record && s.cursor[1] <= s.record + s.length) s.cursor[1] = s.record + k;
}

// Convert the ICL (Gen11) VP9 HCP batch to the Gen12 layout from nyva.
bool iclToGen12(const Submission &sub) {
	auto *b = const_cast<uint32_t *>(sub.batch);
	const uint32_t n = sub.words;
	if (n < 16 || b[0] != 0x13000082 || b[4] || b[5] != 0x10000002 || !sub.record) return false;
	uint32_t *status = nullptr;
	for (uint32_t i = 3; i + 5 <= sub.length && sub.record[i] & 1; i += 5)
		if ((sub.record[i] >> 5 & 0xfffff) == 6) status = &sub.record[i];
	if (!status) return false;
	*status = (*status & ~(0xfffffu << 5)) | 3 << 5;
	const uint32_t prologue[10] = {0x0e800000, 0x03000100, 0x10400002, b[6], b[7], b[8], 0, 0, 0, 0};
	memcpy(b, prologue, sizeof(prologue));
	bool pipeMode = false, control = false, surface = false, pba = false, bitstream = false;
	uint32_t width = 0;
	for (uint32_t i = 10; i < n;) {
		const uint32_t h = b[i];
		uint32_t length = 1;
		if (h >> 29 == 0) {
			const uint32_t op = h >> 23 & 0x3f;
			if (op == 0x0a) break;
			if (op == 0x20 || op == 0x24) b[i] = h | 0x00400000;
			if (op == 0x20) length = (h & 0x3ff) + 2;
			else if (op == 0x24 || op == 0x31 || op == 0x1d) length = (h & 0xff) + 2;
			else if (op == 0x26) length = (h & 0x3f) + 2;
		} else if (h >> 29 == 3) {
			length = h >> 16 == 0x6800 ? 1 : (h & 0xfff) + 2;
			if (h == 0x738a0001) control = true;
			if (h == 0x73800005) pipeMode = true;
			if (h == 0x73810003 && i + 2 < n) surface = (b[i + 2] & 0xf8000000) == 0x20000000 || (b[i + 2] & 0xf8000000) == 0x68000000;
			if (h == 0x73b0000a && i + 1 < n) width = (b[i + 1] & 0x3fff) + 1;
			if (h == 0x73a00001 && i + 2 < n &&
			    (iclMain() || (vp9Session && static_cast<uint64_t>(b[i + 1]) + b[i + 2] <= at<uint32_t>(vp9Session->pool, 8))))
				bitstream = true;
			if (h == 0x73820077 && i + 121 <= n) {
				static const uint8_t attributes[] = {3, 6, 9, 12, 15, 18, 21, 24, 27, 30, 33, 36, 53, 56, 59, 62, 65, 82, 85, 88, 91,
					94, 97, 100, 103, 106, 109, 112, 115, 118};
				for (const uint32_t j : attributes)
					b[i + j] = (b[i + j] & 0x1000) | (j == 3 || j == 18 || j == 21 || j == 33 || j == 82 ? 0x1a : 0xe);
				if (b[i + 6] & 0x1000) b[i + 4] = 0x6000;
				if (b[i + 15] & 0x1000) b[i + 13] = 0x1000;
				pba = true;
			}
			if (h == 0x7383001b && i + 4 < n) b[i + 3] = 6;
		} else return false;
		i += length;
	}
	if (!(pipeMode && control && surface && pba && bitstream && width && width <= 8192)) {
		static int logs;
		if (logs++ < 4) logmsg("VP9 batch check failed: pipe=%d ctrl=%d surf=%d pba=%d bs=%d w=%u n=%u", pipeMode, control, surface, pba, bitstream, width, n);
		return false;
	}
	return true;
}

long iclSubmit(void *os, void *cmd, void *a2, void *a3, void *a4, void *a5) {
	Submission sub {};
	findSubmission(os, cmd, sub);
	if (sub.words && sub.record && std::find(sub.batch, sub.batchEnd, 0x73800005U) != sub.batchEnd) {
		const bool safe = iclToGen12(sub);
		syncRecordCursor(sub);
		static int logs;
		if (safe) {
			if (logs++ < 4) logmsg("VP9 batch converted, %u dwords", sub.words);
		} else {
			if (logs++ < 8) logmsg("VP9 batch NOT converted (%u dwords) - dropped", sub.words);
			return 0;
		}
	}
	const Submit orig = iclSubmitOriginal.load(std::memory_order_acquire);
	return orig ? orig(os, cmd, a2, a3, a4, a5) : 0;
}
void hookSubmit(uint8_t *os) {
	if (!os) return;
	auto *slot = reinterpret_cast<Submit *>(os + 0x2d0);
	const Submit cur = __atomic_load_n(slot, std::memory_order_acquire);
	if (cur != iclSubmit && reinterpret_cast<uintptr_t>(cur) - iclBase < 0x232000) {
		Submit expected = nullptr;
		if (!iclSubmitOriginal.compare_exchange_strong(expected, cur, std::memory_order_acq_rel))
			expected = iclSubmitOriginal.load(std::memory_order_acquire);
		if (cur == expected) __atomic_store_n(slot, iclSubmit, std::memory_order_release);
	}
}

// ICL device check workaround: rewrite hw-caps query device id.
StructMethod iclStructMethod;
int iclHwCaps(unsigned connection, uint32_t selector, const void *in, size_t inSize, void *out, size_t *outSize) {
	const int result = iclStructMethod(connection, selector, in, inSize, out, outSize);
	if (!result && selector == 0xb && out && outSize && *outSize >= 12) {
		uint32_t &id = static_cast<uint32_t *>(out)[2];
		static const uint32_t tgl[] = {0x9a788086, 0x9a408086, 0x9a608086, 0x9a688086, 0x9a708086, 0x9a508086, 0x9a588086, 0x9a598086};
		for (uint32_t t : tgl) {
			if (id == t) {
				logmsg("ICL hw caps: device %08x -> 8a528086", id);
				id = 0x8a528086;
				break;
			}
		}
	}
	return result;
}

bool loadIclOnce() {
	void *icl = dlopen(iclPath, RTLD_NOW | RTLD_LOCAL);
	iclCreate = icl ? reinterpret_cast<Create>(dlsym(icl, "AVD_CreateAVDAccelerator")) : nullptr;
	iclDestroy = icl ? reinterpret_cast<Destroy>(dlsym(icl, "AVD_DestroyAVDAccelerator")) : nullptr;
	Dl_info info {};
	if (!iclCreate || !iclDestroy || !dladdr(reinterpret_cast<void *>(iclCreate), &info)) { logmsg("ICL driver dlopen failed: %s", dlerror()); return false; }
	iclBase = reinterpret_cast<uintptr_t>(info.dli_fbase);
	auto *vtable = reinterpret_cast<uintptr_t *>(iclBase + iclHcpVtable);
	if (vtable[0x78 / 8] != iclBase + 0x19bd50 || vtable[0x80 / 8] != iclBase + 0x19c050 || vtable[0xe0 / 8] != iclBase + 0x1a1210 ||
	    vtable[0xe8 / 8] != iclBase + 0x169fc0 ||
	    *reinterpret_cast<void **>(iclBase + iclStructMethodSlot) != dlsym(RTLD_DEFAULT, "IOConnectCallStructMethod")) {
		logmsg("ICL VA driver build not tested, VP9 off");
		iclCreate = nullptr; iclDestroy = nullptr;
		return false;
	}
	bool ok = replacePointer<StructMethod>(iclStructMethodSlot, iclHwCaps, iclStructMethod, iclBase) &&
		replacePointer<HcpCommand>(iclHcpVtable + 0x78, hcpPipeModeGen12, iclPipeMode, iclBase) &&
		replacePointer<HcpCommand>(iclHcpVtable + 0xe0, hcpBsdGen12, iclBsd, iclBase) &&
		replacePointer<HcpCommand>(iclHcpVtable + 0xe8, hcpVp9BsdGen12, iclVp9Bsd, iclBase) &&
		replacePointer<HcpCommand>(iclHcpVtable + 0x80, hcpSurfaceGen12, iclSurface, iclBase);
	logmsg("ICL driver loaded base=%#lx ok=%d", (unsigned long)iclBase, ok);
	if (!ok) { iclCreate = nullptr; iclDestroy = nullptr; }
	return ok;
}
bool loadIcl() {
	static std::once_flag once;
	static bool ok;
	std::call_once(once, [] { ok = loadIclOnce(); });
	return ok;
}

// Session routing (VP9 sessions use the ICL twin).
void forwardImpl(int I, void *self, void *a, void *b, void *c, void *d, void *e, long *resultOut) {
	std::shared_ptr<Session> active;
	{
		std::lock_guard<std::mutex> guard(lock);
		auto it = sessions.find(self);
		if (it != sessions.end() && it->second && it->second->vp9)
			active = it->second;
	}
	auto prev = std::move(vp9Session);
	vp9Session = active;
	const long result = active ? iclFn[I](active->icl, a, b, c, d, e) : tglFn[I](self, a, b, c, d, e);
	vp9Session = std::move(prev);
	*resultOut = result;
}
template <int I> long forward(void *self, void *a, void *b, void *c, void *d, void *e) {
	long r = 0;
	forwardImpl(I, self, a, b, c, d, e, &r);
	return r;
}
template <int... I> void forwardAll(uint8_t *table, std::integer_sequence<int, I...>) {
	((*reinterpret_cast<void **>(table + 8 + I * 8) = reinterpret_cast<void *>(forward<I>)), ...);
}

long createSession(void *out, void *input, void *b, void *c, void *d, void *e) {
	const long result = tglFn[0](out, input, b, c, d, e);
	if (result || !*static_cast<void **>(out) || !input) return result;
	struct Input { uint32_t index; void *accelerator; } twinInput = *static_cast<Input *>(input);
	{
		std::lock_guard<std::mutex> guard(lock);
		auto it = twins.find(twinInput.accelerator);
		if (it == twins.end()) return result;
		twinInput.accelerator = it->second;
	}
	void *icl = nullptr;
	const long iclResult = iclFn[0](&icl, &twinInput, b, c, d, e);
	if (iclResult || !icl) {
		logmsg("ICL session failed %ld", iclResult);
		return result;
	}
	auto s = std::make_shared<Session>();
	s->icl = icl;
	std::lock_guard<std::mutex> guard(lock);
	sessions[*static_cast<void **>(out)] = std::move(s);
	return result;
}
long allocatePool(void *self, void *input, void *b, void *c, void *d, void *e) {
	const long result = tglFn[5](self, input, b, c, d, e);
	auto *in = static_cast<uint8_t *>(input);
	if (result || !in || at<uint32_t>(in, 0) || at<uint32_t>(in, 0x14) != 1 || !at<void **>(in, 0x18)) return result;
	std::lock_guard<std::mutex> guard(lock);
	auto it = sessions.find(self);
	if (it != sessions.end() && it->second) {
		memcpy(it->second->pool, in, sizeof(it->second->pool));
		it->second->tglBuffer = at<void **>(in, 0x18)[0];
	}
	return result;
}
long destroySession(void *self, void *a, void *b, void *c, void *d, void *e) {
	std::shared_ptr<Session> session;
	{
		std::lock_guard<std::mutex> guard(lock);
		auto it = sessions.find(self);
		if (it != sessions.end()) {
			session = std::move(it->second);
			sessions.erase(it);
		}
	}
	long result = tglFn[1](self, a, b, c, d, e);
	if (session && session->icl) {
		if (session->vp9) at<void *>(static_cast<uint8_t *>(session->icl), 0x90) = nullptr;
		const long iclResult = iclFn[1](session->icl, a, b, c, d, e);
		if (session->vp9) result = iclResult;
	}
	return result;
}
long freePool(void *self, void *type, void *b, void *c, void *d, void *e) {
	std::shared_ptr<Session> session;
	{
		std::lock_guard<std::mutex> guard(lock);
		auto it = sessions.find(self);
		if (it != sessions.end() && it->second && it->second->vp9) session = it->second;
	}
	if (!session || !session->icl) return tglFn[6](self, type, b, c, d, e);
	const bool bitstream = !static_cast<uint32_t>(reinterpret_cast<uintptr_t>(type));
	if (bitstream) at<void *>(static_cast<uint8_t *>(session->icl), 0x90) = nullptr;
	const long result = iclFn[6](session->icl, type, b, c, d, e);
	if (bitstream) tglFn[6](self, type, b, c, d, e);
	return result;
}
long createAccelerators(void *self, void *requests, void *b, void *c, void *d, void *e) {
	bool vp9 = false;
	auto *list = requests ? *static_cast<uint8_t **>(requests) : nullptr;
	for (uint32_t i = 0; list && i < at<uint32_t>(list, 0); i++)
		for (auto *r = at<uint8_t **>(list, 8)[i]; r; r = at<uint8_t *>(r, 0x38))
			vp9 |= at<uint32_t>(r, 0) == 1 && at<uint64_t>(r, 8) == 0x1000;
	std::shared_ptr<Session> session;
	uint32_t poolBytes = 0;
	void *tglBuf = nullptr;
	{
		std::lock_guard<std::mutex> guard(lock);
		auto it = sessions.find(self);
		if (vp9 && it != sessions.end() && it->second && it->second->tglBuffer) {
			session = it->second;
			poolBytes = static_cast<uint32_t>(round_page(at<uint32_t>(session->pool, 8)));
			tglBuf = session->tglBuffer;
		}
	}
	if (!session) return tglFn[2](self, requests, b, c, d, e);
	auto *pool = static_cast<uint8_t *>(session->icl) + 0x80;
	reinterpret_cast<int (*)(uint8_t *)>(iclBase + iclPoolInit)(pool);
	at<uint32_t>(pool, 4) = 1;
	at<uint32_t>(pool, 8) = poolBytes;
	at<void *>(pool, 0x10) = tglBuf;
	const int result = reinterpret_cast<int (*)(void *, uint8_t *, uint32_t)>(iclBase + iclPoolWrap)(at<void *>(static_cast<uint8_t *>(session->icl), 0x38),
	                                                                                                pool + 0x10, poolBytes);
	if (result) {
		logmsg("ICL bitstream pool failed %d", result);
		return result;
	}
	at<uint32_t>(pool, 0xc) = 1;
	{
		std::lock_guard<std::mutex> guard(lock);
		session->vp9 = true;
	}
	logmsg("VP9 session on the ICL VA driver");
	return iclFn[2](session->icl, requests, b, c, d, e);
}

} // namespace

extern "C" __attribute__((visibility("default")))
int AVD_CreateAVDAccelerator(void **accelerator, const void *input, void *metadata) {
	if (!loadDriver()) return 7;
	if (!appleGvaTested()) return driverCreate(accelerator, input, metadata);
	const bool icl = loadIcl();
	int result = driverCreate(accelerator, input, metadata);
	if (result || !*accelerator) { logmsg("stock AVD_Create failed %d", result); return result; }
	auto *table = static_cast<uint8_t *>(*accelerator);
	auto *context = *reinterpret_cast<uint8_t **>(table);
	auto *original = context ? *reinterpret_cast<Description **>(context + 0x30) : nullptr;
	void *twin = nullptr;
	const uint8_t *vp9Entry = nullptr;
	uint8_t iclMetadata[0x40] {};
	if (icl && !iclCreate(&twin, input, iclMetadata) && twin) {
		auto *d = *reinterpret_cast<Description **>(iclMetadata + 8);
		for (uint32_t i = 0; d && i < d->count && !vp9Entry; i++)
			for (auto *e = d->slot[i]; e && !vp9Entry; e = *reinterpret_cast<uint8_t **>(e + 0x430))
				if (at<uint32_t>(e, 0) == 1 && at<uint64_t>(e, 8) == 0x1000) vp9Entry = e;
		if (!vp9Entry) {
			logmsg("ICL twin has no VP9 template entry; twin disabled");
			iclDestroy(twin);
			twin = nullptr;
		} else {
			logmsg("ICL twin=%p vp9Entry=%p", twin, (const void *)vp9Entry);
		}
	}
	auto *description = convert(original, vp9Entry);
	if (!description) {
		logmsg("unexpected accelerator description: original=%p count=%u", (const void *)original, original ? original->count : 0);
		if (twin) iclDestroy(twin);
		driverDestroy(*accelerator);
		*accelerator = nullptr;
		return 7;
	}
	{
		std::lock_guard<std::mutex> guard(lock);
		descriptions[*accelerator] = description;
	}
	auto *slot = reinterpret_cast<GetParameter *>(table + 0x80);
	if (!driverGetParameter) driverGetParameter = *slot;
	*slot = getParameter;
	if (twin) {
		static std::once_flag once;
		std::call_once(once, [&] {
			memcpy(tglFn, table + 8, sizeof(tglFn));
			memcpy(iclFn, static_cast<uint8_t *>(twin) + 8, sizeof(iclFn));
		});
		forwardAll(table, std::make_integer_sequence<int, 16>{});
		*reinterpret_cast<void **>(table + 8) = reinterpret_cast<void *>(createSession);
		*reinterpret_cast<void **>(table + 0x10) = reinterpret_cast<void *>(destroySession);
		*reinterpret_cast<void **>(table + 0x18) = reinterpret_cast<void *>(createAccelerators);
		*reinterpret_cast<void **>(table + 0x30) = reinterpret_cast<void *>(allocatePool);
		*reinterpret_cast<void **>(table + 0x38) = reinterpret_cast<void *>(freePool);
		std::lock_guard<std::mutex> guard(lock);
		twins[*accelerator] = twin;
	}
	*reinterpret_cast<void **>(static_cast<uint8_t *>(metadata) + 8) = description;
	return 0;
}

extern "C" __attribute__((visibility("default")))
int AVD_DestroyAVDAccelerator(void *accelerator) {
	if (!loadDriver()) return 5;
	void *description = nullptr, *twin = nullptr;
	{
		std::lock_guard<std::mutex> guard(lock);
		auto it = descriptions.find(accelerator);
		if (it != descriptions.end()) { description = it->second; descriptions.erase(it); }
		auto t = twins.find(accelerator);
		if (t != twins.end()) { twin = t->second; twins.erase(t); }
	}
	const int result = driverDestroy(accelerator);
	if (twin) iclDestroy(twin);
	free(description);
	return result;
}
