// Standalone pure-C++17 model for Metal 3.x / 3.2 compatibility helpers in
// XePlus-Graphics/extras/mtl-compat/ (no Objective-C / Metal SDK headers so
// contract tests run on both Linux and macOS).
#ifndef WXEG4_MTL3_MODEL_HPP
#define WXEG4_MTL3_MODEL_HPP

#include <stddef.h>
#include <stdint.h>
#include <algorithm>
#include <vector>

namespace WxeG4MTL3 {

// Metal 3.2 MTLShaderValidation values (macOS 15+).
enum class ShaderValidation : uint32_t {
	Default  = 0,
	Enabled  = 1,
	Disabled = 2,
};

// Metal GPU family enum values (Metal/MTLDevice.h).
constexpr int64_t kGPUFamilyCommon1 = 3001;
constexpr int64_t kGPUFamilyCommon2 = 3002;
constexpr int64_t kGPUFamilyCommon3 = 3003;
constexpr int64_t kGPUFamilyMac2    = 2002;
constexpr int64_t kGPUFamilyMetal3  = 5001;
constexpr int64_t kGPUFamilyMetal4  = 5002;

// Known unsupported SPI/Metal 3 pipeline option bits rejected by Big Sur 16.0.32
// AppleIntelTGLGraphicsMTLDriver + XeCompilerAdapter:
//   bit 18 (0x40000): macOS 13-15 SPI option passed by AppleMetalOpenGLRenderer.
constexpr uint64_t kUnsupportedPipelineOptionBits = 0x40000ULL;

constexpr uint64_t sanitizePipelineOptions(uint64_t opts, bool isLegacyIntel) {
	return isLegacyIntel ? (opts & ~kUnsupportedPipelineOptionBits) : opts;
}

struct RenderDescFlags {
	bool supportIndirectCommandBuffers {false};
	bool supportAddingVertexBinaryFunctions {false};
	bool supportAddingFragmentBinaryFunctions {false};
	ShaderValidation shaderValidation {ShaderValidation::Default};
};

struct ComputeDescFlags {
	uint32_t maxTotalThreadsPerThreadgroup {0};
	bool supportIndirectCommandBuffers {false};
	bool supportAddingBinaryFunctions {false};
	ShaderValidation shaderValidation {ShaderValidation::Default};
};

constexpr bool needsRenderDescSanitize(const RenderDescFlags &f) {
	return f.supportIndirectCommandBuffers ||
	       f.supportAddingVertexBinaryFunctions ||
	       f.supportAddingFragmentBinaryFunctions ||
	       f.shaderValidation != ShaderValidation::Default;
}

constexpr bool needsComputeDescSanitize(const ComputeDescFlags &f) {
	return f.maxTotalThreadsPerThreadgroup != 0 ||
	       f.supportIndirectCommandBuffers ||
	       f.supportAddingBinaryFunctions ||
	       f.shaderValidation != ShaderValidation::Default;
}

// Conservative capability policy for Tiger Lake-U (8086:9A78) on 16.0.32:
// Never blindly advertise Metal3/Metal4 because 16.0.32 XeCompilerAdapter
// cannot compile Metal 3+ AIR bitcode or Mesh/RT shaders.
constexpr bool supportsFamilyForTGL16(int64_t family) {
	switch (family) {
		case kGPUFamilyCommon1:
		case kGPUFamilyCommon2:
		case kGPUFamilyCommon3:
		case kGPUFamilyMac2:
			return true;
		case kGPUFamilyMetal3:
		case kGPUFamilyMetal4:
		default:
			return false;
	}
}

struct Allocation {
	uintptr_t handle {};
	uint64_t sizeBytes {};
};

// Pure state model for macOS 15 Metal 3.2 MTLResidencySet:
// Mutations (add/remove/removeAll) stage pending state until commit(),
// matching Apple's MTLResidencySet contract. Committed allocations can then
// be passed directly to useResources:count:usage: on Metal 2.3 encoders.
class ResidencySet {
public:
	explicit ResidencySet(size_t initialCapacity = 0) {
		staged_.reserve(initialCapacity);
		committed_.reserve(initialCapacity);
	}

	void addAllocation(uintptr_t handle, uint64_t sizeBytes) {
		if (!handle) return;
		for (auto &a : staged_) {
			if (a.handle == handle) {
				a.sizeBytes = sizeBytes;
				return;
			}
		}
		staged_.push_back({handle, sizeBytes});
	}

	void removeAllocation(uintptr_t handle) {
		staged_.erase(
			std::remove_if(staged_.begin(), staged_.end(),
			               [handle](const Allocation &a) { return a.handle == handle; }),
			staged_.end());
	}

	void removeAllAllocations() {
		staged_.clear();
	}

	void commit() {
		committed_ = staged_;
		committedSize_ = 0;
		for (const auto &a : committed_) committedSize_ += a.sizeBytes;
		++commitCount_;
	}

	void requestResidency() { resident_ = true; }
	void endResidency() { resident_ = false; }

	bool isResident() const { return resident_; }
	uint64_t commitCount() const { return commitCount_; }
	size_t allocationCount() const { return committed_.size(); }
	uint64_t allocatedSize() const { return committedSize_; }

	bool containsAllocation(uintptr_t handle) const {
		for (const auto &a : committed_)
			if (a.handle == handle) return true;
		return false;
	}

	const std::vector<Allocation> &committedAllocations() const { return committed_; }

private:
	std::vector<Allocation> staged_;
	std::vector<Allocation> committed_;
	uint64_t committedSize_ {0};
	uint64_t commitCount_ {0};
	bool resident_ {false};
};

} // namespace WxeG4MTL3

#endif
