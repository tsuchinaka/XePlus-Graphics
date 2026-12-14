// Standalone CPU contract tests for Gen12 VP9 (HCP), HEVC (VDEnc+HCP), and AV1 (AVP) builders.
#include "gen12_vp9_hcp.hpp"
#include "gen12_hevc_vdenc.hpp"
#include "gen12_av1_avp.hpp"

#include <cassert>
#include <cstdio>
#include <vector>

static unsigned walkBatch(const uint32_t *words, size_t count, std::vector<uint32_t> &opcodes) {
	opcodes.clear();
	size_t at = 0;
	bool sawEnd = false;
	while (at < count) {
		const uint32_t h = words[at];
		if (h == 0x05000000U) {
			opcodes.push_back(h);
			sawEnd = true;
			++at;
			break;
		}
		if (h == 0x00000000U) {
			++at;
			continue;
		}
		assert((h >> 29) == 3U); // Media/3D pipeline command
		const size_t n = (h & 0xFFFU) + 2U;
		assert(n <= count - at);
		opcodes.push_back(h);
		at += n;
	}
	assert(sawEnd);
	assert((count & 1U) == 0U); // 8-byte aligned batch buffer
	for (; at < count; ++at) assert(words[at] == 0x00000000U);
	return static_cast<unsigned>(opcodes.size());
}

static void testVP9() {
	using namespace Gen12VP9;
	uint32_t buf[256] {};
	size_t n = 0;

	FrameParams p {};
	assert(!buildDecodeBatch(p, buf, 256, n));

	p.width = 3840;
	p.height = 2160;
	p.profile = 2;
	p.bitDepth = 10;
	p.keyFrame = true;
	p.surfacePitch = 7680;
	p.reconSurfaceAddr = 0x10000000ULL;
	p.bitstreamBaseAddr = 0x20000000ULL;
	p.bitstreamOffset = 64;
	p.bitstreamSize = 131072;
	p.dblkRowStoreAddr = 0x30000000ULL;
	p.hvdLineRowStoreAddr = 0x30010000ULL;
	p.hvdTileRowStoreAddr = 0x30020000ULL;
	p.probBufferAddr = 0x30030000ULL;
	p.segmentIdAddr = 0x30040000ULL;
	p.metadataLineRowStoreAddr = 0x30050000ULL;
	p.deblockTileLineAddr = 0x30060000ULL;
	p.filterLevel = 0x15;
	p.sharpnessLevel = 5;
	p.segmentationEnabled = true;
	p.segmentationUpdateMap = true;
	p.segmentationTemporalUpdate = true;
	p.lossless = true;
	p.log2TileColumns = 1;
	p.log2TileRows = 1;
	p.headerLengthBytes = 17;
	p.firstPartitionSize = 0x12345;

	assert(buildDecodeBatch(p, buf, 256, n));
	std::vector<uint32_t> ops;
	walkBatch(buf, n, ops);
	assert(ops.size() == 7);
	assert(ops[0] == kHcpPipeModeSelect);
	assert(ops[1] == kHcpSurfaceState);
	assert(ops[2] == kHcpPipeBufAddrState);
	assert(ops[3] == kHcpIndObjBaseAddrState);
	assert(ops[4] == kHcpVp9PicState);
	assert(ops[5] == kHcpBsdObject);
	assert(ops[6] == kMiBatchBufferEnd);

	// 10-bit P010 format (13 << 27) in HCP_SURFACE_STATE DW2 (offset 7 + 2 = 9)
	assert(((buf[9] >> 27) & 0x1FU) == 13U);
	assert(buf[7] == 0x73810003U); // SURFACE_STATE is 5 DWs (DwordLength=3)

	// iHD-audited layouts (2026-12-14): PIPE_BUF_ADDR_STATE slots and
	// VP9_PIC_STATE packing. Locate command bases by opcode scan.
	auto findOp = [&](uint32_t op) {
		for (size_t i = 0; i < n; ++i) if (buf[i] == op) return i;
		return n;
	};
	const size_t pb = findOp(kHcpPipeBufAddrState);
	assert(pb != n);
	assert(buf[pb + 1] == 0x10000000U);              // DecodedPicture DW1
	assert(buf[pb + 4] == 0x30000000U);              // DeblockingFilterLineBuffer DW4
	assert(buf[pb + 7] == 0x30060000U);              // DeblockingFilterTileLineBuffer DW7
	assert(buf[pb + 13] == 0x30050000U);             // MetadataLineBuffer DW13
	assert(buf[pb + 83] == 0x30030000U);             // Vp9ProbabilityBuffer DW83
	assert(buf[pb + 86] == 0x30040000U);             // Vp9SegmentIdBuffer DW86
	assert(buf[pb + 89] == 0x30010000U);             // Vp9HvdLineRowstore DW89
	assert(buf[pb + 92] == 0x30020000U);             // Vp9HvdTileRowstore DW92

	const size_t pic = findOp(kHcpVp9PicState);
	assert(pic != n);
	assert(buf[pic + 1] == 0x086F0EFFU);             // (2160-1)<<16 | (3840-1), 14-bit fields
	// DW2: AdaptProb(1) | FilterLevel 0x15<<17 | Sharpness 5<<23 |
	// SegEnabled/UpdateMap/Temporal/Lossless/Streamout bits 26-30.
	assert(buf[pic + 2] == 0x7EAA0002U);
	// DW3: ProfileLevel 2<<28 | BitdepthMinus8 2<<24 | Log2TileRow 1<<8 | Log2TileCol 1
	assert(buf[pic + 3] == 0x22000101U);
	assert(buf[pic + 4] == 0x40004000U);             // unscaled last-ref factors (1.0)
	assert(buf[pic + 10] == 0x23450011U);            // FirstPartitionSize lo16 | HeaderLength

	// Mismatched profile/bitDepth rejected
	p.bitDepth = 8;
	assert(!buildDecodeBatch(p, buf, 256, n));
	// Overflow rejected
	p.bitDepth = 10;
	assert(!buildDecodeBatch(p, buf, 16, n));
}

static void testHEVCVDEnc() {
	using namespace Gen12HEVCVDEnc;
	uint32_t buf[300] {};
	size_t n = 0;

	EncodeParams p {};
	assert(!buildEncodeBatch(p, buf, 300, n));

	p.width = 1920;
	p.height = 1080;
	p.bitDepth = 8;
	p.qp = 24;
	p.sliceType = SliceType::I;
	p.srcPitch = 1920;
	p.srcSurfaceAddr = 0x40000000ULL;
	p.reconSurfaceAddr = 0x41000000ULL;
	p.bitstreamOutAddr = 0x42000000ULL;
	p.bitstreamMaxBytes = 2U * 1024U * 1024U;

	assert(buildEncodeBatch(p, buf, 300, n));
	std::vector<uint32_t> ops;
	walkBatch(buf, n, ops);
	assert(ops.size() == 11);
	assert(ops[0] == kHcpPipeModeSelect);
	assert(ops[1] == kVdencControlState);
	assert(ops[2] == kVdencPipeModeSelect);
	assert(ops[5] == kVdencPipeBufAddrState);
	assert(ops[6] == kHcpPicState);
	assert(ops[7] == kHcpSliceState);
	assert(ops[8] == kVdencHevcTileSliceState);
	assert(ops[9] == kVdencWalkerState);
	assert(ops[10] == kMiBatchBufferEnd);

	// P-frame without ref surface must fail; with ref surface must pass
	p.sliceType = SliceType::P;
	assert(!buildEncodeBatch(p, buf, 300, n));
	p.refSurfaceAddr = 0x43000000ULL;
	p.bitDepth = 10;
	assert(buildEncodeBatch(p, buf, 300, n));

	// Overflow rejected
	assert(!buildEncodeBatch(p, buf, 32, n));
}

static void testAV1() {
	using namespace Gen12AV1;
	uint32_t buf[320] {};
	size_t n = 0;

	FrameParams p {};
	assert(!buildDecodeBatch(p, buf, 320, n));

	p.width = 3840;
	p.height = 2160;
	p.profile = 0;
	p.bitDepth = 10;
	p.frameType = FrameType::Key;
	p.use128x128Superblock = true;
	p.filmGrainPresent = true;
	p.baseQIdx = 96;
	p.loopFilterLevelY[0] = 12;
	p.loopFilterLevelY[1] = 10;
	p.surfacePitch = 7680;
	p.reconSurfaceAddr = 0x50000000ULL;
	p.bitstreamBaseAddr = 0x60000000ULL;
	p.bitstreamTotalSize = 262144;
	p.bsdRowStoreAddr = 0x70000000ULL;
	p.dbfRowStoreAddr = 0x70010000ULL;
	p.ipdRowStoreAddr = 0x70020000ULL;
	p.cdfTableInitAddr = 0x70030000ULL;
	p.cdfTableBwdAddr = 0x70040000ULL;
	p.tile = {0, 0, 30, 17, 128, 100000};

	assert(buildDecodeBatch(p, buf, 320, n));
	std::vector<uint32_t> ops;
	walkBatch(buf, n, ops);
	assert(ops.size() == 9);
	assert(ops[0] == kAvpPipeModeSelect);
	assert(ops[1] == kAvpSurfaceState);
	assert(ops[2] == kAvpPipeBufAddrState);
	assert(ops[3] == kAvpIndObjBaseAddrState);
	assert(ops[4] == kAvpPicState);
	assert(ops[5] == kAvpInloopFilterState);
	assert(ops[6] == kAvpTileCoding);
	assert(ops[7] == kAvpBsdObject);
	assert(ops[8] == kMiBatchBufferEnd);

	// Out-of-bounds tile rejected
	p.tile.bitstreamOffset = 200000;
	assert(!buildDecodeBatch(p, buf, 320, n));
	// Overflow rejected
	p.tile.bitstreamOffset = 128;
	assert(!buildDecodeBatch(p, buf, 64, n));
}

int main() {
	testVP9();
	testHEVCVDEnc();
	testAV1();
	std::printf("PASS test_gen12_media: VP9 HCP, HEVC VDEnc, AV1 AVP batch builders\n");
	return 0;
}
