// XePlus Tahoe VP9 VA adapter.
// Routes VP9 sessions to a twin accelerator built by Tahoe's system ICL VA
// driver and converts its Gen11 HCP commands to Gen12 before submission; all
// other sessions stay on the original TGL VA driver (preserved as
// Contents/Resources/AppleIntelTGLGraphicsVADriver.orig).
//
// Portions of the VP9 twin, Gen11->Gen12 command conversion and ICL build
// offsets derive from NootedYellow tools/nyva (umeow0716), licensed under the
// Thou Shalt Not Profit License 1.0; see THIRD_PARTY.md and docs/SOURCES.md.
#include <dlfcn.h>
#include <os/log.h>
#include <sys/mman.h>
#include <unistd.h>
#include <algorithm>
#include <cstdarg>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <vector>
#include <mutex>
#include <utility>

#ifndef TGL_ORIG_NAME
#define TGL_ORIG_NAME "../Resources/Donor/AppleIntelTGLGraphicsVADriver.orig"
#endif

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
bool driverTried;
GetParameter driverGetParameter;

// Load stock TGL VA driver sitting next to this image.
bool loadDriver() {
	if (driverCreate && driverDestroy) return true;
	if (driverTried) return false;
	driverTried = true;
	Dl_info self {};
	if (!dladdr(reinterpret_cast<void *>(&AVD_CreateAVDAccelerator), &self) || !self.dli_fname) return false;
	char path[1024];
	strlcpy(path, self.dli_fname, sizeof(path));
	if (auto *slash = strrchr(path, '/')) slash[1] = 0;
	else return false;
	strlcat(path, TGL_ORIG_NAME, sizeof(path));
	void *driver = dlopen(path, RTLD_NOW | RTLD_LOCAL);
	if (!driver) { logmsg("stock driver load failed: %s", dlerror()); return false; }
	driverCreate = reinterpret_cast<Create>(dlsym(driver, "AVD_CreateAVDAccelerator"));
	driverDestroy = reinterpret_cast<Destroy>(dlsym(driver, "AVD_DestroyAVDAccelerator"));
	Dl_info info {};
	if (driverCreate && dladdr(reinterpret_cast<void *>(driverCreate), &info)) driverBase = reinterpret_cast<uintptr_t>(info.dli_fbase);
	logmsg("stock driver loaded base=%#lx create=%p destroy=%p", (unsigned long)driverBase, (void *)driverCreate, (void *)driverDestroy);
	return driverCreate && driverDestroy;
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
Submit iclSubmitOriginal;
std::map<void *, void *> twins; // TGL accelerator -> ICL twin
struct Session {
	void *icl;
	bool vp9;
	uint8_t pool[0x20];
	void *tglBuffer;
};
thread_local Session *vp9Session;
std::map<void *, Session> sessions;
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
	if (!(pipeMode && control && surface && pba && bitstream && width && width <= 4096)) {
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
	return iclSubmitOriginal(os, cmd, a2, a3, a4, a5);
}
void hookSubmit(uint8_t *os) {
	if (os && at<Submit>(os, 0x2d0) != iclSubmit && reinterpret_cast<uintptr_t>(at<Submit>(os, 0x2d0)) - iclBase < 0x232000) {
		if (!iclSubmitOriginal) iclSubmitOriginal = at<Submit>(os, 0x2d0);
		if (at<Submit>(os, 0x2d0) == iclSubmitOriginal) at<Submit>(os, 0x2d0) = iclSubmit;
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
	void *icl = nullptr;
	{
		std::lock_guard<std::mutex> guard(lock);
		auto it = sessions.find(self);
		if (it != sessions.end() && it->second.vp9) {
			icl = it->second.icl;
			vp9Session = &it->second;
		}
	}
	const long result = icl ? iclFn[I](icl, a, b, c, d, e) : tglFn[I](self, a, b, c, d, e);
	vp9Session = nullptr;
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
	std::lock_guard<std::mutex> guard(lock);
	sessions[*static_cast<void **>(out)] = {icl};
	return result;
}
long allocatePool(void *self, void *input, void *b, void *c, void *d, void *e) {
	const long result = tglFn[5](self, input, b, c, d, e);
	auto *in = static_cast<uint8_t *>(input);
	if (result || !in || at<uint32_t>(in, 0) || at<uint32_t>(in, 0x14) != 1 || !at<void **>(in, 0x18)) return result;
	std::lock_guard<std::mutex> guard(lock);
	auto it = sessions.find(self);
	if (it != sessions.end()) {
		memcpy(it->second.pool, in, sizeof(it->second.pool));
		it->second.tglBuffer = at<void **>(in, 0x18)[0];
	}
	return result;
}
long destroySession(void *self, void *a, void *b, void *c, void *d, void *e) {
	Session session {};
	{
		std::lock_guard<std::mutex> guard(lock);
		auto it = sessions.find(self);
		if (it != sessions.end()) {
			session = it->second;
			sessions.erase(it);
		}
	}
	long result = tglFn[1](self, a, b, c, d, e);
	if (session.icl) {
		if (session.vp9) at<void *>(static_cast<uint8_t *>(session.icl), 0x90) = nullptr;
		const long iclResult = iclFn[1](session.icl, a, b, c, d, e);
		if (session.vp9) result = iclResult;
	}
	return result;
}
long freePool(void *self, void *type, void *b, void *c, void *d, void *e) {
	void *icl = nullptr;
	{
		std::lock_guard<std::mutex> guard(lock);
		auto it = sessions.find(self);
		if (it != sessions.end() && it->second.vp9) icl = it->second.icl;
	}
	if (!icl) return tglFn[6](self, type, b, c, d, e);
	const bool bitstream = !static_cast<uint32_t>(reinterpret_cast<uintptr_t>(type));
	if (bitstream) at<void *>(static_cast<uint8_t *>(icl), 0x90) = nullptr;
	const long result = iclFn[6](icl, type, b, c, d, e);
	if (bitstream) tglFn[6](self, type, b, c, d, e);
	return result;
}
long createAccelerators(void *self, void *requests, void *b, void *c, void *d, void *e) {
	bool vp9 = false;
	auto *list = requests ? *static_cast<uint8_t **>(requests) : nullptr;
	for (uint32_t i = 0; list && i < at<uint32_t>(list, 0); i++)
		for (auto *r = at<uint8_t **>(list, 8)[i]; r; r = at<uint8_t *>(r, 0x38))
			vp9 |= at<uint32_t>(r, 0) == 1 && at<uint64_t>(r, 8) == 0x1000;
	Session *session = nullptr;
	{
		std::lock_guard<std::mutex> guard(lock);
		auto it = sessions.find(self);
		if (vp9 && it != sessions.end() && it->second.tglBuffer) session = &it->second;
	}
	if (!session) return tglFn[2](self, requests, b, c, d, e);
	auto *pool = static_cast<uint8_t *>(session->icl) + 0x80;
	reinterpret_cast<int (*)(uint8_t *)>(iclBase + iclPoolInit)(pool);
	at<uint32_t>(pool, 4) = 1;
	at<uint32_t>(pool, 8) = static_cast<uint32_t>(round_page(at<uint32_t>(session->pool, 8)));
	at<void *>(pool, 0x10) = session->tglBuffer;
	const int result = reinterpret_cast<int (*)(void *, uint8_t *, uint32_t)>(iclBase + iclPoolWrap)(at<void *>(static_cast<uint8_t *>(session->icl), 0x38),
	                                                                                                pool + 0x10, at<uint32_t>(pool, 8));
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
