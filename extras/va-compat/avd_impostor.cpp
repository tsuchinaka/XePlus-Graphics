// AVD VA-driver impostor skeleton (WIP, not installed).
//
// Replaces AppleIntelTGLGraphicsVADriver's binary the way the Metal
// impostor (extras/mtl-compat) replaces the MTLDriver's: exports the same
// entry points, delegates to impostor_orig.dylib in the same bundle, and
// intercepts only VP9 accelerator/config creation once the AVD contract
// is fully mapped. Today this is a pure passthrough — behavior identical
// to stock. See README.md in this directory for the contract map and the
// unknowns that block real VP9 interception.
//
// Accelerator-object internals (disassembly, 2026-12-14): after the config
// copy, AVD_CreateAVDAccelerator fills the 0x90-byte object from template
// tables at VA 0x754D00/0x754E20/0x754F30/0x754F50 (15/13/4/5 slots): each
// slot gets a NULL-terminated list of 0x430-byte template blocks memcpy'd
// in and linked via +0x428. Templates are resource descriptors (magic
// 0x3E9/0x3EA/0x3EB/0xC0ED, pixel formats NV12/P010/rawb/Y16V) — there is
// no per-codec factory table and no VP9 slot to hijack; interception must
// happen at the opts/config level in AVD_CreateAVDAccelerator itself.
//
// Method table at accel+0x08..+0x80 (16 slots, classified statically by
// callees/strings — XePlus-Lab/research/avd-method-slots.txt):
//   +0x08 Gen75IntelGVARendererCreateDriver (IOAccelDevice/Shared create)
//   +0x10 renderer destroy (IOAccel releases, operator delete)
//   +0x18 CreateContext-class (IOConnectCallStructMethod + calloc)
//   +0x20 context teardown-class (IOConnectCallStructMethod only)
//   +0x28..+0x48 internal helpers (no external calls; unclassified)
//   +0x50 internal helper (unclassified)
//   +0x58 Gen75IntelGVAScheduleAVDCommands (submission entry)
//   +0x60 internal helper (unclassified)
//   +0x68 xscript get/setparam plumbing
//   +0x70 internal helper (unclassified)
//   +0x78 Gen75IntelGVASetDriverParameter
//   +0x80 Gen75IntelGVAGetDriverParameter
// Interception design: after orig create succeeds, wrap slots +0x18,
// +0x20 and +0x58 in the returned object (save originals, install
// trampolines that inspect codec/context args and route VP9 to the
// companion implementation, everything else to the originals).

//
// L1 note (VideoToolbox matching, measured): client-side enumeration for
// vp09/qvp9 requires the AllowAlternateDecoderSelection matching option
// (gate byte 0x44f40 stays 0 on Intel - its setter is dead code, sentinel
// initializes to 0, verified by runtime readback). Neither
// VTIsHardwareDecodeSupported nor browsers set it, so VP9 session
// creation normally never reaches this driver. Even with matching
// bypassed manually, AppleGVA's VP9 createContext fails earlier
// (resource-template/format lookups in 0x5ded80, before the driver
// slot): controlled capture 2026-12-14 07:12 with H264 control in the
// same service process logged zero AVD_Create calls for VP9. The
// IOGVAVP9DecodeCapabilities query (flow vtable +0x20) is a separate
// slot not consulted on the session-create path. This impostor only
// becomes relevant once L3 createContext succeeds.
//
// Live evidence (2026-12-14 capture through an always-hook test build,
// rolled back after): during a full H264 AVAssetReader decode the ONLY
// table slot called was +0x18, exactly once at context creation:
//   args: this, gpuVA(packed, aperture 0x7000_00000000), 1, ptr, handle,
//         ptr, ptr, 0
// Slots +0x58 (Schedule) and +0x78/+0x80 (params) were never called in
// the decode path — submission bypasses the table via IOAccel resources
// from the accelerator object. AVD_Create itself is lazy (first decode,
// not session creation) and cached per service process.
//
// Known entry points (verified by dlsym/disassembly, 2026-12-14):
//   int AVD_CreateAVDAccelerator(void **out, const void *opts, void *ctx)
//     - *out is NULLed first; allocates a 0x90-byte accelerator object whose
//       first field points at a 0x38-byte copy of opts[0..0x28) (5 Qwords
//       copied from opts+0x00..0x20); returns 7 when allocation fails.
//   int AVD_DestroyAVDAccelerator(void *accel)
// AppleGVA resolves both by plain name via dlsym on this bundle's handle.
#include <dlfcn.h>
#include <os/log.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string>

namespace {

// Observed opts layout (disassembly of AVD_CreateAVDAccelerator, VA driver
// file VA 0x2B903): the driver copies five Qwords from opts+0x00..0x20 into
// a freshly allocated 0x38-byte config struct, whose +0x18 field is then
// overwritten with the accelerator object pointer.
//
// Caller-side construction mapped from AppleGVA (cache vmaddr
// 0x7ffa0c59f7a6 function, PluginConnect flow): the stack opts struct is
//   +0x00 u32  flagA = (this+0x44C == -1) ? -1 : 0
//   +0x04 u32  padding (unwritten)
//   +0x08 ptr  (this+0x44C != -1) ? &this[0x450] : NULL
//   +0x10 u32  flagB = (this+0x44C != -1) ? -1 : 0
//   +0x18..0x27 zeroed
// The field at this+0x428 that PluginConnect range-gates is the GPU
// *family* ID (0x1080000 | familyBits: HD4000=2, HD5000=4, BDW=8, SKL=0x10,
// KBL=0x20, ICL=0x80 — from legacy __DATA family->bundle descriptor tables;
// TGL is absent there and selected via the modern IOAccel path, likely
// sharing ICL's 0x80 bit behind the single-value 0x1080080 accept).
// Codec selection itself travels via the ctx argument (3rd), not via the
// copied opts Qwords — the log probe below exists to map it from live
// create attempts once installed for testing.
struct AvdOptsProbe {
	uint32_t flagA;
	uint32_t padding;
	const void *fieldPtr;
	uint32_t flagB;
	uint32_t reserved14;
	uint64_t zero18;
	uint64_t zero20;
};

os_log_t g_log = nullptr;

void logOpts(const void *opts, const void *ctx) {
	if (!g_log) g_log = os_log_create("com.tsuchinaka.xegucavd", "create");
	if (opts) {
		const AvdOptsProbe *p = static_cast<const AvdOptsProbe *>(opts);
		os_log_info(g_log, "AVD_Create opts: flagA=%{public}08x ptr=%{public}p flagB=%{public}08x zero18=%{public}016llx zero20=%{public}016llx",
		            p->flagA, p->fieldPtr, p->flagB,
		            (unsigned long long)p->zero18, (unsigned long long)p->zero20);
		FILE *f = fopen("/tmp/xeguc_avd.log", "a");
		if (f) {
			fprintf(f, "AVD_Create opts: flagA=%08x ptr=%p flagB=%08x zero18=%016llx zero20=%016llx\n",
			        p->flagA, p->fieldPtr, p->flagB,
			        (unsigned long long)p->zero18, (unsigned long long)p->zero20);
			fclose(f);
		}
	}
	if (ctx) {
		const uint64_t *q = static_cast<const uint64_t *>(ctx);
		os_log_info(g_log, "AVD_Create ctx : %{public}016llx %{public}016llx %{public}016llx %{public}016llx %{public}016llx %{public}016llx",
		            (unsigned long long)q[0], (unsigned long long)q[1],
		            (unsigned long long)q[2], (unsigned long long)q[3],
		            (unsigned long long)q[4], (unsigned long long)q[5]);
		FILE *f = fopen("/tmp/xeguc_avd.log", "a");
		if (f) {
			fprintf(f, "AVD_Create ctx : %016llx %016llx %016llx %016llx %016llx %016llx\n",
			        (unsigned long long)q[0], (unsigned long long)q[1],
			        (unsigned long long)q[2], (unsigned long long)q[3],
			        (unsigned long long)q[4], (unsigned long long)q[5]);
			fclose(f);
		}
	}
}

using CreateFn = int (*)(void **out, const void *opts, void *ctx);
using DestroyFn = int (*)(void *accel);

CreateFn g_origCreate = nullptr;
DestroyFn g_origDestroy = nullptr;
bool g_triedLoad = false;

bool loadOrig() {
	if (g_origCreate && g_origDestroy) return true;
	if (g_triedLoad) return false;
	g_triedLoad = true;

	Dl_info info{};
	if (!dladdr(reinterpret_cast<void *>(&loadOrig), &info) || !info.dli_fname) return false;
	std::string selfPath(info.dli_fname);
	const size_t slash = selfPath.find_last_of('/');
	if (slash == std::string::npos) return false;
	const std::string origPath = selfPath.substr(0, slash + 1) + "impostor_orig.dylib";

	void *handle = dlopen(origPath.c_str(), RTLD_NOW | RTLD_GLOBAL);
	if (!handle) return false;
	g_origCreate = reinterpret_cast<CreateFn>(dlsym(handle, "AVD_CreateAVDAccelerator"));
	g_origDestroy = reinterpret_cast<DestroyFn>(dlsym(handle, "AVD_DestroyAVDAccelerator"));
	return g_origCreate && g_origDestroy;
}

// Capture trampolines for the classified slots (see README slot map):
// +0x18 CreateContext-class, +0x58 ScheduleAVDCommands,
// +0x78 SetDriverParameter, +0x80 GetDriverParameter. Installed only when
// XEGUC_AVD_HOOKS=1 is present in the VSDecoderXPCService environment
// (launchctl setenv before starting a capture, unset after): each logs its
// first 8 integer/pointer args and forwards verbatim. Method signatures
// are not yet mapped, so arg types are treated as opaque uintptr_t —
// adequate for layout discovery, not for production interception.
using GenericFn = uintptr_t (*)(uintptr_t, uintptr_t, uintptr_t, uintptr_t,
                                uintptr_t, uintptr_t, uintptr_t, uintptr_t);
GenericFn g_orig18 = nullptr, g_orig58 = nullptr, g_orig78 = nullptr, g_orig80 = nullptr;

void logCall(const char *name, uintptr_t a0, uintptr_t a1, uintptr_t a2, uintptr_t a3,
             uintptr_t a4, uintptr_t a5, uintptr_t a6, uintptr_t a7) {
	FILE *f = fopen("/tmp/xeguc_avd.log", "a");
	if (!f) return;
	fprintf(f, "%s args: %016llx %016llx %016llx %016llx %016llx %016llx %016llx %016llx\n", name,
	        (unsigned long long)a0, (unsigned long long)a1, (unsigned long long)a2,
	        (unsigned long long)a3, (unsigned long long)a4, (unsigned long long)a5,
	        (unsigned long long)a6, (unsigned long long)a7);
	fclose(f);
}

uintptr_t hook18(uintptr_t a0, uintptr_t a1, uintptr_t a2, uintptr_t a3, uintptr_t a4, uintptr_t a5, uintptr_t a6, uintptr_t a7) {
	logCall("slot+0x18", a0, a1, a2, a3, a4, a5, a6, a7);
	return g_orig18(a0, a1, a2, a3, a4, a5, a6, a7);
}
uintptr_t hook58(uintptr_t a0, uintptr_t a1, uintptr_t a2, uintptr_t a3, uintptr_t a4, uintptr_t a5, uintptr_t a6, uintptr_t a7) {
	logCall("slot+0x58", a0, a1, a2, a3, a4, a5, a6, a7);
	return g_orig58(a0, a1, a2, a3, a4, a5, a6, a7);
}
uintptr_t hook78(uintptr_t a0, uintptr_t a1, uintptr_t a2, uintptr_t a3, uintptr_t a4, uintptr_t a5, uintptr_t a6, uintptr_t a7) {
	logCall("slot+0x78", a0, a1, a2, a3, a4, a5, a6, a7);
	return g_orig78(a0, a1, a2, a3, a4, a5, a6, a7);
}
uintptr_t hook80(uintptr_t a0, uintptr_t a1, uintptr_t a2, uintptr_t a3, uintptr_t a4, uintptr_t a5, uintptr_t a6, uintptr_t a7) {
	logCall("slot+0x80", a0, a1, a2, a3, a4, a5, a6, a7);
	return g_orig80(a0, a1, a2, a3, a4, a5, a6, a7);
}

void installHooks(void *accel) {
	if (!accel || !getenv("XEGUC_AVD_HOOKS")) return;
	uint64_t *slots = static_cast<uint64_t *>(accel);
	auto hook = [&](int qwordIndex, GenericFn tramp, GenericFn *orig) {
		if (!*orig) *orig = reinterpret_cast<GenericFn>(slots[qwordIndex]);
		slots[qwordIndex] = reinterpret_cast<uint64_t>(reinterpret_cast<void *>(tramp));
	};
	hook(3, &hook18, &g_orig18);    // accel+0x18
	hook(11, &hook58, &g_orig58);   // accel+0x58
	hook(15, &hook78, &g_orig78);   // accel+0x78
	hook(16, &hook80, &g_orig80);   // accel+0x80
}

}  // namespace

extern "C" int AVD_CreateAVDAccelerator(void **out, const void *opts, void *ctx) {
	if (!loadOrig() || !g_origCreate) return 7;
	// Debug aid (remove before any distribution): record the opts Qwords
	// AppleGVA passes so the codec/config fields can be mapped empirically
	// by contrasting H264 vs VP9 session attempts.
	logOpts(opts, ctx);
	// TODO(vp9): intercept VP9 profile/config requests here, once the AVD
	// config layout is mapped. Until then this impostor must remain a pure
	// passthrough.
	int rc = g_origCreate(out, opts, ctx);
	if (rc == 0 && out && *out) {
		// Accelerator object: +0x00 = config copy ptr, +0x08..+0x80 = the
		// 16-entry method table (driver VAs 0x135D9..0x161C3 at build time).
		// Dump the slots so interception can patch individual methods once
		// their roles are identified.
		const uint64_t *slots = static_cast<const uint64_t *>(*out);
		FILE *f = fopen("/tmp/xeguc_avd.log", "a");
		if (f) {
			fprintf(f, "AVD_Create accel methods:");
			for (int i = 0; i < 16; ++i) fprintf(f, " %016llx", (unsigned long long)slots[1 + i]);
			fprintf(f, "\n");
			fclose(f);
		}
		installHooks(*out);
	}
	return rc;
}

extern "C" int AVD_DestroyAVDAccelerator(void *accel) {
	if (!loadOrig() || !g_origDestroy) return 7;
	return g_origDestroy(accel);
}
