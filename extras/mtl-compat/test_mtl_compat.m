#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/message.h>
#import <stdio.h>

int main(void) {
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        if (!dev) {
            fprintf(stderr, "FAIL: no Metal device\n");
            return 1;
        }
        BOOL sdas = ((BOOL (*)(id, SEL))objc_msgSend)(dev, sel_registerName("supportsDynamicAttributeStride"));
        printf("Device: %s supportsDynamicAttributeStride=%d\n", dev.name.UTF8String, (int)sdas);
        if (sdas != NO) {
            fprintf(stderr, "FAIL: expected supportsDynamicAttributeStride=0\n");
            return 2;
        }
        if ([dev.name isEqualToString:@"Intel(R) TGL Unknown"]) {
            fprintf(stderr, "FAIL: device name still 'Intel(R) TGL Unknown'\n");
            return 6;
        }

        // Verify original impostor_orig.dylib archive compatibility still works
        NSError *archErr = nil;
        MTLBinaryArchiveDescriptor *bad = [[MTLBinaryArchiveDescriptor alloc] init];
        id<MTLBinaryArchive> arch = [dev newBinaryArchiveWithDescriptor:bad error:&archErr];
        printf("BinaryArchive: arch=%p err=%s\n", (__bridge void *)arch, archErr ? archErr.localizedDescription.UTF8String : "(null)");

        id<MTLCommandQueue> q = [dev newCommandQueue];
        MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:16 height:16 mipmapped:NO];
        td.usage = MTLTextureUsageRenderTarget;
        id<MTLTexture> tex = [dev newTextureWithDescriptor:td];
        id<MTLBuffer> buf0 = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
        id<MTLBuffer> buf1 = [dev newBufferWithLength:256 options:MTLResourceStorageModeShared];
        uint32_t tmp[4] = {1, 2, 3, 4};

        // 1. Test ALL 4 Render attributeStride: selectors
        {
            MTLRenderPassDescriptor *rpd = [MTLRenderPassDescriptor renderPassDescriptor];
            rpd.colorAttachments[0].texture = tex;
            rpd.colorAttachments[0].loadAction = MTLLoadActionClear;
            rpd.colorAttachments[0].storeAction = MTLStoreActionStore;
            id<MTLCommandBuffer> cb = [q commandBuffer];
            id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rpd];
            [enc setVertexBuffer:buf0 offset:0 attributeStride:MTLAttributeStrideStatic atIndex:0];
            [enc setVertexBufferOffset:16 attributeStride:MTLAttributeStrideStatic atIndex:0];
            [enc setVertexBytes:tmp length:sizeof(tmp) attributeStride:MTLAttributeStrideStatic atIndex:1];
            id<MTLBuffer> bufs[2] = {buf0, buf1};
            NSUInteger offs[2] = {0, 16};
            NSUInteger strs[2] = {MTLAttributeStrideStatic, MTLAttributeStrideStatic};
            [enc setVertexBuffers:bufs offsets:offs attributeStrides:strs withRange:NSMakeRange(2, 2)];
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            if (cb.status != MTLCommandBufferStatusCompleted || cb.error) {
                fprintf(stderr, "FAIL: render CB status=%lu err=%s\n", (unsigned long)cb.status, cb.error.localizedDescription.UTF8String);
                return 3;
            }
            printf("Render 4/4 attributeStride selectors: PASS\n");
        }

        // 2. Test ALL 4 Compute attributeStride: selectors with a real compute kernel
        {
            NSError *err = nil;
            NSString *src = @"#include <metal_stdlib>\nusing namespace metal;\nkernel void k(device uint *out [[buffer(0)]], constant uint *in0 [[buffer(1)]], device uint *in1 [[buffer(2)]], device uint *in2 [[buffer(3)]], uint i [[thread_position_in_grid]]) { if (i == 0) out[0] = in0[0] + in1[0] + in2[0]; }";
            id<MTLLibrary> lib = [dev newLibraryWithSource:src options:nil error:&err];
            id<MTLFunction> fn = [lib newFunctionWithName:@"k"];
            MTLComputePipelineDescriptor *cpd = [MTLComputePipelineDescriptor new];
            cpd.computeFunction = fn;
            cpd.maxTotalThreadsPerThreadgroup = 256;
            cpd.supportIndirectCommandBuffers = YES;
            id<MTLComputePipelineState> pso = [dev newComputePipelineStateWithDescriptor:cpd options:0 reflection:nil error:&err];
            if (!pso) {
                fprintf(stderr, "FAIL: compute PSO err=%s\n", err.localizedDescription.UTF8String);
                return 4;
            }
            *(uint32_t *)buf0.contents = 0;
            *((uint32_t *)buf0.contents + 4) = 10; // offset 16
            *(uint32_t *)buf1.contents = 30;
            uint32_t cval = 2;

            id<MTLCommandBuffer> cb = [q commandBuffer];
            id<MTLComputeCommandEncoder> enc = [cb computeCommandEncoder];
            [enc setComputePipelineState:pso];
            [enc setBuffer:buf0 offset:0 attributeStride:MTLAttributeStrideStatic atIndex:0];
            [enc setBytes:&cval length:sizeof(cval) attributeStride:MTLAttributeStrideStatic atIndex:1];
            id<MTLBuffer> bufs[2] = {buf0, buf1};
            NSUInteger offs[2] = {16, 0};
            NSUInteger strs[2] = {MTLAttributeStrideStatic, MTLAttributeStrideStatic};
            [enc setBuffers:bufs offsets:offs attributeStrides:strs withRange:NSMakeRange(2, 2)];
            [enc setBufferOffset:16 attributeStride:MTLAttributeStrideStatic atIndex:2];
            [enc dispatchThreads:MTLSizeMake(1, 1, 1) threadsPerThreadgroup:MTLSizeMake(1, 1, 1)];
            [enc endEncoding];
            [cb commit];
            [cb waitUntilCompleted];
            uint32_t got = *(uint32_t *)buf0.contents;
            if (cb.status != MTLCommandBufferStatusCompleted || cb.error || got != 42) {
                fprintf(stderr, "FAIL: compute CB status=%lu got=%u (expected 42)\n", (unsigned long)cb.status, got);
                return 5;
            }
            printf("Compute 4/4 attributeStride selectors (2+10+30=%u): PASS\n", got);
        }

        // 3. Test Render PSO with supportIndirectCommandBuffers=YES (WebGPU / Metal 3)
        {
            NSError *err = nil;
            NSString *rsrc = @"#include <metal_stdlib>\nusing namespace metal;\n"
                "vertex float4 vs(uint i [[vertex_id]]) { return float4(0,0,0,1); }\n"
                "fragment float4 fs() { return float4(1,0,0,1); }\n";
            id<MTLLibrary> rlib = [dev newLibraryWithSource:rsrc options:nil error:&err];
            MTLRenderPipelineDescriptor *rdesc = [MTLRenderPipelineDescriptor new];
            rdesc.vertexFunction = [rlib newFunctionWithName:@"vs"];
            rdesc.fragmentFunction = [rlib newFunctionWithName:@"fs"];
            rdesc.colorAttachments[0].pixelFormat = MTLPixelFormatBGRA8Unorm;
            rdesc.supportIndirectCommandBuffers = YES;
            id<MTLRenderPipelineState> rpso = [dev newRenderPipelineStateWithDescriptor:rdesc error:&err];
            if (!rpso || !rdesc.supportIndirectCommandBuffers) {
                fprintf(stderr, "FAIL: render PSO ICB err=%s mutated=%d\n",
                        err ? err.localizedDescription.UTF8String : "(null)", (int)!rdesc.supportIndirectCommandBuffers);
                return 7;
            }
            printf("Render PSO supportIndirectCommandBuffers=YES sanitizer: PASS\n");

            // 4. Test Render PSO with AppleMetalOpenGLRenderer SPI option bit 0x40000
            rdesc.supportIndirectCommandBuffers = NO;
            MTLPipelineOption spiOpts = (MTLPipelineOption)(MTLPipelineOptionBindingInfo | MTLPipelineOptionBufferTypeInfo | 0x40000ULL);
            MTLAutoreleasedRenderPipelineReflection refl = nil;
            id<MTLRenderPipelineState> glpso = [dev newRenderPipelineStateWithDescriptor:rdesc options:spiOpts reflection:&refl error:&err];
            if (!glpso) {
                fprintf(stderr, "FAIL: render PSO SPI option 0x40003 err=%s\n",
                        err ? err.localizedDescription.UTF8String : "(null)");
                return 8;
            }
            printf("Render PSO SPI option 0x40003 (AppleMetalOpenGLRenderer) sanitizer: PASS\n");
        }

        {
            dispatch_group_t group = dispatch_group_create();
            __block int fails = 0;
            for (int i = 0; i < 4; i++) {
                dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                    NSError *cerr = nil;
                    NSString *csrc = [NSString stringWithFormat:@"#include <metal_stdlib>\nusing namespace metal;\nkernel void k(device uint *o [[buffer(0)]], uint gid [[thread_position_in_grid]]) { if (gid == 0) o[0] = %d; }\n", 10 + i];
                    id<MTLLibrary> clib = [dev newLibraryWithSource:csrc options:nil error:&cerr];
                    if (!clib) __atomic_add_fetch(&fails, 1, __ATOMIC_RELAXED);
                });
            }
            dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
            if (fails) {
                fprintf(stderr, "FAIL: parallel library compiles %d\n", fails);
                return 9;
            }
            printf("Parallel library compiles 4/4: PASS\n");
        }

        // 6. IOSurface-backed MTLTexture cache: a recycled IOSurface reuses a
        // usable texture wrapper; descriptor changes do not alias.
        {
            NSDictionary *props = @{
                (id)kIOSurfaceWidth: @64, (id)kIOSurfaceHeight: @64,
                (id)kIOSurfaceBytesPerElement: @4,
                (id)kIOSurfacePixelFormat: @((uint32_t)0x42475241)
            };
            IOSurfaceRef surf = IOSurfaceCreate((__bridge CFDictionaryRef)props);
            if (!surf) { fprintf(stderr, "FAIL: IOSurfaceCreate\n"); return 10; }
            MTLTextureDescriptor *sd = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:64 height:64 mipmapped:NO];
            sd.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
            sd.storageMode = MTLStorageModeShared;
            for (int pass = 0; pass < 2; pass++) {
                MTLTextureDescriptor *use = pass == 0 ? sd : [sd copy];
                id<MTLTexture> st = [dev newTextureWithDescriptor:use iosurface:surf plane:0];
                if (!st) { fprintf(stderr, "FAIL: IOSurface texture nil\n"); return 10; }
                MTLRenderPassDescriptor *rp = [MTLRenderPassDescriptor renderPassDescriptor];
                rp.colorAttachments[0].texture = st;
                rp.colorAttachments[0].loadAction = MTLLoadActionClear;
                rp.colorAttachments[0].storeAction = MTLStoreActionStore;
                rp.colorAttachments[0].clearColor = pass == 0 ? MTLClearColorMake(1, 0, 0, 1) : MTLClearColorMake(0, 1, 0, 1);
                id<MTLCommandBuffer> cb = [q commandBuffer];
                id<MTLRenderCommandEncoder> enc = [cb renderCommandEncoderWithDescriptor:rp];
                [enc endEncoding];
                [cb commit];
                [cb waitUntilCompleted];
                if (cb.status != MTLCommandBufferStatusCompleted || cb.error) {
                    fprintf(stderr, "FAIL: IOSurface render CB err=%s\n", cb.error.localizedDescription.UTF8String);
                    return 10;
                }
                IOSurfaceLock(surf, kIOSurfaceLockReadOnly, NULL);
                const uint8_t *px = (const uint8_t *)IOSurfaceGetBaseAddress(surf);
                uint8_t b = px[0], g = px[1], r = px[2];
                IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);
                if (pass == 0 ? !(r > 200 && g < 40 && b < 40) : !(g > 200 && r < 40 && b < 40)) {
                    fprintf(stderr, "FAIL: IOSurface pass %d pixel b=%u g=%u r=%u\n", pass, b, g, r);
                    return 10;
                }
            }
            MTLTextureDescriptor *sd2 = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:64 mipmapped:NO];
            sd2.usage = sd.usage; sd2.storageMode = sd.storageMode;
            id<MTLTexture> a = [dev newTextureWithDescriptor:sd iosurface:surf plane:0];
            id<MTLTexture> b = [dev newTextureWithDescriptor:sd2 iosurface:surf plane:0];
            if (!a || !b || a == b) { fprintf(stderr, "FAIL: IOSurface descriptor alias\n"); return 10; }
            CFRelease(surf);
            printf("IOSurface texture cache + descriptor keying: PASS\n");
        }

        printf("ALL METAL 14+ / OPENGL-TO-METAL COMPATIBILITY CHECKS PASSED\n");
    }
    return 0;
}
