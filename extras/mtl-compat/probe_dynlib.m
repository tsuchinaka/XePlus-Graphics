#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <stdio.h>
int main(void) {
    @autoreleasepool {
        id<MTLDevice> dev = MTLCreateSystemDefaultDevice();
        NSError *err = nil;
        NSString *src = @"#include <metal_stdlib>\nusing namespace metal;\nkernel void k(device uint *o [[buffer(0)]]) { o[0] = 1; }\n";
        MTLCompileOptions *opt = [MTLCompileOptions new];
        opt.libraryType = MTLLibraryTypeDynamic;
        opt.installName = @"probe.metallib";
        id<MTLLibrary> lib = [dev newLibraryWithSource:src options:opt error:&err];
        printf("dynlib_source lib=%p err=%s\n", (__bridge void *)lib, err ? err.localizedDescription.UTF8String : "-");
        if (!lib) return 0;
        id<MTLDynamicLibrary> dyn = [dev newDynamicLibrary:lib error:&err];
        printf("newDynamicLibrary dyn=%p err=%s\n", (__bridge void *)dyn, err ? err.localizedDescription.UTF8String : "-");
        if (!dyn) return 0;
        NSURL *url = [NSURL fileURLWithPath:@"/Users/tsu/Documents/XePlusMain/XePlus-Graphics/extras/mtl-compat/build/probe.metallib"];
        BOOL ok = [dyn serializeToURL:url error:&err];
        printf("serialize %d err=%s\n", (int)ok, err ? err.localizedDescription.UTF8String : "-");
    }
    return 0;
}
