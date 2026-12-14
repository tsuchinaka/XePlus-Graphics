// Clean-room Gen12 (Tiger Lake VCS0) HEVC Main / Main10 VDEnc + HCP command builder.
// Reference: Intel media-driver Gen12 VDEnc & HCP HW command definitions (MIT licensed).
// Standalone header (no macOS/IOKit dependencies) for host CPU verification on 8086:9A78.
#ifndef XEPLUS_GEN12_HEVC_VDENC_HPP
#define XEPLUS_GEN12_HEVC_VDENC_HPP

#include <stddef.h>
#include <stdint.h>

namespace Gen12HEVCVDEnc {

constexpr uint32_t kMiNoop                   = 0x00000000U;
constexpr uint32_t kMiBatchBufferEnd         = 0x05000000U;

// Gen12 HCP encode commands
constexpr uint32_t kHcpPipeModeSelect        = 0x73800005U; // 7 dwords
constexpr uint32_t kHcpSurfaceState          = 0x73810001U; // 3 dwords
constexpr uint32_t kHcpPicState              = 0x73900024U; // 38 dwords
constexpr uint32_t kHcpSliceState            = 0x73920009U; // 11 dwords

// Gen12 VDEnc commands (matching kern_tgl_vdenc.hpp opcode family 0x708x)
constexpr uint32_t kVdencControlState        = 0x708B0000U; // 2 dwords
constexpr uint32_t kVdencPipeModeSelect      = 0x70800004U; // 6 dwords
constexpr uint32_t kVdencSrcSurfaceState     = 0x70810004U; // 6 dwords
constexpr uint32_t kVdencRefSurfaceState     = 0x70820004U; // 6 dwords
constexpr uint32_t kVdencDsRefSurfaceState   = 0x70830008U; // 10 dwords
constexpr uint32_t kVdencPipeBufAddrState    = 0x70840045U; // 71 dwords
constexpr uint32_t kVdencHevcTileSliceState  = 0x70890016U; // 24 dwords
constexpr uint32_t kVdencWalkerState         = 0x70870019U; // 27 dwords

enum class SliceType : uint8_t {
	B = 0,
	P = 1,
	I = 2,
};

struct EncodeParams {
	uint16_t width {};
	uint16_t height {};
	uint8_t bitDepth {8};      // 8 (Main) or 10 (Main10)
	uint8_t qp {26};           // 1..51
	SliceType sliceType {SliceType::I};
	uint8_t log2MinLumaCb {3}; // 8x8
	uint8_t log2MaxLumaCb {6}; // 64x64 LCU
	uint32_t srcPitch {};
	uint64_t srcSurfaceAddr {};
	uint64_t reconSurfaceAddr {};
	uint64_t bitstreamOutAddr {};
	uint32_t bitstreamMaxBytes {};
	uint64_t refSurfaceAddr {}; // required for P/B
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

inline bool validParams(const EncodeParams &p) {
	if (p.width < 64 || p.width > 8192 || p.height < 64 || p.height > 8192) return false;
	if ((p.width & 7U) || (p.height & 7U)) return false;
	if (p.bitDepth != 8 && p.bitDepth != 10) return false;
	if (p.qp < 1 || p.qp > 51) return false;
	if (!p.srcPitch || !p.srcSurfaceAddr || !p.reconSurfaceAddr || !p.bitstreamOutAddr || !p.bitstreamMaxBytes)
		return false;
	if (p.sliceType != SliceType::I && !p.refSurfaceAddr) return false;
	return true;
}

inline bool buildEncodeBatch(const EncodeParams &p, uint32_t *out, size_t capWords, size_t &outWords) {
	outWords = 0;
	if (!out || !validParams(p)) return false;
	BatchWriter w {out, capWords, 0, false};

	// 1. HCP_PIPE_MODE_SELECT (CodecSelect=1 Encode, CodecStandard=0 HEVC, VDEnc=1)
	w.push(kHcpPipeModeSelect);
	w.push((0U << 5) | (1U << 1) | 1U); // CodecSelect=Encode, VDEncMode=1, Standard=HEVC
	w.pushZeros(5);

	// 2. VDENC_CONTROL_STATE (VdencInitialization=1)
	w.push(kVdencControlState);
	w.push(1U << 1);

	// 3. VDENC_PIPE_MODE_SELECT (StandardSelect=0 HEVC, BitDepth)
	w.push(kVdencPipeModeSelect);
	w.push((0U) | ((p.bitDepth == 10 ? 1U : 0U) << 9)); // Standard=HEVC (bits 3:0), BitDepth
	w.push(0x002B030AU); // Gen12 TGL VDEnc default tuning DW2
	w.push(0x07000303U); // Gen12 TGL VDEnc default tuning DW3
	w.pushZeros(2);

	// 4. VDENC_SRC_SURFACE_STATE (6 dwords)
	const uint32_t fmt = (p.bitDepth == 10) ? 13U : 4U; // P010 vs NV12
	w.push(kVdencSrcSurfaceState);
	w.push(0);
	w.push(((uint32_t(p.height - 1U) & 0x3FFFU) << 18) | ((uint32_t(p.width - 1U) & 0x3FFFU) << 4));
	w.push((fmt << 27) | ((p.srcPitch - 1U) & 0x1FFFFU));
	w.pushZeros(2);

	// 5. VDENC_REF_SURFACE_STATE (6 dwords)
	w.push(kVdencRefSurfaceState);
	w.push(0);
	w.push(((uint32_t(p.height - 1U) & 0x3FFFU) << 18) | ((uint32_t(p.width - 1U) & 0x3FFFU) << 4));
	w.push((fmt << 27) | ((p.srcPitch - 1U) & 0x1FFFFU));
	w.pushZeros(2);

	// 6. VDENC_PIPE_BUF_ADDR_STATE (71 dwords)
	w.push(kVdencPipeBufAddrState);
	w.pushZeros(6);                 // DW1..6: DS forward/backward unused for single-pass CQP
	w.pushZeros(3);                 // DW7..9: Gen12 reserved
	w.pushAddr(p.srcSurfaceAddr);   // DW10..11: Original uncompressed picture
	w.push(0);                      // DW12: MOCS
	w.pushZeros(9);                 // DW13..21
	w.pushAddr(p.refSurfaceAddr);   // DW22..23: L0 ref0 (0 for I-frame)
	w.pushZeros(71 - 24);

	// 7. HCP_PIC_STATE (38 dwords: frame dims in 8x8 min CUs, bit depth, QP)
	const uint32_t cuW = p.width / 8U;
	const uint32_t cuH = p.height / 8U;
	w.push(kHcpPicState);
	w.push(((cuH - 1U) << 16) | (cuW - 1U));
	w.push(((uint32_t(p.log2MaxLumaCb - 3U) & 3U) << 2) | (uint32_t(p.log2MinLumaCb - 3U) & 3U));
	w.push((p.bitDepth == 10 ? 2U : 0U) << 24);
	w.pushZeros(38 - 4);

	// 8. HCP_SLICE_STATE (11 dwords)
	w.push(kHcpSliceState);
	w.push(0); // Slice start CTU (0,0)
	w.push((static_cast<uint32_t>(p.sliceType) & 3U) | (1U << 3)); // LastSliceInTile
	w.push(uint32_t(p.qp) & 0x3FU);
	w.pushZeros(11 - 4);

	// 9. VDENC_HEVC_VP9_TILE_SLICE_STATE (24 dwords)
	w.push(kVdencHevcTileSliceState);
	w.push(((uint32_t(p.height - 1U) & 0xFFFFU) << 16) | (uint32_t(p.width - 1U) & 0xFFFFU));
	w.push(uint32_t(p.qp) & 0x3FU);
	w.pushZeros(24 - 3);

	// 10. VDENC_WALKER_STATE (27 dwords)
	w.push(kVdencWalkerState);
	w.pushZeros(4);
	w.push(uint32_t(p.width - 1U));
	w.pushZeros(27 - 6);

	// 11. MI_BATCH_BUFFER_END (+ alignment NOOP)
	w.push(kMiBatchBufferEnd);
	if (w.len & 1U) w.push(kMiNoop);

	if (w.overflow) return false;
	outWords = w.len;
	return true;
}

} // namespace Gen12HEVCVDEnc

#endif
