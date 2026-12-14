// Clean-room Gen12 (Tiger Lake VCS0) VP9 Decode HCP command-buffer builder.
// DW layouts audited 2026-12-14 against Intel media-driver Gen12 sources
// (mhw_vdbox_hcp_hwcmd_g12_X.h command definitions and
// AddHcpVp9PicStateCmd/AddHcpPipeBufAddrCmd packing in
// mhw_vdbox_hcp_g12_X.cpp; MIT-licensed reference, layouts reimplemented).
// Standalone header (no macOS/IOKit dependencies) for host CPU verification and
// future AppleGVAVPXDecoder / VA companion integration on 8086:9A78 (UHD G4).
//
// Scope notes from the audit:
// - HCP_VP9_PIC_STATE decode emission is 12 DWs (DwordLength=10,
//   opcode 0x73B0000A); the remaining generated DWs are encode-oriented.
//   BaseQIndex is parsed by HCP from the bitstream on decode, so it is
//   deliberately not a PIC_STATE input here.
// - HCP_SURFACE_STATE is 5 DWs (opcode 0x73810003), not 3.
// - HCP_PIPE_BUF_ADDR_STATE is 104 DWs; buffer slots follow the Gen12
//   command layout (probability buffer DW83-84, segment-id DW86-87,
//   VP9 HVD line rowstore DW89-90, tile rowstore DW92-93).
// - Real submission additionally needs HuC copy packets for segment-id /
//   probability resets (iHD decode_vp9_buffer_update.cpp) and driver-side
//   patch-list addressing; this builder emits command dwords only.
#ifndef XEPLUS_GEN12_VP9_HCP_HPP
#define XEPLUS_GEN12_VP9_HCP_HPP

#include <stddef.h>
#include <stdint.h>
#include <string.h>

namespace Gen12VP9 {

constexpr uint32_t kMiNoop                 = 0x00000000U;
constexpr uint32_t kMiBatchBufferEnd       = 0x05000000U;

constexpr uint32_t kHcpPipeModeSelect      = 0x73800005U; // 7 dwords
constexpr uint32_t kHcpSurfaceState        = 0x73810003U; // 5 dwords
constexpr uint32_t kHcpPipeBufAddrState    = 0x73820066U; // 104 dwords
constexpr uint32_t kHcpIndObjBaseAddrState = 0x7383001BU; // 29 dwords
constexpr uint32_t kHcpBsdObject           = 0x73A00001U; // 3 dwords
constexpr uint32_t kHcpVp9PicState         = 0x73B0000AU; // 12 dwords (decode)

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
	bool frameParallelDecoding {false};
	bool allowHiPrecisionMv {false};
	uint8_t mcompFilterType {};
	uint8_t refFrameSignBias {}; // bits: last | golden<<1 | altref<<2
	bool usePrevInFindMv {false};
	bool hybridPrediction {false};
	bool selectableTxMode {false};
	bool lastFrameType {false};
	bool refreshFrameContext {false};
	bool segmentationEnabled {false};
	bool segmentationUpdateMap {false};
	bool segmentationTemporalUpdate {false};
	bool segmentIdStreamin {false};
	bool lossless {false};
	uint8_t filterLevel {};
	uint8_t sharpnessLevel {};
	uint8_t log2TileColumns {};
	uint8_t log2TileRows {};
	uint8_t chromaSamplingFormat {}; // 0=4:2:0, 1=4:2:2, 2=4:4:4
	uint32_t surfacePitch {};
	uint64_t reconSurfaceAddr {};
	uint64_t bitstreamBaseAddr {};
	uint32_t bitstreamOffset {};
	uint32_t bitstreamSize {};
	uint32_t headerLengthBytes {};
	uint32_t firstPartitionSize {};
	// Reference frame dims per slot [last, golden, altref]; 0 = current dims.
	uint16_t refWidth[3] {};
	uint16_t refHeight[3] {};
	uint64_t dblkRowStoreAddr {};
	uint64_t deblockTileLineAddr {};
	uint64_t deblockTileColAddr {};
	uint64_t metadataLineRowStoreAddr {};
	uint64_t hvdLineRowStoreAddr {};
	uint64_t hvdTileRowStoreAddr {};
	uint64_t probBufferAddr {};
	uint64_t segmentIdAddr {};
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

inline uint32_t vp9ScaleFactor(uint16_t refDim, uint16_t curDim) {
	// 1<<14 == 1.0 (VP9 scale-factor fixed point, iHD m_vp9ScalingFactor).
	return (static_cast<uint32_t>(refDim) << 14) / curDim;
}

inline bool buildDecodeBatch(const FrameParams &p, uint32_t *out, size_t capWords, size_t &outWords) {
	outWords = 0;
	if (!out || !validParams(p)) return false;
	BatchWriter w {out, capWords, 0, false};

	// 1. HCP_PIPE_MODE_SELECT (CodecSelect=Decode, CodecStandardSelect=VP9)
	w.push(kHcpPipeModeSelect);
	w.push((1U << 5) | 0U); // CodecStandardSelect=VP9 (bits 7:5), CodecSelect=Decode (bit 0)
	w.pushZeros(5);

	// 2. HCP_SURFACE_STATE (5 DWs: pitch/id, y-offset/format, alpha/y-offset, MMC)
	const uint32_t fmt = static_cast<uint32_t>(p.bitDepth == 10 ? PixelFormat::P010_10Bit : PixelFormat::NV12_8Bit);
	w.push(kHcpSurfaceState);
	w.push(((p.surfacePitch - 1U) & 0x1FFFFU) | (0U << 28)); // SurfaceId=0, bits 28:31
	w.push(fmt << 27);                                        // SurfaceFormat bits 31:27, YOffsetForUCb=0
	w.push(0);                                                // DefaultAlphaValue + YOffsetForVCr
	w.push(0);                                                // MemoryCompression...

	// 3. HCP_PIPE_BUF_ADDR_STATE (104 DWs; Gen12 slot layout, attrs zeroed —
	//    a submitting driver patch list owns MOCS/compression attributes)
	const size_t pipeBufBase = w.len;
	w.push(kHcpPipeBufAddrState);
	w.pushZeros(103);
	if (!w.overflow) {
		auto putAddr = [&](size_t dw, uint64_t addr) {
			out[pipeBufBase + dw] = static_cast<uint32_t>(addr & 0xFFFFFFFFULL);
			out[pipeBufBase + dw + 1] = static_cast<uint32_t>(addr >> 32);
		};
		putAddr(1, p.reconSurfaceAddr);              // DecodedPicture DW1-2
		putAddr(4, p.dblkRowStoreAddr);               // DeblockingFilterLineBuffer DW4-5
		putAddr(7, p.deblockTileLineAddr);            // DeblockingFilterTileLineBuffer DW7-8
		putAddr(10, p.deblockTileColAddr);            // DeblockingFilterTileColumnBuffer DW10-11
		putAddr(13, p.metadataLineRowStoreAddr);      // MetadataLineBuffer DW13-14
		putAddr(83, p.probBufferAddr);                // Vp9ProbabilityBufferReadWrite DW83-84
		putAddr(86, p.segmentIdAddr);                 // Vp9SegmentIdBufferReadWrite DW86-87
		putAddr(89, p.hvdLineRowStoreAddr);           // Vp9HvdLineRowstoreBufferReadWrite DW89-90
		putAddr(92, p.hvdTileRowStoreAddr);           // Vp9HvdTileRowstoreBufferReadWrite DW92-93
	}

	// 4. HCP_IND_OBJ_BASE_ADDR_STATE (29 dwords: compressed bitstream base)
	w.push(kHcpIndObjBaseAddrState);
	w.pushAddr(p.bitstreamBaseAddr);  // DW1-2: Indirect bitstream object base
	w.push(0);                        // DW3: MOCS
	w.pushAddr(p.bitstreamBaseAddr + p.bitstreamOffset + p.bitstreamSize); // DW4-5: Upper bound
	w.pushZeros(29 - 6);

	// 5. HCP_VP9_PIC_STATE (12 DWs decode emission, iHD AddHcpVp9PicStateCmd)
	const uint32_t refW[3] = {p.refWidth[0] ? p.refWidth[0] : p.width,
	                          p.refWidth[1] ? p.refWidth[1] : p.width,
	                          p.refWidth[2] ? p.refWidth[2] : p.width};
	const uint32_t refH[3] = {p.refHeight[0] ? p.refHeight[0] : p.height,
	                          p.refHeight[1] ? p.refHeight[1] : p.height,
	                          p.refHeight[2] ? p.refHeight[2] : p.height};
	const bool adaptProbabilities = !p.errorResilient && !p.frameParallelDecoding;
	const bool segUpdateMap = p.segmentationEnabled && p.segmentationUpdateMap;
	w.push(kHcpVp9PicState);
	w.push((((p.height - 1U) & 0x3FFFU) << 16) | ((p.width - 1U) & 0x3FFFU)); // DW1
	uint32_t dw2 = (p.keyFrame ? 0U : 1U)                                     // FrameType
		| (adaptProbabilities ? (1U << 1) : 0U)                               // AdaptProbabilitiesFlag
		| (p.intraOnly ? (1U << 2) : 0U)                                      // IntraonlyFlag
		| (p.allowHiPrecisionMv ? (1U << 3) : 0U)                             // AllowHiPrecisionMv
		| ((p.mcompFilterType & 7U) << 4)                                     // McompFilterType
		| ((p.refFrameSignBias & 7U) << 7)                                    // RefFrameSignBias02
		| (p.usePrevInFindMv ? (1U << 10) : 0U)                               // UsePrevInFindMvReferences
		| (p.hybridPrediction ? (1U << 11) : 0U)                              // HybridPredictionMode
		| (p.selectableTxMode ? (1U << 12) : 0U)                              // SelectableTxMode
		| (p.lastFrameType ? (1U << 13) : 0U)                                 // LastFrameType
		| (p.refreshFrameContext ? (1U << 14) : 0U)                           // RefreshFrameContext
		| (p.errorResilient ? (1U << 15) : 0U)                                // ErrorResilientMode
		| (p.frameParallelDecoding ? (1U << 16) : 0U)                         // FrameParallelDecodingMode
		| ((p.filterLevel & 0x3FU) << 17)                                     // FilterLevel
		| ((p.sharpnessLevel & 7U) << 23)                                     // SharpnessLevel
		| (p.segmentationEnabled ? (1U << 26) : 0U)                           // SegmentationEnabled
		| (segUpdateMap ? (1U << 27) : 0U)                                    // SegmentationUpdateMap
		| ((segUpdateMap && p.segmentationTemporalUpdate) ? (1U << 28) : 0U) // SegmentationTemporalUpdate
		| (p.lossless ? (1U << 29) : 0U)                                      // LosslessMode
		| (segUpdateMap ? (1U << 30) : 0U)                                    // SegmentIdStreamoutEnable
		| (p.segmentIdStreamin ? (1U << 31) : 0U);                            // SegmentIdStreaminEnable
	w.push(dw2);                                                              // DW2
	w.push((p.log2TileColumns & 0xFU)                                        // DW3
		| ((p.log2TileRows & 3U) << 8)
		| ((p.chromaSamplingFormat & 3U) << 22)
		| (((p.bitDepth - 8U) & 0xFU) << 24)                                  // Bitdepthminus8
		| ((p.profile & 0xFU) << 28));                                        // ProfileLevel
	w.push(vp9ScaleFactor(static_cast<uint16_t>(refH[0]), p.height)          // DW4 last scale
		| (vp9ScaleFactor(static_cast<uint16_t>(refW[0]), p.width) << 16));
	w.push(vp9ScaleFactor(static_cast<uint16_t>(refH[1]), p.height)          // DW5 golden scale
		| (vp9ScaleFactor(static_cast<uint16_t>(refW[1]), p.width) << 16));
	w.push(vp9ScaleFactor(static_cast<uint16_t>(refH[2]), p.height)          // DW6 altref scale
		| (vp9ScaleFactor(static_cast<uint16_t>(refW[2]), p.width) << 16));
	w.push((((refH[0] - 1U) & 0x3FFFU) << 16) | ((refW[0] - 1U) & 0x3FFFU)); // DW7 last
	w.push((((refH[1] - 1U) & 0x3FFFU) << 16) | ((refW[1] - 1U) & 0x3FFFU)); // DW8 golden
	w.push((((refH[2] - 1U) & 0x3FFFU) << 16) | ((refW[2] - 1U) & 0x3FFFU)); // DW9 altref
	w.push(((p.firstPartitionSize & 0xFFFFU) << 16) | (p.headerLengthBytes & 0xFFU)); // DW10
	w.push(0);                                                                // DW11 (decode leaves zero)

	// 6. HCP_BSD_OBJECT (DW1=IndirectBsdDataLength, DW2=IndirectDataStartAddress)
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
