// WXEG4 Safari 27.2 (WebKit 20625) WebKit.GPU AVMediaDataRequester spin-loop guard.
// Compiled with -fobjc-arc -O2 and linked alongside wxeg4_mtl_compat.m.
//
// Root cause (verified in WebCore 20625.2.8.18.4 on macOS 15.8.3 AVFCore):
//   AudioVideoRendererAVFObjC::flushVideo() invokes
//   VideoMediaSampleRenderer::resetReadyForMoreMediaData() before
//   m_readyForMoreMediaDataFunction (+0x120) is set or before any samples are
//   enqueued. The registered requestMediaDataWhenReadyOnQueue:usingBlock: block
//   returns without calling stopRequestingMediaData or enqueueSampleBuffer:,
//   causing AVFCore's -[AVMediaDataRequester _requestMediaDataIfReady] to
//   re-dispatch itself onto dispatch_get_main_queue() indefinitely at ~95% CPU,
//   starving WebKit.GPU's main runloop and stalling Safari video playback.
//
// Strictly scoped: activates only inside the system WebKit.GPU process or
// Orion's in-process WebKit (both load this driver bundle).

#import <Foundation/Foundation.h>
#import <mach-o/dyld.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/lock.h>
#import <stdlib.h>
#import <string.h>

typedef struct {
    uintptr_t key;
    uint64_t enqueueSeq;
    uint64_t requestToken;
} MediaRendererSlot;

#define MAX_RENDERER_SLOTS 64

static os_unfair_lock gMediaLock = OS_UNFAIR_LOCK_INIT;
static MediaRendererSlot gSlots[MAX_RENDERER_SLOTS];
static uint32_t gSlotCursor = 0;

static _Thread_local BOOL gInternalStop = NO;
static _Thread_local BOOL gInRequestWrap = NO;

static MediaRendererSlot *find_or_create_slot_locked(uintptr_t key) {
    int empty = -1;
    for (int i = 0; i < MAX_RENDERER_SLOTS; i++) {
        if (gSlots[i].key == key) return &gSlots[i];
        if (empty < 0 && gSlots[i].key == 0) empty = i;
    }
    int idx = (empty >= 0) ? empty : (int)(gSlotCursor++ % MAX_RENDERER_SLOTS);
    gSlots[idx].key = key;
    gSlots[idx].enqueueSeq = 0;
    gSlots[idx].requestToken = 0;
    return &gSlots[idx];
}

static void bump_enqueue_seq(id obj) {
    uintptr_t key = (uintptr_t)(__bridge void *)obj;
    os_unfair_lock_lock(&gMediaLock);
    MediaRendererSlot *s = find_or_create_slot_locked(key);
    s->enqueueSeq++;
    os_unfair_lock_unlock(&gMediaLock);
}

static uint64_t get_enqueue_seq(id obj) {
    uintptr_t key = (uintptr_t)(__bridge void *)obj;
    os_unfair_lock_lock(&gMediaLock);
    MediaRendererSlot *s = find_or_create_slot_locked(key);
    uint64_t seq = s->enqueueSeq;
    os_unfair_lock_unlock(&gMediaLock);
    return seq;
}

static uint64_t bump_request_token(id obj) {
    uintptr_t key = (uintptr_t)(__bridge void *)obj;
    os_unfair_lock_lock(&gMediaLock);
    MediaRendererSlot *s = find_or_create_slot_locked(key);
    uint64_t tok = ++s->requestToken;
    os_unfair_lock_unlock(&gMediaLock);
    return tok;
}

static uint64_t get_request_token(id obj) {
    uintptr_t key = (uintptr_t)(__bridge void *)obj;
    os_unfair_lock_lock(&gMediaLock);
    MediaRendererSlot *s = find_or_create_slot_locked(key);
    uint64_t tok = s->requestToken;
    os_unfair_lock_unlock(&gMediaLock);
    return tok;
}

static void clear_slot(id obj) {
    uintptr_t key = (uintptr_t)(__bridge void *)obj;
    os_unfair_lock_lock(&gMediaLock);
    for (int i = 0; i < MAX_RENDERER_SLOTS; i++) {
        if (gSlots[i].key == key) {
            gSlots[i].key = 0;
            gSlots[i].enqueueSeq = 0;
            gSlots[i].requestToken = 0;
            break;
        }
    }
    os_unfair_lock_unlock(&gMediaLock);
}

typedef void (*ReqMediaFn)(id, SEL, dispatch_queue_t, void (^)(void));
typedef void (*StopMediaFn)(id, SEL);
typedef void (*EnqueueFn)(id, SEL, void *);
typedef void (*FlushFn)(id, SEL);

static ReqMediaFn orig_vr_request = NULL;
static StopMediaFn orig_vr_stop = NULL;
static EnqueueFn orig_vr_enqueue = NULL;
static FlushFn orig_vr_flush = NULL;
static FlushFn orig_vr_flushAndRemove = NULL;

static ReqMediaFn orig_dl_request = NULL;
static StopMediaFn orig_dl_stop = NULL;
static EnqueueFn orig_dl_enqueue = NULL;
static FlushFn orig_dl_flush = NULL;
static FlushFn orig_dl_flushAndRemove = NULL;

static void guarded_request_media(id self, SEL _cmd, dispatch_queue_t queue, void (^block)(void), ReqMediaFn origFn) {
    uint64_t myToken = bump_request_token(self);
    if (!block || gInRequestWrap) {
        origFn(self, _cmd, queue, block);
        return;
    }

    __weak id weakSelf = self;
    dispatch_queue_t targetQueue = queue ? queue : dispatch_get_main_queue();
    void (^origBlock)(void) = [block copy];
    __block uint64_t lastSeq = get_enqueue_seq(self);
    __block uint32_t idleSpins = 0;
    __block BOOL didScheduleRetry = NO;

    void (^wrapped)(void) = ^{
        id strongSelf = weakSelf;
        if (!strongSelf) return;

        uint64_t before = get_enqueue_seq(strongSelf);
        if (before != lastSeq) {
            idleSpins = 0;
            lastSeq = before;
        }

        origBlock();

        uint64_t after = get_enqueue_seq(strongSelf);
        if (after != before) {
            idleSpins = 0;
            lastSeq = after;
            return;
        }

        // If the requester already stopped or was replaced inside origBlock, do nothing.
        if (get_request_token(strongSelf) != myToken) {
            return;
        }

        idleSpins++;
        if (idleSpins >= 2) {
            // Break AVMediaDataRequester's infinite busy-spin on main_queue.
            gInternalStop = YES;
            ((void (*)(id, SEL))objc_msgSend)(strongSelf, @selector(stopRequestingMediaData));
            gInternalStop = NO;

            // Fire a single deferred probe after 50 ms in case WebCore installs its
            // readyForMoreMediaData callback once main_queue drains IPC.
            if (!didScheduleRetry) {
                didScheduleRetry = YES;
                uint64_t expectedSeq = after;
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC), targetQueue, ^{
                    id s = weakSelf;
                    if (!s) return;
                    if (get_request_token(s) != myToken) return;
                    if (get_enqueue_seq(s) != expectedSeq) return;
                    BOOL ready = ((BOOL (*)(id, SEL))objc_msgSend)(s, @selector(isReadyForMoreMediaData));
                    if (ready) {
                        origBlock();
                    }
                });
            }
        }
    };

    gInRequestWrap = YES;
    origFn(self, _cmd, queue, wrapped);
    gInRequestWrap = NO;
}

static void wxeg4_vr_request(id self, SEL _cmd, dispatch_queue_t queue, void (^block)(void)) {
    guarded_request_media(self, _cmd, queue, block, orig_vr_request);
}
static void wxeg4_vr_stop(id self, SEL _cmd) {
    if (!gInternalStop && !gInRequestWrap) bump_request_token(self);
    orig_vr_stop(self, _cmd);
}
static void wxeg4_vr_enqueue(id self, SEL _cmd, void *sbuf) {
    bump_enqueue_seq(self);
    orig_vr_enqueue(self, _cmd, sbuf);
}
static void wxeg4_vr_flush(id self, SEL _cmd) {
    bump_enqueue_seq(self);
    orig_vr_flush(self, _cmd);
}
static void wxeg4_vr_flushAndRemove(id self, SEL _cmd) {
    bump_enqueue_seq(self);
    orig_vr_flushAndRemove(self, _cmd);
}

static void wxeg4_dl_request(id self, SEL _cmd, dispatch_queue_t queue, void (^block)(void)) {
    guarded_request_media(self, _cmd, queue, block, orig_dl_request);
}
static void wxeg4_dl_stop(id self, SEL _cmd) {
    if (!gInternalStop && !gInRequestWrap) bump_request_token(self);
    orig_dl_stop(self, _cmd);
}
static void wxeg4_dl_enqueue(id self, SEL _cmd, void *sbuf) {
    bump_enqueue_seq(self);
    orig_dl_enqueue(self, _cmd, sbuf);
}
static void wxeg4_dl_flush(id self, SEL _cmd) {
    bump_enqueue_seq(self);
    orig_dl_flush(self, _cmd);
}
static void wxeg4_dl_flushAndRemove(id self, SEL _cmd) {
    bump_enqueue_seq(self);
    orig_dl_flushAndRemove(self, _cmd);
}

static void swizzle_method(Class cls, SEL sel, IMP replacement, IMP *origOut) {
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    IMP prev = method_getImplementation(m);
    if (origOut) __atomic_store_n(origOut, prev, __ATOMIC_RELEASE);
    method_setImplementation(m, replacement);
}

static int gInstalledVR = 0;
static int gInstalledDL = 0;

static void try_install_webkit_media_guards(void) {
    if (!__atomic_load_n(&gInstalledVR, __ATOMIC_ACQUIRE)) {
        Class vr = objc_getClass("AVSampleBufferVideoRenderer");
        if (vr && !__atomic_exchange_n(&gInstalledVR, 1, __ATOMIC_ACQ_REL)) {
            swizzle_method(vr, @selector(requestMediaDataWhenReadyOnQueue:usingBlock:), (IMP)wxeg4_vr_request, (IMP *)&orig_vr_request);
            swizzle_method(vr, @selector(stopRequestingMediaData), (IMP)wxeg4_vr_stop, (IMP *)&orig_vr_stop);
            swizzle_method(vr, @selector(enqueueSampleBuffer:), (IMP)wxeg4_vr_enqueue, (IMP *)&orig_vr_enqueue);
            swizzle_method(vr, @selector(flush), (IMP)wxeg4_vr_flush, (IMP *)&orig_vr_flush);
            swizzle_method(vr, @selector(flushAndRemoveImage), (IMP)wxeg4_vr_flushAndRemove, (IMP *)&orig_vr_flushAndRemove);
            (void)clear_slot;
        }
    }
    if (!__atomic_load_n(&gInstalledDL, __ATOMIC_ACQUIRE)) {
        Class dl = objc_getClass("AVSampleBufferDisplayLayer");
        if (dl && !__atomic_exchange_n(&gInstalledDL, 1, __ATOMIC_ACQ_REL)) {
            swizzle_method(dl, @selector(requestMediaDataWhenReadyOnQueue:usingBlock:), (IMP)wxeg4_dl_request, (IMP *)&orig_dl_request);
            swizzle_method(dl, @selector(stopRequestingMediaData), (IMP)wxeg4_dl_stop, (IMP *)&orig_dl_stop);
            swizzle_method(dl, @selector(enqueueSampleBuffer:), (IMP)wxeg4_dl_enqueue, (IMP *)&orig_dl_enqueue);
            swizzle_method(dl, @selector(flush), (IMP)wxeg4_dl_flush, (IMP *)&orig_dl_flush);
            swizzle_method(dl, @selector(flushAndRemoveImage), (IMP)wxeg4_dl_flushAndRemove, (IMP *)&orig_dl_flushAndRemove);
        }
    }
}

static void on_dyld_image_added(const struct mach_header *mh, intptr_t vmaddr_slide) {
    (void)mh;
    (void)vmaddr_slide;
    if (__atomic_load_n(&gInstalledVR, __ATOMIC_RELAXED) &&
        __atomic_load_n(&gInstalledDL, __ATOMIC_RELAXED)) {
        return;
    }
    try_install_webkit_media_guards();
}

__attribute__((constructor))
static void wxeg4_webkit_media_fix_init(void) {
    const char *prog = getprogname();
    // Orion embeds WebKit in its own process; both hosts load this driver
    // bundle and need the same AVFCore spin guard.
    if (!prog || (strcmp(prog, "com.apple.WebKit.GPU") != 0 && strcmp(prog, "com.apple.WebKit.GPU.Orion") != 0 && strcmp(prog, "Orion") != 0)) {
        return;
    }
    try_install_webkit_media_guards();
    if (!__atomic_load_n(&gInstalledVR, __ATOMIC_RELAXED) ||
        !__atomic_load_n(&gInstalledDL, __ATOMIC_RELAXED)) {
        _dyld_register_func_for_add_image(on_dyld_image_added);
    }
}
