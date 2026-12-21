// WXEG4 Metal 14+ / MoltenVK compatibility shim for legacy Intel TGL Metal driver (16.0.32).
// Loaded as a re-exporting wrapper around original impostor_orig.dylib inside
// AppleIntelTGLGraphicsMTLDriver.bundle.
//
// Hot-path optimization:
//   Caches MTLIGAccel* Class pointers and direct native IMPs once on first sight
//   so every render/compute buffer bind reduces to a single Class pointer compare
//   and direct C function-pointer tail call (no class_getName, no strncmp, no
//   secondary objc_msgSend).

#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#import <dispatch/dispatch.h>
#import <mach/mach_time.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>
#import <pthread.h>
#import <os/lock.h>
#import <sys/sysctl.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>
#import <stdint.h>
#import "wxeg4_compile_queue.h"

// --- Fast Tahoe descriptor wrappers ---
// impostor_orig.dylib's _descriptorPrivate wrappers call dladdr()/strlen()/strcmp()
// on every render pass, pipeline descriptor and color attachment access to decide
// whether the caller is inside AppleIntelTGLGraphicsMTLDriver. Resolve the driver's
// __TEXT range once and replace the per-call symbolication with a range check while
// preserving the original descriptor-copy/fixup behavior.
typedef id (*Wxeg4DescriptorFn)(id, SEL);
static uintptr_t gWxeg4MtlDriverLo = 0, gWxeg4MtlDriverHi = 0;
static Wxeg4DescriptorFn gWxeg4NativePass = NULL, gWxeg4NativeAttachment = NULL;
static Wxeg4DescriptorFn gWxeg4RealRender = NULL, gWxeg4FakeRender = NULL;
static Wxeg4DescriptorFn gWxeg4OrigRenderPass = NULL, gWxeg4OrigRender = NULL, gWxeg4OrigAttachment = NULL;
static __thread uint8_t gWxeg4PassStorage[0xc0] __attribute__((aligned(16)));
static __thread uint64_t gWxeg4AttachmentStorage;

static void wxeg4ResolveMtlDriverRange(void) {
    static const char suffix[] = "/AppleIntelTGLGraphicsMTLDriver.bundle/Contents/MacOS/AppleIntelTGLGraphicsMTLDriver";
    const size_t k = sizeof(suffix) - 1;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name) continue;
        const size_t n = strlen(name);
        if (n < k || strcmp(name + n - k, suffix) != 0) continue;
        const struct mach_header_64 *h = (const struct mach_header_64 *)_dyld_get_image_header(i);
        if (!h || h->magic != MH_MAGIC_64) continue;
        const struct load_command *lc = (const struct load_command *)(h + 1);
        for (uint32_t j = 0; j < h->ncmds; j++) {
            if (lc->cmd == LC_SEGMENT_64) {
                const struct segment_command_64 *seg = (const struct segment_command_64 *)lc;
                if (strncmp(seg->segname, "__TEXT", 16) == 0) {
                    gWxeg4MtlDriverLo = (uintptr_t)h + (uintptr_t)seg->vmaddr;
                    gWxeg4MtlDriverHi = gWxeg4MtlDriverLo + (uintptr_t)seg->vmsize;
                    return;
                }
            }
            lc = (const struct load_command *)((const char *)lc + lc->cmdsize);
        }
    }
}

static inline BOOL wxeg4CallerInMtlDriver(void *ret) {
    const uintptr_t p = (uintptr_t)ret;
    return gWxeg4MtlDriverHi > gWxeg4MtlDriverLo && p >= gWxeg4MtlDriverLo && p < gWxeg4MtlDriverHi;
}

static void *wxeg4FindLocalSymbol(const char *name) {
    void *anchor = dlsym(RTLD_DEFAULT, "xe_install_descriptor_placement");
    if (!anchor) return NULL;
    Dl_info info;
    if (!dladdr(anchor, &info) || !info.dli_fbase) return NULL;
    const struct mach_header_64 *h = (const struct mach_header_64 *)info.dli_fbase;
    if (h->magic != MH_MAGIC_64) return NULL;
    const struct load_command *lc = (const struct load_command *)(h + 1);
    const struct symtab_command *sym = NULL;
    for (uint32_t i = 0; i < h->ncmds; i++) {
        if (lc->cmd == LC_SYMTAB) { sym = (const struct symtab_command *)lc; break; }
        lc = (const struct load_command *)((const char *)lc + lc->cmdsize);
    }
    if (!sym) return NULL;
    const struct nlist_64 *nl = (const struct nlist_64 *)((const char *)h + sym->symoff);
    const char *str = (const char *)h + sym->stroff;
    for (uint32_t i = 0; i < sym->nsyms; i++) {
        if (nl[i].n_un.n_strx && strcmp(str + nl[i].n_un.n_strx, name) == 0)
            return (void *)((const char *)h + nl[i].n_value);
    }
    return NULL;
}

static id wxeg4FastRenderPass(id self, SEL _cmd) {
    if (!gWxeg4NativePass) return gWxeg4OrigRenderPass ? gWxeg4OrigRenderPass(self, _cmd) : nil;
    id native = gWxeg4NativePass(self, _cmd);
    if (native && wxeg4CallerInMtlDriver(__builtin_return_address(0))) {
        uint8_t *src = (uint8_t *)native;
        uint8_t *dst = gWxeg4PassStorage;
        memcpy(dst, src, 0xc0);
        dst[0x29] = src[0x2a];
        dst[0x2a] = src[0x2b];
        dst[0x2b] = 0;
        return (id)dst;
    }
    return native;
}

static id wxeg4FastRender(id self, SEL _cmd) {
    if (!gWxeg4RealRender) return gWxeg4OrigRender ? gWxeg4OrigRender(self, _cmd) : nil;
    id native = gWxeg4RealRender(self, _cmd);
    if (native && wxeg4CallerInMtlDriver(__builtin_return_address(0))) {
        const uint64_t v = *(const uint64_t *)((const uint8_t *)native + 0xe0);
        if (v & 0xaULL) return gWxeg4OrigRender ? gWxeg4OrigRender(self, _cmd) : native;
        const uint64_t r12 = ((v >> 5) & 0xFFFFFFFFF8000000ULL) |
                             (uint64_t)((uint32_t)(v >> 2) & 0x7fffffcU) |
                             (v & 1ULL) | ((v >> 1) & 2ULL);
        id fake = gWxeg4FakeRender ? gWxeg4FakeRender(self, _cmd) : nil;
        if (fake) *(uint64_t *)((uint8_t *)fake + 0xd0) = r12;
        return fake ? fake : native;
    }
    return native;
}

static id wxeg4FastAttachment(id self, SEL _cmd) {
    if (!gWxeg4NativeAttachment) return gWxeg4OrigAttachment ? gWxeg4OrigAttachment(self, _cmd) : nil;
    id native = gWxeg4NativeAttachment(self, _cmd);
    if (native && wxeg4CallerInMtlDriver(__builtin_return_address(0))) {
        const uint64_t rcx = *(const uint64_t *)native;
        if (rcx & 0x1000000002ULL) return gWxeg4OrigAttachment ? gWxeg4OrigAttachment(self, _cmd) : native;
        gWxeg4AttachmentStorage = (rcx & 1ULL) | ((rcx >> 1) & 0x7fffffeULL) |
                                  ((rcx >> 5) & 0x78000000ULL) |
                                  ((rcx >> 6) & 0xFFFFFFFF80000000ULL);
        return (id)&gWxeg4AttachmentStorage;
    }
    return native;
}

static void wxeg4InstallFastDescriptorWrappers(void) {
    wxeg4ResolveMtlDriverRange();
    void *nativePassVar = wxeg4FindLocalSymbol("_nativePass");
    void *nativeAttachVar = wxeg4FindLocalSymbol("_nativeAttachment");
    if (nativePassVar) gWxeg4NativePass = *(Wxeg4DescriptorFn *)nativePassVar;
    if (nativeAttachVar) gWxeg4NativeAttachment = *(Wxeg4DescriptorFn *)nativeAttachVar;
    void *realVar = dlsym(RTLD_DEFAULT, "real_render");
    if (realVar) gWxeg4RealRender = *(Wxeg4DescriptorFn *)realVar;
    gWxeg4FakeRender = (Wxeg4DescriptorFn)dlsym(RTLD_DEFAULT, "fake_render");
    Class passCls = objc_getClass("MTLRenderPassDescriptorInternal");
    if (passCls && gWxeg4NativePass) {
        Method m = class_getInstanceMethod(passCls, sel_registerName("_descriptorPrivate"));
        if (m) { gWxeg4OrigRenderPass = (Wxeg4DescriptorFn)method_getImplementation(m); method_setImplementation(m, (IMP)wxeg4FastRenderPass); }
    }
    Class pipeCls = objc_getClass("MTLRenderPipelineDescriptorInternal");
    if (pipeCls && gWxeg4RealRender && gWxeg4FakeRender) {
        Method m = class_getInstanceMethod(pipeCls, sel_registerName("_descriptorPrivate"));
        if (m) { gWxeg4OrigRender = (Wxeg4DescriptorFn)method_getImplementation(m); method_setImplementation(m, (IMP)wxeg4FastRender); }
    }
    Class attCls = objc_getClass("MTLRenderPipelineColorAttachmentDescriptorInternal");
    if (attCls && gWxeg4NativeAttachment) {
        Method m = class_getInstanceMethod(attCls, sel_registerName("_descriptorPrivate"));
        if (m) { gWxeg4OrigAttachment = (Wxeg4DescriptorFn)method_getImplementation(m); method_setImplementation(m, (IMP)wxeg4FastAttachment); }
    }
    if (getenv("WXEG4_DEBUG")) {
        NSLog(@"[wxeg4] fast descriptor wrappers: pass=%d render=%d attach=%d range=%lx-%lx",
              gWxeg4NativePass != NULL, (gWxeg4RealRender && gWxeg4FakeRender), gWxeg4NativeAttachment != NULL,
              (unsigned long)gWxeg4MtlDriverLo, (unsigned long)gWxeg4MtlDriverHi);
    }
}

typedef void (*SetBufFn)(id, SEL, id<MTLBuffer>, NSUInteger, NSUInteger);
typedef void (*SetOffFn)(id, SEL, NSUInteger, NSUInteger);
typedef void (*SetBytesFn)(id, SEL, const void *, NSUInteger, NSUInteger);
typedef void (*SetBufsFn)(id, SEL, const id<MTLBuffer> *, const NSUInteger *, NSRange);

static BOOL (*orig_supportsDynamicAttributeStride)(id, SEL) = NULL;
static NSString *(*orig_deviceName)(id, SEL) = NULL;
static id (*orig_newLibraryWithSource)(id, SEL, NSString *, MTLCompileOptions *, NSError **) = NULL;
static void (*orig_newLibraryWithSourceAsync)(id, SEL, NSString *, MTLCompileOptions *, id) = NULL;
static id (*orig_newComputePSO)(id, SEL, MTLComputePipelineDescriptor *, MTLPipelineOption, MTLAutoreleasedComputePipelineReflection *, NSError **) = NULL;
static void (*orig_newComputePSOAsync)(id, SEL, MTLComputePipelineDescriptor *, MTLPipelineOption, id) = NULL;
static id (*orig_newRenderPSOSimple)(id, SEL, MTLRenderPipelineDescriptor *, NSError **) = NULL;
static id (*orig_newRenderPSO)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, MTLAutoreleasedRenderPipelineReflection *, NSError **) = NULL;
static void (*orig_newRenderPSOSimpleAsync)(id, SEL, MTLRenderPipelineDescriptor *, id) = NULL;
static void (*orig_newRenderPSOAsync)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, id) = NULL;
static void (*orig_setRenderPipelineState)(id, SEL, id) = NULL;
static void (*orig_endEncoding)(id, SEL) = NULL;
static void (*orig_drawPrim)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger) = NULL;
static void (*orig_drawPrimInst)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger, NSUInteger) = NULL;
static void (*orig_drawPrimInstBase)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger, NSUInteger, NSUInteger) = NULL;
static void (*orig_drawIdx)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id, NSUInteger) = NULL;
static void (*orig_drawIdxInst)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id, NSUInteger, NSUInteger) = NULL;
static void (*orig_drawIdxInstBase)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id, NSUInteger, NSUInteger, NSInteger, NSUInteger) = NULL;
static Class gWxeg4PendingPSOCls = Nil;
static void (*orig_cmdBufDidComplete)(id, SEL, unsigned long long, unsigned long long, NSError *) = NULL;
static id (*orig_newTexWithDesc)(id, SEL, MTLTextureDescriptor *) = NULL;
static id (*orig_newTexWithDescIOSurface)(id, SEL, MTLTextureDescriptor *, IOSurfaceRef, NSUInteger) = NULL;
static NSString *gResolvedDeviceName = nil;
static uint64_t gWxeg4ErrLogCount = 0;
static uint64_t gWxeg4IOSurfTexLogCount = 0;

static void wxeg4LogError(const char *tag, NSError *err, unsigned long long extra) {
    uint64_t n = __atomic_add_fetch(&gWxeg4ErrLogCount, 1, __ATOMIC_RELAXED);
    if (n > 48) return;
    NSLog(@"[wxeg4-err] #%llu %s extra=0x%llx err=%@",
          (unsigned long long)n, tag, extra, err ? [err localizedDescription] : @"(nil)");
}

static void wxeg4LogTexture(const char *tag, MTLTextureDescriptor *desc, IOSurfaceRef surf, NSUInteger plane, id res, BOOL isErr) {
    uint64_t n = isErr
        ? __atomic_add_fetch(&gWxeg4ErrLogCount, 1, __ATOMIC_RELAXED)
        : __atomic_add_fetch(&gWxeg4IOSurfTexLogCount, 1, __ATOMIC_RELAXED);
    if (isErr ? (n > 48) : (n > 12)) return;
    long long comp = -1;
    if (desc && [desc respondsToSelector:@selector(compressionType)]) {
        comp = ((long long (*)(id, SEL))objc_msgSend)(desc, @selector(compressionType));
    }
    NSLog(@"[%s] #%llu proc=%s tex=%p fmt=%lu type=%lu %lux%lu stor=%lu usage=0x%lx comp=%lld surf=0x%x(pf=0x%x) plane=%lu",
          isErr ? "wxeg4-err" : "wxeg4-tex", (unsigned long long)n,
          getprogname() ? getprogname() : "?", res,
          desc ? (unsigned long)desc.pixelFormat : 0UL,
          desc ? (unsigned long)desc.textureType : 0UL,
          desc ? (unsigned long)desc.width : 0UL,
          desc ? (unsigned long)desc.height : 0UL,
          desc ? (unsigned long)desc.storageMode : 0UL,
          desc ? (unsigned long)desc.usage : 0UL,
          comp,
          surf ? (unsigned)IOSurfaceGetID(surf) : 0U,
          surf ? (unsigned)IOSurfaceGetPixelFormat(surf) : 0U,
          (unsigned long)plane);
}

// Caps how many synchronous pipeline builds this process parks on the
// compiler at once. Each build is submitted through Metal's async entry
// point, then the caller waits on its own thread. That leaves
// com.apple.MTLCompilerConnectionQueue free to accept the next job instead
// of holding it inside xpc_connection_send_message_with_reply_sync.
// adapter.dylib's _xe_air_lock stays inside each MTLCompilerService.
static mach_timebase_info_data_t gWxeg4Timebase;
static uint64_t gWxeg4PsoSyncCount = 0;
static uint64_t gWxeg4CompileOverlap = 0;
static uint64_t gWxeg4PsoSanitizedCount = 0;
static uint64_t gWxeg4PsoSlowCount = 0;
static uint64_t gWxeg4PsoTotalNs = 0;
static uint64_t gWxeg4PsoGateWaitNs = 0;
static uint64_t gWxeg4PsoWorkNs = 0;
static uint64_t gWxeg4PsoMaxNs = 0;
static const uint64_t kWxeg4PsoSlowNs = 100000000ULL; // 100 ms

static inline uint64_t wxeg4PsoNowNs(void) {
    uint64_t ticks = mach_absolute_time();
    if (gWxeg4Timebase.denom == 0) return ticks;
    return (uint64_t)((unsigned __int128)ticks * (unsigned __int128)gWxeg4Timebase.numer /
                      (unsigned __int128)gWxeg4Timebase.denom);
}
static void wxeg4PsoGateWait(void);
static void wxeg4PsoGateSignal(void);
static void wxeg4PsoRecord(uint64_t startNs, uint64_t workStartNs, const char *kind) {
    uint64_t endNs = wxeg4PsoNowNs();
    uint64_t dt = endNs >= startNs ? endNs - startNs : 0;
    // startNs includes time queued on the PSO gate. workStartNs is taken
    // after gate acquisition; work covers async submission and completion wait.
    uint64_t waitNs = workStartNs >= startNs ? workStartNs - startNs : 0;
    uint64_t workNs = endNs >= workStartNs ? endNs - workStartNs : 0;
    __atomic_add_fetch(&gWxeg4PsoSyncCount, 1, __ATOMIC_RELAXED);
    __atomic_add_fetch(&gWxeg4PsoTotalNs, dt, __ATOMIC_RELAXED);
    __atomic_add_fetch(&gWxeg4PsoGateWaitNs, waitNs, __ATOMIC_RELAXED);
    __atomic_add_fetch(&gWxeg4PsoWorkNs, workNs, __ATOMIC_RELAXED);
    uint64_t curMax = __atomic_load_n(&gWxeg4PsoMaxNs, __ATOMIC_RELAXED);
    while (dt > curMax &&
           !__atomic_compare_exchange_n(&gWxeg4PsoMaxNs, &curMax, dt, false,
                                        __ATOMIC_RELAXED, __ATOMIC_RELAXED)) {}
    if (dt >= kWxeg4PsoSlowNs) {
        uint64_t slow = __atomic_add_fetch(&gWxeg4PsoSlowCount, 1, __ATOMIC_RELAXED);
        // First slow PSO per process, then every 16th: startup shader waves
        // can exceed 100 ms many times over and must not flood the log.
        if (slow == 1 || (slow & 15ULL) == 0) {
            uint64_t total = __atomic_load_n(&gWxeg4PsoSyncCount, __ATOMIC_RELAXED);
            uint64_t savedNs = __atomic_load_n(&gWxeg4PsoTotalNs, __ATOMIC_RELAXED);
            uint64_t sanitized = __atomic_load_n(&gWxeg4PsoSanitizedCount, __ATOMIC_RELAXED);
            NSLog(@"[wxeg4] slow %s PSO %.1f ms (sync=%llu slow=%llu sanitized=%llu overlap=%llu total=%.1f s max=%.1f ms wait=%.1f ms work=%.1f ms)",
                  kind, dt / 1e6, (unsigned long long)total, (unsigned long long)slow,
                  (unsigned long long)sanitized,
                  (unsigned long long)__atomic_load_n(&gWxeg4CompileOverlap, __ATOMIC_RELAXED),
                  savedNs / 1e9,
                  __atomic_load_n(&gWxeg4PsoMaxNs, __ATOMIC_RELAXED) / 1e6,
                  waitNs / 1e6, workNs / 1e6);
        }
    }
}

// --- Asynchronous render pipeline compilation (sync API -> deferred proxy) ---
// Clients such as Roblox create render pipeline states through the synchronous
// newRenderPipelineStateWithDescriptor:error: path while streaming new
// materials. On the legacy TGL driver each first-time pipeline build costs
// 100-1200 ms in MTLCompilerService, stalling the render thread. Submit those
// builds through Metal's async entry point and return a lightweight pending
// pipeline object immediately; it resolves (waits) only when an encoder binds
// it. Concurrency is bounded to the online CPU count so bursts compile in
// parallel without flooding the compiler service.

// Async PSO modes: 0=sync, 1=proxy (default, resolves/waits at bind),
// 2=skip (non-blocking at bind; skips draws until pending PSO finishes).
enum { kWxeg4PsoModeSync = 0, kWxeg4PsoModeProxy = 1, kWxeg4PsoModeSkip = 2 };
static int gWxeg4PsoAsyncMode = -1;
static int gWxeg4StateDedup = -1;
static unsigned gWxeg4PsoMaxInFlight = 2;
static __attribute__((aligned(64))) pthread_mutex_t gWxeg4PsoQueueLock = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t gWxeg4PsoQueueCond = PTHREAD_COND_INITIALIZER;
static unsigned gWxeg4PsoInFlight = 0;
static unsigned gWxeg4PsoSyncWaiters = 0;
static uint64_t gWxeg4PsoPromoted = 0;
static dispatch_queue_t gWxeg4PsoSubmitQueue = NULL;
typedef struct Wxeg4PsoQueueNode {
    id job;
    struct Wxeg4PsoQueueNode *next;
} Wxeg4PsoQueueNode;
static Wxeg4PsoQueueNode *gWxeg4PsoQueueHead = NULL, *gWxeg4PsoQueueTail = NULL;

enum { kWxeg4EncSlots = 16 };
typedef struct {
    uintptr_t enc;
    uintptr_t lastPso;
    uint8_t skipDraws;
} Wxeg4EncState;
static __attribute__((aligned(64))) os_unfair_lock gWxeg4EncLock = OS_UNFAIR_LOCK_INIT;
static Wxeg4EncState gWxeg4EncStates[kWxeg4EncSlots];
static __attribute__((aligned(64))) uint64_t gWxeg4PsoDedupSkipped = 0;
static uint64_t gWxeg4AsyncDrawsSkipped = 0;

static inline unsigned wxeg4EncSlotIdx(uintptr_t enc) {
    return (unsigned)((enc >> 6) & (kWxeg4EncSlots - 1));
}
static inline BOOL wxeg4EncSkipping(id enc) {
    const uintptr_t key = (uintptr_t)enc;
    os_unfair_lock_lock(&gWxeg4EncLock);
    const Wxeg4EncState *s = &gWxeg4EncStates[wxeg4EncSlotIdx(key)];
    const BOOL skip = (s->enc == key && s->skipDraws != 0);
    os_unfair_lock_unlock(&gWxeg4EncLock);
    if (skip) __atomic_add_fetch(&gWxeg4AsyncDrawsSkipped, 1, __ATOMIC_RELAXED);
    return skip;
}
static inline void wxeg4EncClear(id enc) {
    const uintptr_t key = (uintptr_t)enc;
    os_unfair_lock_lock(&gWxeg4EncLock);
    Wxeg4EncState *s = &gWxeg4EncStates[wxeg4EncSlotIdx(key)];
    if (s->enc == key) { s->enc = 0; s->lastPso = 0; s->skipDraws = 0; }
    os_unfair_lock_unlock(&gWxeg4EncLock);
}

static inline int wxeg4PsoAsyncMode(void) {
    int v = __atomic_load_n(&gWxeg4PsoAsyncMode, __ATOMIC_RELAXED);
    if (__builtin_expect(v < 0, 0)) {
        const char *mode = getenv("WXEG4_PSO_ASYNC_MODE");
        const char *e = getenv("WXEG4_PSO_ASYNC");
        if (!orig_newRenderPSOSimpleAsync || (e && e[0] == '0' && e[1] == 0) ||
            (mode && strcmp(mode, "sync") == 0)) {
            v = kWxeg4PsoModeSync;
        } else if (mode && strcmp(mode, "skip") == 0) {
            v = kWxeg4PsoModeSkip;
        } else {
            v = kWxeg4PsoModeProxy;
        }
        __atomic_store_n(&gWxeg4PsoAsyncMode, v, __ATOMIC_RELAXED);
    }
    return v;
}
static inline BOOL wxeg4PsoAsyncEnabled(void) {
    return wxeg4PsoAsyncMode() != kWxeg4PsoModeSync;
}
static inline BOOL wxeg4StateDedupEnabled(void) {
    int v = __atomic_load_n(&gWxeg4StateDedup, __ATOMIC_RELAXED);
    if (__builtin_expect(v < 0, 0)) {
        const char *e = getenv("WXEG4_STATE_DEDUP");
        v = !(e && e[0] == '0' && e[1] == 0);
        __atomic_store_n(&gWxeg4StateDedup, v, __ATOMIC_RELAXED);
    }
    return v != 0;
}

@class Wxeg4PendingRenderPSO;
static void wxeg4PsoPump(void);

@interface Wxeg4PendingRenderPSO : NSObject {
@public
    id<MTLDevice> _device;
    MTLRenderPipelineDescriptor *_desc;
    NSString *_label;
    id _pso;
    NSError *_error;
    dispatch_group_t _done;
    uint64_t _startNs;
    uint64_t _workStartNs;
    int32_t _ready;
    int32_t _retryDone;
    int32_t _queued;
    int32_t _started;
}
- (instancetype)initWithDevice:(id<MTLDevice>)dev descriptor:(MTLRenderPipelineDescriptor *)desc;
- (void)wxeg4CompleteWithPso:(id)pso error:(NSError *)err;
- (id)wxeg4ResolveInternal;
@end

static void wxeg4PromoteAndStartIfPending(Wxeg4PendingRenderPSO *job);

@implementation Wxeg4PendingRenderPSO
- (instancetype)initWithDevice:(id<MTLDevice>)dev descriptor:(MTLRenderPipelineDescriptor *)desc {
    self = [super init];
    if (!self) return nil;
    _device = [dev retain];
    // Copy descriptor so callers may safely mutate/reuse it right after returning.
    _desc = [desc copy];
    if (!_desc) {
        [_device release];
        _device = nil;
        [self release];
        return nil;
    }
    _label = [[_desc label] copy];
    _done = dispatch_group_create();
    dispatch_group_enter(_done);
    _startNs = wxeg4PsoNowNs();
    _ready = 0;
    _retryDone = 0;
    _queued = 0;
    _started = 0;
    return self;
}
- (void)dealloc {
    [_device release];
    [_desc release];
    [_label release];
    [_pso release];
    [_error release];
    if (_done) {
        if (!__atomic_load_n(&_ready, __ATOMIC_ACQUIRE)) dispatch_group_leave(_done);
        dispatch_release(_done);
    }
    [super dealloc];
}
- (id<MTLDevice>)device { return _device; }
- (NSString *)label {
    @synchronized(self) {
        return [[_label copy] autorelease];
    }
}
- (void)setLabel:(NSString *)label {
    @synchronized(self) {
        [_label release];
        _label = [label copy];
        if (__atomic_load_n(&_ready, __ATOMIC_ACQUIRE) && _pso && !_error) [_pso setLabel:_label];
    }
}
- (void)wxeg4CompleteWithPso:(id)pso error:(NSError *)err {
    @synchronized(self) {
        if (pso) _pso = [pso retain];
        if (err) _error = [err retain];
        if (_pso && !_error && _label) [_pso setLabel:_label];
        __atomic_store_n(&_ready, 1, __ATOMIC_RELEASE);
    }
    dispatch_group_leave(_done);
}
- (id)wxeg4ResolveInternal {
    if (!__atomic_load_n(&_ready, __ATOMIC_ACQUIRE)) {
        wxeg4PromoteAndStartIfPending(self);
        dispatch_group_wait(_done, DISPATCH_TIME_FOREVER);
    }
    id res = _pso;
    if (!res && !__atomic_load_n(&_retryDone, __ATOMIC_ACQUIRE)) {
        @synchronized(self) {
            if (!_pso && !_retryDone) {
                NSError *rerr = nil;
                _pso = [orig_newRenderPSOSimple(_device, @selector(newRenderPipelineStateWithDescriptor:error:), _desc, &rerr) retain];
                if (!_pso) wxeg4LogError("newRenderPSOSimple-retry", rerr ?: _error, 0);
            }
            _retryDone = 1;
            res = _pso;
        }
    }
    return res;
}
- (BOOL)isKindOfClass:(Class)cls {
    if ([super isKindOfClass:cls]) return YES;
    id res = [self wxeg4ResolveInternal];
    return res ? [res isKindOfClass:cls] : NO;
}
- (BOOL)respondsToSelector:(SEL)sel {
    if ([super respondsToSelector:sel]) return YES;
    id res = [self wxeg4ResolveInternal];
    return res ? [res respondsToSelector:sel] : NO;
}
- (BOOL)conformsToProtocol:(Protocol *)p {
    if ([super conformsToProtocol:p]) return YES;
    id res = [self wxeg4ResolveInternal];
    return res ? [res conformsToProtocol:p] : NO;
}
- (id)forwardingTargetForSelector:(SEL)sel {
    return [self wxeg4ResolveInternal];
}
@end

static void wxeg4PsoGateWait(void) {
    pthread_mutex_lock(&gWxeg4PsoQueueLock);
    gWxeg4PsoSyncWaiters++;
    while (gWxeg4PsoInFlight >= gWxeg4PsoMaxInFlight)
        pthread_cond_wait(&gWxeg4PsoQueueCond, &gWxeg4PsoQueueLock);
    gWxeg4PsoSyncWaiters--;
    gWxeg4PsoInFlight++;
    const BOOL shouldPump = (gWxeg4PsoSyncWaiters == 0 &&
                             gWxeg4PsoInFlight < gWxeg4PsoMaxInFlight &&
                             gWxeg4PsoQueueHead != NULL);
    pthread_mutex_unlock(&gWxeg4PsoQueueLock);
    if (shouldPump) wxeg4PsoPump();
}

static void wxeg4PsoGateSignal(void) {
    BOOL wakeSync = NO;
    pthread_mutex_lock(&gWxeg4PsoQueueLock);
    if (gWxeg4PsoInFlight > 0) gWxeg4PsoInFlight--;
    if (gWxeg4PsoSyncWaiters > 0 && gWxeg4PsoInFlight < gWxeg4PsoMaxInFlight) {
        pthread_cond_broadcast(&gWxeg4PsoQueueCond);
        wakeSync = YES;
    }
    pthread_mutex_unlock(&gWxeg4PsoQueueLock);
    if (!wakeSync) wxeg4PsoPump();
}

static void wxeg4StartRenderJob(Wxeg4PendingRenderPSO *job) {
    // Exactly one thread (submit queue or promoting waiter) wins submission.
    if (__atomic_exchange_n(&job->_started, 1, __ATOMIC_ACQ_REL) != 0) return;
    job->_workStartNs = wxeg4PsoNowNs();
    void (^handler)(id, NSError *) = [^(id<MTLRenderPipelineState> pso, NSError *err) {
        if (!pso || err) wxeg4LogError("newRenderPSOSimpleAsync", err, 0);
        wxeg4PsoRecord(job->_startNs, job->_workStartNs, "render");
        [job wxeg4CompleteWithPso:pso error:err];
        wxeg4PsoGateSignal();
    } copy];
    orig_newRenderPSOSimpleAsync(job->_device,
                                 @selector(newRenderPipelineStateWithDescriptor:completionHandler:),
                                 job->_desc, handler);
    [handler release];
}

static void wxeg4PromoteAndStartIfPending(Wxeg4PendingRenderPSO *job) {
    if (!job || __atomic_load_n(&job->_started, __ATOMIC_ACQUIRE)) return;
    const char *qlabel = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
    if (wxeg4_on_compiler_connection_queue(qlabel)) return;
    BOOL tookNode = NO;
    pthread_mutex_lock(&gWxeg4PsoQueueLock);
    if (job->_queued) {
        Wxeg4PsoQueueNode **pp = &gWxeg4PsoQueueHead;
        Wxeg4PsoQueueNode *prev = NULL;
        while (*pp) {
            Wxeg4PsoQueueNode *cur = *pp;
            if (cur->job == job) {
                *pp = cur->next;
                if (cur == gWxeg4PsoQueueTail) gWxeg4PsoQueueTail = prev;
                free(cur);
                job->_queued = 0;
                // Prioritize the frame-critical waiter immediately instead of
                // blocking behind speculative queued builds on a saturated CPU.
                gWxeg4PsoInFlight++;
                tookNode = YES;
                break;
            }
            prev = cur;
            pp = &cur->next;
        }
    }
    pthread_mutex_unlock(&gWxeg4PsoQueueLock);
    if (tookNode || !__atomic_load_n(&job->_started, __ATOMIC_ACQUIRE)) {
        __atomic_add_fetch(&gWxeg4PsoPromoted, 1, __ATOMIC_RELAXED);
        wxeg4StartRenderJob(job);
        if (tookNode) [job release];
    }
}

static void wxeg4PsoPump(void) {
    for (;;) {
        pthread_mutex_lock(&gWxeg4PsoQueueLock);
        Wxeg4PsoQueueNode *node = gWxeg4PsoQueueHead;
        if (!node || gWxeg4PsoSyncWaiters > 0 || gWxeg4PsoInFlight >= gWxeg4PsoMaxInFlight) {
            pthread_mutex_unlock(&gWxeg4PsoQueueLock);
            break;
        }
        gWxeg4PsoQueueHead = node->next;
        if (!gWxeg4PsoQueueHead) gWxeg4PsoQueueTail = NULL;
        Wxeg4PendingRenderPSO *job = (Wxeg4PendingRenderPSO *)node->job;
        job->_queued = 0;
        gWxeg4PsoInFlight++;
        pthread_mutex_unlock(&gWxeg4PsoQueueLock);
        free(node);
        // Submit off the render/UI thread at USER_INITIATED QoS so descriptor
        // serialization and XPC handoff avoid frame stalls without starving
        // under CPU load or downgrading MTLCompilerService's QoS voucher.
        if (gWxeg4PsoSubmitQueue) {
            dispatch_async(gWxeg4PsoSubmitQueue, ^{
                @autoreleasepool {
                    wxeg4StartRenderJob(job);
                    [job release];
                }
            });
        } else {
            wxeg4StartRenderJob(job);
            [job release];
        }
    }
}

static void wxeg4_setRenderPipelineState(id self, SEL _cmd, id pso) {
    if (pso && object_getClass(pso) == gWxeg4PendingPSOCls) {
        Wxeg4PendingRenderPSO *pending = (Wxeg4PendingRenderPSO *)pso;
        if (wxeg4PsoAsyncMode() == kWxeg4PsoModeSkip &&
            !__atomic_load_n(&pending->_ready, __ATOMIC_ACQUIRE)) {
            const uintptr_t key = (uintptr_t)self;
            os_unfair_lock_lock(&gWxeg4EncLock);
            Wxeg4EncState *s = &gWxeg4EncStates[wxeg4EncSlotIdx(key)];
            s->enc = key;
            s->lastPso = 0;
            s->skipDraws = 1;
            os_unfair_lock_unlock(&gWxeg4EncLock);
            return;
        }
        id resolved = [pending wxeg4ResolveInternal];
        if (!resolved) {
            wxeg4LogError("setRenderPipelineState-pending", pending->_error, 0);
            if (wxeg4PsoAsyncMode() == kWxeg4PsoModeSkip) {
                const uintptr_t key = (uintptr_t)self;
                os_unfair_lock_lock(&gWxeg4EncLock);
                Wxeg4EncState *s = &gWxeg4EncStates[wxeg4EncSlotIdx(key)];
                s->enc = key;
                s->lastPso = 0;
                s->skipDraws = 1;
                os_unfair_lock_unlock(&gWxeg4EncLock);
            }
            return;
        }
        pso = resolved;
    }
    const uintptr_t key = (uintptr_t)self;
    const uintptr_t psoKey = (uintptr_t)pso;
    const BOOL dedup = wxeg4StateDedupEnabled() && psoKey != 0;
    BOOL skipBind = NO;
    os_unfair_lock_lock(&gWxeg4EncLock);
    Wxeg4EncState *s = &gWxeg4EncStates[wxeg4EncSlotIdx(key)];
    if (dedup && s->enc == key && s->skipDraws == 0 && s->lastPso == psoKey) {
        skipBind = YES;
    } else {
        s->enc = key;
        s->lastPso = psoKey;
        s->skipDraws = 0;
    }
    os_unfair_lock_unlock(&gWxeg4EncLock);
    if (skipBind) {
        __atomic_add_fetch(&gWxeg4PsoDedupSkipped, 1, __ATOMIC_RELAXED);
        return;
    }
    if (orig_setRenderPipelineState) orig_setRenderPipelineState(self, _cmd, pso);
}

static void wxeg4_endEncoding(id self, SEL _cmd) {
    wxeg4EncClear(self);
    if (orig_endEncoding) orig_endEncoding(self, _cmd);
}

static void wxeg4_drawPrim(id self, SEL _cmd, MTLPrimitiveType t, NSUInteger start, NSUInteger count) {
    if (wxeg4EncSkipping(self)) return;
    if (orig_drawPrim) orig_drawPrim(self, _cmd, t, start, count);
}
static void wxeg4_drawPrimInst(id self, SEL _cmd, MTLPrimitiveType t, NSUInteger start, NSUInteger count, NSUInteger inst) {
    if (wxeg4EncSkipping(self)) return;
    if (orig_drawPrimInst) orig_drawPrimInst(self, _cmd, t, start, count, inst);
}
static void wxeg4_drawPrimInstBase(id self, SEL _cmd, MTLPrimitiveType t, NSUInteger start, NSUInteger count, NSUInteger inst, NSUInteger baseInst) {
    if (wxeg4EncSkipping(self)) return;
    if (orig_drawPrimInstBase) orig_drawPrimInstBase(self, _cmd, t, start, count, inst, baseInst);
}
static void wxeg4_drawIdx(id self, SEL _cmd, MTLPrimitiveType t, NSUInteger count, MTLIndexType it, id buf, NSUInteger off) {
    if (wxeg4EncSkipping(self)) return;
    if (orig_drawIdx) orig_drawIdx(self, _cmd, t, count, it, buf, off);
}
static void wxeg4_drawIdxInst(id self, SEL _cmd, MTLPrimitiveType t, NSUInteger count, MTLIndexType it, id buf, NSUInteger off, NSUInteger inst) {
    if (wxeg4EncSkipping(self)) return;
    if (orig_drawIdxInst) orig_drawIdxInst(self, _cmd, t, count, it, buf, off, inst);
}
static void wxeg4_drawIdxInstBase(id self, SEL _cmd, MTLPrimitiveType t, NSUInteger count, MTLIndexType it, id buf, NSUInteger off, NSUInteger inst, NSInteger baseV, NSUInteger baseInst) {
    if (wxeg4EncSkipping(self)) return;
    if (orig_drawIdxInstBase) orig_drawIdxInstBase(self, _cmd, t, count, it, buf, off, inst, baseV, baseInst);
}

static void (*orig_setVertexBuffer)(id, SEL, id<MTLBuffer>, NSUInteger, NSUInteger, NSUInteger) = NULL;
static void (*orig_setVertexBufferOffset)(id, SEL, NSUInteger, NSUInteger, NSUInteger) = NULL;
static void (*orig_setVertexBytes)(id, SEL, const void *, NSUInteger, NSUInteger, NSUInteger) = NULL;
static void (*orig_setVertexBuffers)(id, SEL, const id<MTLBuffer> *, const NSUInteger *, const NSUInteger *, NSRange) = NULL;

static void (*orig_setComputeBuffer)(id, SEL, id<MTLBuffer>, NSUInteger, NSUInteger, NSUInteger) = NULL;
static void (*orig_setComputeBufferOffset)(id, SEL, NSUInteger, NSUInteger, NSUInteger) = NULL;
static void (*orig_setComputeBytes)(id, SEL, const void *, NSUInteger, NSUInteger, NSUInteger) = NULL;
static void (*orig_setComputeBuffers)(id, SEL, const id<MTLBuffer> *, const NSUInteger *, const NSUInteger *, NSRange) = NULL;

// Cached fast-path class pointers (as uintptr_t), selectors, and direct native IMPs.
static uintptr_t gDeviceCls = 0;
static uintptr_t gRenderEncCls = 0;
static uintptr_t gComputeEncCls = 0;

static SEL gSelSetVertexBuffer = NULL;
static SEL gSelSetVertexBufferOffset = NULL;
static SEL gSelSetVertexBytes = NULL;
static SEL gSelSetVertexBuffers = NULL;
static SetBufFn   gImpSetVertexBuffer = NULL;
static SetOffFn   gImpSetVertexBufferOffset = NULL;
static SetBytesFn gImpSetVertexBytes = NULL;
static SetBufsFn  gImpSetVertexBuffers = NULL;

static SEL gSelSetComputeBuffer = NULL;
static SEL gSelSetComputeBufferOffset = NULL;
static SEL gSelSetComputeBytes = NULL;
static SEL gSelSetComputeBuffers = NULL;
static SetBufFn   gImpSetComputeBuffer = NULL;
static SetOffFn   gImpSetComputeBufferOffset = NULL;
static SetBytesFn gImpSetComputeBytes = NULL;
static SetBufsFn  gImpSetComputeBuffers = NULL;

static inline BOOL isLegacyIntelMetalClass(Class cls) {
    if (!cls) return NO;
    const char *name = class_getName(cls);
    return name != NULL && strncmp(name, "MTLIGAccel", 10) == 0;
}

static __attribute__((noinline)) void cacheRenderEncoderClass(Class cls) {
    if (!isLegacyIntelMetalClass(cls)) return;
    SetBufFn   f0 = (SetBufFn)class_getMethodImplementation(cls, gSelSetVertexBuffer);
    SetOffFn   f1 = (SetOffFn)class_getMethodImplementation(cls, gSelSetVertexBufferOffset);
    SetBytesFn f2 = (SetBytesFn)class_getMethodImplementation(cls, gSelSetVertexBytes);
    SetBufsFn  f3 = (SetBufsFn)class_getMethodImplementation(cls, gSelSetVertexBuffers);
    __atomic_store_n(&gImpSetVertexBuffer, f0, __ATOMIC_RELAXED);
    __atomic_store_n(&gImpSetVertexBufferOffset, f1, __ATOMIC_RELAXED);
    __atomic_store_n(&gImpSetVertexBytes, f2, __ATOMIC_RELAXED);
    __atomic_store_n(&gImpSetVertexBuffers, f3, __ATOMIC_RELAXED);
    __atomic_store_n(&gRenderEncCls, (uintptr_t)cls, __ATOMIC_RELEASE);
}

static __attribute__((noinline)) void cacheComputeEncoderClass(Class cls) {
    if (!isLegacyIntelMetalClass(cls)) return;
    SetBufFn   f0 = (SetBufFn)class_getMethodImplementation(cls, gSelSetComputeBuffer);
    SetOffFn   f1 = (SetOffFn)class_getMethodImplementation(cls, gSelSetComputeBufferOffset);
    SetBytesFn f2 = (SetBytesFn)class_getMethodImplementation(cls, gSelSetComputeBytes);
    SetBufsFn  f3 = (SetBufsFn)class_getMethodImplementation(cls, gSelSetComputeBuffers);
    __atomic_store_n(&gImpSetComputeBuffer, f0, __ATOMIC_RELAXED);
    __atomic_store_n(&gImpSetComputeBufferOffset, f1, __ATOMIC_RELAXED);
    __atomic_store_n(&gImpSetComputeBytes, f2, __ATOMIC_RELAXED);
    __atomic_store_n(&gImpSetComputeBuffers, f3, __ATOMIC_RELAXED);
    __atomic_store_n(&gComputeEncCls, (uintptr_t)cls, __ATOMIC_RELEASE);
}

static BOOL wxeg4_supportsDynamicAttributeStride(id self, SEL _cmd) {
    Class cls = object_getClass(self);
    uintptr_t cached = __atomic_load_n(&gDeviceCls, __ATOMIC_ACQUIRE);
    if (__builtin_expect((uintptr_t)cls == cached && cached != 0, 1)) return NO;
    if (isLegacyIntelMetalClass(cls)) {
        __atomic_store_n(&gDeviceCls, (uintptr_t)cls, __ATOMIC_RELEASE);
        return NO;
    }
    return orig_supportsDynamicAttributeStride ? orig_supportsDynamicAttributeStride(self, _cmd) : NO;
}

// --- Legacy-device truth patches ---
// The Big Sur MTLIGAccelDevice inherits these optional-capability getters from
// Tahoe's _MTLDevice defaults. Several claim features the 16.0.32 driver cannot
// actually create (shared texture handles, binary archives/libraries, dynamic
// libraries, CMP/GFX indirect command buffers), one refers to absent ray-tracing
// hardware, and supportsPlacementSparse throws NSInvalidArgumentException on
// the legacy device. Answer conservative NO only for MTLIGAccel* devices; other
// devices keep the original implementation. Encodings are verified before
// swizzling and a second invocation leaves the first wrapper/IMP in place.
typedef BOOL (*Wxeg4BoolGetterFn)(id, SEL);
typedef struct {
    SEL sel;
    Wxeg4BoolGetterFn orig;
} Wxeg4LegacyFalseEntry;
enum { kWxeg4LegacyFalseMax = 10 };
static Wxeg4LegacyFalseEntry gWxeg4LegacyFalse[kWxeg4LegacyFalseMax];

static BOOL wxeg4_legacyFalseBool(id self, SEL _cmd) {
    if (isLegacyIntelMetalClass(object_getClass(self))) return NO;
    for (size_t i = 0; i < kWxeg4LegacyFalseMax; i++) {
        if (gWxeg4LegacyFalse[i].sel == _cmd) {
            Wxeg4BoolGetterFn orig = gWxeg4LegacyFalse[i].orig;
            return orig ? orig(self, _cmd) : NO;
        }
    }
    return NO;
}

static void wxeg4SwizzleLegacyFalse(Class devCls, const char *selName) {
    if (!devCls) return;
    SEL sel = sel_registerName(selName);
    Method m = class_getInstanceMethod(devCls, sel);
    if (!m) return;
    const char *enc = method_getTypeEncoding(m);
    if (!enc || (strcmp(enc, "B16@0:8") != 0 && strcmp(enc, "c16@0:8") != 0)) return;
    Wxeg4BoolGetterFn prev = (Wxeg4BoolGetterFn)method_setImplementation(m, (IMP)wxeg4_legacyFalseBool);
    if (!prev || prev == (Wxeg4BoolGetterFn)wxeg4_legacyFalseBool) return; // already wrapped
    for (size_t i = 0; i < kWxeg4LegacyFalseMax; i++) {
        if (gWxeg4LegacyFalse[i].sel == NULL || gWxeg4LegacyFalse[i].sel == sel) {
            gWxeg4LegacyFalse[i].sel = sel;
            gWxeg4LegacyFalse[i].orig = prev;
            return;
        }
    }
    // Table full: restore the original so no capability report is ever hidden.
    method_setImplementation(m, (IMP)prev);
}

static void wxeg4InstallLegacyFalseCapabilities(Class devCls) {
    static const char *const kSelectors[] = {
        "supportsPlacementSparse",
        "supportsSharedTextureHandles",
        "supportsBinaryArchives",
        "supportsBinaryLibraries",
        "supportsDynamicLibraries",
        "supportsStatefulDynamicLibraries",
        "supportsCMPIndirectCommandBuffers",
        "supportsGFXIndirectCommandBuffers",
        "supportsRayTracingBuffersFromTables",
        "supportsPrimitiveMotionBlur",
    };
    for (size_t i = 0; i < sizeof(kSelectors) / sizeof(kSelectors[0]); i++) {
        wxeg4SwizzleLegacyFalse(devCls, kSelectors[i]);
    }
}

static NSString *resolveIntelDeviceName(id dev) {
    NSString *resolved = nil;
    uint64_t regID = ((uint64_t (*)(id, SEL))objc_msgSend)(dev, @selector(registryID));
    if (regID != 0) {
        CFMutableDictionaryRef match = IORegistryEntryIDMatching(regID);
        mach_port_t mainPort = MACH_PORT_NULL;
        if (@available(macOS 12.0, *)) mainPort = kIOMainPortDefault;
        io_service_t svc = match ? IOServiceGetMatchingService(mainPort, match) : IO_OBJECT_NULL;
        if (svc != IO_OBJECT_NULL) {
            CFTypeRef modelProp = IORegistryEntrySearchCFProperty(
                svc, kIOServicePlane, CFSTR("model"), kCFAllocatorDefault,
                kIORegistryIterateRecursively | kIORegistryIterateParents);
            if (modelProp) {
                if (CFGetTypeID(modelProp) == CFDataGetTypeID()) {
                    const UInt8 *bytes = CFDataGetBytePtr((CFDataRef)modelProp);
                    CFIndex len = CFDataGetLength((CFDataRef)modelProp);
                    while (len > 0 && bytes[len - 1] == '\0') len--;
                    if (len > 0) {
                        resolved = [[NSString alloc] initWithBytes:bytes length:(NSUInteger)len encoding:NSUTF8StringEncoding];
                    }
                } else if (CFGetTypeID(modelProp) == CFStringGetTypeID()) {
                    NSString *s = (NSString *)modelProp;
                    if (s.length > 0) resolved = [s copy];
                }
                CFRelease(modelProp);
            }
            if (!resolved) {
                CFTypeRef devIdProp = IORegistryEntrySearchCFProperty(
                    svc, kIOServicePlane, CFSTR("device-id"), kCFAllocatorDefault,
                    kIORegistryIterateRecursively | kIORegistryIterateParents);
                if (devIdProp) {
                    if (CFGetTypeID(devIdProp) == CFDataGetTypeID() && CFDataGetLength((CFDataRef)devIdProp) >= 2) {
                        uint16_t did = 0;
                        memcpy(&did, CFDataGetBytePtr((CFDataRef)devIdProp), sizeof(did));
                        if (did == 0x9A78 || did == 0x9A60 || did == 0x9A68 || did == 0x9A70) {
                            resolved = [@"Intel(R) UHD Graphics" copy];
                        } else {
                            resolved = [@"Intel(R) Iris(R) Xe Graphics" copy];
                        }
                    }
                    CFRelease(devIdProp);
                }
            }
            IOObjectRelease(svc);
        }
    }
    return resolved ? resolved : [@"Intel(R) Xe Graphics" copy];
}

static MTLComputePipelineDescriptor *sanitizeComputeDesc(id dev, MTLComputePipelineDescriptor *desc, BOOL *didCopy) {
    *didCopy = NO;
    if (!desc) return nil;
    Class cls = object_getClass(dev);
    uintptr_t cached = __atomic_load_n(&gDeviceCls, __ATOMIC_ACQUIRE);
    BOOL isIntel = (__builtin_expect((uintptr_t)cls == cached && cached != 0, 1)) || isLegacyIntelMetalClass(cls);
    if (!isIntel) return desc;
    if (cached == 0) __atomic_store_n(&gDeviceCls, (uintptr_t)cls, __ATOMIC_RELEASE);
    if (desc.maxTotalThreadsPerThreadgroup == 0 && !desc.supportIndirectCommandBuffers) return desc;
    MTLComputePipelineDescriptor *copy = [desc copy];
    if (!copy) return desc;
    copy.maxTotalThreadsPerThreadgroup = 0;
    copy.supportIndirectCommandBuffers = NO;
    __atomic_add_fetch(&gWxeg4PsoSanitizedCount, 1, __ATOMIC_RELAXED);
    *didCopy = YES;
    return copy;
}

// macOS 13-15 Metal SPI option bit (1 << 18 = 0x40000), passed by
// AppleMetalOpenGLRenderer (opts = 0x40003) and newer frameworks. Big Sur
// AppleIntelTGLGraphicsMTLDriver (16.0.32) + XeCompilerAdapter reject
// requests with this extra flag ("Xe compiler unsupported serialized request"),
// causing AppleMetalOpenGLRenderer to fall back to CPU software rendering.
static inline MTLPipelineOption sanitizePipelineOptions(id dev, MTLPipelineOption opts) {
    const MTLPipelineOption kUnsupportedSpiBit = (MTLPipelineOption)0x40000ULL;
    if (__builtin_expect((opts & kUnsupportedSpiBit) == 0, 1)) return opts;
    Class cls = object_getClass(dev);
    uintptr_t cached = __atomic_load_n(&gDeviceCls, __ATOMIC_ACQUIRE);
    BOOL isIntel = (__builtin_expect((uintptr_t)cls == cached && cached != 0, 1)) || isLegacyIntelMetalClass(cls);
    if (!isIntel) return opts;
    if (cached == 0) __atomic_store_n(&gDeviceCls, (uintptr_t)cls, __ATOMIC_RELEASE);
    __atomic_add_fetch(&gWxeg4PsoSanitizedCount, 1, __ATOMIC_RELAXED);
    return opts & ~kUnsupportedSpiBit;
}

typedef struct {
    id object;
    id reflection;
    NSError *error;
    dispatch_semaphore_t done;
    uint32_t fired;
} Wxeg4CompileSlot;

static void wxeg4SlotInit(Wxeg4CompileSlot *slot) {
    slot->object = nil;
    slot->reflection = nil;
    slot->error = nil;
    slot->fired = 0;
    slot->done = dispatch_semaphore_create(0);
}
static void wxeg4SlotFinish(Wxeg4CompileSlot *slot, id object, id reflection, NSError *error) {
    if (__atomic_exchange_n(&slot->fired, 1, __ATOMIC_ACQ_REL)) return;
    if (object) slot->object = [object retain];
    if (reflection) slot->reflection = [reflection retain];
    if (error) slot->error = [error retain];
    dispatch_semaphore_signal(slot->done);
}
static void wxeg4SlotWait(Wxeg4CompileSlot *slot) {
    dispatch_semaphore_wait(slot->done, DISPATCH_TIME_FOREVER);
    dispatch_release(slot->done);
    slot->done = nil;
}
static void wxeg4SlotPublish(Wxeg4CompileSlot *slot, NSError **err, id *reflectionOut) {
    if (err) *err = [slot->error autorelease];
    else [slot->error release];
    slot->error = nil;
    if (reflectionOut) {
        *reflectionOut = [slot->reflection autorelease];
        slot->reflection = nil;
    } else {
        [slot->reflection release];
        slot->reflection = nil;
    }
}
static inline BOOL wxeg4OverlapCompile(const void *asyncImp) {
    if (!asyncImp) return NO;
    const char *label = dispatch_queue_get_label(DISPATCH_CURRENT_QUEUE_LABEL);
    if (wxeg4_on_compiler_connection_queue(label)) return NO;
    uint64_t n = __atomic_add_fetch(&gWxeg4CompileOverlap, 1, __ATOMIC_RELAXED);
    if (n == 1) NSLog(@"[wxeg4] compile submits leave the compiler connection queue");
    return YES;
}

static id wxeg4_newLibraryWithSource(
    id self, SEL _cmd, NSString *src, MTLCompileOptions *opts, NSError **err) {
    if (!orig_newLibraryWithSource) return nil;
    NSError *localErr = nil;
    id res = nil;
    if (wxeg4OverlapCompile(orig_newLibraryWithSourceAsync)) {
        __block Wxeg4CompileSlot slot;
        wxeg4SlotInit(&slot);
        void (^handler)(id<MTLLibrary>, NSError *) = [^(id<MTLLibrary> lib, NSError *compileErr) {
            wxeg4SlotFinish(&slot, lib, nil, compileErr);
        } copy];
        orig_newLibraryWithSourceAsync(self, @selector(newLibraryWithSource:options:completionHandler:), src, opts, handler);
        wxeg4SlotWait(&slot);
        [handler release];
        wxeg4SlotPublish(&slot, &localErr, NULL);
        res = slot.object;
    } else {
        res = orig_newLibraryWithSource(self, _cmd, src, opts, &localErr);
    }
    if (err) *err = localErr;
    if (!res || localErr) {
        wxeg4LogError("newLibraryWithSource", localErr, opts ? (unsigned long long)opts.languageVersion : 0);
    }
    return res;
}

static void wxeg4_newLibraryWithSourceAsync(
    id self, SEL _cmd, NSString *src, MTLCompileOptions *opts, id handler) {
    if (!orig_newLibraryWithSourceAsync) return;
    if (!handler) {
        orig_newLibraryWithSourceAsync(self, _cmd, src, opts, handler);
        return;
    }
    unsigned long long lang = opts ? (unsigned long long)opts.languageVersion : 0;
    void (^origBlock)(id<MTLLibrary>, NSError *) = [handler copy];
    void (^wrapped)(id<MTLLibrary>, NSError *) = ^(id<MTLLibrary> lib, NSError *err) {
        if (!lib || err) {
            wxeg4LogError("newLibraryWithSourceAsync", err, lang);
        }
        origBlock(lib, err);
        [origBlock release];
    };
    orig_newLibraryWithSourceAsync(self, _cmd, src, opts, wrapped);
}

static id wxeg4_newComputePSO(
    id self, SEL _cmd, MTLComputePipelineDescriptor *desc, MTLPipelineOption opts,
    MTLAutoreleasedComputePipelineReflection *refl, NSError **err) {
    if (!orig_newComputePSO) return nil;
    BOOL copied = NO;
    MTLComputePipelineDescriptor *useDesc = sanitizeComputeDesc(self, desc, &copied);
    MTLPipelineOption useOpts = sanitizePipelineOptions(self, opts);
    NSError *localErr = nil;
    uint64_t startNs = wxeg4PsoNowNs();
    wxeg4PsoGateWait();
    uint64_t workStartNs = wxeg4PsoNowNs();
    id res = nil;
    if (wxeg4OverlapCompile(orig_newComputePSOAsync)) {
        __block Wxeg4CompileSlot slot;
        wxeg4SlotInit(&slot);
        void (^handler)(id<MTLComputePipelineState>, id, NSError *) = [^(id<MTLComputePipelineState> pso, id compileRefl, NSError *compileErr) {
            wxeg4SlotFinish(&slot, pso, compileRefl, compileErr);
        } copy];
        orig_newComputePSOAsync(self, @selector(newComputePipelineStateWithDescriptor:options:completionHandler:), useDesc, useOpts, handler);
        wxeg4SlotWait(&slot);
        [handler release];
        wxeg4SlotPublish(&slot, &localErr, (id *)refl);
        res = slot.object;
    } else {
        res = orig_newComputePSO(self, _cmd, useDesc, useOpts, refl, &localErr);
    }
    wxeg4PsoGateSignal();
    wxeg4PsoRecord(startNs, workStartNs, "compute");
    if (err) *err = localErr;
    if (!res || localErr) {
        wxeg4LogError("newComputePSO", localErr, (unsigned long long)opts);
    }
    if (copied) [useDesc release];
    return res;
}

static void wxeg4_newComputePSOAsync(
    id self, SEL _cmd, MTLComputePipelineDescriptor *desc, MTLPipelineOption opts, id handler) {
    if (!orig_newComputePSOAsync) return;
    BOOL copied = NO;
    MTLComputePipelineDescriptor *useDesc = sanitizeComputeDesc(self, desc, &copied);
    MTLPipelineOption useOpts = sanitizePipelineOptions(self, opts);
    orig_newComputePSOAsync(self, _cmd, useDesc, useOpts, handler);
    if (copied) [useDesc release];
}

// XeCompilerAdapter.bundle rejects MTLRenderPipelineDescriptor with
// supportIndirectCommandBuffers=YES ("Xe compiler unsupported fragment/vertex state").
// WebKit's WebGPU.framework (Safari) and modern Metal 3 renderers set it on render
// descriptors. Shallow-copy on MTLIGAccel* only when set so callers are not mutated.
static inline MTLRenderPipelineDescriptor *sanitizeRenderDesc(
    id dev, MTLRenderPipelineDescriptor *desc, BOOL *didCopy) {
    *didCopy = NO;
    if (!desc || !desc.supportIndirectCommandBuffers) return desc;
    Class cls = object_getClass(dev);
    uintptr_t cached = __atomic_load_n(&gDeviceCls, __ATOMIC_ACQUIRE);
    BOOL isIntel = (__builtin_expect((uintptr_t)cls == cached && cached != 0, 1)) || isLegacyIntelMetalClass(cls);
    if (!isIntel) return desc;
    if (cached == 0) __atomic_store_n(&gDeviceCls, (uintptr_t)cls, __ATOMIC_RELEASE);
    MTLRenderPipelineDescriptor *copy = [desc copy];
    if (!copy) return desc;
    copy.supportIndirectCommandBuffers = NO;
    __atomic_add_fetch(&gWxeg4PsoSanitizedCount, 1, __ATOMIC_RELAXED);
    *didCopy = YES;
    return copy;
}

static id wxeg4EnqueueAsyncRenderPSO(id dev, MTLRenderPipelineDescriptor *useDesc, BOOL *didCopyDesc) {
    if (!wxeg4PsoAsyncEnabled() || !wxeg4OverlapCompile(orig_newRenderPSOSimpleAsync)) return nil;
    Wxeg4PendingRenderPSO *job = [[Wxeg4PendingRenderPSO alloc] initWithDevice:dev descriptor:useDesc];
    Wxeg4PsoQueueNode *node = job ? (Wxeg4PsoQueueNode *)malloc(sizeof(*node)) : NULL;
    if (job && node) {
        node->job = [job retain];
        node->next = NULL;
        pthread_mutex_lock(&gWxeg4PsoQueueLock);
        job->_queued = 1;
        if (gWxeg4PsoQueueTail) gWxeg4PsoQueueTail->next = node;
        else gWxeg4PsoQueueHead = node;
        gWxeg4PsoQueueTail = node;
        pthread_mutex_unlock(&gWxeg4PsoQueueLock);
        if (*didCopyDesc) { [useDesc release]; *didCopyDesc = NO; }
        wxeg4PsoPump();
        return job;
    }
    if (node) free(node);
    if (job) [job release];
    return nil;
}

static id wxeg4_newRenderPSOSimple(
    id self, SEL _cmd, MTLRenderPipelineDescriptor *desc, NSError **err) {
    if (!orig_newRenderPSOSimple) return nil;
    BOOL copied = NO;
    MTLRenderPipelineDescriptor *useDesc = sanitizeRenderDesc(self, desc, &copied);

    // Non-blocking path: submit the build asynchronously and hand back a
    // pending pipeline that resolves at first encoder bind or property use.
    id pending = wxeg4EnqueueAsyncRenderPSO(self, useDesc, &copied);
    if (pending) return pending;

    NSError *localErr = nil;
    uint64_t startNs = wxeg4PsoNowNs();
    wxeg4PsoGateWait();
    uint64_t workStartNs = wxeg4PsoNowNs();
    id res = nil;
    if (wxeg4OverlapCompile(orig_newRenderPSOSimpleAsync)) {
        __block Wxeg4CompileSlot slot;
        wxeg4SlotInit(&slot);
        void (^handler)(id<MTLRenderPipelineState>, NSError *) = [^(id<MTLRenderPipelineState> pso, NSError *compileErr) {
            wxeg4SlotFinish(&slot, pso, nil, compileErr);
        } copy];
        orig_newRenderPSOSimpleAsync(self, @selector(newRenderPipelineStateWithDescriptor:completionHandler:), useDesc, handler);
        wxeg4SlotWait(&slot);
        [handler release];
        wxeg4SlotPublish(&slot, &localErr, NULL);
        res = slot.object;
    } else {
        res = orig_newRenderPSOSimple(self, _cmd, useDesc, &localErr);
    }
    wxeg4PsoGateSignal();
    wxeg4PsoRecord(startNs, workStartNs, "render");
    if (err) *err = localErr;
    if (!res || localErr) {
        wxeg4LogError("newRenderPSOSimple", localErr, 0);
    }
    if (copied) [useDesc release];
    return res;
}

static id wxeg4_newRenderPSO(
    id self, SEL _cmd, MTLRenderPipelineDescriptor *desc, MTLPipelineOption opts,
    MTLAutoreleasedRenderPipelineReflection *refl, NSError **err) {
    if (!orig_newRenderPSO) return nil;
    BOOL copied = NO;
    MTLRenderPipelineDescriptor *useDesc = sanitizeRenderDesc(self, desc, &copied);
    MTLPipelineOption useOpts = sanitizePipelineOptions(self, opts);
    // When callers request neither options nor reflection, defer via the same
    // safe descriptor-copied async proxy as the simple overload.
    if (useOpts == MTLPipelineOptionNone && refl == NULL) {
        id pending = wxeg4EnqueueAsyncRenderPSO(self, useDesc, &copied);
        if (pending) return pending;
    }
    NSError *localErr = nil;
    uint64_t startNs = wxeg4PsoNowNs();
    wxeg4PsoGateWait();
    uint64_t workStartNs = wxeg4PsoNowNs();
    id res = nil;
    if (wxeg4OverlapCompile(orig_newRenderPSOAsync)) {
        __block Wxeg4CompileSlot slot;
        wxeg4SlotInit(&slot);
        void (^handler)(id<MTLRenderPipelineState>, id, NSError *) = [^(id<MTLRenderPipelineState> pso, id compileRefl, NSError *compileErr) {
            wxeg4SlotFinish(&slot, pso, compileRefl, compileErr);
        } copy];
        orig_newRenderPSOAsync(self, @selector(newRenderPipelineStateWithDescriptor:options:completionHandler:), useDesc, useOpts, handler);
        wxeg4SlotWait(&slot);
        [handler release];
        wxeg4SlotPublish(&slot, &localErr, (id *)refl);
        res = slot.object;
    } else {
        res = orig_newRenderPSO(self, _cmd, useDesc, useOpts, refl, &localErr);
    }
    wxeg4PsoGateSignal();
    wxeg4PsoRecord(startNs, workStartNs, "render");
    if (err) *err = localErr;
    if (!res || localErr) {
        wxeg4LogError("newRenderPSO", localErr, (unsigned long long)opts);
    }
    if (copied) [useDesc release];
    return res;
}

static void wxeg4_newRenderPSOSimpleAsync(
    id self, SEL _cmd, MTLRenderPipelineDescriptor *desc, id handler) {
    if (!orig_newRenderPSOSimpleAsync) return;
    BOOL copied = NO;
    MTLRenderPipelineDescriptor *useDesc = sanitizeRenderDesc(self, desc, &copied);
    if (handler) {
        void (^origBlock)(id<MTLRenderPipelineState>, NSError *) = [handler copy];
        void (^wrapped)(id<MTLRenderPipelineState>, NSError *) = ^(id<MTLRenderPipelineState> pso, NSError *err) {
            if (!pso || err) wxeg4LogError("newRenderPSOSimpleAsync", err, 0);
            origBlock(pso, err);
            [origBlock release];
        };
        orig_newRenderPSOSimpleAsync(self, _cmd, useDesc, wrapped);
    } else {
        orig_newRenderPSOSimpleAsync(self, _cmd, useDesc, handler);
    }
    if (copied) [useDesc release];
}

static void wxeg4_newRenderPSOAsync(
    id self, SEL _cmd, MTLRenderPipelineDescriptor *desc, MTLPipelineOption opts, id handler) {
    if (!orig_newRenderPSOAsync) return;
    BOOL copied = NO;
    MTLRenderPipelineDescriptor *useDesc = sanitizeRenderDesc(self, desc, &copied);
    MTLPipelineOption useOpts = sanitizePipelineOptions(self, opts);
    if (handler) {
        unsigned long long rawOpts = (unsigned long long)opts;
        void (^origBlock)(id<MTLRenderPipelineState>, id, NSError *) = [handler copy];
        void (^wrapped)(id<MTLRenderPipelineState>, id, NSError *) = ^(id<MTLRenderPipelineState> pso, id refl, NSError *err) {
            if (!pso || err) wxeg4LogError("newRenderPSOAsync", err, rawOpts);
            origBlock(pso, refl, err);
            [origBlock release];
        };
        orig_newRenderPSOAsync(self, _cmd, useDesc, useOpts, wrapped);
    } else {
        orig_newRenderPSOAsync(self, _cmd, useDesc, useOpts, handler);
    }
    if (copied) [useDesc release];
}

static void wxeg4_cmdBufDidComplete(
    id self, SEL _cmd, unsigned long long startTime, unsigned long long endTime, NSError *err) {
    if (err) {
        wxeg4LogError("cmdBufDidComplete", err, (unsigned long long)[err code]);
    }
    if (orig_cmdBufDidComplete) orig_cmdBufDidComplete(self, _cmd, startTime, endTime, err);
}

static id wxeg4_newTexWithDesc(id self, SEL _cmd, MTLTextureDescriptor *desc) {
    id res = orig_newTexWithDesc ? orig_newTexWithDesc(self, _cmd, desc) : nil;
    if (!res) wxeg4LogTexture("newTextureWithDescriptor", desc, NULL, 0, res, YES);
    return res;
}

// --- macOS 26 MTLTextureViewDescriptor adapter ---
// The 16.0.32 driver implements the legacy
// newTextureViewWithPixelFormat:textureType:levels:slices:swizzle: selector but
// not the macOS 26 newTextureViewWithDescriptor: entry point inherited from
// Tahoe's _MTLResource, which raises NSInvalidArgumentException. Rebuild the
// request from the five public MTLTextureViewDescriptor fields and return nil
// instead of throwing for malformed or unsupported combinations. The legacy
// selector's Metal validation aborts the process on incompatible pixel formats
// or texture types, so only provably compatible combinations reach it; unknown
// cross-format views conservatively return nil (the new API previously threw).
static BOOL wxeg4PixelFormatsViewCompatible(MTLPixelFormat src, MTLPixelFormat dst) {
    if (src == dst) return YES;
    switch (src) {
        case MTLPixelFormatRGBA8Unorm:
        case MTLPixelFormatRGBA8Unorm_sRGB:
        case MTLPixelFormatBGRA8Unorm:
        case MTLPixelFormatBGRA8Unorm_sRGB:
            return dst == MTLPixelFormatRGBA8Unorm || dst == MTLPixelFormatRGBA8Unorm_sRGB ||
                   dst == MTLPixelFormatBGRA8Unorm || dst == MTLPixelFormatBGRA8Unorm_sRGB;
        case MTLPixelFormatR16Unorm:  return dst == MTLPixelFormatR16Snorm;
        case MTLPixelFormatR16Snorm:  return dst == MTLPixelFormatR16Unorm;
        case MTLPixelFormatRG16Unorm: return dst == MTLPixelFormatRG16Snorm;
        case MTLPixelFormatRG16Snorm: return dst == MTLPixelFormatRG16Unorm;
        case MTLPixelFormatRGBA16Unorm: return dst == MTLPixelFormatRGBA16Snorm;
        case MTLPixelFormatRGBA16Snorm: return dst == MTLPixelFormatRGBA16Unorm;
        case MTLPixelFormatDepth24Unorm_Stencil8: return dst == MTLPixelFormatX24_Stencil8;
        case MTLPixelFormatX24_Stencil8:          return dst == MTLPixelFormatDepth24Unorm_Stencil8;
        case MTLPixelFormatDepth32Float_Stencil8: return dst == MTLPixelFormatX32_Stencil8;
        case MTLPixelFormatX32_Stencil8:          return dst == MTLPixelFormatDepth32Float_Stencil8;
        default: return NO;
    }
}

static BOOL wxeg4TextureTypesViewCompatible(MTLTextureType src, MTLTextureType dst) {
    if (src == dst) return YES;
    switch (src) {
        case MTLTextureType2DArray:
            return dst == MTLTextureType2D;
        case MTLTextureTypeCube:
            return dst == MTLTextureType2D || dst == MTLTextureType2DArray;
        case MTLTextureTypeCubeArray:
            return dst == MTLTextureType2D || dst == MTLTextureType2DArray ||
                   dst == MTLTextureTypeCube || dst == MTLTextureTypeCubeArray;
        case MTLTextureType1DArray:
            return dst == MTLTextureType1D;
        default:
            return NO;
    }
}

static id wxeg4_newTextureViewWithDescriptor(id self, SEL _cmd, id descriptor) {
    (void)_cmd;
    if (!descriptor) return nil;
    if (@available(macOS 26.0, *)) {
        MTLPixelFormat srcFormat = MTLPixelFormatInvalid;
        MTLTextureType srcType = MTLTextureType2D;
        MTLPixelFormat pixelFormat = MTLPixelFormatInvalid;
        MTLTextureType textureType = MTLTextureType2D;
        NSRange levelRange = NSMakeRange(0, 1);
        NSRange sliceRange = NSMakeRange(0, 1);
        MTLTextureSwizzleChannels swizzle = MTLTextureSwizzleChannelsMake(
            MTLTextureSwizzleRed, MTLTextureSwizzleGreen, MTLTextureSwizzleBlue, MTLTextureSwizzleAlpha);
        @try {
            MTLTextureViewDescriptor *viewDesc = (MTLTextureViewDescriptor *)descriptor;
            srcFormat = (MTLPixelFormat)[self pixelFormat];
            srcType = (MTLTextureType)[self textureType];
            pixelFormat = viewDesc.pixelFormat;
            textureType = viewDesc.textureType;
            levelRange = viewDesc.levelRange;
            sliceRange = viewDesc.sliceRange;
            swizzle = viewDesc.swizzle;
        } @catch (__unused NSException *ex) {
            return nil;
        }
        if (pixelFormat == MTLPixelFormatInvalid) return nil;
        if (textureType < MTLTextureType1D || textureType > MTLTextureTypeTextureBuffer) return nil;
        if (levelRange.length == 0 || sliceRange.length == 0) return nil;
        if (levelRange.location > NSUIntegerMax - levelRange.length) return nil;
        if (sliceRange.location > NSUIntegerMax - sliceRange.length) return nil;
        if (swizzle.red > MTLTextureSwizzleAlpha || swizzle.green > MTLTextureSwizzleAlpha ||
            swizzle.blue > MTLTextureSwizzleAlpha || swizzle.alpha > MTLTextureSwizzleAlpha) return nil;
        if (!wxeg4PixelFormatsViewCompatible(srcFormat, pixelFormat)) return nil;
        if (!wxeg4TextureTypesViewCompatible(srcType, textureType)) return nil;
        SEL legacy = @selector(newTextureViewWithPixelFormat:textureType:levels:slices:swizzle:);
        if (![self respondsToSelector:legacy]) return nil;
        @try {
            return ((id (*)(id, SEL, MTLPixelFormat, MTLTextureType, NSRange, NSRange,
                            MTLTextureSwizzleChannels))objc_msgSend)(
                self, legacy, pixelFormat, textureType, levelRange, sliceRange, swizzle);
        } @catch (__unused NSException *ex) {
            return nil;
        }
    }
    return nil;
}

static void wxeg4InstallTextureViewDescriptorAdapter(void) {
    Class texCls = objc_getClass("MTLIGAccelTexture");
    if (!texCls) return;
    SEL sel = sel_registerName("newTextureViewWithDescriptor:");
    Method inherited = class_getInstanceMethod(texCls, sel);
    if (inherited) {
        const char *enc = method_getTypeEncoding(inherited);
        if (!enc || strcmp(enc, "@24@0:8@16") != 0) return;
    }
    // class_addMethod fails if MTLIGAccelTexture already implements the method
    // directly (another copy of this shim, or a future driver): leave it alone.
    class_addMethod(texCls, sel, (IMP)wxeg4_newTextureViewWithDescriptor, "@24@0:8@16");
}

static int gWxeg4LogIOSurf = -1;
static inline BOOL wxeg4ShouldLogIOSurf(void) {
    int v = __atomic_load_n(&gWxeg4LogIOSurf, __ATOMIC_RELAXED);
    if (__builtin_expect(v < 0, 0)) {
        const char *pn = getprogname();
        v = pn && (strcmp(pn, "com.apple.WebKit.GPU") == 0 ||
                   strcmp(pn, "test_ca_colormatrix") == 0 ||
                   strcmp(pn, "wk_layer_inspect") == 0);
        __atomic_store_n(&gWxeg4LogIOSurf, v, __ATOMIC_RELAXED);
    }
    return v != 0;
}

// --- Bounded IOSurface-backed MTLTexture cache ---
// WindowServer compositing (CA surface flattens) and Chromium's Viz/video
// pipeline create and destroy IOSurface-backed textures for the same small
// pool of IOSurfaces every frame. Each miss costs IOSurface property queries
// and IOAccelResourceCreate kernel round trips; each release costs an
// ioAccelResourceFinalize round trip. Cache the immutable IOSurface texture
// wrapper per (device, IOSurface, plane, descriptor) so recycled surfaces
// reuse one texture. Set WXEG4_TEX_CACHE=0 to disable.
enum { kWxeg4TexCacheCap = 16 };
static const size_t kWxeg4TexCacheMaxEntryBytes = 32ULL * 1024ULL * 1024ULL;
static const size_t kWxeg4TexCacheMaxTotalBytes = 128ULL * 1024ULL * 1024ULL;
typedef struct {
    uintptr_t device;
    uint32_t surfaceID;
    uint32_t plane;
    uint64_t width, height, depth, mipmapLevelCount, sampleCount, arrayLength;
    uint32_t pixelFormat, textureType, usage, storageMode, cpuCacheMode, hazardTrackingMode;
    uint64_t resourceOptions;
    uint32_t allowGPUOptimizedContents;
    uint32_t compressionType;
    uint32_t swizzle;
    uint32_t sparsePageSize;
} Wxeg4TexKey;
typedef struct {
    Wxeg4TexKey key;
    id texture;
    IOSurfaceRef surface;
    size_t allocBytes;
    uint64_t lastUse;
} Wxeg4TexCacheEntry;
static Wxeg4TexCacheEntry gWxeg4TexCache[kWxeg4TexCacheCap];
static unsigned gWxeg4TexCacheCount;
static size_t gWxeg4TexCacheTotalBytes;
static uint64_t gWxeg4TexCacheClock;
static uint64_t gWxeg4TexCacheHits;
static uint64_t gWxeg4TexCacheMisses;
static uint64_t gWxeg4TexCacheEvictions;
static uint64_t gWxeg4TexCacheSkippedBytes;
static pthread_mutex_t gWxeg4TexCacheLock = PTHREAD_MUTEX_INITIALIZER;
static int gWxeg4TexCacheEnabled = -1;
static int gWxeg4TexCacheStats = -1;

static inline BOOL wxeg4TexCacheStatsEnabled(void) {
    int v = __atomic_load_n(&gWxeg4TexCacheStats, __ATOMIC_RELAXED);
    if (__builtin_expect(v < 0, 0)) {
        const char *e = getenv("WXEG4_TEX_CACHE_STATS");
        v = (e && e[0] == '1' && e[1] == 0) ? 1 : 0;
        __atomic_store_n(&gWxeg4TexCacheStats, v, __ATOMIC_RELAXED);
    }
    return v != 0;
}

static inline void wxeg4TexCacheMaybeLogStats(void) {
    if (!wxeg4TexCacheStatsEnabled()) return;
    uint64_t h = __atomic_load_n(&gWxeg4TexCacheHits, __ATOMIC_RELAXED);
    uint64_t m = __atomic_load_n(&gWxeg4TexCacheMisses, __ATOMIC_RELAXED);
    if (((h + m) & 1023ULL) == 0 && (h + m) > 0) {
        NSLog(@"[wxeg4-tex-stats] proc=%s hits=%llu misses=%llu evictions=%llu skipped=%llu entries=%u bytes=%zu",
              getprogname() ? getprogname() : "?",
              (unsigned long long)h, (unsigned long long)m,
              (unsigned long long)__atomic_load_n(&gWxeg4TexCacheEvictions, __ATOMIC_RELAXED),
              (unsigned long long)__atomic_load_n(&gWxeg4TexCacheSkippedBytes, __ATOMIC_RELAXED),
              gWxeg4TexCacheCount, gWxeg4TexCacheTotalBytes);
    }
}

static void wxeg4TexCacheEvictEntryLocked(unsigned idx) {
    Wxeg4TexCacheEntry *e = &gWxeg4TexCache[idx];
    if (gWxeg4TexCacheTotalBytes >= e->allocBytes) gWxeg4TexCacheTotalBytes -= e->allocBytes;
    else gWxeg4TexCacheTotalBytes = 0;
    if (e->texture) { [e->texture release]; e->texture = nil; }
    if (e->surface) { CFRelease(e->surface); e->surface = NULL; }
    e->allocBytes = 0;
    e->lastUse = 0;
    memset(&e->key, 0, sizeof(e->key));
    __atomic_add_fetch(&gWxeg4TexCacheEvictions, 1, __ATOMIC_RELAXED);
}

static inline BOOL wxeg4TexCacheEnabled(void) {
    int v = __atomic_load_n(&gWxeg4TexCacheEnabled, __ATOMIC_RELAXED);
    if (__builtin_expect(v < 0, 0)) {
        const char *e = getenv("WXEG4_TEX_CACHE");
        v = !(e && e[0] == '0' && e[1] == 0);
        __atomic_store_n(&gWxeg4TexCacheEnabled, v, __ATOMIC_RELAXED);
    }
    return v != 0;
}

static BOOL wxeg4MakeTexKey(id device, MTLTextureDescriptor *desc, IOSurfaceRef surf,
                            NSUInteger plane, Wxeg4TexKey *k) {
    if (!device || !desc || !surf) return NO;
    const uint32_t sid = (uint32_t)IOSurfaceGetID(surf);
    if (!sid || plane > UINT32_MAX) return NO;
    static BOOL hasCompressionType = NO, hasSwizzle = NO, hasSparsePageSize = NO;
    static dispatch_once_t descOnce;
    dispatch_once(&descOnce, ^{
        Class cls = [MTLTextureDescriptor class];
        hasCompressionType = [cls instancesRespondToSelector:@selector(compressionType)];
        hasSwizzle = [cls instancesRespondToSelector:@selector(swizzle)];
        hasSparsePageSize = [cls instancesRespondToSelector:@selector(placementSparsePageSize)];
    });
    memset(k, 0, sizeof(*k));
    k->device = (uintptr_t)device;
    k->surfaceID = sid;
    k->plane = (uint32_t)plane;
    k->width = desc.width; k->height = desc.height; k->depth = desc.depth;
    k->mipmapLevelCount = desc.mipmapLevelCount;
    k->sampleCount = desc.sampleCount;
    k->arrayLength = desc.arrayLength;
    k->pixelFormat = (uint32_t)desc.pixelFormat;
    k->textureType = (uint32_t)desc.textureType;
    k->usage = (uint32_t)desc.usage;
    k->storageMode = (uint32_t)desc.storageMode;
    k->cpuCacheMode = (uint32_t)desc.cpuCacheMode;
    k->hazardTrackingMode = (uint32_t)desc.hazardTrackingMode;
    k->resourceOptions = (uint64_t)desc.resourceOptions;
    k->allowGPUOptimizedContents = desc.allowGPUOptimizedContents ? 1U : 0U;
    if (hasCompressionType)
        k->compressionType = (uint32_t)((NSUInteger (*)(id, SEL))objc_msgSend)(desc, @selector(compressionType));
    if (hasSwizzle) {
        MTLTextureSwizzleChannels s = ((MTLTextureSwizzleChannels (*)(id, SEL))objc_msgSend)(desc, @selector(swizzle));
        memcpy(&k->swizzle, &s, sizeof(s));
    }
    if (hasSparsePageSize)
        k->sparsePageSize = (uint32_t)((NSUInteger (*)(id, SEL))objc_msgSend)(desc, @selector(placementSparsePageSize));
    return YES;
}

static id wxeg4_newTexWithDescIOSurface(id self, SEL _cmd, MTLTextureDescriptor *desc, IOSurfaceRef surf, NSUInteger plane) {
    if (!orig_newTexWithDescIOSurface) return nil;
    Wxeg4TexKey key;
    const BOOL cacheable = wxeg4TexCacheEnabled() && wxeg4MakeTexKey(self, desc, surf, plane, &key);
    if (cacheable) {
        pthread_mutex_lock(&gWxeg4TexCacheLock);
        for (unsigned i = 0; i < gWxeg4TexCacheCount; i++) {
            if (gWxeg4TexCache[i].key.surfaceID == key.surfaceID &&
                memcmp(&gWxeg4TexCache[i].key, &key, sizeof(key)) == 0) {
                Wxeg4TexCacheEntry *e = &gWxeg4TexCache[i];
                e->lastUse = ++gWxeg4TexCacheClock;
                id hit = [e->texture retain];
                pthread_mutex_unlock(&gWxeg4TexCacheLock);
                __atomic_add_fetch(&gWxeg4TexCacheHits, 1, __ATOMIC_RELAXED);
                wxeg4TexCacheMaybeLogStats();
                if (wxeg4ShouldLogIOSurf()) wxeg4LogTexture("newTexIOSurface", desc, surf, plane, hit, NO);
                return hit;
            }
        }
        pthread_mutex_unlock(&gWxeg4TexCacheLock);
        __atomic_add_fetch(&gWxeg4TexCacheMisses, 1, __ATOMIC_RELAXED);
        wxeg4TexCacheMaybeLogStats();
    }
    id res = orig_newTexWithDescIOSurface(self, _cmd, desc, surf, plane);
    if (!res) {
        wxeg4LogTexture("newTexIOSurface-NIL", desc, surf, plane, res, YES);
        return nil;
    }
    if (cacheable) {
        const size_t allocBytes = IOSurfaceGetAllocSize(surf);
        if (allocBytes > kWxeg4TexCacheMaxEntryBytes) {
            __atomic_add_fetch(&gWxeg4TexCacheSkippedBytes, 1, __ATOMIC_RELAXED);
        } else {
            pthread_mutex_lock(&gWxeg4TexCacheLock);
            unsigned idx = UINT32_MAX;
            for (unsigned i = 0; i < gWxeg4TexCacheCount; i++) {
                if (gWxeg4TexCache[i].key.surfaceID == key.surfaceID &&
                    memcmp(&gWxeg4TexCache[i].key, &key, sizeof(key)) == 0) { idx = i; break; }
            }
            if (idx == UINT32_MAX) {
                // Evict LRU entries while adding this surface would exceed the byte budget.
                while (gWxeg4TexCacheTotalBytes + allocBytes > kWxeg4TexCacheMaxTotalBytes &&
                       gWxeg4TexCacheCount > 0) {
                    unsigned lru = 0;
                    for (unsigned i = 1; i < gWxeg4TexCacheCount; i++)
                        if (gWxeg4TexCache[i].lastUse < gWxeg4TexCache[lru].lastUse) lru = i;
                    wxeg4TexCacheEvictEntryLocked(lru);
                    if (lru != gWxeg4TexCacheCount - 1)
                        gWxeg4TexCache[lru] = gWxeg4TexCache[gWxeg4TexCacheCount - 1];
                    memset(&gWxeg4TexCache[gWxeg4TexCacheCount - 1], 0, sizeof(Wxeg4TexCacheEntry));
                    gWxeg4TexCacheCount--;
                }
                if (gWxeg4TexCacheCount < kWxeg4TexCacheCap) {
                    idx = gWxeg4TexCacheCount++;
                } else {
                    idx = 0;
                    for (unsigned i = 1; i < gWxeg4TexCacheCount; i++)
                        if (gWxeg4TexCache[i].lastUse < gWxeg4TexCache[idx].lastUse) idx = i;
                    wxeg4TexCacheEvictEntryLocked(idx);
                }
                gWxeg4TexCache[idx].key = key;
                gWxeg4TexCache[idx].texture = [res retain];
                gWxeg4TexCache[idx].surface = surf;
                CFRetain(surf);
                gWxeg4TexCache[idx].allocBytes = allocBytes;
                gWxeg4TexCache[idx].lastUse = ++gWxeg4TexCacheClock;
                gWxeg4TexCacheTotalBytes += allocBytes;
            }
            pthread_mutex_unlock(&gWxeg4TexCacheLock);
        }
    }
    if (wxeg4ShouldLogIOSurf()) wxeg4LogTexture("newTexIOSurface", desc, surf, plane, res, NO);
    return res;
}

static NSString *wxeg4_deviceName(id self, SEL _cmd) {
    NSString *orig = orig_deviceName ? orig_deviceName(self, _cmd) : nil;
    if (!orig) return nil;
    Class cls = object_getClass(self);
    uintptr_t cached = __atomic_load_n(&gDeviceCls, __ATOMIC_ACQUIRE);
    BOOL isIntel = (__builtin_expect((uintptr_t)cls == cached && cached != 0, 1)) || isLegacyIntelMetalClass(cls);
    if (!isIntel) return orig;
    if (cached == 0) __atomic_store_n(&gDeviceCls, (uintptr_t)cls, __ATOMIC_RELEASE);
    if (![orig isEqualToString:@"Intel(R) TGL Unknown"]) return orig;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gResolvedDeviceName = resolveIntelDeviceName(self);
    });
    return gResolvedDeviceName ? gResolvedDeviceName : orig;
}

// --- Render command encoder attributeStride: direct-IMP fast path ---

static void wxeg4_setVertexBufferOffsetStrideIndex(
    id self, SEL _cmd, id<MTLBuffer> buf, NSUInteger offset, NSUInteger stride, NSUInteger index) {
    Class cls = object_getClass(self);
    uintptr_t cached = __atomic_load_n(&gRenderEncCls, __ATOMIC_ACQUIRE);
    if (__builtin_expect((uintptr_t)cls == cached && cached != 0, 1)) {
        gImpSetVertexBuffer(self, gSelSetVertexBuffer, buf, offset, index);
        return;
    }
    if (isLegacyIntelMetalClass(cls)) {
        cacheRenderEncoderClass(cls);
        ((SetBufFn)objc_msgSend)(self, gSelSetVertexBuffer, buf, offset, index);
        return;
    }
    if (orig_setVertexBuffer) orig_setVertexBuffer(self, _cmd, buf, offset, stride, index);
}

static void wxeg4_setVertexBufferOffsetOnlyStrideIndex(
    id self, SEL _cmd, NSUInteger offset, NSUInteger stride, NSUInteger index) {
    Class cls = object_getClass(self);
    uintptr_t cached = __atomic_load_n(&gRenderEncCls, __ATOMIC_ACQUIRE);
    if (__builtin_expect((uintptr_t)cls == cached && cached != 0, 1)) {
        gImpSetVertexBufferOffset(self, gSelSetVertexBufferOffset, offset, index);
        return;
    }
    if (isLegacyIntelMetalClass(cls)) {
        cacheRenderEncoderClass(cls);
        ((SetOffFn)objc_msgSend)(self, gSelSetVertexBufferOffset, offset, index);
        return;
    }
    if (orig_setVertexBufferOffset) orig_setVertexBufferOffset(self, _cmd, offset, stride, index);
}

static void wxeg4_setVertexBytesLengthStrideIndex(
    id self, SEL _cmd, const void *bytes, NSUInteger length, NSUInteger stride, NSUInteger index) {
    Class cls = object_getClass(self);
    uintptr_t cached = __atomic_load_n(&gRenderEncCls, __ATOMIC_ACQUIRE);
    if (__builtin_expect((uintptr_t)cls == cached && cached != 0, 1)) {
        gImpSetVertexBytes(self, gSelSetVertexBytes, bytes, length, index);
        return;
    }
    if (isLegacyIntelMetalClass(cls)) {
        cacheRenderEncoderClass(cls);
        ((SetBytesFn)objc_msgSend)(self, gSelSetVertexBytes, bytes, length, index);
        return;
    }
    if (orig_setVertexBytes) orig_setVertexBytes(self, _cmd, bytes, length, stride, index);
}

static void wxeg4_setVertexBuffersOffsetsStridesRange(
    id self, SEL _cmd, const id<MTLBuffer> *buffers, const NSUInteger *offsets,
    const NSUInteger *strides, NSRange range) {
    Class cls = object_getClass(self);
    uintptr_t cached = __atomic_load_n(&gRenderEncCls, __ATOMIC_ACQUIRE);
    if (__builtin_expect((uintptr_t)cls == cached && cached != 0, 1)) {
        gImpSetVertexBuffers(self, gSelSetVertexBuffers, buffers, offsets, range);
        return;
    }
    if (isLegacyIntelMetalClass(cls)) {
        cacheRenderEncoderClass(cls);
        ((SetBufsFn)objc_msgSend)(self, gSelSetVertexBuffers, buffers, offsets, range);
        return;
    }
    if (orig_setVertexBuffers) orig_setVertexBuffers(self, _cmd, buffers, offsets, strides, range);
}

// --- Compute command encoder attributeStride: direct-IMP fast path ---

static void wxeg4_setComputeBufferOffsetStrideIndex(
    id self, SEL _cmd, id<MTLBuffer> buf, NSUInteger offset, NSUInteger stride, NSUInteger index) {
    Class cls = object_getClass(self);
    uintptr_t cached = __atomic_load_n(&gComputeEncCls, __ATOMIC_ACQUIRE);
    if (__builtin_expect((uintptr_t)cls == cached && cached != 0, 1)) {
        gImpSetComputeBuffer(self, gSelSetComputeBuffer, buf, offset, index);
        return;
    }
    if (isLegacyIntelMetalClass(cls)) {
        cacheComputeEncoderClass(cls);
        ((SetBufFn)objc_msgSend)(self, gSelSetComputeBuffer, buf, offset, index);
        return;
    }
    if (orig_setComputeBuffer) orig_setComputeBuffer(self, _cmd, buf, offset, stride, index);
}

static void wxeg4_setComputeBufferOffsetOnlyStrideIndex(
    id self, SEL _cmd, NSUInteger offset, NSUInteger stride, NSUInteger index) {
    Class cls = object_getClass(self);
    uintptr_t cached = __atomic_load_n(&gComputeEncCls, __ATOMIC_ACQUIRE);
    if (__builtin_expect((uintptr_t)cls == cached && cached != 0, 1)) {
        gImpSetComputeBufferOffset(self, gSelSetComputeBufferOffset, offset, index);
        return;
    }
    if (isLegacyIntelMetalClass(cls)) {
        cacheComputeEncoderClass(cls);
        ((SetOffFn)objc_msgSend)(self, gSelSetComputeBufferOffset, offset, index);
        return;
    }
    if (orig_setComputeBufferOffset) orig_setComputeBufferOffset(self, _cmd, offset, stride, index);
}

static void wxeg4_setComputeBytesLengthStrideIndex(
    id self, SEL _cmd, const void *bytes, NSUInteger length, NSUInteger stride, NSUInteger index) {
    Class cls = object_getClass(self);
    uintptr_t cached = __atomic_load_n(&gComputeEncCls, __ATOMIC_ACQUIRE);
    if (__builtin_expect((uintptr_t)cls == cached && cached != 0, 1)) {
        gImpSetComputeBytes(self, gSelSetComputeBytes, bytes, length, index);
        return;
    }
    if (isLegacyIntelMetalClass(cls)) {
        cacheComputeEncoderClass(cls);
        ((SetBytesFn)objc_msgSend)(self, gSelSetComputeBytes, bytes, length, index);
        return;
    }
    if (orig_setComputeBytes) orig_setComputeBytes(self, _cmd, bytes, length, stride, index);
}

static void wxeg4_setComputeBuffersOffsetsStridesRange(
    id self, SEL _cmd, const id<MTLBuffer> *buffers, const NSUInteger *offsets,
    const NSUInteger *strides, NSRange range) {
    Class cls = object_getClass(self);
    uintptr_t cached = __atomic_load_n(&gComputeEncCls, __ATOMIC_ACQUIRE);
    if (__builtin_expect((uintptr_t)cls == cached && cached != 0, 1)) {
        gImpSetComputeBuffers(self, gSelSetComputeBuffers, buffers, offsets, range);
        return;
    }
    if (isLegacyIntelMetalClass(cls)) {
        cacheComputeEncoderClass(cls);
        ((SetBufsFn)objc_msgSend)(self, gSelSetComputeBuffers, buffers, offsets, range);
        return;
    }
    if (orig_setComputeBuffers) orig_setComputeBuffers(self, _cmd, buffers, offsets, strides, range);
}

static IMP swizzleIfMatching(Class cls, SEL sel, const char *expectedEncoding, IMP replacement) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return NULL;
    const char *enc = method_getTypeEncoding(m);
    if (!enc) return NULL;
    if (expectedEncoding && strcmp(enc, expectedEncoding) != 0) {
        return NULL;
    }
    return method_setImplementation(m, replacement);
}

static unsigned wxeg4ChooseCompileConcurrency(void) {
    const char *env = getenv("WXEG4_PSO_THREADS");
    if (env && env[0]) {
        long v = strtol(env, NULL, 10);
        if (v >= 1 && v <= 8) return (unsigned)v;
    }
    // Prefer physical core count: on 2C/4T Tiger Lake-U, 2 threads match 4-thread
    // batch throughput while halving per-PSO compile latency.
    int phys = 0;
    size_t sz = sizeof(phys);
    long ncpu = (sysctlbyname("hw.physicalcpu", &phys, &sz, NULL, 0) == 0 && phys > 0)
        ? (long)phys
        : sysconf(_SC_NPROCESSORS_ONLN);
    if (ncpu < 2) ncpu = 2;
    if (ncpu > 8) ncpu = 8;
    return (unsigned)ncpu;
}

__attribute__((constructor))
static void wxeg4_install_mtl_compat(void) {
    mach_timebase_info(&gWxeg4Timebase);
    unsigned conc = wxeg4ChooseCompileConcurrency();
    gWxeg4PsoMaxInFlight = conc;
    gWxeg4PsoSubmitQueue = dispatch_queue_create(
        "com.xeplus.wxeg4.pso-submit",
        dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_USER_INITIATED, 0));
    gWxeg4PendingPSOCls = objc_getClass("Wxeg4PendingRenderPSO");
    gSelSetVertexBuffer       = @selector(setVertexBuffer:offset:atIndex:);
    gSelSetVertexBufferOffset = @selector(setVertexBufferOffset:atIndex:);
    gSelSetVertexBytes        = @selector(setVertexBytes:length:atIndex:);
    gSelSetVertexBuffers      = @selector(setVertexBuffers:offsets:withRange:);
    gSelSetComputeBuffer      = @selector(setBuffer:offset:atIndex:);
    gSelSetComputeBufferOffset = @selector(setBufferOffset:atIndex:);
    gSelSetComputeBytes       = @selector(setBytes:length:atIndex:);
    gSelSetComputeBuffers     = @selector(setBuffers:offsets:withRange:);

    Class devCls = objc_getClass("_MTLDevice");
    if (devCls) {
        Method m = class_getInstanceMethod(devCls, sel_registerName("supportsDynamicAttributeStride"));
        if (m) {
            const char *enc = method_getTypeEncoding(m);
            if (enc && (strcmp(enc, "B16@0:8") == 0 || strcmp(enc, "c16@0:8") == 0)) {
                orig_supportsDynamicAttributeStride =
                    (BOOL (*)(id, SEL))method_setImplementation(m, (IMP)wxeg4_supportsDynamicAttributeStride);
            }
        }
        wxeg4InstallLegacyFalseCapabilities(devCls);
        orig_deviceName = (NSString *(*)(id, SEL))
            swizzleIfMatching(devCls, @selector(name), "@16@0:8", (IMP)wxeg4_deviceName);
        orig_newLibraryWithSource = (id (*)(id, SEL, NSString *, MTLCompileOptions *, NSError **))
            swizzleIfMatching(devCls, @selector(newLibraryWithSource:options:error:),
                              "@40@0:8@16@24^@32", (IMP)wxeg4_newLibraryWithSource);
        orig_newLibraryWithSourceAsync = (void (*)(id, SEL, NSString *, MTLCompileOptions *, id))
            swizzleIfMatching(devCls, @selector(newLibraryWithSource:options:completionHandler:),
                              "v40@0:8@16@24@?32", (IMP)wxeg4_newLibraryWithSourceAsync);
        orig_newComputePSO = (id (*)(id, SEL, MTLComputePipelineDescriptor *, MTLPipelineOption, MTLAutoreleasedComputePipelineReflection *, NSError **))
            swizzleIfMatching(devCls, @selector(newComputePipelineStateWithDescriptor:options:reflection:error:),
                              "@48@0:8@16Q24^@32^@40", (IMP)wxeg4_newComputePSO);
        orig_newComputePSOAsync = (void (*)(id, SEL, MTLComputePipelineDescriptor *, MTLPipelineOption, id))
            swizzleIfMatching(devCls, @selector(newComputePipelineStateWithDescriptor:options:completionHandler:),
                              "v40@0:8@16Q24@?32", (IMP)wxeg4_newComputePSOAsync);
        orig_newRenderPSOSimple = (id (*)(id, SEL, MTLRenderPipelineDescriptor *, NSError **))
            swizzleIfMatching(devCls, @selector(newRenderPipelineStateWithDescriptor:error:),
                              "@32@0:8@16^@24", (IMP)wxeg4_newRenderPSOSimple);
        orig_newRenderPSO = (id (*)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, MTLAutoreleasedRenderPipelineReflection *, NSError **))
            swizzleIfMatching(devCls, @selector(newRenderPipelineStateWithDescriptor:options:reflection:error:),
                              "@48@0:8@16Q24^@32^@40", (IMP)wxeg4_newRenderPSO);
        orig_newRenderPSOSimpleAsync = (void (*)(id, SEL, MTLRenderPipelineDescriptor *, id))
            swizzleIfMatching(devCls, @selector(newRenderPipelineStateWithDescriptor:completionHandler:),
                              "v32@0:8@16@?24", (IMP)wxeg4_newRenderPSOSimpleAsync);
        orig_newRenderPSOAsync = (void (*)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, id))
            swizzleIfMatching(devCls, @selector(newRenderPipelineStateWithDescriptor:options:completionHandler:),
                              "v40@0:8@16Q24@?32", (IMP)wxeg4_newRenderPSOAsync);
    }

    Class cbCls = objc_getClass("_MTLCommandBuffer");
    if (cbCls) {
        orig_cmdBufDidComplete = (void (*)(id, SEL, unsigned long long, unsigned long long, NSError *))
            swizzleIfMatching(cbCls, sel_registerName("didCompleteWithStartTime:endTime:error:"),
                              "v40@0:8Q16Q24@32", (IMP)wxeg4_cmdBufDidComplete);
    }

    Class igDevCls = objc_getClass("MTLIGAccelDevice");
    if (igDevCls) {
        orig_newTexWithDesc = (id (*)(id, SEL, MTLTextureDescriptor *))
            swizzleIfMatching(igDevCls, @selector(newTextureWithDescriptor:),
                              "@24@0:8@16", (IMP)wxeg4_newTexWithDesc);
        orig_newTexWithDescIOSurface = (id (*)(id, SEL, MTLTextureDescriptor *, IOSurfaceRef, NSUInteger))
            swizzleIfMatching(igDevCls, @selector(newTextureWithDescriptor:iosurface:plane:),
                              "@40@0:8@16^{__IOSurface=}24Q32", (IMP)wxeg4_newTexWithDescIOSurface);
    }
    wxeg4InstallTextureViewDescriptorAdapter();

    // Default MoltenVK Argument Buffers OFF on legacy TGL 16.0.32 (avoids
    // RetroArch MoltenVK 1.3.0 encodeMetalArgumentBuffer SIGSEGV and Minecraft
    // 26.3 2D descriptor corruption) while respecting explicit user overrides.
    setenv("MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS", "0", 0);

    Class igEncCls = objc_getClass("MTLIGAccelRenderCommandEncoder");
    if (igEncCls) {
        orig_setRenderPipelineState = (void (*)(id, SEL, id))
            swizzleIfMatching(igEncCls, @selector(setRenderPipelineState:), "v24@0:8@16",
                              (IMP)wxeg4_setRenderPipelineState);
        orig_endEncoding = (void (*)(id, SEL))
            swizzleIfMatching(igEncCls, @selector(endEncoding), "v16@0:8",
                              (IMP)wxeg4_endEncoding);
        // Install draw-skip wrappers only when WXEG4_PSO_ASYNC_MODE=skip is requested
        // (zero overhead in default proxy and sync modes).
        const char *modeEnv = getenv("WXEG4_PSO_ASYNC_MODE");
        if (modeEnv && strcmp(modeEnv, "skip") == 0) {
            orig_drawPrim = (void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger))
                swizzleIfMatching(igEncCls, @selector(drawPrimitives:vertexStart:vertexCount:),
                                  "v40@0:8Q16Q24Q32", (IMP)wxeg4_drawPrim);
            orig_drawPrimInst = (void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger, NSUInteger))
                swizzleIfMatching(igEncCls, @selector(drawPrimitives:vertexStart:vertexCount:instanceCount:),
                                  "v48@0:8Q16Q24Q32Q40", (IMP)wxeg4_drawPrimInst);
            orig_drawPrimInstBase = (void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger, NSUInteger, NSUInteger))
                swizzleIfMatching(igEncCls, @selector(drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:),
                                  "v56@0:8Q16Q24Q32Q40Q48", (IMP)wxeg4_drawPrimInstBase);
            orig_drawIdx = (void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id, NSUInteger))
                swizzleIfMatching(igEncCls, @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:),
                                  "v56@0:8Q16Q24Q32@40Q48", (IMP)wxeg4_drawIdx);
            orig_drawIdxInst = (void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id, NSUInteger, NSUInteger))
                swizzleIfMatching(igEncCls, @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:),
                                  "v64@0:8Q16Q24Q32@40Q48Q56", (IMP)wxeg4_drawIdxInst);
            orig_drawIdxInstBase = (void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id, NSUInteger, NSUInteger, NSInteger, NSUInteger))
                swizzleIfMatching(igEncCls, @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:baseVertex:baseInstance:),
                                  "v80@0:8Q16Q24Q32@40Q48Q56q64Q72", (IMP)wxeg4_drawIdxInstBase);
        }
    }

    Class encCls = objc_getClass("_MTLCommandEncoder");
    if (!encCls) return;

    orig_setVertexBuffer = (void (*)(id, SEL, id<MTLBuffer>, NSUInteger, NSUInteger, NSUInteger))
        swizzleIfMatching(encCls, @selector(setVertexBuffer:offset:attributeStride:atIndex:),
                          "v48@0:8@16Q24Q32Q40", (IMP)wxeg4_setVertexBufferOffsetStrideIndex);
    orig_setVertexBufferOffset = (void (*)(id, SEL, NSUInteger, NSUInteger, NSUInteger))
        swizzleIfMatching(encCls, @selector(setVertexBufferOffset:attributeStride:atIndex:),
                          "v40@0:8Q16Q24Q32", (IMP)wxeg4_setVertexBufferOffsetOnlyStrideIndex);
    orig_setVertexBytes = (void (*)(id, SEL, const void *, NSUInteger, NSUInteger, NSUInteger))
        swizzleIfMatching(encCls, @selector(setVertexBytes:length:attributeStride:atIndex:),
                          "v48@0:8r^v16Q24Q32Q40", (IMP)wxeg4_setVertexBytesLengthStrideIndex);
    orig_setVertexBuffers = (void (*)(id, SEL, const id<MTLBuffer> *, const NSUInteger *, const NSUInteger *, NSRange))
        swizzleIfMatching(encCls, @selector(setVertexBuffers:offsets:attributeStrides:withRange:),
                          "v56@0:8r^@16r^Q24r^Q32{_NSRange=QQ}40", (IMP)wxeg4_setVertexBuffersOffsetsStridesRange);

    orig_setComputeBuffer = (void (*)(id, SEL, id<MTLBuffer>, NSUInteger, NSUInteger, NSUInteger))
        swizzleIfMatching(encCls, @selector(setBuffer:offset:attributeStride:atIndex:),
                          "v48@0:8@16Q24Q32Q40", (IMP)wxeg4_setComputeBufferOffsetStrideIndex);
    orig_setComputeBufferOffset = (void (*)(id, SEL, NSUInteger, NSUInteger, NSUInteger))
        swizzleIfMatching(encCls, @selector(setBufferOffset:attributeStride:atIndex:),
                          "v40@0:8Q16Q24Q32", (IMP)wxeg4_setComputeBufferOffsetOnlyStrideIndex);
    orig_setComputeBytes = (void (*)(id, SEL, const void *, NSUInteger, NSUInteger, NSUInteger))
        swizzleIfMatching(encCls, @selector(setBytes:length:attributeStride:atIndex:),
                          "v48@0:8r^v16Q24Q32Q40", (IMP)wxeg4_setComputeBytesLengthStrideIndex);
    orig_setComputeBuffers = (void (*)(id, SEL, const id<MTLBuffer> *, const NSUInteger *, const NSUInteger *, NSRange))
        swizzleIfMatching(encCls, @selector(setBuffers:offsets:attributeStrides:withRange:),
                          "v56@0:8r^@16r^Q24r^Q32{_NSRange=QQ}40", (IMP)wxeg4_setComputeBuffersOffsetsStridesRange);

    wxeg4InstallFastDescriptorWrappers();
}
