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
// Known entry points (verified by dlsym/disassembly, 2026-12-14):
//   int AVD_CreateAVDAccelerator(void **out, const void *opts, void *ctx)
//     - *out is NULLed first; allocates a 0x90-byte accelerator object whose
//       first field points at a 0x38-byte copy of opts[0..0x28) (5 Qwords
//       copied from opts+0x00..0x20); returns 7 when allocation fails.
//   int AVD_DestroyAVDAccelerator(void *accel)
// AppleGVA resolves both by plain name via dlsym on this bundle's handle.
#include <dlfcn.h>
#include <stdint.h>
#include <string>

namespace {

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

}  // namespace

extern "C" int AVD_CreateAVDAccelerator(void **out, const void *opts, void *ctx) {
	if (!loadOrig() || !g_origCreate) return 7;
	// TODO(vp9): inspect the config in opts (first 0x28 bytes are copied by
	// the original driver) and intercept VP9 profile/config requests here,
	// once the AVD config layout is mapped from AppleGVA. Until then this
	// impostor must remain a pure passthrough.
	return g_origCreate(out, opts, ctx);
}

extern "C" int AVD_DestroyAVDAccelerator(void *accel) {
	if (!loadOrig() || !g_origDestroy) return 7;
	return g_origDestroy(accel);
}
