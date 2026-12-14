// GVAX decoder plug-in factory wrapper skeleton (WIP, not installed).
//
// The stock factory GVACODEC_VTDecoder_CreateInstance (AppleGVAVPXDecoder
// bundle, verified by disassembly 2026-12-14):
//   - pthread_once loads AppleGVA.framework and resolves
//     AVFCODEC2_CreateMediaAcceleratorInterface by name
//   - calls it to create the AppleGVA decoder object, wraps it in a CM
//     object (fields: +0x08 GVA object, +0x60 flag set when type=='qvp9',
//     +0x64=1, +0x70=0, +0xd0=4 for qvp9), returns *out
//   - error returns: -12903 bundle missing, -12907 resolve failed,
//     -12904 decoder-object creation failed (FigSignalError codes)
//
// Measured: the factory succeeds standalone on this machine (in-process
// probe, both 'qvp9' and 0 type args), so the VP9 refusal for
// VTDecompressionSessionCreate (-12906, no VTDecoderXPCService spawn)
// happens in VideoToolbox client-side matching BEFORE factory creation
// (capability advertisement), not inside the factory. The staged
// IOGVAVP9DecodeCapabilities publication in XePlus (9f6631b) targets
// exactly that matching layer; this stub exists for the next layer down:
// if matching passes, intercept StartSession (GVAVP9_VTDecoder_StartSession
// in the stock bundle) to route VP9 sessions to the AVD companion.
//
// NOTE: AppleGVAVPXDecoder.bundle lives on the sealed system volume.
// Replacing it is likely infeasible without breaking the seal, unlike the
// /Library/GPUBundles VA driver this project already impostors. Treat this
// file as design documentation unless a Cryptex-safe install route appears.
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <string>

namespace {

using FactoryFn = int (*)(uint32_t type, void *refcon, void **out);

FactoryFn g_origFactory = nullptr;
bool g_triedLoad = false;

bool loadOrig() {
	if (g_origFactory) return true;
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
	g_origFactory = reinterpret_cast<FactoryFn>(dlsym(handle, "GVACODEC_VTDecoder_CreateInstance"));
	return g_origFactory != nullptr;
}

}  // namespace

extern "C" int GVACODEC_VTDecoder_CreateInstance(uint32_t type, void *refcon, void **out) {
	if (!loadOrig() || !g_origFactory) return -12907;
	FILE *f = fopen("/tmp/xeguc_gvax.log", "a");
	if (f) {
		fprintf(f, "GVACODEC factory type=0x%08x refcon=%p out=%p\n", type, refcon, (void *)out);
		fclose(f);
	}
	// TODO(vp9): wrap the returned CM object's StartSession method to route
	// VP9 sessions to the AVD companion (see README layer map, L2/L4).
	return g_origFactory(type, refcon, out);
}
