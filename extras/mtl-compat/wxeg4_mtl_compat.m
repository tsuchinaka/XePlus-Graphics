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
    *didCopy = YES;
    return copy;
}

static id wxeg4_newComputePSO(
    id self, SEL _cmd, MTLComputePipelineDescriptor *desc, MTLPipelineOption opts,
    MTLAutoreleasedComputePipelineReflection *refl, NSError **err) {
    if (!orig_newComputePSO) return nil;
    BOOL copied = NO;
    MTLComputePipelineDescriptor *useDesc = sanitizeComputeDesc(self, desc, &copied);
    id res = orig_newComputePSO(self, _cmd, useDesc, opts, refl, err);
    if (copied) [useDesc release];
    return res;
}

static void wxeg4_newComputePSOAsync(
    id self, SEL _cmd, MTLComputePipelineDescriptor *desc, MTLPipelineOption opts, id handler) {
    if (!orig_newComputePSOAsync) return;
    BOOL copied = NO;
    MTLComputePipelineDescriptor *useDesc = sanitizeComputeDesc(self, desc, &copied);
    orig_newComputePSOAsync(self, _cmd, useDesc, opts, handler);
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
    *didCopy = YES;
    return copy;
}

static id wxeg4_newRenderPSOSimple(
    id self, SEL _cmd, MTLRenderPipelineDescriptor *desc, NSError **err) {
    if (!orig_newRenderPSOSimple) return nil;
    BOOL copied = NO;
    MTLRenderPipelineDescriptor *useDesc = sanitizeRenderDesc(self, desc, &copied);
    id res = orig_newRenderPSOSimple(self, _cmd, useDesc, err);
    if (copied) [useDesc release];
    return res;
}

static id wxeg4_newRenderPSO(
    id self, SEL _cmd, MTLRenderPipelineDescriptor *desc, MTLPipelineOption opts,
    MTLAutoreleasedRenderPipelineReflection *refl, NSError **err) {
    if (!orig_newRenderPSO) return nil;
    BOOL copied = NO;
    MTLRenderPipelineDescriptor *useDesc = sanitizeRenderDesc(self, desc, &copied);
    id res = orig_newRenderPSO(self, _cmd, useDesc, opts, refl, err);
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
    orig_newRenderPSOAsync(self, _cmd, useDesc, opts, handler);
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
