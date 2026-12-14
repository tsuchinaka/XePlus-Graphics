// Clean-room Gen12 (Tiger Lake VCS0) VP9 Decode HCP command-buffer builder.
// Reference: Intel media-driver Gen12 HCP HW command definitions (MIT licensed).
// Standalone header (no macOS/IOKit dependencies) for host CPU verification and
// future AppleGVAVPXDecoder / VA companion integration on 8086:9A78 (UHD G4).
#ifndef XEPLUS_GEN12_VP9_HCP_HPP
#define XEPLUS_GEN12_VP9_HCP_HPP

#include <stddef.h>
#include <stdint.h>
#include <string.h>

namespace Gen12VP9 {

constexpr uint32_t kMiNoop                 = 0x00000000U;
constexpr uint32_t kMiBatchBufferEnd       = 0x05000000U;

constexpr uint32_t kHcpPipeModeSelect      = 0x73800005U; // 7 dwords
constexpr uint32_t kHcpSurfaceState        = 0x73810001U; // 3 dwords
constexpr uint32_t kHcpPipeBufAddrState    = 0x73820066U; // 104 dwords
constexpr uint32_t kHcpIndObjBaseAddrState = 0x7383001BU; // 29 dwords
constexpr uint32_t kHcpBsdObject           = 0x73A00001U; // 3 dwords
constexpr uint32_t kHcpVp9PicState         = 0x73B0000AU; // 12 dwords
constexpr uint32_t kHcpVp9SegmentState     = 0x73B20005U; // 7 dwords

enum class PixelFormat : uint8_t {
	NV12_8Bit  = 4,  // PLANAR_420_8
	P010_10Bit = 13, // P010
};

struct FrameParams {
	uint16_t width {};
	uint16_t height {};
	uint8_t profile {};        // 0 = 8-bit 4:2:0, 2 = 10-bit 4:2:0
	uint8_t bitDepth {8};      // 8 or 10
	bool keyFrame {true};
	bool intraOnly {false};
	bool errorResilient {false};
	bool segmentationEnabled {false};
	bool lossless {false};
	uint8_t baseQIndex {};
	uint8_t filterLevel {};
	uint8_t sharpnessLevel {};
	uint32_t surfacePitch {};
	uint64_t reconSurfaceAddr {};
	uint64_t bitstreamBaseAddr {};
	uint32_t bitstreamOffset {};
	uint32_t bitstreamSize {};
	uint64_t probBufferAddr {};
	uint64_t segmentIdAddr {};
	uint64_t dblkRowStoreAddr {};
	uint64_t hvdLineRowStoreAddr {};
	uint64_t hvdTileRowStoreAddr {};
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
	if (p.profile != 0 && p.profile != 2) return false;
	if ((p.profile == 0 && p.bitDepth != 8) || (p.profile == 2 && p.bitDepth != 10)) return false;
	if (!p.surfacePitch || !p.reconSurfaceAddr || !p.bitstreamBaseAddr || !p.bitstreamSize) return false;
	return true;
}

inline bool buildDecodeBatch(const FrameParams &p, uint32_t *out, size_t capWords, size_t &outWords) {
	outWords = 0;
	if (!out || !validParams(p)) return false;
	BatchWriter w {out, capWords, 0, false};

	// 1. HCP_PIPE_MODE_SELECT (Decode=0, CodecStandard=1 VP9)
	w.push(kHcpPipeModeSelect);
	w.push((1U << 5) | 0U); // CodecStandardSelect=VP9 (bits 7:5), CodecSelect=Decode (bit 0)
	w.pushZeros(5);

	// 2. HCP_SURFACE_STATE (SurfaceId=0 decoded picture)
	const uint32_t fmt = static_cast<uint32_t>(p.bitDepth == 10 ? PixelFormat::P010_10Bit : PixelFormat::NV12_8Bit);
	w.push(kHcpSurfaceState);
	w.push((0U << 28) | ((p.surfacePitch - 1U) & 0x1FFFFU));
	w.push((fmt << 27) | ((p.height & 0xFFFFU)));

	// 3. HCP_PIPE_BUF_ADDR_STATE (104 dwords: recon + rowstore/prob/seg buffers)
	w.push(kHcpPipeBufAddrState);
	w.pushAddr(p.reconSurfaceAddr);   // DW1-2: Decoded picture
	w.push(0);                        // DW3: MemObjCtrlState
	w.pushAddr(p.dblkRowStoreAddr);   // DW4-5: Deblocking filter line buffer
	w.push(0);                        // DW6
	w.pushAddr(p.hvdLineRowStoreAddr);// DW7-8: HVD line rowstore
	w.push(0);                        // DW9
	w.pushAddr(p.hvdTileRowStoreAddr);// DW10-11: HVD tile rowstore
	w.push(0);                        // DW12
	w.pushZeros(104 - 13);            // Remaining ref/prob/segment slots zero-init

	// 4. HCP_IND_OBJ_BASE_ADDR_STATE (29 dwords: compressed bitstream base)
	w.push(kHcpIndObjBaseAddrState);
	w.pushAddr(p.bitstreamBaseAddr);  // DW1-2: Indirect bitstream object base
	w.push(0);                        // DW3: MOCS
	w.pushAddr(p.bitstreamBaseAddr + p.bitstreamOffset + p.bitstreamSize); // DW4-5: Upper bound
	w.pushZeros(29 - 6);

	// 5. HCP_VP9_PIC_STATE (12 dwords)
	w.push(kHcpVp9PicState);
	w.push(((uint32_t(p.height - 1U) & 0xFFFFU) << 16) | (uint32_t(p.width - 1U) & 0xFFFFU));
	uint32_t dw2 = (p.keyFrame ? 0U : 1U)
		| (p.intraOnly ? (1U << 2) : 0U)
		| (p.errorResilient ? (1U << 5) : 0U)
		| (p.segmentationEnabled ? (1U << 7) : 0U)
		| (p.lossless ? (1U << 12) : 0U);
	w.push(dw2);
	w.push((uint32_t(p.sharpnessLevel & 7U) << 16) | (uint32_t(p.filterLevel & 0x3FU) << 8) | p.baseQIndex);
	w.push((uint32_t(p.profile & 3U) << 28) | ((p.bitDepth == 10 ? 2U : 0U) << 24));
	w.pushZeros(12 - 5);

	// 6. HCP_BSD_OBJECT (3 dwords: compressed frame length & offset)
	w.push(kHcpBsdObject);
	w.push(p.bitstreamSize);
	w.push(p.bitstreamOffset);

	// 7. MI_BATCH_BUFFER_END (+ alignment NOOP)
	w.push(kMiBatchBufferEnd);
	if (w.len & 1U) w.push(kMiNoop);

	if (w.overflow) return false;
	outWords = w.len;
	return true;
}

} // namespace Gen12VP9

#endif
