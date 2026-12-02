#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <dlfcn.h>

typedef uint32_t VkFlags;
typedef uint32_t VkBool32;
typedef uint64_t VkDeviceSize;
typedef int32_t  VkResult;
typedef void* VkInstance;
typedef void* VkPhysicalDevice;
typedef void* VkDevice;
typedef void* VkQueue;
typedef void* VkCommandPool;
typedef void* VkCommandBuffer;
typedef void* VkBuffer;
typedef void* VkImage;
typedef void* VkImageView;
typedef void* VkDeviceMemory;
typedef void* VkRenderPass;
typedef void* VkFramebuffer;
typedef void* VkShaderModule;
typedef void* VkPipelineLayout;
typedef void* VkPipeline;
typedef void* VkFence;
typedef void* VkPipelineCache;

typedef struct { int sType; const void* pNext; const char* pApplicationName; uint32_t applicationVersion; const char* pEngineName; uint32_t engineVersion; uint32_t apiVersion; } VkApplicationInfo;
typedef struct { int sType; const void* pNext; VkFlags flags; const VkApplicationInfo* pApplicationInfo; uint32_t enabledLayerCount; const char* const* ppEnabledLayerNames; uint32_t enabledExtensionCount; const char* const* ppEnabledExtensionNames; } VkInstanceCreateInfo;
typedef struct { uint32_t apiVersion, driverVersion, vendorID, deviceID, deviceType; char deviceName[256]; uint8_t pipelineCacheUUID[16]; uint8_t rest[1024]; } VkPhysicalDeviceProperties;
typedef struct { VkFlags propertyFlags; uint32_t heapIndex; } VkMemoryType;
typedef struct { VkDeviceSize size; VkFlags flags; } VkMemoryHeap;
typedef struct { uint32_t memoryTypeCount; VkMemoryType memoryTypes[32]; uint32_t memoryHeapCount; VkMemoryHeap memoryHeaps[16]; } VkPhysicalDeviceMemoryProperties;
typedef struct { int sType; const void* pNext; VkFlags flags; uint32_t queueFamilyIndex; uint32_t queueCount; const float* pQueuePriorities; } VkDeviceQueueCreateInfo;
typedef struct { int sType; const void* pNext; VkFlags flags; uint32_t queueCreateInfoCount; const VkDeviceQueueCreateInfo* pQueueCreateInfos; uint32_t enabledLayerCount; const char* const* ppEnabledLayerNames; uint32_t enabledExtensionCount; const char* const* ppEnabledExtensionNames; const void* pEnabledFeatures; } VkDeviceCreateInfo;
typedef struct { int sType; const void* pNext; VkFlags flags; uint32_t queueFamilyIndex; } VkCommandPoolCreateInfo;
typedef struct { int sType; const void* pNext; VkCommandPool commandPool; int level; uint32_t commandBufferCount; } VkCommandBufferAllocateInfo;
typedef struct { int sType; const void* pNext; VkFlags flags; VkDeviceSize size; VkFlags usage; int sharingMode; uint32_t queueFamilyIndexCount; const uint32_t* pQueueFamilyIndices; } VkBufferCreateInfo;
typedef struct { uint32_t width, height, depth; } VkExtent3D;
typedef struct { uint32_t width, height; } VkExtent2D;
typedef struct { int32_t x, y; } VkOffset2D;
typedef struct { VkOffset2D offset; VkExtent2D extent; } VkRect2D;
typedef struct { int sType; const void* pNext; VkFlags flags; int imageType; int format; VkExtent3D extent; uint32_t mipLevels; uint32_t arrayLayers; int samples; int tiling; VkFlags usage; int sharingMode; uint32_t queueFamilyIndexCount; const uint32_t* pQueueFamilyIndices; int initialLayout; } VkImageCreateInfo;
typedef struct { VkDeviceSize size, alignment; uint32_t memoryTypeBits; } VkMemoryRequirements;
typedef struct { int sType; const void* pNext; VkDeviceSize allocationSize; uint32_t memoryTypeIndex; } VkMemoryAllocateInfo;
typedef struct { uint32_t aspectMask, baseMipLevel, levelCount, baseArrayLayer, layerCount; } VkImageSubresourceRange;
typedef struct { int r, g, b, a; } VkComponentMapping;
typedef struct { int sType; const void* pNext; VkFlags flags; VkImage image; int viewType; int format; VkComponentMapping components; VkImageSubresourceRange subresourceRange; } VkImageViewCreateInfo;
typedef struct { VkFlags flags; int format; int samples; int loadOp; int storeOp; int stencilLoadOp; int stencilStoreOp; int initialLayout; int finalLayout; } VkAttachmentDescription;
typedef struct { uint32_t attachment; int layout; } VkAttachmentReference;
typedef struct { VkFlags flags; int pipelineBindPoint; uint32_t inputAttachmentCount; const VkAttachmentReference* pInputAttachments; uint32_t colorAttachmentCount; const VkAttachmentReference* pColorAttachments; const VkAttachmentReference* pResolveAttachments; const VkAttachmentReference* pDepthStencilAttachment; uint32_t preserveAttachmentCount; const uint32_t* pPreserveAttachments; } VkSubpassDescription;
typedef struct { int sType; const void* pNext; VkFlags flags; uint32_t attachmentCount; const VkAttachmentDescription* pAttachments; uint32_t subpassCount; const VkSubpassDescription* pSubpasses; uint32_t dependencyCount; const void* pDependencies; } VkRenderPassCreateInfo;
typedef struct { int sType; const void* pNext; VkFlags flags; VkRenderPass renderPass; uint32_t attachmentCount; const VkImageView* pAttachments; uint32_t width, height, layers; } VkFramebufferCreateInfo;
typedef struct { int sType; const void* pNext; VkFlags flags; size_t codeSize; const uint32_t* pCode; } VkShaderModuleCreateInfo;
typedef struct { int sType; const void* pNext; VkFlags flags; uint32_t setLayoutCount; const void* pSetLayouts; uint32_t pushConstantRangeCount; const void* pPushConstantRanges; } VkPipelineLayoutCreateInfo;
typedef struct { int sType; const void* pNext; VkFlags flags; int stage; VkShaderModule module; const char* pName; const void* pSpecializationInfo; } VkPipelineShaderStageCreateInfo;
typedef struct { uint32_t binding, stride; int inputRate; } VkVertexInputBindingDescription;
typedef struct { uint32_t location, binding; int format; uint32_t offset; } VkVertexInputAttributeDescription;
typedef struct { int sType; const void* pNext; VkFlags flags; uint32_t vertexBindingDescriptionCount; const VkVertexInputBindingDescription* pVertexBindingDescriptions; uint32_t vertexAttributeDescriptionCount; const VkVertexInputAttributeDescription* pVertexAttributeDescriptions; } VkPipelineVertexInputStateCreateInfo;
typedef struct { int sType; const void* pNext; VkFlags flags; int topology; VkBool32 primitiveRestartEnable; } VkPipelineInputAssemblyStateCreateInfo;
typedef struct { float x, y, width, height, minDepth, maxDepth; } VkViewport;
typedef struct { int sType; const void* pNext; VkFlags flags; uint32_t viewportCount; const VkViewport* pViewports; uint32_t scissorCount; const VkRect2D* pScissors; } VkPipelineViewportStateCreateInfo;
typedef struct { int sType; const void* pNext; VkFlags flags; VkBool32 depthClampEnable; VkBool32 rasterizerDiscardEnable; int polygonMode; VkFlags cullMode; int frontFace; VkBool32 depthBiasEnable; float depthBiasConstantFactor, depthBiasClamp, depthBiasSlopeFactor, lineWidth; } VkPipelineRasterizationStateCreateInfo;
typedef struct { int sType; const void* pNext; VkFlags flags; int rasterizationSamples; VkBool32 sampleShadingEnable; float minSampleShading; const uint32_t* pSampleMask; VkBool32 alphaToCoverageEnable; VkBool32 alphaToOneEnable; } VkPipelineMultisampleStateCreateInfo;
typedef struct { VkBool32 blendEnable; int srcColorBlendFactor, dstColorBlendFactor, colorBlendOp, srcAlphaBlendFactor, dstAlphaBlendFactor, alphaBlendOp; VkFlags colorWriteMask; } VkPipelineColorBlendAttachmentState;
typedef struct { int sType; const void* pNext; VkFlags flags; VkBool32 logicOpEnable; int logicOp; uint32_t attachmentCount; const VkPipelineColorBlendAttachmentState* pAttachments; float blendConstants[4]; } VkPipelineColorBlendStateCreateInfo;
typedef struct { int sType; const void* pNext; VkFlags flags; uint32_t stageCount; const VkPipelineShaderStageCreateInfo* pStages; const VkPipelineVertexInputStateCreateInfo* pVertexInputState; const VkPipelineInputAssemblyStateCreateInfo* pInputAssemblyState; const void* pTessellationState; const VkPipelineViewportStateCreateInfo* pViewportState; const VkPipelineRasterizationStateCreateInfo* pRasterizationState; const VkPipelineMultisampleStateCreateInfo* pMultisampleState; const void* pDepthStencilState; const VkPipelineColorBlendStateCreateInfo* pColorBlendState; const void* pDynamicState; VkPipelineLayout layout; VkRenderPass renderPass; uint32_t subpass; VkPipeline basePipelineHandle; int32_t basePipelineIndex; } VkGraphicsPipelineCreateInfo;
typedef struct { int sType; const void* pNext; VkFlags flags; const void* pInheritanceInfo; } VkCommandBufferBeginInfo;
typedef struct { float float32[4]; } VkClearValue;
typedef struct { int sType; const void* pNext; VkRenderPass renderPass; VkFramebuffer framebuffer; VkRect2D renderArea; uint32_t clearValueCount; const VkClearValue* pClearValues; } VkRenderPassBeginInfo;
typedef struct { uint32_t aspectMask, mipLevel, baseArrayLayer, layerCount; } VkImageSubresourceLayers;
typedef struct { VkDeviceSize bufferOffset; uint32_t bufferRowLength, bufferImageHeight; VkImageSubresourceLayers imageSubresource; int32_t x, y, z; VkExtent3D imageExtent; } VkBufferImageCopy;
typedef struct { int sType; const void* pNext; uint32_t waitSemaphoreCount; const void* pWaitSemaphores; const VkFlags* pWaitDstStageMask; uint32_t commandBufferCount; const VkCommandBuffer* pCommandBuffers; uint32_t signalSemaphoreCount; const void* pSignalSemaphores; } VkSubmitInfo;

// Minimal valid SPIR-V 1.0 vertex shader:
// #version 450
// layout(location=0) in vec2 pos;
// void main() { gl_Position = vec4(pos, 0.0, 1.0); }
static const uint32_t vert_spv[] = {
    0x07230203, 0x00010000, 0x00080001, 0x00000018, 0x00000000,
    0x00020011, 0x00000001, // OpCapability Shader
    0x0003000e, 0x00000000, 0x00000001, // OpMemoryModel Logical GLSL450
    0x0007000f, 0x00000000, 0x00000004, 0x6e69616d, 0x00000000, 0x0000000d, 0x00000011, // OpEntryPoint Vertex %4 "main" %13 %17
    0x00050048, 0x0000000b, 0x00000000, 0x0000000b, 0x00000000, // MemberDecorate %11 0 BuiltIn Position
    0x00030047, 0x0000000b, 0x00000002, // Decorate %11 Block
    0x00040047, 0x00000011, 0x0000001e, 0x00000000, // Decorate %17 Location 0
    0x00020013, 0x00000002, // %2 = OpTypeVoid
    0x00030021, 0x00000003, 0x00000002, // %3 = OpTypeFunction %2
    0x00030016, 0x00000006, 0x00000020, // %6 = OpTypeFloat 32
    0x00040017, 0x00000007, 0x00000006, 0x00000004, // %7 = OpTypeVector %6 4
    0x00040017, 0x0000000f, 0x00000006, 0x00000002, // %15 = OpTypeVector %6 2
    0x0003001e, 0x0000000b, 0x00000007, // %11 = OpTypeStruct %7
    0x00040020, 0x0000000c, 0x00000003, 0x0000000b, // %12 = OpTypePointer Output %11
    0x0004003b, 0x0000000c, 0x0000000d, 0x00000003, // %13 = OpVariable %12 Output
    0x00040015, 0x0000000e, 0x00000020, 0x00000001, // %14 = OpTypeInt 32 1
    0x0004002b, 0x0000000e, 0x0000000a, 0x00000000, // %10 = OpConstant %14 0
    0x00040020, 0x00000010, 0x00000001, 0x0000000f, // %16 = OpTypePointer Input %15
    0x0004003b, 0x00000010, 0x00000011, 0x00000001, // %17 = OpVariable %16 Input
    0x0004002b, 0x00000006, 0x00000012, 0x00000000, // %18 = OpConstant %6 0.0
    0x0004002b, 0x00000006, 0x00000013, 0x3f800000, // %19 = OpConstant %6 1.0
    0x00040020, 0x00000016, 0x00000003, 0x00000007, // %22 = OpTypePointer Output %7
    0x00050036, 0x00000002, 0x00000004, 0x00000000, 0x00000003, // OpFunction
    0x000200f8, 0x00000005, // OpLabel %5
    0x0004003d, 0x0000000f, 0x00000014, 0x00000011, // %20 = OpLoad %15 %17
    0x00050051, 0x00000006, 0x00000008, 0x00000014, 0x00000000, // %8 = CompositeExtract %6 %20 0
    0x00050051, 0x00000006, 0x00000009, 0x00000014, 0x00000001, // %9 = CompositeExtract %6 %20 1
    0x00070050, 0x00000007, 0x00000015, 0x00000008, 0x00000009, 0x00000012, 0x00000013, // %21 = CompositeConstruct %7
    0x00050041, 0x00000016, 0x00000017, 0x0000000d, 0x0000000a, // %23 = AccessChain %22 %13 %10
    0x0003003e, 0x00000017, 0x00000015, // OpStore %23 %21
    0x000100fd, // OpReturn
    0x00010038  // OpFunctionEnd
};

// Minimal valid SPIR-V 1.0 fragment shader:
// #version 450
// layout(location=0) out vec4 col;
// void main() { col = vec4(0.0, 1.0, 0.0, 1.0); }
static const uint32_t frag_spv[] = {
    0x07230203, 0x00010000, 0x00080001, 0x0000000e, 0x00000000,
    0x00020011, 0x00000001,
    0x0003000e, 0x00000000, 0x00000001,
    0x0006000f, 0x00000004, 0x00000004, 0x6e69616d, 0x00000000, 0x00000009,
    0x00030010, 0x00000004, 0x00000007, // OpExecutionMode %4 OriginUpperLeft
    0x00040047, 0x00000009, 0x0000001e, 0x00000000, // Decorate %9 Location 0
    0x00020013, 0x00000002,
    0x00030021, 0x00000003, 0x00000002,
    0x00030016, 0x00000006, 0x00000020,
    0x00040017, 0x00000007, 0x00000006, 0x00000004,
    0x00040020, 0x00000008, 0x00000003, 0x00000007,
    0x0004003b, 0x00000008, 0x00000009, 0x00000003,
    0x0004002b, 0x00000006, 0x0000000a, 0x00000000,
    0x0004002b, 0x00000006, 0x0000000b, 0x3f800000,
    0x0007002c, 0x00000007, 0x0000000c, 0x0000000a, 0x0000000b, 0x0000000a, 0x0000000b,
    0x00050036, 0x00000002, 0x00000004, 0x00000000, 0x00000003,
    0x000200f8, 0x00000005,
    0x0003003e, 0x00000009, 0x0000000c,
    0x000100fd,
    0x00010038
};

#define LOAD(fn) typeof(fn) p_##fn = dlsym(lib, #fn); if (!p_##fn) { fprintf(stderr, "missing %s\n", #fn); return 1; }
#define CHECK(x) do { VkResult _r = (x); if (_r != 0) { fprintf(stderr, "FAIL %s = %d\n", #x, _r); return 1; } } while (0)

static uint32_t findMem(VkPhysicalDeviceMemoryProperties *mp, uint32_t bits, uint32_t flags) {
    for (uint32_t i = 0; i < mp->memoryTypeCount; i++)
        if ((bits & (1u << i)) && (mp->memoryTypes[i].propertyFlags & flags) == flags) return i;
    return 0;
}

int main(void) {
    void *lib = dlopen("/Applications/Dolphin.app/Contents/Frameworks/libMoltenVK.dylib", RTLD_NOW);
    if (!lib) { fprintf(stderr, "dlopen failed: %s\n", dlerror()); return 1; }
    VkResult (*vkCreateInstance)(const VkInstanceCreateInfo*, const void*, VkInstance*) = dlsym(lib, "vkCreateInstance");
    VkResult (*vkEnumeratePhysicalDevices)(VkInstance, uint32_t*, VkPhysicalDevice*) = dlsym(lib, "vkEnumeratePhysicalDevices");
    void (*vkGetPhysicalDeviceProperties)(VkPhysicalDevice, VkPhysicalDeviceProperties*) = dlsym(lib, "vkGetPhysicalDeviceProperties");
    void (*vkGetPhysicalDeviceMemoryProperties)(VkPhysicalDevice, VkPhysicalDeviceMemoryProperties*) = dlsym(lib, "vkGetPhysicalDeviceMemoryProperties");
    VkResult (*vkCreateDevice)(VkPhysicalDevice, const VkDeviceCreateInfo*, const void*, VkDevice*) = dlsym(lib, "vkCreateDevice");
    void (*vkGetDeviceQueue)(VkDevice, uint32_t, uint32_t, VkQueue*) = dlsym(lib, "vkGetDeviceQueue");
    VkResult (*vkCreateCommandPool)(VkDevice, const VkCommandPoolCreateInfo*, const void*, VkCommandPool*) = dlsym(lib, "vkCreateCommandPool");
    VkResult (*vkAllocateCommandBuffers)(VkDevice, const VkCommandBufferAllocateInfo*, VkCommandBuffer*) = dlsym(lib, "vkAllocateCommandBuffers");
    VkResult (*vkCreateBuffer)(VkDevice, const VkBufferCreateInfo*, const void*, VkBuffer*) = dlsym(lib, "vkCreateBuffer");
    void (*vkGetBufferMemoryRequirements)(VkDevice, VkBuffer, VkMemoryRequirements*) = dlsym(lib, "vkGetBufferMemoryRequirements");
    VkResult (*vkAllocateMemory)(VkDevice, const VkMemoryAllocateInfo*, const void*, VkDeviceMemory*) = dlsym(lib, "vkAllocateMemory");
    VkResult (*vkBindBufferMemory)(VkDevice, VkBuffer, VkDeviceMemory, VkDeviceSize) = dlsym(lib, "vkBindBufferMemory");
    VkResult (*vkMapMemory)(VkDevice, VkDeviceMemory, VkDeviceSize, VkDeviceSize, VkFlags, void**) = dlsym(lib, "vkMapMemory");
    void (*vkUnmapMemory)(VkDevice, VkDeviceMemory) = dlsym(lib, "vkUnmapMemory");
    VkResult (*vkCreateImage)(VkDevice, const VkImageCreateInfo*, const void*, VkImage*) = dlsym(lib, "vkCreateImage");
    void (*vkGetImageMemoryRequirements)(VkDevice, VkImage, VkMemoryRequirements*) = dlsym(lib, "vkGetImageMemoryRequirements");
    VkResult (*vkBindImageMemory)(VkDevice, VkImage, VkDeviceMemory, VkDeviceSize) = dlsym(lib, "vkBindImageMemory");
    VkResult (*vkCreateImageView)(VkDevice, const VkImageViewCreateInfo*, const void*, VkImageView*) = dlsym(lib, "vkCreateImageView");
    VkResult (*vkCreateRenderPass)(VkDevice, const VkRenderPassCreateInfo*, const void*, VkRenderPass*) = dlsym(lib, "vkCreateRenderPass");
    VkResult (*vkCreateFramebuffer)(VkDevice, const VkFramebufferCreateInfo*, const void*, VkFramebuffer*) = dlsym(lib, "vkCreateFramebuffer");
    VkResult (*vkCreateShaderModule)(VkDevice, const VkShaderModuleCreateInfo*, const void*, VkShaderModule*) = dlsym(lib, "vkCreateShaderModule");
    VkResult (*vkCreatePipelineLayout)(VkDevice, const VkPipelineLayoutCreateInfo*, const void*, VkPipelineLayout*) = dlsym(lib, "vkCreatePipelineLayout");
    VkResult (*vkCreateGraphicsPipelines)(VkDevice, VkPipelineCache, uint32_t, const VkGraphicsPipelineCreateInfo*, const void*, VkPipeline*) = dlsym(lib, "vkCreateGraphicsPipelines");
    VkResult (*vkBeginCommandBuffer)(VkCommandBuffer, const VkCommandBufferBeginInfo*) = dlsym(lib, "vkBeginCommandBuffer");
    void (*vkCmdBeginRenderPass)(VkCommandBuffer, const VkRenderPassBeginInfo*, int) = dlsym(lib, "vkCmdBeginRenderPass");
    void (*vkCmdBindPipeline)(VkCommandBuffer, int, VkPipeline) = dlsym(lib, "vkCmdBindPipeline");
    void (*vkCmdBindVertexBuffers)(VkCommandBuffer, uint32_t, uint32_t, const VkBuffer*, const VkDeviceSize*) = dlsym(lib, "vkCmdBindVertexBuffers");
    void (*vkCmdBindIndexBuffer)(VkCommandBuffer, VkBuffer, VkDeviceSize, int) = dlsym(lib, "vkCmdBindIndexBuffer");
    void (*vkCmdDrawIndexed)(VkCommandBuffer, uint32_t, uint32_t, uint32_t, int32_t, uint32_t) = dlsym(lib, "vkCmdDrawIndexed");
    void (*vkCmdEndRenderPass)(VkCommandBuffer) = dlsym(lib, "vkCmdEndRenderPass");
    void (*vkCmdCopyImageToBuffer)(VkCommandBuffer, VkImage, int, VkBuffer, uint32_t, const VkBufferImageCopy*) = dlsym(lib, "vkCmdCopyImageToBuffer");
    VkResult (*vkEndCommandBuffer)(VkCommandBuffer) = dlsym(lib, "vkEndCommandBuffer");
    VkResult (*vkQueueSubmit)(VkQueue, uint32_t, const VkSubmitInfo*, VkFence) = dlsym(lib, "vkQueueSubmit");
    VkResult (*vkQueueWaitIdle)(VkQueue) = dlsym(lib, "vkQueueWaitIdle");

    VkApplicationInfo app = {0, NULL, "vk_draw_test", 1, "test", 1, (1u<<22)|(2u<<12)};
    VkInstanceCreateInfo ici = {1, NULL, 0, &app, 0, NULL, 0, NULL};
    VkInstance inst = NULL;
    CHECK(vkCreateInstance(&ici, NULL, &inst));
    uint32_t cnt = 1; VkPhysicalDevice pd = NULL;
    CHECK(vkEnumeratePhysicalDevices(inst, &cnt, &pd));
    VkPhysicalDeviceProperties props; memset(&props, 0, sizeof(props));
    vkGetPhysicalDeviceProperties(pd, &props);
    printf("Vulkan GPU: %s (vendor=0x%x dev=0x%x api=%u.%u.%u)\n",
           props.deviceName, props.vendorID, props.deviceID,
           props.apiVersion>>22, (props.apiVersion>>12)&0x3ff, props.apiVersion&0xfff);
    VkPhysicalDeviceMemoryProperties mp; vkGetPhysicalDeviceMemoryProperties(pd, &mp);

    float prio = 1.0f;
    VkDeviceQueueCreateInfo qci = {2, NULL, 0, 0, 1, &prio};
    VkDeviceCreateInfo dci = {3, NULL, 0, 1, &qci, 0, NULL, 0, NULL, NULL};
    VkDevice dev = NULL;
    CHECK(vkCreateDevice(pd, &dci, NULL, &dev));
    VkQueue q = NULL; vkGetDeviceQueue(dev, 0, 0, &q);

    VkCommandPoolCreateInfo cpci = {39, NULL, 0, 0};
    VkCommandPool cp = NULL; CHECK(vkCreateCommandPool(dev, &cpci, NULL, &cp));
    VkCommandBufferAllocateInfo cbai = {40, NULL, cp, 0, 1};
    VkCommandBuffer cb = NULL; CHECK(vkAllocateCommandBuffers(dev, &cbai, &cb));

    // Vertex + Index + Readback buffer (shared host-visible)
    VkBufferCreateInfo bci = {12, NULL, 0, 4096, 0x80|0x40|0x2, 0, 0, NULL}; // VERTEX | INDEX | TRANSFER_DST
    VkBuffer buf = NULL; CHECK(vkCreateBuffer(dev, &bci, NULL, &buf));
    VkMemoryRequirements mr; vkGetBufferMemoryRequirements(dev, buf, &mr);
    VkMemoryAllocateInfo mai = {5, NULL, mr.size, findMem(&mp, mr.memoryTypeBits, 6)}; // HOST_VISIBLE|COHERENT
    VkDeviceMemory bmem = NULL; CHECK(vkAllocateMemory(dev, &mai, NULL, &bmem));
    CHECK(vkBindBufferMemory(dev, buf, bmem, 0));
    void *ptr = NULL; CHECK(vkMapMemory(dev, bmem, 0, 4096, 0, &ptr));
    float verts[6] = {-1.0f, -1.0f, 3.0f, -1.0f, -1.0f, 3.0f};
    uint16_t idxs[3] = {0, 1, 2};
    memcpy(ptr, verts, sizeof(verts));
    memcpy((uint8_t*)ptr + 256, idxs, sizeof(idxs));
    memset((uint8_t*)ptr + 1024, 0, 1024);

    // 16x16 RGBA8 render target image
    VkImageCreateInfo imgci = {14, NULL, 0, 1, 37, {16, 16, 1}, 1, 1, 1, 0, 0x10|0x1, 0, 0, NULL, 0}; // R8G8B8A8_UNORM, COLOR_ATT|TRANSFER_SRC
    VkImage img = NULL; CHECK(vkCreateImage(dev, &imgci, NULL, &img));
    vkGetImageMemoryRequirements(dev, img, &mr);
    VkMemoryAllocateInfo imai = {5, NULL, mr.size, findMem(&mp, mr.memoryTypeBits, 1)}; // DEVICE_LOCAL
    VkDeviceMemory imem = NULL; CHECK(vkAllocateMemory(dev, &imai, NULL, &imem));
    CHECK(vkBindImageMemory(dev, img, imem, 0));

    VkImageViewCreateInfo ivci = {15, NULL, 0, img, 1, 37, {0,0,0,0}, {1, 0, 1, 0, 1}};
    VkImageView iv = NULL; CHECK(vkCreateImageView(dev, &ivci, NULL, &iv));

    VkAttachmentDescription att = {0, 37, 1, 1, 0, 2, 1, 0, 6}; // CLEAR -> STORE, UNDEFINED -> TRANSFER_SRC_OPTIMAL
    VkAttachmentReference cref = {0, 2}; // COLOR_ATTACHMENT_OPTIMAL
    VkSubpassDescription sub = {0, 0, 0, NULL, 1, &cref, NULL, NULL, 0, NULL};
    VkRenderPassCreateInfo rpci = {38, NULL, 0, 1, &att, 1, &sub, 0, NULL};
    VkRenderPass rp = NULL; CHECK(vkCreateRenderPass(dev, &rpci, NULL, &rp));

    VkFramebufferCreateInfo fbci = {37, NULL, 0, rp, 1, &iv, 16, 16, 1};
    VkFramebuffer fb = NULL; CHECK(vkCreateFramebuffer(dev, &fbci, NULL, &fb));

    VkShaderModuleCreateInfo vsi = {16, NULL, 0, sizeof(vert_spv), vert_spv};
    VkShaderModuleCreateInfo fsi = {16, NULL, 0, sizeof(frag_spv), frag_spv};
    VkShaderModule vsm = NULL, fsm = NULL;
    CHECK(vkCreateShaderModule(dev, &vsi, NULL, &vsm));
    CHECK(vkCreateShaderModule(dev, &fsi, NULL, &fsm));

    VkPipelineLayoutCreateInfo plci = {30, NULL, 0, 0, NULL, 0, NULL};
    VkPipelineLayout pl = NULL; CHECK(vkCreatePipelineLayout(dev, &plci, NULL, &pl));

    VkPipelineShaderStageCreateInfo stages[2] = {
        {18, NULL, 0, 1, vsm, "main", NULL},
        {18, NULL, 0, 16, fsm, "main", NULL}
    };
    VkVertexInputBindingDescription vbd = {0, 8, 0};
    VkVertexInputAttributeDescription vad = {0, 0, 103, 0}; // R32G32_SFLOAT
    VkPipelineVertexInputStateCreateInfo vis = {19, NULL, 0, 1, &vbd, 1, &vad};
    VkPipelineInputAssemblyStateCreateInfo ias = {20, NULL, 0, 3, 0}; // TRIANGLE_LIST
    VkViewport vp = {0, 0, 16, 16, 0, 1};
    VkRect2D sc = {{0, 0}, {16, 16}};
    VkPipelineViewportStateCreateInfo vps = {22, NULL, 0, 1, &vp, 1, &sc};
    VkPipelineRasterizationStateCreateInfo rs = {23, NULL, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1.0f};
    VkPipelineMultisampleStateCreateInfo ms = {24, NULL, 0, 1, 0, 0, NULL, 0, 0};
    VkPipelineColorBlendAttachmentState cba = {0, 0, 0, 0, 0, 0, 0, 0xf};
    VkPipelineColorBlendStateCreateInfo cbs = {26, NULL, 0, 0, 0, 1, &cba, {0,0,0,0}};
    VkGraphicsPipelineCreateInfo gpci = {28, NULL, 0, 2, stages, &vis, &ias, NULL, &vps, &rs, &ms, NULL, &cbs, NULL, pl, rp, 0, NULL, -1};
    VkPipeline pipe = NULL; CHECK(vkCreateGraphicsPipelines(dev, NULL, 1, &gpci, NULL, &pipe));

    VkCommandBufferBeginInfo cbbi = {42, NULL, 1, NULL};
    CHECK(vkBeginCommandBuffer(cb, &cbbi));
    VkClearValue cv = {{1.0f, 0.0f, 0.0f, 1.0f}};
    VkRenderPassBeginInfo rpbi = {43, NULL, rp, fb, {{0,0},{16,16}}, 1, &cv};
    vkCmdBeginRenderPass(cb, &rpbi, 0);
    vkCmdBindPipeline(cb, 0, pipe);
    VkDeviceSize voff = 0;
    vkCmdBindVertexBuffers(cb, 0, 1, &buf, &voff);
    vkCmdBindIndexBuffer(cb, buf, 256, 0); // UINT16
    vkCmdDrawIndexed(cb, 3, 1, 0, 0, 0);
    vkCmdEndRenderPass(cb);
    VkBufferImageCopy bic = {1024, 0, 0, {1, 0, 0, 1}, 0, 0, 0, {16, 16, 1}};
    vkCmdCopyImageToBuffer(cb, img, 6, buf, 1, &bic);
    CHECK(vkEndCommandBuffer(cb));

    VkSubmitInfo si = {4, NULL, 0, NULL, NULL, 1, &cb, 0, NULL};
    CHECK(vkQueueSubmit(q, 1, &si, NULL));
    CHECK(vkQueueWaitIdle(q));

    uint8_t *px = (uint8_t*)ptr + 1024;
    printf("VULKAN DRAW PASS! pixel[0]=(%u,%u,%u,%u) pixel[center]=(%u,%u,%u,%u)\n",
           px[0], px[1], px[2], px[3], px[(8*16+8)*4], px[(8*16+8)*4+1], px[(8*16+8)*4+2], px[(8*16+8)*4+3]);
    vkUnmapMemory(dev, bmem);
    return 0;
}
