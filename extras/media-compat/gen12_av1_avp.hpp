// Clean-room Gen12 (Tiger Lake VCS0) AV1 Decode AVP command-buffer builder.
// Reference: Intel media-driver Gen12 AVP HW command definitions (MIT licensed).
// Standalone header (no macOS/IOKit dependencies) for host CPU verification and
// future macOS MediaExtension (MEVideoDecoder) / ffmpeg VCS0 backend on 8086:9A78.
#ifndef XEPLUS_GEN12_AV1_AVP_HPP
#define XEPLUS_GEN12_AV1_AVP_HPP

#include <stddef.h>
#include <stdint.h>

namespace Gen12AV1 {

constexpr uint32_t kMiNoop                 = 0x00000000U;
constexpr uint32_t kMiBatchBufferEnd       = 0x05000000U;

// Gen12 AVP (AV1 Video Processor) command headers (mhw_vdbox_avp_hwcmd_g12_X.h)
constexpr uint32_t kAvpPipeModeSelect      = 0x71800004U; // 6 dwords
constexpr uint32_t kAvpSurfaceState        = 0x71810003U; // 5 dwords
constexpr uint32_t kAvpPipeBufAddrState    = 0x71820082U; // 132 dwords
constexpr uint32_t kAvpIndObjBaseAddrState = 0x71830009U; // 11 dwords
constexpr uint32_t kAvpTileCoding          = 0x71950004U; // 6 dwords
constexpr uint32_t kAvpBsdObject           = 0x71A00001U; // 3 dwords
constexpr uint32_t kAvpPicState            = 0x71B00039U; // 59 dwords
constexpr uint32_t kAvpSegmentState        = 0x71B20002U; // 4 dwords
constexpr uint32_t kAvpInloopFilterState   = 0x71B3000DU; // 15 dwords

enum class FrameType : uint8_t {
	Key       = 0,
	Inter     = 1,
	IntraOnly = 2,
	Switch    = 3,
};

struct TileParams {
	uint16_t tileRow {};
	uint16_t tileCol {};
	uint16_t tileWidthInSb {};
	uint16_t tileHeightInSb {};
	uint32_t bitstreamOffset {};
	uint32_t bitstreamSize {};
};

struct FrameParams {
	uint16_t width {};
	uint16_t height {};
	uint8_t profile {};        // 0 = Main (8/10-bit 4:2:0)
	uint8_t bitDepth {8};      // 8 or 10
	FrameType frameType {FrameType::Key};
	bool use128x128Superblock {false};
	bool filmGrainPresent {false}; // Note: Gen12 film grain uses post-AVP EU/Metal pass
	uint8_t baseQIdx {};
	uint8_t loopFilterLevelY[2] {};
	uint32_t surfacePitch {};
	uint64_t reconSurfaceAddr {};
	uint64_t bitstreamBaseAddr {};
	uint32_t bitstreamTotalSize {};
	uint64_t bsdRowStoreAddr {};
	uint64_t dbfRowStoreAddr {};
	uint64_t ipdRowStoreAddr {};
	uint64_t cdfTableInitAddr {};
	uint64_t cdfTableBwdAddr {};
	TileParams tile {};
};

struct BatchWriter {
	uint32_t *buf {};
	size_t cap {};
	size_t len {};
	bool overflow {false};

	void push(uint32_t dw) {
		if (len < cap) buf[len++] = dw;
		else overflow = true;
	}
	void pushZeros(size_t n) {
		for (size_t i = 0; i < n; ++i) push(0);
	}
	void pushAddr(uint64_t addr) {
		push(static_cast<uint32_t>(addr & 0xFFFFFFFFULL));
		push(static_cast<uint32_t>(addr >> 32));
	}
};

inline bool validParams(const FrameParams &p) {
	if (p.width < 16 || p.width > 8192 || p.height < 16 || p.height > 8192) return false;
	if (p.profile != 0) return false;
	if (p.bitDepth != 8 && p.bitDepth != 10) return false;
	if (!p.surfacePitch || !p.reconSurfaceAddr || !p.bitstreamBaseAddr || !p.bitstreamTotalSize) return false;
	if (!p.tile.bitstreamSize || p.tile.bitstreamOffset + p.tile.bitstreamSize > p.bitstreamTotalSize) return false;
	return true;
}

inline bool buildDecodeBatch(const FrameParams &p, uint32_t *out, size_t capWords, size_t &outWords) {
	outWords = 0;
	if (!out || !validParams(p)) return false;
	BatchWriter w {out, capWords, 0, false};

	// 1. AVP_PIPE_MODE_SELECT (Decode=0, Standard=AV1)
	w.push(kAvpPipeModeSelect);
	w.push((2U << 5) | 0U); // CodecStandardSelect=AV1, CodecSelect=Decode
	w.pushZeros(4);

	// 2. AVP_SURFACE_STATE (5 dwords: SurfaceId=0 current decoded picture)
	const uint32_t fmt = (p.bitDepth == 10) ? 13U : 4U; // P010 vs NV12
	w.push(kAvpSurfaceState);
	w.push((0U << 28) | ((p.surfacePitch - 1U) & 0x1FFFFU));
	w.push((fmt << 27) | (p.height & 0xFFFFU));
	w.pushZeros(2);

	// 3. AVP_PIPE_BUF_ADDR_STATE (132 dwords)
	w.push(kAvpPipeBufAddrState);
	w.pushAddr(p.reconSurfaceAddr); // DW1..2: Reconstructed output picture
	w.push(0);                      // DW3: MOCS
	w.pushAddr(p.bsdRowStoreAddr);  // DW4..5: Bitstream decode line buffer
	w.push(0);                      // DW6
	w.pushAddr(p.dbfRowStoreAddr);  // DW7..8: Deblocking filter line buffer
	w.push(0);                      // DW9
	w.pushAddr(p.ipdRowStoreAddr);  // DW10..11: Intra-prediction line buffer
	w.push(0);                      // DW12
	w.pushAddr(p.cdfTableInitAddr); // DW13..14: CDF init buffer
	w.push(0);                      // DW15
	w.pushAddr(p.cdfTableBwdAddr);  // DW16..17: CDF backward adaptation buffer
	w.push(0);                      // DW18
	w.pushZeros(132 - 19);

	// 4. AVP_IND_OBJ_BASE_ADDR_STATE (11 dwords)
	w.push(kAvpIndObjBaseAddrState);
	w.pushAddr(p.bitstreamBaseAddr);
	w.push(0);
	w.pushAddr(p.bitstreamBaseAddr + p.bitstreamTotalSize);
	w.pushZeros(11 - 6);

	// 5. AVP_PIC_STATE (59 dwords)
	w.push(kAvpPicState);
	w.push(((uint32_t(p.height - 1U) & 0xFFFFU) << 16) | (uint32_t(p.width - 1U) & 0xFFFFU));
	const uint32_t dw2 = (static_cast<uint32_t>(p.frameType) & 3U)
		| (p.use128x128Superblock ? (1U << 4) : 0U)
		| ((p.bitDepth == 10 ? 1U : 0U) << 8)
		| (p.filmGrainPresent ? (1U << 12) : 0U);
	w.push(dw2);
	w.push(p.baseQIdx);
	w.pushZeros(59 - 4);

	// 6. AVP_INLOOP_FILTER_STATE (15 dwords)
	w.push(kAvpInloopFilterState);
	w.push((uint32_t(p.loopFilterLevelY[1] & 0x3FU) << 8) | (p.loopFilterLevelY[0] & 0x3FU));
	w.pushZeros(15 - 2);

	// 7. AVP_TILE_CODING (6 dwords)
	w.push(kAvpTileCoding);
	w.push((uint32_t(p.tile.tileRow) << 16) | p.tile.tileCol);
	w.push((uint32_t(p.tile.tileHeightInSb) << 16) | p.tile.tileWidthInSb);
	w.pushZeros(6 - 3);

	// 8. AVP_BSD_OBJECT (3 dwords)
	w.push(kAvpBsdObject);
	w.push(p.tile.bitstreamSize);
	w.push(p.tile.bitstreamOffset);

	// 9. MI_BATCH_BUFFER_END (+ alignment NOOP)
	w.push(kMiBatchBufferEnd);
	if (w.len & 1U) w.push(kMiNoop);

	if (w.overflow) return false;
	outWords = w.len;
	return true;
}

} // namespace Gen12AV1

#endif
