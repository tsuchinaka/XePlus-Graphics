#include "wxeg4_mtl3_model.hpp"
#include "wxeg4_compile_queue.h"
#include <cassert>
#include <cstdio>

int main() {
	using namespace WxeG4MTL3;

	// 1. Pipeline option sanitization
	assert(sanitizePipelineOptions(0x40003ULL, true) == 0x3ULL);
	assert(sanitizePipelineOptions(0x40003ULL, false) == 0x40003ULL);
	assert(sanitizePipelineOptions(0x3ULL, true) == 0x3ULL);

	// 2. Descriptor sanitization predicates
	RenderDescFlags rf {};
	assert(!needsRenderDescSanitize(rf));
	rf.shaderValidation = ShaderValidation::Enabled;
	assert(needsRenderDescSanitize(rf));
	rf = {};
	rf.supportAddingFragmentBinaryFunctions = true;
	assert(needsRenderDescSanitize(rf));

	ComputeDescFlags cf {};
	assert(!needsComputeDescSanitize(cf));
	cf.shaderValidation = ShaderValidation::Disabled;
	assert(needsComputeDescSanitize(cf));
	cf = {};
	cf.maxTotalThreadsPerThreadgroup = 256;
	assert(needsComputeDescSanitize(cf));

	// 3. Conservative TGL 16.0.32 GPU family policy
	assert(supportsFamilyForTGL16(kGPUFamilyCommon1));
	assert(supportsFamilyForTGL16(kGPUFamilyCommon2));
	assert(supportsFamilyForTGL16(kGPUFamilyCommon3));
	assert(supportsFamilyForTGL16(kGPUFamilyMac2));
	assert(!supportsFamilyForTGL16(kGPUFamilyMetal3));
	assert(!supportsFamilyForTGL16(kGPUFamilyMetal4));

	// 4. MTLResidencySet staged vs committed contract
	ResidencySet rs(4);
	assert(rs.allocationCount() == 0 && rs.allocatedSize() == 0 && !rs.isResident());

	rs.addAllocation(0, 1024); // null handle ignored
	rs.addAllocation(0x1000, 4096);
	rs.addAllocation(0x2000, 8192);
	rs.addAllocation(0x1000, 16384); // dedupe + update size
	// Not visible until commit()
	assert(rs.allocationCount() == 0 && !rs.containsAllocation(0x1000));

	rs.commit();
	assert(rs.commitCount() == 1);
	assert(rs.allocationCount() == 2);
	assert(rs.allocatedSize() == 16384 + 8192);
	assert(rs.containsAllocation(0x1000) && rs.containsAllocation(0x2000));

	rs.requestResidency();
	assert(rs.isResident());

	// Remove staged, still visible in committed until next commit()
	rs.removeAllocation(0x1000);
	assert(rs.containsAllocation(0x1000));
	rs.commit();
	assert(rs.allocationCount() == 1 && !rs.containsAllocation(0x1000) && rs.allocatedSize() == 8192);

	rs.removeAllAllocations();
	rs.commit();
	assert(rs.allocationCount() == 0 && rs.allocatedSize() == 0);
	rs.endResidency();
	assert(!rs.isResident());

	// 5. Sync compiles must not run on the serial compiler-connection queue.
	assert(!wxeg4_on_compiler_connection_queue(nullptr));
	assert(!wxeg4_on_compiler_connection_queue(""));
	assert(!wxeg4_on_compiler_connection_queue("com.apple.main-thread"));
	assert(wxeg4_on_compiler_connection_queue("com.apple.MTLCompilerConnectionQueue"));

	std::printf("PASS test_mtl3_model: ResidencySet, shaderValidation, GPU family policy, compile queue\n");
	return 0;
}
