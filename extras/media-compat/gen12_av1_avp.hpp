// Clean-room Gen12 (Tiger Lake VCS0) AV1 Decode AVP command-buffer builder.
// Audited against MIT-licensed Intel media-driver Gen12 AVP HW command definitions
// (mhw_vdbox_avp_hwcmd_g12_X.{h,cpp} and mhw_vdbox_avp_g12_X.cpp).
// Standalone header (no macOS/IOKit dependencies) for host CPU verification and
// VideoToolbox / VCS0 backend on 8086:9A78.
#ifndef XEPLUS_GEN12_AV1_AVP_HPP
#define XEPLUS_GEN12_AV1_AVP_HPP

#include <stddef.h>
#include <stdint.h>

namespace Gen12AV1 {

constexpr uint32_t kMiNoop                 = 0x00000000U;
constexpr uint32_t kMiBatchBufferEnd       = 0x05000000U;
constexpr uint32_t kMfxWait                = 0x68000100U;

// Gen12 AVP (AV1 Video Processor) command headers (mhw_vdbox_avp_hwcmd_g12_X.cpp)
constexpr uint32_t kVdControlState         = 0x718A0001U; // 3 dwords (AVP pipeline)
constexpr uint32_t kAvpPipeModeSelect      = 0x71800004U; // 6 dwords
constexpr uint32_t kAvpSurfaceState        = 0x71810003U; // 5 dwords
constexpr uint32_t kAvpPipeBufAddrState    = 0x718200BAU; // 188 dwords
constexpr uint32_t kAvpIndObjBaseAddrState = 0x71830004U; // 6 dwords
constexpr uint32_t kAvpInterPredState      = 0x7192000DU; // 15 dwords
constexpr uint32_t kAvpTileCoding          = 0x71950004U; // 6 dwords
constexpr uint32_t kAvpTileCodingLst       = 0x71950005U; // 7 dwords
constexpr uint32_t kAvpBsdObject           = 0x71A00001U; // 3 dwords
constexpr uint32_t kAvpPicState            = 0x71B00031U; // 51 dwords
constexpr uint32_t kAvpSegmentState        = 0x71B20002U; // 4 dwords
constexpr uint32_t kAvpInloopFilterState   = 0x71B3000DU; // 15 dwords

// AVP_SURFACE_STATE DW2 SurfaceFormat
constexpr uint32_t kFmtP010Variant         = 3U;
constexpr uint32_t kFmtPlanar420_8         = 4U;  // NV12
constexpr uint32_t kFmtP010                = 13U; // P010

// AVP_PIPE_BUF_ADDR_STATE DW offsets (audited from mhw_vdbox_avp_g12_X.cpp)
namespace BufAddrDw {
	constexpr size_t kRef0               = 1;   // + 2*i for i=0..7 (DW1..16), attr DW17
	constexpr size_t kDecodedOutput      = 18;  // DW18..19, attr DW20
	constexpr size_t kIntrabcOutput      = 24;  // DW24..25, attr DW26
	constexpr size_t kCdfInit            = 27;  // DW27..28, attr DW29
	constexpr size_t kCdfBwd             = 30;  // DW30..31, attr DW32
	constexpr size_t kSegIdRead          = 33;  // DW33..34, attr DW35
	constexpr size_t kSegIdWrite         = 36;  // DW36..37, attr DW38
	constexpr size_t kColMv0             = 39;  // + 2*i for i=0..7 (DW39..54), attr DW55
	constexpr size_t kCurMv              = 56;  // DW56..57, attr DW58
	constexpr size_t kBsdLine            = 62;  // DW62..63, attr DW64
	constexpr size_t kBsdTileLine        = 65;  // DW65..66, attr DW67
	constexpr size_t kIntraLine          = 68;  // DW68..69, attr DW70
	constexpr size_t kIntraTileLine      = 71;  // DW71..72, attr DW73
	constexpr size_t kSpatialMvLine      = 74;  // DW74..75, attr DW76
	constexpr size_t kSpatialMvTileLine  = 77;  // DW77..78, attr DW79
	constexpr size_t kLrMetaTileCol      = 80;  // DW80..81, attr DW82
	constexpr size_t kDbfCtrlLine        = 83;  // DW83..84, attr DW85
	constexpr size_t kDbfCtrlTileLine    = 86;  // DW86..87, attr DW88
	constexpr size_t kDbfCtrlTileCol     = 89;  // DW89..90, attr DW91
	constexpr size_t kDbfLineY           = 92;  // DW92..93, attr DW94
	constexpr size_t kDbfLineU           = 95;  // DW95..96, attr DW97
	constexpr size_t kDbfLineV           = 98;  // DW98..99, attr DW100
	constexpr size_t kDbfTileLineY       = 101; // DW101..102, attr DW103
	constexpr size_t kDbfTileLineV       = 104; // DW104..105, attr DW106 (note V before U in HW)
	constexpr size_t kDbfTileLineU       = 107; // DW107..108, attr DW109
	constexpr size_t kDbfTileColY        = 110; // DW110..111, attr DW112
	constexpr size_t kDbfTileColU        = 113; // DW113..114, attr DW115
	constexpr size_t kDbfTileColV        = 116; // DW116..117, attr DW118
	constexpr size_t kCdefLineY          = 119; // DW119..120, attr DW121 (U=122, V=125)
	constexpr size_t kCdefTileLineY      = 128; // DW128..129, attr DW130 (U=131, V=134)
	constexpr size_t kCdefTileColY       = 137; // DW137..138, attr DW139
	constexpr size_t kCdefMetaTileLine   = 140; // DW140..141, attr DW142
	constexpr size_t kCdefMetaTileCol    = 143; // DW143..144, attr DW145
	constexpr size_t kCdefTopLeft        = 146; // DW146..147, attr DW148
	constexpr size_t kSuperResTileColY   = 149; // DW149..150, attr DW151
	constexpr size_t kSuperResTileColU   = 152; // DW152..153, attr DW154
	constexpr size_t kSuperResTileColV   = 155; // DW155..156, attr DW157
	constexpr size_t kLrTileColY         = 158; // DW158..159, attr DW160
	constexpr size_t kLrTileColU         = 161; // DW161..162, attr DW163
	constexpr size_t kLrTileColV         = 164; // DW164..165, attr DW166
	constexpr size_t kStatusError        = 176; // DW176..177, attr DW178
	constexpr size_t kBdsStreamout       = 179; // DW179..180, attr DW181
} // namespace BufAddrDw

enum class FrameType : uint8_t {
	Key       = 0,
	Inter     = 1,
	IntraOnly = 2,
	Switch    = 3,
};

struct TileParams {
	uint16_t tileRow {};
	uint16_t tileCol {};
	uint16_t tileWidthInSb {};   // in superblocks (1..64)
	uint16_t tileHeightInSb {};  // in superblocks (1..1024)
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
	void setAddr64(size_t base, size_t dwOff, uint64_t addr) {
		if (base + dwOff + 1 < cap && addr) {
			buf[base + dwOff]     = static_cast<uint32_t>(addr & 0xFFFFFFFFULL);
			buf[base + dwOff + 1] = static_cast<uint32_t>(addr >> 32);
		}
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

	// 1. AVP_PIPE_MODE_SELECT (6 DWs: CodecStandardSelect=2 AV1, CodecSelect=0 Decode)
	w.push(kAvpPipeModeSelect);
	w.push((2U << 5) | 0U);
	w.pushZeros(4);

	// 2. AVP_SURFACE_STATE (5 DWs: SurfaceId=0 decoded picture)
	const uint32_t fmt = (p.bitDepth == 10) ? kFmtP010 : kFmtPlanar420_8;
	w.push(kAvpSurfaceState);
	w.push((0U << 28) | ((p.surfacePitch - 1U) & 0x1FFFFU));
	w.push((fmt << 27) | (uint32_t(p.height) & 0x7FFFU));
	w.pushZeros(2);

	// 3. AVP_PIPE_BUF_ADDR_STATE (188 DWs — exact Gen12.0 DW offsets)
	const size_t pbBase = w.len;
	w.push(kAvpPipeBufAddrState);
	w.pushZeros(187);
	w.setAddr64(pbBase, BufAddrDw::kDecodedOutput, p.reconSurfaceAddr);
	w.setAddr64(pbBase, BufAddrDw::kCdfInit,       p.cdfTableInitAddr);
	w.setAddr64(pbBase, BufAddrDw::kCdfBwd,        p.cdfTableBwdAddr);
	w.setAddr64(pbBase, BufAddrDw::kBsdLine,       p.bsdRowStoreAddr);
	w.setAddr64(pbBase, BufAddrDw::kIntraLine,     p.ipdRowStoreAddr);
	w.setAddr64(pbBase, BufAddrDw::kDbfLineY,      p.dbfRowStoreAddr);

	// 4. AVP_IND_OBJ_BASE_ADDR_STATE (6 DWs: DW1..2 base, DW3..4 upper bound, DW5 attr)
	w.push(kAvpIndObjBaseAddrState);
	w.pushAddr(p.bitstreamBaseAddr);
	w.pushAddr(p.bitstreamBaseAddr + p.bitstreamTotalSize);
	w.push(0);

	// 5. AVP_PIC_STATE (51 DWs — exact Gen12.0 bitfields)
	const bool intraOnly = (p.frameType == FrameType::Key || p.frameType == FrameType::IntraOnly);
	w.push(kAvpPicState);
	w.push(((uint32_t(p.height - 1U) & 0xFFFFU) << 16) | (uint32_t(p.width - 1U) & 0xFFFFU)); // DW1
	const uint32_t dw2 = (1U << 0) // SequenceChromaSubsamplingFormat = 4:2:0
		| (((p.bitDepth == 10) ? 1U : 0U) << 3)
		| (p.use128x128Superblock ? (1U << 7) : 0U);
	w.push(dw2); // DW2
	const uint32_t dw3 = ((static_cast<uint32_t>(p.frameType) & 3U) << 16)
		| (intraOnly ? (1U << 19) : 0U)
		| (1U << 20); // ShowFrameFlag
	w.push(dw3); // DW3
	w.push(uint32_t(p.baseQIdx) << 16); // DW4
	w.pushZeros(51 - 5);

	// 6. AVP_INLOOP_FILTER_STATE (15 DWs)
	w.push(kAvpInloopFilterState);
	w.push((uint32_t(p.loopFilterLevelY[1] & 0x3FU) << 6) | (p.loopFilterLevelY[0] & 0x3FU));
	w.pushZeros(7); // DW2..DW8
	w.push(((uint32_t(p.width - 1U) & 0xFFFFU)) | (8U << 16)); // DW9: SuperResDenom=8 when disabled
	w.push(0); // DW10: Loop Restoration disabled
	w.push(0x4000U); // DW11: LumaPlaneXStepQn = 1<<14
	w.push(0); // DW12
	w.push(0x4000U); // DW13: ChromaPlaneXStepQn = 1<<14
	w.push(0); // DW14

	// 7. AVP_TILE_CODING (6 DWs)
	w.push(kAvpTileCoding);
	w.push(0); // DW1: FrameTileId=0, TgTileNum=0, TileGroupId=0
	w.push((uint32_t(p.tile.tileRow & 0x3FFU) << 16) | (p.tile.tileCol & 0x3FFU)); // DW2
	const uint32_t twM1 = p.tile.tileWidthInSb ? (p.tile.tileWidthInSb - 1U) : 0U;
	const uint32_t thM1 = p.tile.tileHeightInSb ? (p.tile.tileHeightInSb - 1U) : 0U;
	w.push(((thM1 & 0x3FFU) << 16) | (twM1 & 0x3FU)); // DW3
	w.push((1U << 25) | (1U << 26) | (1U << 27) | (1U << 28) | (1U << 29)); // DW4: last tile flags
	w.push(1U); // DW5: NumberOfActiveBePipes=1

	// 8. AVP_BSD_OBJECT (3 DWs)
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
