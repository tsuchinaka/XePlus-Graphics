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
#import <Metal/Metal.h>
#import <dispatch/dispatch.h>
#import <mach/mach_time.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <stdlib.h>
#import <string.h>

typedef void (*SetBufFn)(id, SEL, id<MTLBuffer>, NSUInteger, NSUInteger);
typedef void (*SetOffFn)(id, SEL, NSUInteger, NSUInteger);
typedef void (*SetBytesFn)(id, SEL, const void *, NSUInteger, NSUInteger);
typedef void (*SetBufsFn)(id, SEL, const id<MTLBuffer> *, const NSUInteger *, NSRange);

static BOOL (*orig_supportsDynamicAttributeStride)(id, SEL) = NULL;
static NSString *(*orig_deviceName)(id, SEL) = NULL;
static id (*orig_newComputePSO)(id, SEL, MTLComputePipelineDescriptor *, MTLPipelineOption, MTLAutoreleasedComputePipelineReflection *, NSError **) = NULL;
static void (*orig_newComputePSOAsync)(id, SEL, MTLComputePipelineDescriptor *, MTLPipelineOption, id) = NULL;
static id (*orig_newRenderPSOSimple)(id, SEL, MTLRenderPipelineDescriptor *, NSError **) = NULL;
static id (*orig_newRenderPSO)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, MTLAutoreleasedRenderPipelineReflection *, NSError **) = NULL;
static void (*orig_newRenderPSOSimpleAsync)(id, SEL, MTLRenderPipelineDescriptor *, id) = NULL;
static void (*orig_newRenderPSOAsync)(id, SEL, MTLRenderPipelineDescriptor *, MTLPipelineOption, id) = NULL;
static NSString *gResolvedDeviceName = nil;

// Per-process gate for synchronous PSO creation plus slow-PSO telemetry.
// MTLCompilerService already serializes build requests on its own serial
// queue and adapter.dylib holds _xe_air_lock only around its LLVM AIR
// translation, so this gate does not change either. It only stops one
// client process from stacking synchronous PSO creations on top of each
// other (each one waits for the service anyway).
static dispatch_semaphore_t gWxeg4PsoGate = NULL;
static mach_timebase_info_data_t gWxeg4Timebase;
static uint64_t gWxeg4PsoSyncCount = 0;
static uint64_t gWxeg4PsoSanitizedCount = 0;
static uint64_t gWxeg4PsoSlowCount = 0;
static uint64_t gWxeg4PsoTotalNs = 0;
static uint64_t gWxeg4PsoMaxNs = 0;
static const uint64_t kWxeg4PsoSlowNs = 100000000ULL; // 100 ms

static inline uint64_t wxeg4PsoNowNs(void) {
    uint64_t ticks = mach_absolute_time();
    if (gWxeg4Timebase.denom == 0) return ticks;
    return (uint64_t)((unsigned __int128)ticks * (unsigned __int128)gWxeg4Timebase.numer /
                      (unsigned __int128)gWxeg4Timebase.denom);
}
static inline void wxeg4PsoGateWait(void) {
    if (gWxeg4PsoGate) dispatch_semaphore_wait(gWxeg4PsoGate, DISPATCH_TIME_FOREVER);
}
static inline void wxeg4PsoGateSignal(void) {
    if (gWxeg4PsoGate) dispatch_semaphore_signal(gWxeg4PsoGate);
}
static void wxeg4PsoRecord(uint64_t startNs, const char *kind) {
    uint64_t endNs = wxeg4PsoNowNs();
    uint64_t dt = endNs >= startNs ? endNs - startNs : 0;
    __atomic_add_fetch(&gWxeg4PsoSyncCount, 1, __ATOMIC_RELAXED);
    __atomic_add_fetch(&gWxeg4PsoTotalNs, dt, __ATOMIC_RELAXED);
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
            NSLog(@"[wxeg4] slow %s PSO %.1f ms (sync=%llu slow=%llu sanitized=%llu total=%.1f s max=%.1f ms)",
                  kind, dt / 1e6, (unsigned long long)total, (unsigned long long)slow,
                  (unsigned long long)sanitized, savedNs / 1e9,
                  __atomic_load_n(&gWxeg4PsoMaxNs, __ATOMIC_RELAXED) / 1e6);
        }
    }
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

static NSString *resolveIntelDeviceName(id dev) {
    NSString *resolved = nil;
    uint64_t regID = ((uint64_t (*)(id, SEL))objc_msgSend)(dev, @selector(registryID));
    if (regID != 0) {
        CFMutableDictionaryRef match = IORegistryEntryIDMatching(regID);
        io_service_t svc = match ? IOServiceGetMatchingService(kIOMainPortDefault, match) : IO_OBJECT_NULL;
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

static id wxeg4_newComputePSO(
    id self, SEL _cmd, MTLComputePipelineDescriptor *desc, MTLPipelineOption opts,
    MTLAutoreleasedComputePipelineReflection *refl, NSError **err) {
    if (!orig_newComputePSO) return nil;
    BOOL copied = NO;
    MTLComputePipelineDescriptor *useDesc = sanitizeComputeDesc(self, desc, &copied);
    MTLPipelineOption useOpts = sanitizePipelineOptions(self, opts);
    uint64_t startNs = wxeg4PsoNowNs();
    wxeg4PsoGateWait();
    id res = orig_newComputePSO(self, _cmd, useDesc, useOpts, refl, err);
    wxeg4PsoGateSignal();
    wxeg4PsoRecord(startNs, "compute");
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

static id wxeg4_newRenderPSOSimple(
    id self, SEL _cmd, MTLRenderPipelineDescriptor *desc, NSError **err) {
    if (!orig_newRenderPSOSimple) return nil;
    BOOL copied = NO;
    MTLRenderPipelineDescriptor *useDesc = sanitizeRenderDesc(self, desc, &copied);
    uint64_t startNs = wxeg4PsoNowNs();
    wxeg4PsoGateWait();
    id res = orig_newRenderPSOSimple(self, _cmd, useDesc, err);
    wxeg4PsoGateSignal();
    wxeg4PsoRecord(startNs, "render");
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
    uint64_t startNs = wxeg4PsoNowNs();
    wxeg4PsoGateWait();
    id res = orig_newRenderPSO(self, _cmd, useDesc, useOpts, refl, err);
    wxeg4PsoGateSignal();
    wxeg4PsoRecord(startNs, "render");
    if (copied) [useDesc release];
    return res;
}

static void wxeg4_newRenderPSOSimpleAsync(
    id self, SEL _cmd, MTLRenderPipelineDescriptor *desc, id handler) {
    if (!orig_newRenderPSOSimpleAsync) return;
    BOOL copied = NO;
    MTLRenderPipelineDescriptor *useDesc = sanitizeRenderDesc(self, desc, &copied);
    orig_newRenderPSOSimpleAsync(self, _cmd, useDesc, handler);
    if (copied) [useDesc release];
}

static void wxeg4_newRenderPSOAsync(
    id self, SEL _cmd, MTLRenderPipelineDescriptor *desc, MTLPipelineOption opts, id handler) {
    if (!orig_newRenderPSOAsync) return;
    BOOL copied = NO;
    MTLRenderPipelineDescriptor *useDesc = sanitizeRenderDesc(self, desc, &copied);
    MTLPipelineOption useOpts = sanitizePipelineOptions(self, opts);
    orig_newRenderPSOAsync(self, _cmd, useDesc, useOpts, handler);
    if (copied) [useDesc release];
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

__attribute__((constructor))
static void wxeg4_install_mtl_compat(void) {
    mach_timebase_info(&gWxeg4Timebase);
    gWxeg4PsoGate = dispatch_semaphore_create(1);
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
        orig_deviceName = (NSString *(*)(id, SEL))
            swizzleIfMatching(devCls, @selector(name), "@16@0:8", (IMP)wxeg4_deviceName);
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

    // Default MoltenVK Argument Buffers OFF on legacy TGL 16.0.32 (avoids
    // RetroArch MoltenVK 1.3.0 encodeMetalArgumentBuffer SIGSEGV and Minecraft
    // 26.3 2D descriptor corruption) while respecting explicit user overrides.
    setenv("MVK_CONFIG_USE_METAL_ARGUMENT_BUFFERS", "0", 0);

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
}
