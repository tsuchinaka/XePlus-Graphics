// bench_mtl_compile.m — repeatable Metal compile-time baseline for the
// legacy AppleIntelTGLGraphicsMTLDriver (Metal 2.x) stack.
//
// Measures:
//   - device creation
//   - first library compile in a fresh process (MTLCompilerService start +
//     XeCompilerAdapter / IGC load + source compile)
//   - same-source library compile again (Metal cache hit)
//   - subsequent unique library compiles (warm compiler service, no cache)
//   - first compute pipeline state (PSO) compile (backend warm-up)
//   - same-PSO compile again (Metal cache hit)
//   - a batch of unique compute PSOs, optionally across worker threads
//   - first render PSO compile and subsequent unique render PSOs
//
// Example:
//   clang -arch x86_64 -O2 -fobjc-arc -framework Foundation -framework Metal \
//       -o build/bench_mtl_compile bench_mtl_compile.m
//   ./build/bench_mtl_compile --libs 3 --pso 4 --render 2 --threads 1
//   ./build/bench_mtl_compile --pso 8 --threads 2 --json
//
// Source strings are seeded by --tag (default: pid + time) so repeated runs
// with distinct tags force real compiles, while two runs with the same tag
// share source/pipeline keys for cross-process cache checks.

#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <mach/mach_time.h>
#import <stdatomic.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

static mach_timebase_info_data_t gTimebase;

static inline double wxbench_now_ms(void) {
    return (double)mach_absolute_time() * (double)gTimebase.numer /
           (double)gTimebase.denom / 1e6;
}

static NSString *wxbench_compute_source(NSString *tag, int count) {
    NSMutableString *s = [NSMutableString stringWithFormat:
        @"#include <metal_stdlib>\nusing namespace metal;\n"];
    for (int i = 0; i < count; i++) {
        [s appendFormat:
            @"kernel void %@_k%d(device uint *out [[buffer(0)]], constant uint &in [[buffer(1)]], uint gid [[thread_position_in_grid]]) {"
             " uint v = in + gid * %du + %du; out[gid] = (v * 2654435761u) ^ (v >> 13); }\n",
            tag, i, 3 + i, 17 + i * 7];
    }
    return s;
}

static NSString *wxbench_render_source(NSString *tag, int count) {
    NSMutableString *s = [NSMutableString stringWithFormat:
        @"#include <metal_stdlib>\nusing namespace metal;\n"];
    for (int i = 0; i < count; i++) {
        [s appendFormat:
            @"vertex float4 %@_vs%d(uint vid [[vertex_id]]) {"
             " float2 p = float2((float)(vid & 1u), (float)((vid >> 1) & 1u));"
             " return float4(p * %d.0, %d.0, 1.0); }\n"
             @"fragment float4 %@_fs%d() { return float4(0.25, 0.5, 0.75, 1.0) * %d.0; }\n",
            tag, i, 1 + i, i, tag, i, 1 + i];
    }
    return s;
}

static id<MTLLibrary> wxbench_compile_library(id<MTLDevice> dev, NSString *src,
                                              const char *phase, NSError **errOut) {
    NSError *err = nil;
    id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
    if (!lib) {
        fprintf(stderr, "bench_mtl_compile: %s failed: %s\n", phase,
                err ? err.localizedDescription.UTF8String : "(nil error)");
        if (errOut) *errOut = err;
    }
    return lib;
}

static id<MTLComputePipelineState> wxbench_make_compute_pso(id<MTLDevice> dev, id<MTLLibrary> lib,
                                                            NSString *name, const char *phase) {
    id<MTLFunction> fn = [lib newFunctionWithName:name];
    if (!fn) {
        fprintf(stderr, "bench_mtl_compile: %s missing function %s\n", phase, name.UTF8String);
        return nil;
    }
    MTLComputePipelineDescriptor *d = [MTLComputePipelineDescriptor new];
    d.computeFunction = fn;
    NSError *err = nil;
    id<MTLComputePipelineState> pso =
        [dev newComputePipelineStateWithDescriptor:d options:MTLPipelineOptionNone reflection:nil error:&err];
    if (!pso) {
        fprintf(stderr, "bench_mtl_compile: %s failed: %s\n", phase,
                err ? err.localizedDescription.UTF8String : "(nil error)");
    }
    return pso;
}

static id<MTLRenderPipelineState> wxbench_make_render_pso(id<MTLDevice> dev, id<MTLLibrary> lib,
                                                          NSString *tag, int idx, const char *phase) {
    id<MTLFunction> vs = [lib newFunctionWithName:[NSString stringWithFormat:@"%@_vs%d", tag, idx]];
    id<MTLFunction> fs = [lib newFunctionWithName:[NSString stringWithFormat:@"%@_fs%d", tag, idx]];
    if (!vs || !fs) {
        fprintf(stderr, "bench_mtl_compile: %s missing render functions %d\n", phase, idx);
        return nil;
    }
    MTLRenderPipelineDescriptor *d = [MTLRenderPipelineDescriptor new];
    d.vertexFunction = vs;
    d.fragmentFunction = fs;
    d.colorAttachments[0].pixelFormat = MTLPixelFormatRGBA8Unorm;
    NSError *err = nil;
    id<MTLRenderPipelineState> pso = [dev newRenderPipelineStateWithDescriptor:d error:&err];
    if (!pso) {
        fprintf(stderr, "bench_mtl_compile: %s failed: %s\n", phase,
                err ? err.localizedDescription.UTF8String : "(nil error)");
    }
    return pso;
}

static void wxbench_print_ms_double(const char *key, double v) {
    printf("  %-28s %8.3f ms\n", key, v);
}

static void wxbench_print_json_double_array(const char *key, const double *v, int n, BOOL comma) {
    printf("\"%s\":[", key);
    for (int i = 0; i < n; i++) printf("%s%.3f", i ? "," : "", v[i]);
    printf("]%s", comma ? "," : "");
}

int main(int argc, char **argv) {
    @autoreleasepool {
        mach_timebase_info(&gTimebase);
        int nLibs = 3, nPso = 4, nRender = 2, nThreads = 1;
        BOOL json = NO;
        NSString *tag = nil;
        for (int i = 1; i < argc; i++) {
            if (!strcmp(argv[i], "--libs") && i + 1 < argc) nLibs = atoi(argv[++i]);
            else if (!strcmp(argv[i], "--pso") && i + 1 < argc) nPso = atoi(argv[++i]);
            else if (!strcmp(argv[i], "--render") && i + 1 < argc) nRender = atoi(argv[++i]);
            else if (!strcmp(argv[i], "--threads") && i + 1 < argc) nThreads = atoi(argv[++i]);
            else if (!strcmp(argv[i], "--tag") && i + 1 < argc) tag = [NSString stringWithUTF8String:argv[++i]];
            else if (!strcmp(argv[i], "--json")) json = YES;
            else if (!strcmp(argv[i], "--help") || !strcmp(argv[i], "-h")) {
                printf("usage: %s [--libs N] [--pso N] [--render N] [--threads N] [--tag TAG] [--json]\n", argv[0]);
                return 0;
            } else {
                fprintf(stderr, "bench_mtl_compile: unknown argument %s\n", argv[i]);
                return 64;
            }
        }
        if (nLibs < 0 || nPso < 1 || nRender < 0 || nThreads < 1) {
            fprintf(stderr, "bench_mtl_compile: invalid counts\n");
            return 64;
        }
        if (nThreads > nPso) nThreads = nPso;
        if (!tag) tag = [NSString stringWithFormat:@"t%u_%llu", (unsigned)getpid(),
                         (unsigned long long)(wxbench_now_ms() * 1000.0)];
        // Sanitize non-identifier characters (e.g., '-') so Metal function names stay valid.
        {
            NSMutableString *clean = [NSMutableString stringWithCapacity:tag.length + 1];
            for (NSUInteger i = 0; i < tag.length; i++) {
                unichar c = [tag characterAtIndex:i];
                BOOL ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
                          (c >= '0' && c <= '9') || c == '_';
                if (i == 0 && (c >= '0' && c <= '9')) [clean appendString:@"_"];
                [clean appendFormat:@"%c", ok ? (char)c : '_'];
            }
            tag = clean.length ? clean : @"t";
        }

        double tStart = wxbench_now_ms();
        double t0 = wxbench_now_ms();
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        double deviceMs = wxbench_now_ms() - t0;
        if (!dev) {
            fprintf(stderr, "bench_mtl_compile: no Metal device\n");
            return 1;
        }

        // 1. First library compile in this process: includes MTLCompilerService
        //    launch and adapter/IGC initialization.
        NSString *firstSrc = wxbench_compute_source(tag, 1);
        double t = wxbench_now_ms();
        id<MTLLibrary> firstLib = wxbench_compile_library(dev, firstSrc, "library_first", NULL);
        double libraryFirstMs = wxbench_now_ms() - t;
        if (!firstLib) return 2;

        // 2. Same source again: Metal's in-process/disk cache hit.
        t = wxbench_now_ms();
        id<MTLLibrary> firstLibAgain = wxbench_compile_library(dev, firstSrc, "library_repeat_hit", NULL);
        double libraryHitMs = wxbench_now_ms() - t;
        if (!firstLibAgain) return 2;

        // 3. Unique libraries, warm compiler service.
        double *libUnique = nLibs ? calloc((size_t)nLibs, sizeof(double)) : NULL;
        for (int i = 0; i < nLibs; i++) {
            NSString *src = wxbench_compute_source([NSString stringWithFormat:@"%@_u%d", tag, i], 1);
            t = wxbench_now_ms();
            id<MTLLibrary> lib = wxbench_compile_library(dev, src, "library_unique", NULL);
            libUnique[i] = wxbench_now_ms() - t;
            if (!lib) return 2;
        }

        // 4. First compute PSO from the already-compiled first library: this
        //    pays compiler-backend pipeline compilation.
        t = wxbench_now_ms();
        id<MTLComputePipelineState> firstPso =
            wxbench_make_compute_pso(dev, firstLib, [NSString stringWithFormat:@"%@_k0", tag], "compute_pso_first");
        double computeFirstMs = wxbench_now_ms() - t;
        if (!firstPso) return 3;

        // 5. Same PSO descriptor again: Metal's PSO cache hit.
        t = wxbench_now_ms();
        id<MTLComputePipelineState> firstPsoAgain =
            wxbench_make_compute_pso(dev, firstLib, [NSString stringWithFormat:@"%@_k0", tag], "compute_pso_repeat_hit");
        double computeHitMs = wxbench_now_ms() - t;
        if (!firstPsoAgain) return 3;

        // 6. Batch of unique compute PSOs, optionally across worker threads.
        //    Functions are compiled into the library up front so the timed
        //    section measures pipeline-state creation only.
        NSString *batchTag = [tag stringByAppendingString:@"_b"];
        id<MTLLibrary> batchLib = wxbench_compile_library(dev, wxbench_compute_source(batchTag, nPso),
                                                          "compute_batch_library", NULL);
        if (!batchLib) return 3;
        double *computeBatch = calloc((size_t)nPso, sizeof(double));
        int *computeFailed = calloc((size_t)nPso, sizeof(int));
        NSMutableArray *keepAlive = [NSMutableArray array];
        double batchStart = wxbench_now_ms();
        if (nThreads <= 1) {
            for (int i = 0; i < nPso; i++) {
                double s = wxbench_now_ms();
                id<MTLComputePipelineState> pso =
                    wxbench_make_compute_pso(dev, batchLib, [NSString stringWithFormat:@"%@_k%d", batchTag, i],
                                             "compute_batch");
                computeBatch[i] = wxbench_now_ms() - s;
                if (!pso) computeFailed[i] = 1;
                else [keepAlive addObject:pso];
            }
        } else {
            dispatch_group_t grp = dispatch_group_create();
            dispatch_semaphore_t slots = dispatch_semaphore_create(nThreads);
            dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
            for (int i = 0; i < nPso; i++) {
                dispatch_semaphore_wait(slots, DISPATCH_TIME_FOREVER);
                dispatch_group_async(grp, q, ^{
                    @autoreleasepool {
                        double s = wxbench_now_ms();
                        id<MTLComputePipelineState> pso =
                            wxbench_make_compute_pso(dev, batchLib,
                                                     [NSString stringWithFormat:@"%@_k%d", batchTag, i],
                                                     "compute_batch");
                        computeBatch[i] = wxbench_now_ms() - s;
                        if (!pso) computeFailed[i] = 1;
                        else @synchronized (keepAlive) { [keepAlive addObject:pso]; }
                    }
                    dispatch_semaphore_signal(slots);
                });
            }
            dispatch_group_wait(grp, DISPATCH_TIME_FOREVER);
        }
        double computeBatchWallMs = wxbench_now_ms() - batchStart;
        int computeBatchFailed = 0;
        for (int i = 0; i < nPso; i++) computeBatchFailed += computeFailed[i];
        if (computeBatchFailed) return 3;

        // 7. Render PSOs (first compile + remaining unique + resolve wait for deferred proxy).
        double renderLibraryMs = 0, renderFirstMs = 0, renderResolveMs = 0;
        double *renderUnique = nRender > 1 ? calloc((size_t)(nRender - 1), sizeof(double)) : NULL;
        if (nRender > 0) {
            NSString *rsrc = wxbench_render_source(tag, nRender);
            t = wxbench_now_ms();
            id<MTLLibrary> rlib = wxbench_compile_library(dev, rsrc, "render_library", NULL);
            renderLibraryMs = wxbench_now_ms() - t;
            if (!rlib) return 4;
            t = wxbench_now_ms();
            id<MTLRenderPipelineState> rpso = wxbench_make_render_pso(dev, rlib, tag, 0, "render_pso_first");
            renderFirstMs = wxbench_now_ms() - t;
            if (!rpso) return 4;
            [keepAlive addObject:rpso];
            for (int i = 1; i < nRender; i++) {
                t = wxbench_now_ms();
                id<MTLRenderPipelineState> more = wxbench_make_render_pso(dev, rlib, tag, i, "render_pso");
                renderUnique[i - 1] = wxbench_now_ms() - t;
                if (!more) return 4;
                [keepAlive addObject:more];
            }
            // Trigger real compilation completion if the shim returned a deferred proxy.
            t = wxbench_now_ms();
            for (id obj in keepAlive) {
                if ([obj conformsToProtocol:@protocol(MTLRenderPipelineState)]) {
                    (void)[(id<MTLRenderPipelineState>)obj supportIndirectCommandBuffers];
                }
            }
            renderResolveMs = wxbench_now_ms() - t;
        }

        double totalMs = wxbench_now_ms() - tStart;
        if (json) {
            printf("{\"tag\":\"%s\",\"device\":\"%s\",", tag.UTF8String, dev.name.UTF8String);
            printf("\"threads\":%d,\"device_create_ms\":%.3f,", nThreads, deviceMs);
            printf("\"library_first_ms\":%.3f,\"library_repeat_hit_ms\":%.3f,",
                   libraryFirstMs, libraryHitMs);
            wxbench_print_json_double_array("library_unique_ms", libUnique, nLibs, YES);
            printf("\"compute_pso_first_ms\":%.3f,\"compute_pso_repeat_hit_ms\":%.3f,",
                   computeFirstMs, computeHitMs);
            wxbench_print_json_double_array("compute_batch_ms", computeBatch, nPso, YES);
            printf("\"compute_batch_wall_ms\":%.3f,", computeBatchWallMs);
            printf("\"render_library_ms\":%.3f,\"render_pso_first_ms\":%.3f,",
                   renderLibraryMs, renderFirstMs);
            wxbench_print_json_double_array("render_pso_ms", renderUnique, nRender > 1 ? nRender - 1 : 0, YES);
            printf("\"render_pso_resolve_ms\":%.3f,\"total_ms\":%.3f}\n", renderResolveMs, totalMs);
        } else {
            printf("bench_mtl_compile device=\"%s\" tag=%s threads=%d\n",
                   dev.name.UTF8String, tag.UTF8String, nThreads);
            wxbench_print_ms_double("device_create", deviceMs);
            wxbench_print_ms_double("library_first (cold)", libraryFirstMs);
            wxbench_print_ms_double("library_repeat (hit)", libraryHitMs);
            for (int i = 0; i < nLibs; i++) {
                char key[64];
                snprintf(key, sizeof(key), "library_unique[%d]", i);
                wxbench_print_ms_double(key, libUnique[i]);
            }
            wxbench_print_ms_double("compute_pso_first", computeFirstMs);
            wxbench_print_ms_double("compute_pso_repeat (hit)", computeHitMs);
            for (int i = 0; i < nPso; i++) {
                char key[64];
                snprintf(key, sizeof(key), "compute_batch[%d]", i);
                wxbench_print_ms_double(key, computeBatch[i]);
            }
            wxbench_print_ms_double("compute_batch_wall", computeBatchWallMs);
            if (nRender > 0) {
                wxbench_print_ms_double("render_library", renderLibraryMs);
                wxbench_print_ms_double("render_pso_first", renderFirstMs);
                for (int i = 1; i < nRender; i++) {
                    char key[64];
                    snprintf(key, sizeof(key), "render_pso[%d]", i);
                    wxbench_print_ms_double(key, renderUnique[i - 1]);
                }
                wxbench_print_ms_double("render_pso_resolve", renderResolveMs);
            }
            wxbench_print_ms_double("total", totalMs);
        }
        free(libUnique);
        free(computeBatch);
        free(computeFailed);
        free(renderUnique);
        return 0;
    }
}
