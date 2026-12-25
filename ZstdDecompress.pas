{ ZstdDecompress.pas - Pure Pascal port of zstd 1.5.7 decompressor
  Port of: lib/decompress/zstd_decompress_block.c, zstd_decompress.c, zstd_ddict.c

  Differences from the C reference (output is identical):
  - Literals are always decoded into a dedicated buffer inside the DCtx
    (the C code may place them inside dst to save 64 KB of memory).
  - Only the "short" sequence decoder is ported; the "long" variant only
    adds prefetching.
  - The bit container is 64-bit on every target, so the special 32-bit
    "long offsets" path is not needed.
  - Legacy (pre v0.8) frames and multiple-DDict hash sets are not supported.
}
unit ZstdDecompress;

{$I ZstdDefines.inc}

interface

uses
  ZstdCommon, ZstdHufDec;

const
  { ZSTD_dParameter }
  ZSTD_d_windowLogMax = 100;
  ZSTD_d_format = 1000;             { ZSTD_d_experimentalParam1 }
  ZSTD_d_stableOutBuffer = 1001;    { ZSTD_d_experimentalParam2 }
  ZSTD_d_forceIgnoreChecksum = 1002;
  ZSTD_d_refMultipleDDicts = 1003;
  ZSTD_d_disableHuffmanAssembly = 1004;
  ZSTD_d_maxBlockSize = 1005;

  ZSTD_BLOCKSIZE_MAX_MIN = 1 shl 10;

type
  TblockType = (bt_raw = 0, bt_rle = 1, bt_compressed = 2, bt_reserved = 3);

  TblockProperties = record
    blockType: TblockType;
    lastBlock: U32;
    origSize: U32;
  end;

  TZSTD_frameType = (ZSTD_frame = 0, ZSTD_skippableFrame = 1);

  PZSTD_FrameHeader = ^TZSTD_FrameHeader;
  TZSTD_FrameHeader = record
    frameContentSize: UInt64; { if = ZSTD_CONTENTSIZE_UNKNOWN, it means this field is not available. 0 means "empty" }
    windowSize: UInt64;       { can be very large, up to <= frameContentSize }
    blockSizeMax: U32;
    frameType: TZSTD_frameType;
    headerSize: U32;
    dictID: U32;
    checksumFlag: U32;
    _reserved1: U32;
    _reserved2: U32;
  end;

  PZSTD_seqSymbol = ^TZSTD_seqSymbol;
  TZSTD_seqSymbol = packed record
    nextState: U16;
    nbAdditionalBits: U8;
    nbBits: U8;
    baseValue: U32;
  end;

  TZSTD_entropyDTables = record
    LLTable: array[0..(1 shl LLFSELog)] of TZSTD_seqSymbol;
    OFTable: array[0..(1 shl OffFSELog)] of TZSTD_seqSymbol;
    MLTable: array[0..(1 shl MLFSELog)] of TZSTD_seqSymbol;
    hufTable: THUF_DTableStorage;
    rep: array[0..ZSTD_REP_NUM - 1] of U32;
  end;

  PZSTD_DDict = ^TZSTD_DDict;
  TZSTD_DDict = record
    dictBuffer: Pointer;
    dictContent: Pointer;
    dictSize: size_t;
    entropy: TZSTD_entropyDTables;
    dictID: U32;
    entropyPresent: U32;
  end;

  TZSTD_dStage = (ZSTDds_getFrameHeaderSize, ZSTDds_decodeFrameHeader,
    ZSTDds_decodeBlockHeader, ZSTDds_decompressBlock,
    ZSTDds_decompressLastBlock, ZSTDds_checkChecksum,
    ZSTDds_decodeSkippableHeader, ZSTDds_skipFrame);

  TZSTD_dStreamStage = (zdss_init = 0, zdss_loadHeader, zdss_read, zdss_load, zdss_flush);

  TZSTD_dictUses = (ZSTD_use_indefinitely = -1, ZSTD_dont_use = 0, ZSTD_use_once = 1);

  PZSTD_DCtx = ^TZSTD_DCtx;
  TZSTD_DCtx = record
    LLTptr: PZSTD_seqSymbol;
    MLTptr: PZSTD_seqSymbol;
    OFTptr: PZSTD_seqSymbol;
    HUFptr: PHUF_DTable;
    entropy: TZSTD_entropyDTables;
    previousDstEnd: PByte;  { detect continuity }
    prefixStart: PByte;     { start of current segment }
    virtualStart: PByte;    { virtual start of previous segment if it was just before current one }
    dictEnd: PByte;         { end of previous segment }
    expected: size_t;
    fParams: TZSTD_FrameHeader;
    processedCSize: UInt64;
    decodedSize: UInt64;
    bType: TblockType;
    stage: TZSTD_dStage;
    litEntropy: U32;
    fseEntropy: U32;
    xxhState: TXXH64_state;
    headerSize: size_t;
    format: Integer;
    forceIgnoreChecksum: Integer;
    validateChecksum: U32;
    litPtr: PByte;
    litSize: size_t;
    rleSize: size_t;
    isFrameDecompression: Integer;

    { dictionary }
    ddictLocal: PZSTD_DDict;
    ddict: PZSTD_DDict;
    dictID: U32;
    ddictIsCold: Integer;
    dictUses: TZSTD_dictUses;
    maxBlockSizeParam: Integer;

    { streaming }
    streamStage: TZSTD_dStreamStage;
    inBuff: PByte;
    inBuffSize: size_t;
    inPos: size_t;
    maxWindowSize: size_t;
    outBuff: PByte;
    outBuffSize: size_t;
    outStart: size_t;
    outEnd: size_t;
    lhSize: size_t;
    hostageByte: U32;
    noForwardProgress: Integer;
    outBufferMode: Integer;
    expectedOutBuffer: TZSTD_outBuffer;
    oversizedDuration: size_t;

    { workspace }
    headerBuffer: array[0..ZSTD_FRAMEHEADERSIZE_MAX - 1] of Byte;
    litBuffer: array[0..ZSTD_BLOCKSIZE_MAX + WILDCOPY_OVERLENGTH - 1] of Byte;
  end;

  PZSTD_DStream = PZSTD_DCtx;

{ ---- context management ---- }
function ZSTD_createDCtx: PZSTD_DCtx;
function ZSTD_freeDCtx(dctx: PZSTD_DCtx): size_t;
function ZSTD_sizeof_DCtx(dctx: PZSTD_DCtx): size_t;
function ZSTD_estimateDCtxSize: size_t;
procedure ZSTD_copyDCtx(dstDCtx, srcDCtx: PZSTD_DCtx);

{ ---- one-shot ---- }
function ZSTD_decompress(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;
function ZSTD_decompressDCtx(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;
function ZSTD_decompress_usingDict(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t;
  src: Pointer; srcSize: size_t; dict: Pointer; dictSize: size_t): size_t;
function ZSTD_decompress_usingDDict(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t;
  src: Pointer; srcSize: size_t; ddict: PZSTD_DDict): size_t;

{ ---- frame inspection ---- }
function ZSTD_isFrame(buffer: Pointer; size: size_t): U32;
function ZSTD_isSkippableFrame(buffer: Pointer; size: size_t): U32;
function ZSTD_frameHeaderSize(src: Pointer; srcSize: size_t): size_t;
function ZSTD_getFrameHeader(var zfh: TZSTD_FrameHeader; src: Pointer; srcSize: size_t): size_t;
function ZSTD_getFrameHeader_advanced(var zfh: TZSTD_FrameHeader; src: Pointer; srcSize: size_t; format: Integer): size_t;
function ZSTD_getFrameContentSize(src: Pointer; srcSize: size_t): UInt64;
function ZSTD_getDecompressedSize(src: Pointer; srcSize: size_t): UInt64;
function ZSTD_findDecompressedSize(src: Pointer; srcSize: size_t): UInt64;
function ZSTD_findFrameCompressedSize(src: Pointer; srcSize: size_t): size_t;
function ZSTD_decompressBound(src: Pointer; srcSize: size_t): UInt64;
function ZSTD_readSkippableFrame(dst: Pointer; dstCapacity: size_t; magicVariant: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_getDictID_fromDict(dict: Pointer; dictSize: size_t): U32;
function ZSTD_getDictID_fromFrame(src: Pointer; srcSize: size_t): U32;

{ ---- buffer-less streaming ---- }
function ZSTD_decompressBegin(dctx: PZSTD_DCtx): size_t;
function ZSTD_decompressBegin_usingDict(dctx: PZSTD_DCtx; dict: Pointer; dictSize: size_t): size_t;
function ZSTD_decompressBegin_usingDDict(dctx: PZSTD_DCtx; ddict: PZSTD_DDict): size_t;
function ZSTD_nextSrcSizeToDecompress(dctx: PZSTD_DCtx): size_t;
function ZSTD_decompressContinue(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;
function ZSTD_decompressBlock(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;
function ZSTD_insertBlock(dctx: PZSTD_DCtx; blockStart: Pointer; blockSize: size_t): size_t;

{ ---- dictionaries ---- }
function ZSTD_createDDict(dict: Pointer; dictSize: size_t): PZSTD_DDict;
function ZSTD_createDDict_byReference(dictBuffer: Pointer; dictSize: size_t): PZSTD_DDict;
function ZSTD_createDDict_advanced(dict: Pointer; dictSize: size_t; dictLoadMethod, dictContentType: Integer): PZSTD_DDict;
function ZSTD_freeDDict(ddict: PZSTD_DDict): size_t;
function ZSTD_sizeof_DDict(ddict: PZSTD_DDict): size_t;
function ZSTD_getDictID_fromDDict(ddict: PZSTD_DDict): U32;
function ZSTD_DDict_dictContent(ddict: PZSTD_DDict): Pointer;
function ZSTD_DDict_dictSize(ddict: PZSTD_DDict): size_t;

{ ---- advanced parameters ---- }
function ZSTD_dParam_getBounds(dParam: Integer): TZSTD_bounds;
function ZSTD_DCtx_setParameter(dctx: PZSTD_DCtx; dParam: Integer; value: Integer): size_t;
function ZSTD_DCtx_getParameter(dctx: PZSTD_DCtx; dParam: Integer; var value: Integer): size_t;
function ZSTD_DCtx_setMaxWindowSize(dctx: PZSTD_DCtx; maxWindowSize: size_t): size_t;
function ZSTD_DCtx_setFormat(dctx: PZSTD_DCtx; format: Integer): size_t;
function ZSTD_DCtx_reset(dctx: PZSTD_DCtx; reset: Integer): size_t;
function ZSTD_DCtx_loadDictionary(dctx: PZSTD_DCtx; dict: Pointer; dictSize: size_t): size_t;
function ZSTD_DCtx_loadDictionary_byReference(dctx: PZSTD_DCtx; dict: Pointer; dictSize: size_t): size_t;
function ZSTD_DCtx_loadDictionary_advanced(dctx: PZSTD_DCtx; dict: Pointer; dictSize: size_t;
  dictLoadMethod, dictContentType: Integer): size_t;
function ZSTD_DCtx_refDDict(dctx: PZSTD_DCtx; ddict: PZSTD_DDict): size_t;
function ZSTD_DCtx_refPrefix(dctx: PZSTD_DCtx; prefix: Pointer; prefixSize: size_t): size_t;
function ZSTD_DCtx_refPrefix_advanced(dctx: PZSTD_DCtx; prefix: Pointer; prefixSize: size_t; dictContentType: Integer): size_t;

{ ---- streaming ---- }
function ZSTD_createDStream: PZSTD_DStream;
function ZSTD_freeDStream(zds: PZSTD_DStream): size_t;
function ZSTD_initDStream(zds: PZSTD_DStream): size_t;
function ZSTD_initDStream_usingDict(zds: PZSTD_DStream; dict: Pointer; dictSize: size_t): size_t;
function ZSTD_initDStream_usingDDict(zds: PZSTD_DStream; ddict: PZSTD_DDict): size_t;
function ZSTD_resetDStream(zds: PZSTD_DStream): size_t;
function ZSTD_decompressStream(zds: PZSTD_DStream; var output: TZSTD_outBuffer; var input: TZSTD_inBuffer): size_t;
function ZSTD_decompressStream_simpleArgs(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t; var dstPos: size_t;
  src: Pointer; srcSize: size_t; var srcPos: size_t): size_t;
function ZSTD_DStreamInSize: size_t;
function ZSTD_DStreamOutSize: size_t;
function ZSTD_sizeof_DStream(zds: PZSTD_DStream): size_t;
function ZSTD_estimateDStreamSize(windowSize: size_t): size_t;
function ZSTD_decodingBufferSize_min(windowSize, frameContentSize: UInt64): size_t;

{ exposed for the compressor's dictionary loader / tests }
procedure ZSTD_buildFSETable(dt: PZSTD_seqSymbol; normalizedCounter: PS16; maxSymbolValue: U32;
  baseValue: PU32; nbAdditionalBits: PByte; tableLog: U32);
function ZSTD_loadDEntropy(var entropy: TZSTD_entropyDTables; dict: Pointer; dictSize: size_t): size_t;

var
  LL_defaultDTable: array[0..(1 shl LL_DEFAULTNORMLOG)] of TZSTD_seqSymbol;
  OF_defaultDTable: array[0..(1 shl OF_DEFAULTNORMLOG)] of TZSTD_seqSymbol;
  ML_defaultDTable: array[0..(1 shl ML_DEFAULTNORMLOG)] of TZSTD_seqSymbol;

const
  LL_base: array[0..MaxLL] of U32 = (
    0, 1, 2, 3, 4, 5, 6, 7,
    8, 9, 10, 11, 12, 13, 14, 15,
    16, 18, 20, 22, 24, 28, 32, 40,
    48, 64, $80, $100, $200, $400, $800, $1000,
    $2000, $4000, $8000, $10000);
  OF_base: array[0..MaxOff] of U32 = (
    0, 1, 1, 5, $D, $1D, $3D, $7D,
    $FD, $1FD, $3FD, $7FD, $FFD, $1FFD, $3FFD, $7FFD,
    $FFFD, $1FFFD, $3FFFD, $7FFFD, $FFFFD, $1FFFFD, $3FFFFD, $7FFFFD,
    $FFFFFD, $1FFFFFD, $3FFFFFD, $7FFFFFD, $FFFFFFD, $1FFFFFFD, $3FFFFFFD, $7FFFFFFD);
  OF_bits: array[0..MaxOff] of U8 = (
    0, 1, 2, 3, 4, 5, 6, 7,
    8, 9, 10, 11, 12, 13, 14, 15,
    16, 17, 18, 19, 20, 21, 22, 23,
    24, 25, 26, 27, 28, 29, 30, 31);
  ML_base: array[0..MaxML] of U32 = (
    3, 4, 5, 6, 7, 8, 9, 10,
    11, 12, 13, 14, 15, 16, 17, 18,
    19, 20, 21, 22, 23, 24, 25, 26,
    27, 28, 29, 30, 31, 32, 33, 34,
    35, 37, 39, 41, 43, 47, 51, 59,
    67, 83, 99, $83, $103, $203, $403, $803,
    $1003, $2003, $4003, $8003, $10003);

implementation

const
  ZSTD_MAXWINDOWSIZE_DEFAULT = (size_t(1) shl ZSTD_WINDOWLOG_LIMIT_DEFAULT) + 1;
  ZSTD_NO_FORWARD_PROGRESS_MAX = 16;
  ZSTD_WORKSPACETOOLARGE_FACTOR = 3;
  ZSTD_WORKSPACETOOLARGE_MAXDURATION = 128;

  ZSTD_bm_buffered = 0;
  ZSTD_bm_stable = 1;

  set_basic = 0;
  set_rle = 1;
  set_compressed = 2;
  set_repeat = 3;

type
  TStreamingOp = (not_streaming = 0, is_streaming = 1);

{ ======================================================================
  small helpers
  ====================================================================== }

function ZSTD_startingInputLength(format: Integer): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if format = ZSTD_f_zstd1 then Result := 5 else Result := 1;
end;

function ZSTD_frameHeaderSizeMin(format: Integer): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if format = ZSTD_f_zstd1 then Result := 6 else Result := 2;
end;

procedure ZSTD_copy8(dst, src: Pointer); {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  PUInt64(dst)^ := PUInt64(src)^;
end;

procedure ZSTD_copy16(dst, src: Pointer); {$IFDEF HAS_INLINE}inline;{$ENDIF}
var
  a, b: UInt64;
begin
  a := PUInt64(src)^;
  b := PUInt64(PByte(src) + 8)^;
  PUInt64(dst)^ := a;
  PUInt64(PByte(dst) + 8)^ := b;
end;

{ ZSTD_wildcopy : custom version of memcpy(), can overwrite up to WILDCOPY_OVERLENGTH bytes (if length==0) }
procedure ZSTD_wildcopy_noOverlap(op: PByte; ip: PByte; length: ptrdiff_t);
var
  oend: PByte;
begin
  oend := op + length;
  ZSTD_copy16(op, ip);
  if 16 >= length then Exit;
  Inc(op, 16);
  Inc(ip, 16);
  repeat
    ZSTD_copy16(op, ip); Inc(op, 16); Inc(ip, 16);
    ZSTD_copy16(op, ip); Inc(op, 16); Inc(ip, 16);
  until op >= oend;
end;

procedure ZSTD_wildcopy_overlap(op: PByte; ip: PByte; length: ptrdiff_t);
var
  oend: PByte;
  diff: ptrdiff_t;
begin
  { ovtype = ZSTD_overlap_src_before_dst }
  diff := op - ip;
  oend := op + length;
  if diff < WILDCOPY_VECLEN then
  begin
    repeat
      ZSTD_copy8(op, ip); Inc(op, 8); Inc(ip, 8);
    until op >= oend;
  end
  else
  begin
    ZSTD_copy16(op, ip);
    if 16 >= length then Exit;
    Inc(op, 16);
    Inc(ip, 16);
    repeat
      ZSTD_copy16(op, ip); Inc(op, 16); Inc(ip, 16);
      ZSTD_copy16(op, ip); Inc(op, 16); Inc(ip, 16);
    until op >= oend;
  end;
end;

{ ======================================================================
  Block header
  ====================================================================== }

function ZSTD_getcBlockSize(src: Pointer; srcSize: size_t; var bp: TblockProperties): size_t;
var
  cBlockHeader, cSize: U32;
begin
  if srcSize < ZSTD_BLOCKHEADERSIZE then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  cBlockHeader := MEM_readLE24(src);
  cSize := cBlockHeader shr 3;
  bp.lastBlock := cBlockHeader and 1;
  bp.blockType := TblockType((cBlockHeader shr 1) and 3);
  bp.origSize := cSize; { only useful for RLE }
  if bp.blockType = bt_rle then
  begin
    Result := 1;
    Exit;
  end;
  if bp.blockType = bt_reserved then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  Result := cSize;
end;

function ZSTD_blockSizeMax(dctx: PZSTD_DCtx): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if dctx^.isFrameDecompression <> 0 then
    Result := dctx^.fParams.blockSizeMax
  else
    Result := ZSTD_BLOCKSIZE_MAX;
end;

{ ======================================================================
  Literals
  ====================================================================== }

function ZSTD_decodeLiteralsBlock(dctx: PZSTD_DCtx; src: Pointer; srcSize: size_t;
  dst: Pointer; dstCapacity: size_t): size_t;
var
  istart: PByte;
  litEncType: U32;
  blockSizeMax, lhSize, litSize, litCSize, hufSuccess, expectedWriteSize: size_t;
  singleStream: Boolean;
  lhlCode, lhc: U32;
begin
  if srcSize < MIN_CBLOCK_SIZE then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  istart := PByte(src);
  litEncType := istart[0] and 3;
  blockSizeMax := ZSTD_blockSizeMax(dctx);
  expectedWriteSize := ZSTD_MIN(blockSizeMax, dstCapacity);

  case litEncType of
    set_repeat, set_compressed:
      begin
        if (litEncType = set_repeat) and (dctx^.litEntropy = 0) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_dictionary_corrupted);
          Exit;
        end;
        if srcSize < 5 then
        begin
          Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
          Exit;
        end;
        lhlCode := (istart[0] shr 2) and 3;
        lhc := MEM_readLE32(istart);
        case lhlCode of
          2:
            begin
              singleStream := False;
              lhSize := 4;
              litSize := (lhc shr 4) and $3FFF;
              litCSize := lhc shr 18;
            end;
          3:
            begin
              singleStream := False;
              lhSize := 5;
              litSize := (lhc shr 4) and $3FFFF;
              litCSize := (lhc shr 22) + (size_t(istart[4]) shl 10);
            end;
        else { 0, 1 }
          singleStream := (lhlCode = 0);
          lhSize := 3;
          litSize := (lhc shr 4) and $3FF;
          litCSize := (lhc shr 14) and $3FF;
        end;
        if (litSize > 0) and (dst = nil) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
          Exit;
        end;
        if litSize > blockSizeMax then
        begin
          Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
          Exit;
        end;
        if (not singleStream) and (litSize < MIN_LITERALS_FOR_4_STREAMS) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_literals_headerWrong);
          Exit;
        end;
        if litCSize + lhSize > srcSize then
        begin
          Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
          Exit;
        end;
        if expectedWriteSize < litSize then
        begin
          Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
          Exit;
        end;

        if litEncType = set_repeat then
        begin
          if singleStream then
            hufSuccess := HUF_decompress1X_usingDTable(@dctx^.litBuffer[0], litSize, istart + lhSize, litCSize, dctx^.HUFptr)
          else
            hufSuccess := HUF_decompress4X_usingDTable(@dctx^.litBuffer[0], litSize, istart + lhSize, litCSize, dctx^.HUFptr);
        end
        else
        begin
          if singleStream then
            hufSuccess := HUF_decompress1X1_DCtx(@dctx^.entropy.hufTable[0], @dctx^.litBuffer[0], litSize,
              istart + lhSize, litCSize)
          else
            hufSuccess := HUF_decompress4X_hufOnly(@dctx^.entropy.hufTable[0], @dctx^.litBuffer[0], litSize,
              istart + lhSize, litCSize);
        end;
        if ERR_isError(hufSuccess) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
          Exit;
        end;

        dctx^.litPtr := @dctx^.litBuffer[0];
        dctx^.litSize := litSize;
        dctx^.litEntropy := 1;
        if litEncType = set_compressed then
          dctx^.HUFptr := @dctx^.entropy.hufTable[0];
        Result := litCSize + lhSize;
      end;

    set_basic:
      begin
        lhlCode := (istart[0] shr 2) and 3;
        case lhlCode of
          1:
            begin
              lhSize := 2;
              litSize := MEM_readLE16(istart) shr 4;
            end;
          3:
            begin
              lhSize := 3;
              if srcSize < 3 then
              begin
                Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
                Exit;
              end;
              litSize := MEM_readLE24(istart) shr 4;
            end;
        else { 0, 2 }
          lhSize := 1;
          litSize := istart[0] shr 3;
        end;
        if (litSize > 0) and (dst = nil) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
          Exit;
        end;
        if litSize > blockSizeMax then
        begin
          Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
          Exit;
        end;
        if expectedWriteSize < litSize then
        begin
          Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
          Exit;
        end;
        if lhSize + litSize + WILDCOPY_OVERLENGTH > srcSize then
        begin { risk reading beyond src buffer with wildcopy }
          if litSize + lhSize > srcSize then
          begin
            Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
            Exit;
          end;
          if litSize > 0 then
            Move((istart + lhSize)^, dctx^.litBuffer[0], litSize);
          dctx^.litPtr := @dctx^.litBuffer[0];
          dctx^.litSize := litSize;
          Result := lhSize + litSize;
          Exit;
        end;
        { direct reference into compressed stream }
        dctx^.litPtr := istart + lhSize;
        dctx^.litSize := litSize;
        Result := lhSize + litSize;
      end;

    set_rle:
      begin
        lhlCode := (istart[0] shr 2) and 3;
        case lhlCode of
          1:
            begin
              lhSize := 2;
              if srcSize < 3 then
              begin
                Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
                Exit;
              end;
              litSize := MEM_readLE16(istart) shr 4;
            end;
          3:
            begin
              lhSize := 3;
              if srcSize < 4 then
              begin
                Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
                Exit;
              end;
              litSize := MEM_readLE24(istart) shr 4;
            end;
        else
          lhSize := 1;
          litSize := istart[0] shr 3;
        end;
        if (litSize > 0) and (dst = nil) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
          Exit;
        end;
        if litSize > blockSizeMax then
        begin
          Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
          Exit;
        end;
        if expectedWriteSize < litSize then
        begin
          Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
          Exit;
        end;
        FillChar(dctx^.litBuffer[0], litSize, istart[lhSize]);
        dctx^.litPtr := @dctx^.litBuffer[0];
        dctx^.litSize := litSize;
        Result := lhSize + 1;
      end;
  else
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
  end;
end;

{ ======================================================================
  FSE tables for sequences
  ====================================================================== }

procedure ZSTD_buildSeqTable_rle(dt: PZSTD_seqSymbol; baseValue: U32; nbAddBits: U8);
var
  cell: PZSTD_seqSymbol;
begin
  { header : fastMode = 0, tableLog = 0 }
  PU32(dt)^ := 0;
  dt^.baseValue := 0;
  cell := dt + 1;
  cell^.nbBits := 0;
  cell^.nextState := 0;
  cell^.nbAdditionalBits := nbAddBits;
  cell^.baseValue := baseValue;
end;

procedure ZSTD_buildFSETable(dt: PZSTD_seqSymbol; normalizedCounter: PS16; maxSymbolValue: U32;
  baseValue: PU32; nbAdditionalBits: PByte; tableLog: U32);
var
  tableDecode: PZSTD_seqSymbol;
  maxSV1, tableSize, highThreshold, tableMask, step, s, position, u, symbol, nextState: U32;
  symbolNext: array[0..MaxSeq] of U16;
  spread: array[0..(1 shl MaxFSELog) + 8 - 1] of Byte;
  fastMode: U32;
  largeLimit: S16;
  n, i: Integer;
  pos: size_t;
  sv, add: UInt64;
begin
  tableDecode := dt + 1;
  maxSV1 := maxSymbolValue + 1;
  tableSize := U32(1) shl tableLog;
  highThreshold := tableSize - 1;

  { Init, lay down lowprob symbols }
  fastMode := 1;
  largeLimit := S16(1 shl (tableLog - 1));
  for s := 0 to maxSV1 - 1 do
  begin
    if normalizedCounter[s] = -1 then
    begin
      tableDecode[highThreshold].baseValue := s;
      Dec(highThreshold);
      symbolNext[s] := 1;
    end
    else
    begin
      if normalizedCounter[s] >= largeLimit then fastMode := 0;
      symbolNext[s] := U16(normalizedCounter[s]);
    end;
  end;
  PU32(dt)^ := fastMode;
  dt^.baseValue := tableLog;

  { Spread symbols }
  if highThreshold = tableSize - 1 then
  begin
    tableMask := tableSize - 1;
    step := FSE_TABLESTEP(tableSize);
    add := UInt64($0101010101010101);
    pos := 0;
    sv := 0;
    for s := 0 to maxSV1 - 1 do
    begin
      n := normalizedCounter[s];
      PUInt64(@spread[pos])^ := sv;
      i := 8;
      while i < n do
      begin
        PUInt64(@spread[pos + size_t(i)])^ := sv;
        Inc(i, 8);
      end;
      Inc(pos, size_t(n));
      sv := sv + add;
    end;
    position := 0;
    s := 0;
    while s < tableSize do
    begin
      tableDecode[position and tableMask].baseValue := spread[s];
      tableDecode[(position + step) and tableMask].baseValue := spread[s + 1];
      position := (position + 2 * step) and tableMask;
      Inc(s, 2);
    end;
  end
  else
  begin
    tableMask := tableSize - 1;
    step := FSE_TABLESTEP(tableSize);
    position := 0;
    for s := 0 to maxSV1 - 1 do
    begin
      n := normalizedCounter[s];
      for i := 0 to n - 1 do
      begin
        tableDecode[position].baseValue := s;
        position := (position + step) and tableMask;
        while position > highThreshold do
          position := (position + step) and tableMask; { lowprob area }
      end;
    end;
  end;

  { Build Decoding table }
  for u := 0 to tableSize - 1 do
  begin
    symbol := tableDecode[u].baseValue;
    nextState := symbolNext[symbol];
    Inc(symbolNext[symbol]);
    tableDecode[u].nbBits := Byte(tableLog - ZSTD_highbit32(nextState));
    tableDecode[u].nextState := U16((nextState shl tableDecode[u].nbBits) - tableSize);
    tableDecode[u].nbAdditionalBits := nbAdditionalBits[symbol];
    tableDecode[u].baseValue := baseValue[symbol];
  end;
end;

function ZSTD_buildSeqTable(DTableSpace: PZSTD_seqSymbol; var DTablePtr: PZSTD_seqSymbol;
  encType: U32; max, maxLog: U32; src: Pointer; srcSize: size_t;
  baseValue: PU32; nbAdditionalBits: PByte; defaultTable: PZSTD_seqSymbol; flagRepeatTable: U32): size_t;
var
  symbol, tableLog: U32;
  norm: array[0..MaxSeq] of S16;
  headerSize: size_t;
begin
  case encType of
    set_rle:
      begin
        if srcSize = 0 then
        begin
          Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
          Exit;
        end;
        if PByte(src)^ > max then
        begin
          Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
          Exit;
        end;
        symbol := PByte(src)^;
        ZSTD_buildSeqTable_rle(DTableSpace, baseValue[symbol], nbAdditionalBits[symbol]);
        DTablePtr := DTableSpace;
        Result := 1;
      end;
    set_basic:
      begin
        DTablePtr := defaultTable;
        Result := 0;
      end;
    set_repeat:
      begin
        if flagRepeatTable = 0 then
        begin
          Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
          Exit;
        end;
        Result := 0;
      end;
    set_compressed:
      begin
        headerSize := FSE_readNCount(@norm[0], max, tableLog, src, srcSize);
        if ERR_isError(headerSize) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
          Exit;
        end;
        if tableLog > maxLog then
        begin
          Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
          Exit;
        end;
        ZSTD_buildFSETable(DTableSpace, @norm[0], max, baseValue, nbAdditionalBits, tableLog);
        DTablePtr := DTableSpace;
        Result := headerSize;
      end;
  else
    Result := ZSTD_ERROR(ZSTD_error_GENERIC);
  end;
end;

function ZSTD_decodeSeqHeaders(dctx: PZSTD_DCtx; var nbSeqPtr: Integer; src: Pointer; srcSize: size_t): size_t;
var
  istart, iend, ip: PByte;
  nbSeq: Integer;
  LLtype, OFtype, MLtype: U32;
  hSize: size_t;
begin
  istart := PByte(src);
  iend := istart + srcSize;
  ip := istart;

  if srcSize < MIN_SEQUENCES_SIZE then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;

  { SeqHead }
  nbSeq := ip^;
  Inc(ip);
  if nbSeq > $7F then
  begin
    if nbSeq = $FF then
    begin
      if ip + 2 > iend then
      begin
        Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
        Exit;
      end;
      nbSeq := Integer(MEM_readLE16(ip)) + LONGNBSEQ;
      Inc(ip, 2);
    end
    else
    begin
      if ip >= iend then
      begin
        Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
        Exit;
      end;
      nbSeq := ((nbSeq - $80) shl 8) + ip^;
      Inc(ip);
    end;
  end;
  nbSeqPtr := nbSeq;

  if nbSeq = 0 then
  begin
    { No sequence : section ends immediately }
    if ip <> iend then
    begin
      Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
      Exit;
    end;
    Result := size_t(ip - istart);
    Exit;
  end;

  { FSE table descriptors }
  if ip + 1 > iend then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  if (ip^ and 3) <> 0 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  LLtype := ip^ shr 6;
  OFtype := (ip^ shr 4) and 3;
  MLtype := (ip^ shr 2) and 3;
  Inc(ip);

  { Build DTables }
  hSize := ZSTD_buildSeqTable(@dctx^.entropy.LLTable[0], dctx^.LLTptr, LLtype, MaxLL, LLFSELog,
    ip, size_t(iend - ip), @LL_base[0], @LL_bits[0], @LL_defaultDTable[0], dctx^.fseEntropy);
  if ERR_isError(hSize) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  Inc(ip, hSize);

  hSize := ZSTD_buildSeqTable(@dctx^.entropy.OFTable[0], dctx^.OFTptr, OFtype, MaxOff, OffFSELog,
    ip, size_t(iend - ip), @OF_base[0], @OF_bits[0], @OF_defaultDTable[0], dctx^.fseEntropy);
  if ERR_isError(hSize) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  Inc(ip, hSize);

  hSize := ZSTD_buildSeqTable(@dctx^.entropy.MLTable[0], dctx^.MLTptr, MLtype, MaxML, MLFSELog,
    ip, size_t(iend - ip), @ML_base[0], @ML_bits[0], @ML_defaultDTable[0], dctx^.fseEntropy);
  if ERR_isError(hSize) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  Inc(ip, hSize);

  Result := size_t(ip - istart);
end;

{ ======================================================================
  Sequence execution
  ====================================================================== }

type
  TSeq = record
    litLength: size_t;
    matchLength: size_t;
    offset: size_t;
  end;


const
  dec32table: array[0..7] of U32 = (0, 1, 2, 1, 4, 4, 4, 4);  { added }
  dec64table: array[0..7] of Integer = (8, 8, 8, 7, 8, 9, 10, 11); { subtracted }

{ ZSTD_overlapCopy8 : copies 8 bytes from ip to op and updates op and ip where ip <= op.
  If the offset is < 8 then the offset is spread to at least 8 bytes. }
procedure ZSTD_overlapCopy8(var op: PByte; var ip: PByte; offset: size_t); {$IFDEF HAS_INLINE}inline;{$ENDIF}
var
  sub2: Integer;
begin
  if offset < 8 then
  begin
    sub2 := dec64table[offset];
    op[0] := ip[0];
    op[1] := ip[1];
    op[2] := ip[2];
    op[3] := ip[3];
    Inc(ip, dec32table[offset]);
    PU32(op + 4)^ := PU32(ip)^;
    Dec(ip, sub2);
  end
  else
    ZSTD_copy8(op, ip);
  Inc(ip, 8);
  Inc(op, 8);
end;

{ ZSTD_safecopy : copies length bytes from ip to op, no reads or writes beyond oend_w.
  ovtype: False = no overlap, True = overlap src before dst }
procedure ZSTD_safecopy(op: PByte; oend_w: PByte; ip: PByte; length: ptrdiff_t; overlapSrcBeforeDst: Boolean);
var
  diff: ptrdiff_t;
  oend: PByte;
begin
  diff := op - ip;
  oend := op + length;
  if length < 8 then
  begin
    { Handle short lengths. }
    while op < oend do
    begin
      op^ := ip^;
      Inc(op);
      Inc(ip);
    end;
    Exit;
  end;
  if overlapSrcBeforeDst then
  begin
    { Copy 8 bytes and ensure the offset >= 8 when there can be overlap. }
    ZSTD_overlapCopy8(op, ip, size_t(diff));
    Dec(length, 8);
  end;
  if oend <= oend_w then
  begin
    { No risk of overwrite. }
    if overlapSrcBeforeDst then
      ZSTD_wildcopy_overlap(op, ip, length)
    else
      ZSTD_wildcopy_noOverlap(op, ip, length);
    Exit;
  end;
  if op <= oend_w then
  begin
    { Wildcopy until we get close to the end. }
    if overlapSrcBeforeDst then
      ZSTD_wildcopy_overlap(op, ip, oend_w - op)
    else
      ZSTD_wildcopy_noOverlap(op, ip, oend_w - op);
    Inc(ip, oend_w - op);
    op := oend_w;
  end;
  { Handle the leftovers. }
  while op < oend do
  begin
    op^ := ip^;
    Inc(op);
    Inc(ip);
  end;
end;

{ ZSTD_execSequenceEnd : used near the end of the output buffer, must not write beyond oend }
function ZSTD_execSequenceEnd(op: PByte; oend: PByte; sequence: TSeq; litPtr: PByte; litLimit: PByte;
  prefixStart, virtualStart, dictEnd: PByte): size_t;
var
  oLitEnd, iLitEnd, match, oend_w: PByte;
  sequenceLength, length1: size_t;
begin
  oLitEnd := op + sequence.litLength;
  sequenceLength := sequence.litLength + sequence.matchLength;
  iLitEnd := litPtr + sequence.litLength;
  match := oLitEnd - sequence.offset;
  oend_w := oend - WILDCOPY_OVERLENGTH;

  { bounds checks : careful of address space overflow in 32-bit mode }
  if sequenceLength > size_t(oend - op) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  if sequence.litLength > size_t(litLimit - litPtr) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;

  { copy literals }
  ZSTD_safecopy(op, oend_w, litPtr, ptrdiff_t(sequence.litLength), False);
  op := oLitEnd;
  litPtr := iLitEnd;

  { copy Match }
  if sequence.offset > size_t(oLitEnd - prefixStart) then
  begin
    { offset beyond prefix }
    if sequence.offset > size_t(oLitEnd - virtualStart) then
    begin
      Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
      Exit;
    end;
    match := dictEnd - (prefixStart - match);
    if match + sequence.matchLength <= dictEnd then
    begin
      Move(match^, oLitEnd^, sequence.matchLength);
      Result := sequenceLength;
      Exit;
    end;
    { span extDict & currentPrefixSegment }
    length1 := size_t(dictEnd - match);
    Move(match^, oLitEnd^, length1);
    op := oLitEnd + length1;
    Dec(sequence.matchLength, length1);
    match := prefixStart;
  end;
  ZSTD_safecopy(op, oend_w, match, ptrdiff_t(sequence.matchLength), True);
  Result := sequenceLength;
end;

{ Hot loop. Equivalent to ZSTD_decompressSequences_body() + ZSTD_decodeSequence()
  + ZSTD_execSequence(), with the bitstream and FSE states held in local
  variables so the compiler can keep them in registers. }
function ZSTD_decompressSequences(dctx: PZSTD_DCtx; dst: Pointer; maxDstSize: size_t;
  seqStart: Pointer; seqSize: size_t; nbSeq: Integer): size_t;
var
  ip, iend, ostart, oend, oend_w, op, litPtr, litEnd, prefixStart, vBase, dictEnd: PByte;
  oLitEnd, oMatchEnd, iLitEnd, match: PByte;
  bitD: TBitDStream;
  bc: UInt64;
  bcons: U32;
  bptr, bstart, blimit: PByte;
  tLL, tML, tOF: PZSTD_seqSymbol;
  stLL, stML, stOF: size_t;
  llD, mlD, ofD: PZSTD_seqSymbol;
  rep0, rep1, rep2: size_t;
  sequence: TSeq;
  llBits, mlBits, ofBits, n: U32;
  offset, temp, oneSeqSize, lastLLSize, r, length1, matchLength: size_t;
  ll0: Boolean;
begin
  ip := PByte(seqStart);
  iend := ip + seqSize;
  ostart := PByte(dst);
  oend := ostart + maxDstSize;
  oend_w := oend - WILDCOPY_OVERLENGTH;
  op := ostart;
  litPtr := dctx^.litPtr;
  litEnd := litPtr + dctx^.litSize;
  prefixStart := dctx^.prefixStart;
  vBase := dctx^.virtualStart;
  dictEnd := dctx^.dictEnd;

  { Regen sequences }
  if nbSeq <> 0 then
  begin
    dctx^.fseEntropy := 1;
    rep0 := dctx^.entropy.rep[0];
    rep1 := dctx^.entropy.rep[1];
    rep2 := dctx^.entropy.rep[2];
    r := BIT_initDStream(bitD, ip, size_t(iend - ip));
    if ERR_isError(r) then
    begin
      Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
      Exit;
    end;
    { ZSTD_initFseState x3 }
    tLL := dctx^.LLTptr;
    tOF := dctx^.OFTptr;
    tML := dctx^.MLTptr;
    stLL := size_t(BIT_readBits(bitD, tLL^.baseValue));
    BIT_reloadDStream(bitD);
    stOF := size_t(BIT_readBits(bitD, tOF^.baseValue));
    BIT_reloadDStream(bitD);
    stML := size_t(BIT_readBits(bitD, tML^.baseValue));
    BIT_reloadDStream(bitD);
    Inc(tLL);
    Inc(tOF);
    Inc(tML);

    bc := bitD.bitContainer;
    bcons := bitD.bitsConsumed;
    bptr := bitD.ptr;
    bstart := bitD.start;
    blimit := bitD.limitPtr;

    while nbSeq > 0 do
    begin
      { ---- ZSTD_decodeSequence ---- }
      llD := tLL + stLL;
      mlD := tML + stML;
      ofD := tOF + stOF;
      sequence.matchLength := mlD^.baseValue;
      sequence.litLength := llD^.baseValue;
      llBits := llD^.nbAdditionalBits;
      mlBits := mlD^.nbAdditionalBits;
      ofBits := ofD^.nbAdditionalBits;

      if ofBits > 1 then
      begin
        offset := ofD^.baseValue + size_t((bc shl (bcons and 63)) shr ((64 - ofBits) and 63));
        Inc(bcons, ofBits);
        rep2 := rep1;
        rep1 := rep0;
        rep0 := offset;
      end
      else
      begin
        ll0 := llD^.baseValue = 0;
        if ofBits = 0 then
        begin
          if ll0 then
          begin
            offset := rep1;
            rep1 := rep0;
            rep0 := offset;
          end
          else
            offset := rep0; { rep1 := rep1 ; rep0 := rep0 }
        end
        else
        begin
          offset := ofD^.baseValue + size_t(Ord(ll0)) + size_t((bc shl (bcons and 63)) shr 63);
          Inc(bcons);
          case U32(offset) of
            1: temp := rep1;
            2: temp := rep2;
          else { 3 }
            temp := rep0 - 1;
          end;
          if temp = 0 then temp := 1; { 0 is not valid; input is corrupted; force offset to 1 }
          if offset <> 1 then rep2 := rep1;
          rep1 := rep0;
          rep0 := temp;
          offset := temp;
        end;
      end;
      sequence.offset := offset;

      if mlBits > 0 then
      begin
        Inc(sequence.matchLength, size_t((bc shl (bcons and 63)) shr ((64 - mlBits) and 63)));
        Inc(bcons, mlBits);
      end;

      if llBits + mlBits + ofBits >= 57 - (LLFSELog + MLFSELog + OffFSELog) then
      begin
        { BIT_reloadDStream }
        if (bcons <= 64) and (bptr >= blimit) then
        begin
          Dec(bptr, bcons shr 3);
          bcons := bcons and 7;
          bc := PUInt64(bptr)^;
        end
        else
        begin
          bitD.bitContainer := bc;
          bitD.bitsConsumed := bcons;
          bitD.ptr := bptr;
          BIT_reloadDStream(bitD);
          bc := bitD.bitContainer;
          bcons := bitD.bitsConsumed;
          bptr := bitD.ptr;
        end;
      end;

      if llBits > 0 then
      begin
        Inc(sequence.litLength, size_t((bc shl (bcons and 63)) shr ((64 - llBits) and 63)));
        Inc(bcons, llBits);
      end;

      if nbSeq > 1 then
      begin
        { update FSE states (not for the last sequence) }
        n := llD^.nbBits;
        stLL := llD^.nextState + size_t((bc shr ((64 - bcons - n) and 63)) and ((UInt64(1) shl n) - 1));
        Inc(bcons, n);
        n := mlD^.nbBits;
        stML := mlD^.nextState + size_t((bc shr ((64 - bcons - n) and 63)) and ((UInt64(1) shl n) - 1));
        Inc(bcons, n);
        n := ofD^.nbBits;
        stOF := ofD^.nextState + size_t((bc shr ((64 - bcons - n) and 63)) and ((UInt64(1) shl n) - 1));
        Inc(bcons, n);
        { BIT_reloadDStream }
        if (bcons <= 64) and (bptr >= blimit) then
        begin
          Dec(bptr, bcons shr 3);
          bcons := bcons and 7;
          bc := PUInt64(bptr)^;
        end
        else
        begin
          bitD.bitContainer := bc;
          bitD.bitsConsumed := bcons;
          bitD.ptr := bptr;
          BIT_reloadDStream(bitD);
          bc := bitD.bitContainer;
          bcons := bitD.bitsConsumed;
          bptr := bitD.ptr;
        end;
      end;

      { ---- ZSTD_execSequence ---- }
      oLitEnd := op + sequence.litLength;
      oMatchEnd := oLitEnd + sequence.matchLength;
      iLitEnd := litPtr + sequence.litLength;
      if (iLitEnd > litEnd) or (oMatchEnd > oend_w)
{$IFNDEF CPU64BITS}
        or (size_t(oend - op) < sequence.litLength + sequence.matchLength + WILDCOPY_OVERLENGTH)
{$ENDIF}
      then
      begin
        oneSeqSize := ZSTD_execSequenceEnd(op, oend, sequence, litPtr, litEnd, prefixStart, vBase, dictEnd);
        if ERR_isError(oneSeqSize) then
        begin
          Result := oneSeqSize;
          Exit;
        end;
        litPtr := iLitEnd;
        Inc(op, oneSeqSize);
        Dec(nbSeq);
        Continue;
      end;

      { Copy Literals }
      ZSTD_copy16(op, litPtr);
      if sequence.litLength > 16 then
        ZSTD_wildcopy_noOverlap(op + 16, litPtr + 16, ptrdiff_t(sequence.litLength) - 16);
      litPtr := iLitEnd;
      op := oLitEnd;
      match := oLitEnd - offset;
      matchLength := sequence.matchLength;

      { Copy Match }
      if offset > size_t(oLitEnd - prefixStart) then
      begin
        { offset beyond prefix -> go into extDict }
        if offset > size_t(oLitEnd - vBase) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
          Exit;
        end;
        match := dictEnd + (match - prefixStart);
        if match + matchLength <= dictEnd then
        begin
          Move(match^, oLitEnd^, matchLength);
          op := oMatchEnd;
          Dec(nbSeq);
          Continue;
        end;
        { span extDict & currentPrefixSegment }
        length1 := size_t(dictEnd - match);
        Move(match^, oLitEnd^, length1);
        op := oLitEnd + length1;
        Dec(matchLength, length1);
        match := prefixStart;
      end;

      if offset >= WILDCOPY_VECLEN then
        ZSTD_wildcopy_noOverlap(op, match, ptrdiff_t(matchLength))
      else
      begin
        { Copy 8 bytes and spread the offset to be >= 8. (ZSTD_overlapCopy8) }
        if offset < 8 then
        begin
          op[0] := match[0];
          op[1] := match[1];
          op[2] := match[2];
          op[3] := match[3];
          Inc(match, dec32table[offset]);
          PU32(op + 4)^ := PU32(match)^;
          Dec(match, dec64table[offset]);
        end
        else
          PUInt64(op)^ := PUInt64(match)^;
        Inc(match, 8);
        Inc(op, 8);
        if matchLength > 8 then
          ZSTD_wildcopy_overlap(op, match, ptrdiff_t(matchLength) - 8);
      end;
      op := oMatchEnd;
      Dec(nbSeq);
    end;

    { check if reached exact end }
    if not ((bptr = bstart) and (bcons = BIT_CONTAINER_BITS)) then
    begin
      Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
      Exit;
    end;
    { save reps for next block }
    dctx^.entropy.rep[0] := U32(rep0);
    dctx^.entropy.rep[1] := U32(rep1);
    dctx^.entropy.rep[2] := U32(rep2);
  end;

  { last literal segment }
  lastLLSize := size_t(litEnd - litPtr);
  if lastLLSize > size_t(oend - op) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  if op <> nil then
  begin
    if lastLLSize > 0 then
      Move(litPtr^, op^, lastLLSize);
    Inc(op, lastLLSize);
  end;
  Result := size_t(op - ostart);
end;

function ZSTD_decompressBlock_internal(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t;
  src: Pointer; srcSize: size_t): size_t;
var
  ip: PByte;
  litCSize, seqHSize: size_t;
  nbSeq: Integer;
begin
  ip := PByte(src);
  if srcSize > ZSTD_blockSizeMax(dctx) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;

  { Decode literals section }
  litCSize := ZSTD_decodeLiteralsBlock(dctx, src, srcSize, dst, dstCapacity);
  if ERR_isError(litCSize) then
  begin
    Result := litCSize;
    Exit;
  end;
  Inc(ip, litCSize);
  Dec(srcSize, litCSize);

  { Build Decoding Tables }
  seqHSize := ZSTD_decodeSeqHeaders(dctx, nbSeq, ip, srcSize);
  if ERR_isError(seqHSize) then
  begin
    Result := seqHSize;
    Exit;
  end;
  Inc(ip, seqHSize);
  Dec(srcSize, seqHSize);

  if ((dst = nil) or (dstCapacity = 0)) and (nbSeq > 0) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;

  dctx^.ddictIsCold := 0;
  Result := ZSTD_decompressSequences(dctx, dst, dstCapacity, ip, srcSize, nbSeq);
end;

procedure ZSTD_checkContinuity(dctx: PZSTD_DCtx; dst: Pointer; dstSize: size_t);
begin
  if (PByte(dst) <> dctx^.previousDstEnd) and (dstSize > 0) then
  begin
    { not contiguous }
    dctx^.dictEnd := dctx^.previousDstEnd;
    dctx^.virtualStart := PByte(dst) - (dctx^.previousDstEnd - dctx^.prefixStart);
    dctx^.prefixStart := PByte(dst);
    dctx^.previousDstEnd := PByte(dst);
  end;
end;

function ZSTD_decompressBlock(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;
var
  dSize: size_t;
begin
  dctx^.isFrameDecompression := 0;
  ZSTD_checkContinuity(dctx, dst, dstCapacity);
  dSize := ZSTD_decompressBlock_internal(dctx, dst, dstCapacity, src, srcSize);
  if ERR_isError(dSize) then
  begin
    Result := dSize;
    Exit;
  end;
  dctx^.previousDstEnd := PByte(dst) + dSize;
  Result := dSize;
end;

{ ======================================================================
  DCtx management
  ====================================================================== }

procedure ZSTD_DCtx_resetParameters(dctx: PZSTD_DCtx);
begin
  dctx^.format := ZSTD_f_zstd1;
  dctx^.maxWindowSize := ZSTD_MAXWINDOWSIZE_DEFAULT;
  dctx^.outBufferMode := ZSTD_bm_buffered;
  dctx^.forceIgnoreChecksum := 0;
  dctx^.maxBlockSizeParam := 0;
end;

procedure ZSTD_initDCtx_internal(dctx: PZSTD_DCtx);
begin
  dctx^.ddict := nil;
  dctx^.ddictLocal := nil;
  dctx^.dictEnd := nil;
  dctx^.ddictIsCold := 0;
  dctx^.dictUses := ZSTD_dont_use;
  dctx^.inBuff := nil;
  dctx^.inBuffSize := 0;
  dctx^.outBuffSize := 0;
  dctx^.streamStage := zdss_init;
  dctx^.noForwardProgress := 0;
  dctx^.oversizedDuration := 0;
  dctx^.isFrameDecompression := 1;
  ZSTD_DCtx_resetParameters(dctx);
end;

function ZSTD_createDCtx: PZSTD_DCtx;
begin
  GetMem(Result, SizeOf(TZSTD_DCtx));
  if Result = nil then Exit;
  FillChar(Result^, SizeOf(TZSTD_DCtx) - SizeOf(Result^.litBuffer), 0);
  ZSTD_initDCtx_internal(Result);
end;

procedure ZSTD_clearDict(dctx: PZSTD_DCtx);
begin
  ZSTD_freeDDict(dctx^.ddictLocal);
  dctx^.ddictLocal := nil;
  dctx^.ddict := nil;
  dctx^.dictUses := ZSTD_dont_use;
end;

function ZSTD_freeDCtx(dctx: PZSTD_DCtx): size_t;
begin
  Result := 0;
  if dctx = nil then Exit;
  ZSTD_clearDict(dctx);
  if dctx^.inBuff <> nil then
    FreeMem(dctx^.inBuff);
  dctx^.inBuff := nil;
  FreeMem(dctx);
end;

function ZSTD_sizeof_DCtx(dctx: PZSTD_DCtx): size_t;
begin
  if dctx = nil then
  begin
    Result := 0;
    Exit;
  end;
  Result := SizeOf(TZSTD_DCtx) + ZSTD_sizeof_DDict(dctx^.ddictLocal) + dctx^.inBuffSize + dctx^.outBuffSize;
end;

function ZSTD_estimateDCtxSize: size_t;
begin
  Result := SizeOf(TZSTD_DCtx);
end;

procedure ZSTD_copyDCtx(dstDCtx, srcDCtx: PZSTD_DCtx);
var
  toCopy: size_t;
begin
  { no need to copy workspace }
  toCopy := size_t(PByte(@dstDCtx^.inBuff) - PByte(dstDCtx));
  Move(srcDCtx^, dstDCtx^, toCopy);
end;

{ ======================================================================
  Frame header
  ====================================================================== }

function ZSTD_isFrame(buffer: Pointer; size: size_t): U32;
var
  magic: U32;
begin
  Result := 0;
  if size < ZSTD_FRAMEIDSIZE then Exit;
  magic := MEM_readLE32(buffer);
  if magic = ZSTD_MAGICNUMBER then Result := 1
  else if (magic and ZSTD_MAGIC_SKIPPABLE_MASK) = ZSTD_MAGIC_SKIPPABLE_START then Result := 1;
end;

function ZSTD_isSkippableFrame(buffer: Pointer; size: size_t): U32;
begin
  Result := 0;
  if size < ZSTD_FRAMEIDSIZE then Exit;
  if (MEM_readLE32(buffer) and ZSTD_MAGIC_SKIPPABLE_MASK) = ZSTD_MAGIC_SKIPPABLE_START then Result := 1;
end;

function ZSTD_frameHeaderSize_internal(src: Pointer; srcSize: size_t; format: Integer): size_t;
var
  minInputSize: size_t;
  fhd: Byte;
  dictID, singleSegment, fcsId: U32;
begin
  minInputSize := ZSTD_startingInputLength(format);
  if srcSize < minInputSize then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  fhd := PByte(src)[minInputSize - 1];
  dictID := fhd and 3;
  singleSegment := (fhd shr 5) and 1;
  fcsId := fhd shr 6;
  Result := minInputSize + size_t(singleSegment xor 1) + ZSTD_did_fieldSize[dictID] + ZSTD_fcs_fieldSize[fcsId];
  if (singleSegment <> 0) and (fcsId = 0) then Inc(Result);
end;

function ZSTD_frameHeaderSize(src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_frameHeaderSize_internal(src, srcSize, ZSTD_f_zstd1);
end;

function ZSTD_getFrameHeader_advanced(var zfh: TZSTD_FrameHeader; src: Pointer; srcSize: size_t; format: Integer): size_t;
var
  ip: PByte;
  minInputSize, fhsize, toCopy, pos: size_t;
  hbuf: array[0..3] of Byte;
  fhdByte, wlByte: Byte;
  dictIDSizeCode, checksumFlag, singleSegment, fcsID, windowLog, dictID: U32;
  windowSize, frameContentSize: UInt64;
begin
  ip := PByte(src);
  minInputSize := ZSTD_startingInputLength(format);

  if (srcSize > 0) and (src = nil) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_GENERIC);
    Exit;
  end;
  if srcSize < minInputSize then
  begin
    if (srcSize > 0) and (format <> ZSTD_f_zstd1_magicless) then
    begin
      { when receiving less than minInputSize bytes, check that the first few bytes match a frame magic }
      toCopy := ZSTD_MIN(4, srcSize);
      MEM_writeLE32(@hbuf[0], ZSTD_MAGICNUMBER);
      Move(src^, hbuf[0], toCopy);
      if MEM_readLE32(@hbuf[0]) <> ZSTD_MAGICNUMBER then
      begin
        { not a zstd frame : let's check if it's a skippable frame }
        MEM_writeLE32(@hbuf[0], ZSTD_MAGIC_SKIPPABLE_START);
        Move(src^, hbuf[0], toCopy);
        if (MEM_readLE32(@hbuf[0]) and ZSTD_MAGIC_SKIPPABLE_MASK) <> ZSTD_MAGIC_SKIPPABLE_START then
        begin
          Result := ZSTD_ERROR(ZSTD_error_prefix_unknown);
          Exit;
        end;
      end;
    end;
    Result := minInputSize;
    Exit;
  end;

  FillChar(zfh, SizeOf(zfh), 0);
  if (format <> ZSTD_f_zstd1_magicless) and (MEM_readLE32(src) <> ZSTD_MAGICNUMBER) then
  begin
    if (MEM_readLE32(src) and ZSTD_MAGIC_SKIPPABLE_MASK) = ZSTD_MAGIC_SKIPPABLE_START then
    begin
      { skippable frame }
      if srcSize < ZSTD_SKIPPABLEHEADERSIZE then
      begin
        Result := ZSTD_SKIPPABLEHEADERSIZE; { magic number + frame length }
        Exit;
      end;
      FillChar(zfh, SizeOf(zfh), 0);
      zfh.frameType := ZSTD_skippableFrame;
      zfh.dictID := MEM_readLE32(src) - ZSTD_MAGIC_SKIPPABLE_START;
      zfh.headerSize := ZSTD_SKIPPABLEHEADERSIZE;
      zfh.frameContentSize := MEM_readLE32(PByte(src) + ZSTD_FRAMEIDSIZE);
      Result := 0;
      Exit;
    end;
    Result := ZSTD_ERROR(ZSTD_error_prefix_unknown);
    Exit;
  end;

  { ensure there is enough srcSize to fully read/decode frame header }
  fhsize := ZSTD_frameHeaderSize_internal(src, srcSize, format);
  if srcSize < fhsize then
  begin
    Result := fhsize;
    Exit;
  end;
  zfh.headerSize := U32(fhsize);

  fhdByte := ip[minInputSize - 1];
  pos := minInputSize;
  dictIDSizeCode := fhdByte and 3;
  checksumFlag := (fhdByte shr 2) and 1;
  singleSegment := (fhdByte shr 5) and 1;
  fcsID := fhdByte shr 6;
  windowSize := 0;
  dictID := 0;
  frameContentSize := ZSTD_CONTENTSIZE_UNKNOWN;
  if (fhdByte and $08) <> 0 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_frameParameter_unsupported); { reserved bits, must be zero }
    Exit;
  end;

  if singleSegment = 0 then
  begin
    wlByte := ip[pos];
    Inc(pos);
    windowLog := (wlByte shr 3) + ZSTD_WINDOWLOG_ABSOLUTEMIN;
    if windowLog > ZSTD_WINDOWLOG_MAX then
    begin
      Result := ZSTD_ERROR(ZSTD_error_frameParameter_windowTooLarge);
      Exit;
    end;
    windowSize := UInt64(1) shl windowLog;
    Inc(windowSize, (windowSize shr 3) * (wlByte and 7));
  end;
  case dictIDSizeCode of
    1: begin dictID := ip[pos]; Inc(pos); end;
    2: begin dictID := MEM_readLE16(ip + pos); Inc(pos, 2); end;
    3: begin dictID := MEM_readLE32(ip + pos); Inc(pos, 4); end;
  end;
  case fcsID of
    0: if singleSegment <> 0 then frameContentSize := ip[pos];
    1: frameContentSize := UInt64(MEM_readLE16(ip + pos)) + 256;
    2: frameContentSize := MEM_readLE32(ip + pos);
    3: frameContentSize := MEM_readLE64(ip + pos);
  end;
  if singleSegment <> 0 then windowSize := frameContentSize;

  zfh.frameType := ZSTD_frame;
  zfh.frameContentSize := frameContentSize;
  zfh.windowSize := windowSize;
  if windowSize < ZSTD_BLOCKSIZE_MAX then
    zfh.blockSizeMax := U32(windowSize)
  else
    zfh.blockSizeMax := ZSTD_BLOCKSIZE_MAX;
  zfh.dictID := dictID;
  zfh.checksumFlag := checksumFlag;
  Result := 0;
end;

function ZSTD_getFrameHeader(var zfh: TZSTD_FrameHeader; src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_getFrameHeader_advanced(zfh, src, srcSize, ZSTD_f_zstd1);
end;

function ZSTD_getFrameContentSize(src: Pointer; srcSize: size_t): UInt64;
var
  zfh: TZSTD_FrameHeader;
begin
  if ZSTD_getFrameHeader(zfh, src, srcSize) <> 0 then
  begin
    Result := ZSTD_CONTENTSIZE_ERROR;
    Exit;
  end;
  if zfh.frameType = ZSTD_skippableFrame then
    Result := 0
  else
    Result := zfh.frameContentSize;
end;

function readSkippableFrameSize(src: Pointer; srcSize: size_t): size_t;
var
  sizeU32: U32;
  skippableSize: size_t;
begin
  if srcSize < ZSTD_SKIPPABLEHEADERSIZE then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  sizeU32 := MEM_readLE32(PByte(src) + ZSTD_FRAMEIDSIZE);
  if U32(sizeU32 + ZSTD_SKIPPABLEHEADERSIZE) < sizeU32 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_frameParameter_unsupported);
    Exit;
  end;
  skippableSize := ZSTD_SKIPPABLEHEADERSIZE + size_t(sizeU32);
  if skippableSize > srcSize then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  Result := skippableSize;
end;

function ZSTD_readSkippableFrame(dst: Pointer; dstCapacity: size_t; magicVariant: PU32; src: Pointer; srcSize: size_t): size_t;
var
  magicNumber: U32;
  skippableFrameSize, skippableContentSize: size_t;
begin
  if srcSize < ZSTD_SKIPPABLEHEADERSIZE then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  magicNumber := MEM_readLE32(src);
  skippableFrameSize := readSkippableFrameSize(src, srcSize);
  if ZSTD_isSkippableFrame(src, srcSize) = 0 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_frameParameter_unsupported);
    Exit;
  end;
  if ERR_isError(skippableFrameSize) or (skippableFrameSize < ZSTD_SKIPPABLEHEADERSIZE) or (skippableFrameSize > srcSize) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  skippableContentSize := skippableFrameSize - ZSTD_SKIPPABLEHEADERSIZE;
  if skippableContentSize > dstCapacity then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  if (skippableContentSize > 0) and (dst <> nil) then
    Move((PByte(src) + ZSTD_SKIPPABLEHEADERSIZE)^, dst^, skippableContentSize);
  if magicVariant <> nil then
    magicVariant^ := magicNumber - ZSTD_MAGIC_SKIPPABLE_START;
  Result := skippableContentSize;
end;

type
  TZSTD_frameSizeInfo = record
    nbBlocks: size_t;
    compressedSize: size_t;
    decompressedBound: UInt64;
  end;

function ZSTD_errorFrameSizeInfo(ret: size_t): TZSTD_frameSizeInfo;
begin
  Result.nbBlocks := 0;
  Result.compressedSize := ret;
  Result.decompressedBound := ZSTD_CONTENTSIZE_ERROR;
end;

function ZSTD_findFrameSizeInfo(src: Pointer; srcSize: size_t; format: Integer): TZSTD_frameSizeInfo;
var
  ip, ipstart: PByte;
  remainingSize, nbBlocks, ret, cBlockSize: size_t;
  zfh: TZSTD_FrameHeader;
  bp: TblockProperties;
begin
  FillChar(Result, SizeOf(Result), 0);
  if (format = ZSTD_f_zstd1) and (srcSize >= ZSTD_SKIPPABLEHEADERSIZE)
    and ((MEM_readLE32(src) and ZSTD_MAGIC_SKIPPABLE_MASK) = ZSTD_MAGIC_SKIPPABLE_START) then
  begin
    Result.compressedSize := readSkippableFrameSize(src, srcSize);
    Exit;
  end;

  ip := PByte(src);
  ipstart := ip;
  remainingSize := srcSize;
  nbBlocks := 0;

  { Extract Frame Header }
  ret := ZSTD_getFrameHeader_advanced(zfh, src, srcSize, format);
  if ERR_isError(ret) then
  begin
    Result := ZSTD_errorFrameSizeInfo(ret);
    Exit;
  end;
  if ret > 0 then
  begin
    Result := ZSTD_errorFrameSizeInfo(ZSTD_ERROR(ZSTD_error_srcSize_wrong));
    Exit;
  end;
  Inc(ip, zfh.headerSize);
  Dec(remainingSize, zfh.headerSize);

  { Iterate over each block }
  while True do
  begin
    cBlockSize := ZSTD_getcBlockSize(ip, remainingSize, bp);
    if ERR_isError(cBlockSize) then
    begin
      Result := ZSTD_errorFrameSizeInfo(cBlockSize);
      Exit;
    end;
    if ZSTD_BLOCKHEADERSIZE + cBlockSize > remainingSize then
    begin
      Result := ZSTD_errorFrameSizeInfo(ZSTD_ERROR(ZSTD_error_srcSize_wrong));
      Exit;
    end;
    Inc(ip, ZSTD_BLOCKHEADERSIZE + cBlockSize);
    Dec(remainingSize, ZSTD_BLOCKHEADERSIZE + cBlockSize);
    Inc(nbBlocks);
    if bp.lastBlock <> 0 then Break;
  end;

  { Final frame content checksum }
  if zfh.checksumFlag <> 0 then
  begin
    if remainingSize < 4 then
    begin
      Result := ZSTD_errorFrameSizeInfo(ZSTD_ERROR(ZSTD_error_srcSize_wrong));
      Exit;
    end;
    Inc(ip, 4);
  end;

  Result.nbBlocks := nbBlocks;
  Result.compressedSize := size_t(ip - ipstart);
  if zfh.frameContentSize <> ZSTD_CONTENTSIZE_UNKNOWN then
    Result.decompressedBound := zfh.frameContentSize
  else
    Result.decompressedBound := UInt64(nbBlocks) * zfh.blockSizeMax;
end;

function ZSTD_findFrameCompressedSize_advanced(src: Pointer; srcSize: size_t; format: Integer): size_t;
begin
  Result := ZSTD_findFrameSizeInfo(src, srcSize, format).compressedSize;
end;

function ZSTD_findFrameCompressedSize(src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_findFrameCompressedSize_advanced(src, srcSize, ZSTD_f_zstd1);
end;

function ZSTD_findDecompressedSize(src: Pointer; srcSize: size_t): UInt64;
var
  totalDstSize, fcs: UInt64;
  magicNumber: U32;
  skippableSize, frameSrcSize: size_t;
begin
  totalDstSize := 0;
  while srcSize >= ZSTD_startingInputLength(ZSTD_f_zstd1) do
  begin
    magicNumber := MEM_readLE32(src);
    if (magicNumber and ZSTD_MAGIC_SKIPPABLE_MASK) = ZSTD_MAGIC_SKIPPABLE_START then
    begin
      skippableSize := readSkippableFrameSize(src, srcSize);
      if ERR_isError(skippableSize) then
      begin
        Result := ZSTD_CONTENTSIZE_ERROR;
        Exit;
      end;
      src := PByte(src) + skippableSize;
      Dec(srcSize, skippableSize);
      Continue;
    end;
    fcs := ZSTD_getFrameContentSize(src, srcSize);
    if fcs >= ZSTD_CONTENTSIZE_ERROR then
    begin
      Result := fcs;
      Exit;
    end;
    if totalDstSize + fcs < totalDstSize then
    begin
      Result := ZSTD_CONTENTSIZE_ERROR; { check for overflow }
      Exit;
    end;
    Inc(totalDstSize, fcs);
    frameSrcSize := ZSTD_findFrameCompressedSize(src, srcSize);
    if ERR_isError(frameSrcSize) then
    begin
      Result := ZSTD_CONTENTSIZE_ERROR;
      Exit;
    end;
    src := PByte(src) + frameSrcSize;
    Dec(srcSize, frameSrcSize);
  end;
  if srcSize <> 0 then
    Result := ZSTD_CONTENTSIZE_ERROR
  else
    Result := totalDstSize;
end;

function ZSTD_getDecompressedSize(src: Pointer; srcSize: size_t): UInt64;
var
  ret: UInt64;
begin
  ret := ZSTD_getFrameContentSize(src, srcSize);
  if ret >= ZSTD_CONTENTSIZE_ERROR then Result := 0 else Result := ret;
end;

function ZSTD_decompressBound(src: Pointer; srcSize: size_t): UInt64;
var
  info: TZSTD_frameSizeInfo;
begin
  Result := 0;
  while srcSize > 0 do
  begin
    info := ZSTD_findFrameSizeInfo(src, srcSize, ZSTD_f_zstd1);
    if ERR_isError(info.compressedSize) or (info.decompressedBound = ZSTD_CONTENTSIZE_ERROR) then
    begin
      Result := ZSTD_CONTENTSIZE_ERROR;
      Exit;
    end;
    src := PByte(src) + info.compressedSize;
    Dec(srcSize, info.compressedSize);
    Inc(Result, info.decompressedBound);
  end;
end;

{ ZSTD_decodeFrameHeader : srcSize must be the size provided by ZSTD_frameHeaderSize() }
function ZSTD_decodeFrameHeader(dctx: PZSTD_DCtx; src: Pointer; headerSize: size_t): size_t;
var
  r: size_t;
begin
  r := ZSTD_getFrameHeader_advanced(dctx^.fParams, src, headerSize, dctx^.format);
  if ERR_isError(r) then
  begin
    Result := r;
    Exit;
  end;
  if r > 0 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong); { headerSize too small }
    Exit;
  end;
  if (dctx^.fParams.dictID <> 0) and (dctx^.dictID <> dctx^.fParams.dictID) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dictionary_wrong);
    Exit;
  end;
  if (dctx^.fParams.checksumFlag <> 0) and (dctx^.forceIgnoreChecksum = 0) then
    dctx^.validateChecksum := 1
  else
    dctx^.validateChecksum := 0;
  if dctx^.validateChecksum <> 0 then
    XXH64_reset(dctx^.xxhState, 0);
  Inc(dctx^.processedCSize, headerSize);
  Result := 0;
end;

{ ======================================================================
  Frame decoding
  ====================================================================== }

function ZSTD_insertBlock(dctx: PZSTD_DCtx; blockStart: Pointer; blockSize: size_t): size_t;
begin
  ZSTD_checkContinuity(dctx, blockStart, blockSize);
  dctx^.previousDstEnd := PByte(blockStart) + blockSize;
  Result := blockSize;
end;

function ZSTD_copyRawBlock(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;
begin
  if srcSize > dstCapacity then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  if dst = nil then
  begin
    if srcSize = 0 then Result := 0
    else Result := ZSTD_ERROR(ZSTD_error_dstBuffer_null);
    Exit;
  end;
  if srcSize > 0 then
    Move(src^, dst^, srcSize);
  Result := srcSize;
end;

function ZSTD_setRleBlock(dst: Pointer; dstCapacity: size_t; b: Byte; regenSize: size_t): size_t;
begin
  if regenSize > dstCapacity then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  if dst = nil then
  begin
    if regenSize = 0 then Result := 0
    else Result := ZSTD_ERROR(ZSTD_error_dstBuffer_null);
    Exit;
  end;
  FillChar(dst^, regenSize, b);
  Result := regenSize;
end;

{ ZSTD_decompressFrame : @dctx must be properly initialized; will update *srcPtr and *srcSizePtr }
function ZSTD_decompressFrame(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t;
  var srcPtr: Pointer; var srcSizePtr: size_t): size_t;
var
  istart, ip, ostart, oend, op, oBlockEnd: PByte;
  remainingSrcSize, frameHeaderSize, r, decodedSize, cBlockSize: size_t;
  bp: TblockProperties;
  checkCalc, checkRead: U32;
begin
  istart := PByte(srcPtr);
  ip := istart;
  ostart := PByte(dst);
  if dstCapacity <> 0 then oend := ostart + dstCapacity else oend := ostart;
  op := ostart;
  remainingSrcSize := srcSizePtr;

  { check }
  if remainingSrcSize < ZSTD_frameHeaderSizeMin(dctx^.format) + ZSTD_BLOCKHEADERSIZE then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;

  { Frame Header }
  frameHeaderSize := ZSTD_frameHeaderSize_internal(ip, ZSTD_startingInputLength(dctx^.format), dctx^.format);
  if ERR_isError(frameHeaderSize) then
  begin
    Result := frameHeaderSize;
    Exit;
  end;
  if remainingSrcSize < frameHeaderSize + ZSTD_BLOCKHEADERSIZE then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  r := ZSTD_decodeFrameHeader(dctx, ip, frameHeaderSize);
  if ERR_isError(r) then
  begin
    Result := r;
    Exit;
  end;
  Inc(ip, frameHeaderSize);
  Dec(remainingSrcSize, frameHeaderSize);

  { Shrink the blockSizeMax if enabled }
  if dctx^.maxBlockSizeParam <> 0 then
    dctx^.fParams.blockSizeMax := U32(ZSTD_MIN(dctx^.fParams.blockSizeMax, U32(dctx^.maxBlockSizeParam)));

  { Loop on each block }
  while True do
  begin
    oBlockEnd := oend;
    cBlockSize := ZSTD_getcBlockSize(ip, remainingSrcSize, bp);
    if ERR_isError(cBlockSize) then
    begin
      Result := cBlockSize;
      Exit;
    end;
    Inc(ip, ZSTD_BLOCKHEADERSIZE);
    Dec(remainingSrcSize, ZSTD_BLOCKHEADERSIZE);
    if cBlockSize > remainingSrcSize then
    begin
      Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
      Exit;
    end;

    if (ip >= op) and (ip < oBlockEnd) then
      { We are decompressing in-place. Limit the output pointer so that we
        don't overwrite the block that we are currently reading. }
      oBlockEnd := op + (ip - op);

    case bp.blockType of
      bt_compressed:
        decodedSize := ZSTD_decompressBlock_internal(dctx, op, size_t(oBlockEnd - op), ip, cBlockSize);
      bt_raw:
        { Use oend instead of oBlockEnd because this function is safe to overlap. It uses memmove. }
        decodedSize := ZSTD_copyRawBlock(op, size_t(oend - op), ip, cBlockSize);
      bt_rle:
        decodedSize := ZSTD_setRleBlock(op, size_t(oBlockEnd - op), ip^, bp.origSize);
    else
      Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
      Exit;
    end;
    if ERR_isError(decodedSize) then
    begin
      Result := decodedSize;
      Exit;
    end;
    if dctx^.validateChecksum <> 0 then
      XXH64_update(dctx^.xxhState, op, decodedSize);
    if decodedSize <> 0 then
      Inc(op, decodedSize);
    Inc(ip, cBlockSize);
    Dec(remainingSrcSize, cBlockSize);
    if bp.lastBlock <> 0 then Break;
  end;

  if dctx^.fParams.frameContentSize <> ZSTD_CONTENTSIZE_UNKNOWN then
    if UInt64(op - ostart) <> dctx^.fParams.frameContentSize then
    begin
      Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
      Exit;
    end;

  if dctx^.fParams.checksumFlag <> 0 then
  begin
    { Frame content checksum verification }
    if remainingSrcSize < 4 then
    begin
      Result := ZSTD_ERROR(ZSTD_error_checksum_wrong);
      Exit;
    end;
    if dctx^.forceIgnoreChecksum = 0 then
    begin
      checkCalc := U32(XXH64_digest(dctx^.xxhState));
      checkRead := MEM_readLE32(ip);
      if checkRead <> checkCalc then
      begin
        Result := ZSTD_ERROR(ZSTD_error_checksum_wrong);
        Exit;
      end;
    end;
    Inc(ip, 4);
    Dec(remainingSrcSize, 4);
  end;

  { Allow caller to get size read }
  srcPtr := ip;
  srcSizePtr := remainingSrcSize;
  Result := size_t(op - ostart);
end;

function ZSTD_decompressMultiFrame(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t;
  src: Pointer; srcSize: size_t; dict: Pointer; dictSize: size_t; ddict: PZSTD_DDict): size_t;
var
  dststart: Pointer;
  moreThan1Frame: Boolean;
  magicNumber: U32;
  skippableSize, r, res: size_t;
begin
  dststart := dst;
  moreThan1Frame := False;

  if ddict <> nil then
  begin
    dict := ZSTD_DDict_dictContent(ddict);
    dictSize := ZSTD_DDict_dictSize(ddict);
  end;

  while srcSize >= ZSTD_startingInputLength(dctx^.format) do
  begin
    if (dctx^.format = ZSTD_f_zstd1) and (srcSize >= 4) then
    begin
      magicNumber := MEM_readLE32(src);
      if (magicNumber and ZSTD_MAGIC_SKIPPABLE_MASK) = ZSTD_MAGIC_SKIPPABLE_START then
      begin
        { skippable frame detected : skip it }
        skippableSize := readSkippableFrameSize(src, srcSize);
        if ERR_isError(skippableSize) then
        begin
          Result := skippableSize;
          Exit;
        end;
        src := PByte(src) + skippableSize;
        Dec(srcSize, skippableSize);
        Continue; { check next frame }
      end;
    end;

    if ddict <> nil then
      { we were called from ZSTD_decompress_usingDDict }
      r := ZSTD_decompressBegin_usingDDict(dctx, ddict)
    else
      { this will initialize correctly with no dict if dict == NULL }
      r := ZSTD_decompressBegin_usingDict(dctx, dict, dictSize);
    if ERR_isError(r) then
    begin
      Result := r;
      Exit;
    end;
    ZSTD_checkContinuity(dctx, dst, dstCapacity);

    res := ZSTD_decompressFrame(dctx, dst, dstCapacity, src, srcSize);
    if (ERR_getErrorCode(res) = ZSTD_error_prefix_unknown) and moreThan1Frame then
    begin
      { at least one frame successfully completed, but following bytes are garbage }
      Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
      Exit;
    end;
    if ERR_isError(res) then
    begin
      Result := res;
      Exit;
    end;
    if res <> 0 then
      dst := PByte(dst) + res;
    Dec(dstCapacity, res);
    moreThan1Frame := True;
  end;

  if srcSize <> 0 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong); { input not entirely consumed }
    Exit;
  end;
  Result := size_t(PByte(dst) - PByte(dststart));
end;

function ZSTD_decompress_usingDict(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t;
  src: Pointer; srcSize: size_t; dict: Pointer; dictSize: size_t): size_t;
begin
  Result := ZSTD_decompressMultiFrame(dctx, dst, dstCapacity, src, srcSize, dict, dictSize, nil);
end;

function ZSTD_getDDict(dctx: PZSTD_DCtx): PZSTD_DDict;
begin
  case dctx^.dictUses of
    ZSTD_use_indefinitely:
      Result := dctx^.ddict;
    ZSTD_use_once:
      begin
        dctx^.dictUses := ZSTD_dont_use;
        Result := dctx^.ddict;
      end;
  else { ZSTD_dont_use }
    ZSTD_clearDict(dctx);
    Result := nil;
  end;
end;

function ZSTD_decompressDCtx(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_decompress_usingDDict(dctx, dst, dstCapacity, src, srcSize, ZSTD_getDDict(dctx));
end;

function ZSTD_decompress(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;
var
  dctx: PZSTD_DCtx;
begin
  dctx := ZSTD_createDCtx;
  if dctx = nil then
  begin
    Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;
  Result := ZSTD_decompressDCtx(dctx, dst, dstCapacity, src, srcSize);
  ZSTD_freeDCtx(dctx);
end;

{ ======================================================================
  Advanced streaming decompression API (buffer-less)
  ====================================================================== }

function ZSTD_nextSrcSizeToDecompress(dctx: PZSTD_DCtx): size_t;
begin
  Result := dctx^.expected;
end;

{ Similar to ZSTD_nextSrcSizeToDecompress(), but when a block input can be streamed, we allow
  taking a partial block as the input. }
function ZSTD_nextSrcSizeToDecompressWithInputSize(dctx: PZSTD_DCtx; inputSize: size_t): size_t;
begin
  if not ((dctx^.stage = ZSTDds_decompressBlock) or (dctx^.stage = ZSTDds_decompressLastBlock)) then
  begin
    Result := dctx^.expected;
    Exit;
  end;
  if dctx^.bType <> bt_raw then
  begin
    Result := dctx^.expected;
    Exit;
  end;
  { BOUNDED(1, inputSize, dctx->expected) }
  Result := inputSize;
  if Result < 1 then Result := 1;
  if Result > dctx^.expected then Result := dctx^.expected;
end;

function ZSTD_isSkipFrame(dctx: PZSTD_DCtx): Boolean; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  Result := dctx^.stage = ZSTDds_skipFrame;
end;

function ZSTD_nextInputTypeIsBlock(dctx: PZSTD_DCtx): Boolean;
begin
  Result := dctx^.stage = ZSTDds_decompressBlock;
end;

function ZSTD_decompressContinue(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;
var
  r, cBlockSize, rSize: size_t;
  bp: TblockProperties;
  h32, check32: U32;
begin
  { Sanity check }
  if srcSize <> ZSTD_nextSrcSizeToDecompressWithInputSize(dctx, srcSize) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  ZSTD_checkContinuity(dctx, dst, dstCapacity);
  Inc(dctx^.processedCSize, srcSize);

  case dctx^.stage of
    ZSTDds_getFrameHeaderSize:
      begin
        if dctx^.format = ZSTD_f_zstd1 then
        begin
          if (MEM_readLE32(src) and ZSTD_MAGIC_SKIPPABLE_MASK) = ZSTD_MAGIC_SKIPPABLE_START then
          begin
            { skippable frame }
            Move(src^, dctx^.headerBuffer[0], srcSize);
            dctx^.expected := ZSTD_SKIPPABLEHEADERSIZE - srcSize; { remaining to load to get full skippable frame header }
            dctx^.stage := ZSTDds_decodeSkippableHeader;
            Result := 0;
            Exit;
          end;
        end;
        dctx^.headerSize := ZSTD_frameHeaderSize_internal(src, srcSize, dctx^.format);
        if ERR_isError(dctx^.headerSize) then
        begin
          Result := dctx^.headerSize;
          Exit;
        end;
        Move(src^, dctx^.headerBuffer[0], srcSize);
        dctx^.expected := dctx^.headerSize - srcSize;
        dctx^.stage := ZSTDds_decodeFrameHeader;
        Result := 0;
      end;

    ZSTDds_decodeFrameHeader:
      begin
        Move(src^, dctx^.headerBuffer[dctx^.headerSize - srcSize], srcSize);
        r := ZSTD_decodeFrameHeader(dctx, @dctx^.headerBuffer[0], dctx^.headerSize);
        if ERR_isError(r) then
        begin
          Result := r;
          Exit;
        end;
        dctx^.expected := ZSTD_BLOCKHEADERSIZE;
        dctx^.stage := ZSTDds_decodeBlockHeader;
        Result := 0;
      end;

    ZSTDds_decodeBlockHeader:
      begin
        cBlockSize := ZSTD_getcBlockSize(src, ZSTD_BLOCKHEADERSIZE, bp);
        if ERR_isError(cBlockSize) then
        begin
          Result := cBlockSize;
          Exit;
        end;
        if cBlockSize > dctx^.fParams.blockSizeMax then
        begin
          Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
          Exit;
        end;
        dctx^.expected := cBlockSize;
        dctx^.bType := bp.blockType;
        dctx^.rleSize := bp.origSize;
        if cBlockSize <> 0 then
        begin
          if bp.lastBlock <> 0 then
            dctx^.stage := ZSTDds_decompressLastBlock
          else
            dctx^.stage := ZSTDds_decompressBlock;
          Result := 0;
          Exit;
        end;
        { empty block }
        if bp.lastBlock <> 0 then
        begin
          if dctx^.fParams.checksumFlag <> 0 then
          begin
            dctx^.expected := 4;
            dctx^.stage := ZSTDds_checkChecksum;
          end
          else
          begin
            dctx^.expected := 0; { end of frame }
            dctx^.stage := ZSTDds_getFrameHeaderSize;
          end;
        end
        else
        begin
          dctx^.expected := ZSTD_BLOCKHEADERSIZE; { jump to next header }
          dctx^.stage := ZSTDds_decodeBlockHeader;
        end;
        Result := 0;
      end;

    ZSTDds_decompressLastBlock, ZSTDds_decompressBlock:
      begin
        case dctx^.bType of
          bt_compressed:
            begin
              rSize := ZSTD_decompressBlock_internal(dctx, dst, dstCapacity, src, srcSize);
              dctx^.expected := 0; { Streaming not supported }
            end;
          bt_raw:
            begin
              rSize := ZSTD_copyRawBlock(dst, dstCapacity, src, srcSize);
              if ERR_isError(rSize) then
              begin
                Result := rSize;
                Exit;
              end;
              Dec(dctx^.expected, rSize);
            end;
          bt_rle:
            begin
              rSize := ZSTD_setRleBlock(dst, dstCapacity, PByte(src)^, dctx^.rleSize);
              dctx^.expected := 0; { Streaming not supported }
            end;
        else
          Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
          Exit;
        end;
        if ERR_isError(rSize) then
        begin
          Result := rSize;
          Exit;
        end;
        if rSize > dctx^.fParams.blockSizeMax then
        begin
          Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
          Exit;
        end;
        Inc(dctx^.decodedSize, rSize);
        if dctx^.validateChecksum <> 0 then
          XXH64_update(dctx^.xxhState, dst, rSize);
        dctx^.previousDstEnd := PByte(dst) + rSize;

        { Stay on the same stage until we are finished streaming the block. }
        if dctx^.expected > 0 then
        begin
          Result := rSize;
          Exit;
        end;

        if dctx^.stage = ZSTDds_decompressLastBlock then
        begin
          { end of frame }
          if (dctx^.fParams.frameContentSize <> ZSTD_CONTENTSIZE_UNKNOWN)
            and (dctx^.decodedSize <> dctx^.fParams.frameContentSize) then
          begin
            Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
            Exit;
          end;
          if dctx^.fParams.checksumFlag <> 0 then
          begin
            dctx^.expected := 4;
            dctx^.stage := ZSTDds_checkChecksum;
          end
          else
          begin
            dctx^.expected := 0; { ends here }
            dctx^.stage := ZSTDds_getFrameHeaderSize;
          end;
        end
        else
        begin
          dctx^.stage := ZSTDds_decodeBlockHeader;
          dctx^.expected := ZSTD_BLOCKHEADERSIZE;
        end;
        Result := rSize;
      end;

    ZSTDds_checkChecksum:
      begin
        if dctx^.validateChecksum <> 0 then
        begin
          h32 := U32(XXH64_digest(dctx^.xxhState));
          check32 := MEM_readLE32(src);
          if check32 <> h32 then
          begin
            Result := ZSTD_ERROR(ZSTD_error_checksum_wrong);
            Exit;
          end;
        end;
        dctx^.expected := 0;
        dctx^.stage := ZSTDds_getFrameHeaderSize;
        Result := 0;
      end;

    ZSTDds_decodeSkippableHeader:
      begin
        Move(src^, dctx^.headerBuffer[ZSTD_SKIPPABLEHEADERSIZE - srcSize], srcSize); { complete skippable header }
        dctx^.expected := MEM_readLE32(@dctx^.headerBuffer[ZSTD_FRAMEIDSIZE]); { note : dctx->expected can grow seriously large, beyond local buffer size }
        dctx^.stage := ZSTDds_skipFrame;
        Result := 0;
      end;

    ZSTDds_skipFrame:
      begin
        dctx^.expected := 0;
        dctx^.stage := ZSTDds_getFrameHeaderSize;
        Result := 0;
      end;
  else
    Result := ZSTD_ERROR(ZSTD_error_GENERIC); { impossible }
  end;
end;

function ZSTD_refDictContent(dctx: PZSTD_DCtx; dict: Pointer; dictSize: size_t): size_t;
begin
  dctx^.dictEnd := dctx^.previousDstEnd;
  dctx^.virtualStart := PByte(dict) - (dctx^.previousDstEnd - dctx^.prefixStart);
  dctx^.prefixStart := PByte(dict);
  dctx^.previousDstEnd := PByte(dict) + dictSize;
  Result := 0;
end;

{ ZSTD_loadDEntropy() : dict : must point at beginning of a valid zstd dictionary.
  @return : size of entropy tables read }
function ZSTD_loadDEntropy(var entropy: TZSTD_entropyDTables; dict: Pointer; dictSize: size_t): size_t;
var
  dictPtr, dictEnd: PByte;
  hSize, headerSize, dictContentSize: size_t;
  offcodeNCount: array[0..MaxOff] of S16;
  matchlengthNCount: array[0..MaxML] of S16;
  litlengthNCount: array[0..MaxLL] of S16;
  maxValue, tableLog, rep: U32;
  i: Integer;
begin
  dictPtr := PByte(dict);
  dictEnd := dictPtr + dictSize;

  if dictSize <= 8 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dictionary_corrupted);
    Exit;
  end;
  Inc(dictPtr, 8); { skip header = magic + dictID }

  hSize := HUF_readDTableX2(@entropy.hufTable[0], dictPtr, size_t(dictEnd - dictPtr));
  if ERR_isError(hSize) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dictionary_corrupted);
    Exit;
  end;
  Inc(dictPtr, hSize);

  maxValue := MaxOff;
  headerSize := FSE_readNCount(@offcodeNCount[0], maxValue, tableLog, dictPtr, size_t(dictEnd - dictPtr));
  if ERR_isError(headerSize) or (maxValue > MaxOff) or (tableLog > OffFSELog) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dictionary_corrupted);
    Exit;
  end;
  ZSTD_buildFSETable(@entropy.OFTable[0], @offcodeNCount[0], maxValue, @OF_base[0], @OF_bits[0], tableLog);
  Inc(dictPtr, headerSize);

  maxValue := MaxML;
  headerSize := FSE_readNCount(@matchlengthNCount[0], maxValue, tableLog, dictPtr, size_t(dictEnd - dictPtr));
  if ERR_isError(headerSize) or (maxValue > MaxML) or (tableLog > MLFSELog) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dictionary_corrupted);
    Exit;
  end;
  ZSTD_buildFSETable(@entropy.MLTable[0], @matchlengthNCount[0], maxValue, @ML_base[0], @ML_bits[0], tableLog);
  Inc(dictPtr, headerSize);

  maxValue := MaxLL;
  headerSize := FSE_readNCount(@litlengthNCount[0], maxValue, tableLog, dictPtr, size_t(dictEnd - dictPtr));
  if ERR_isError(headerSize) or (maxValue > MaxLL) or (tableLog > LLFSELog) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dictionary_corrupted);
    Exit;
  end;
  ZSTD_buildFSETable(@entropy.LLTable[0], @litlengthNCount[0], maxValue, @LL_base[0], @LL_bits[0], tableLog);
  Inc(dictPtr, headerSize);

  if dictPtr + 12 > dictEnd then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dictionary_corrupted);
    Exit;
  end;
  dictContentSize := size_t(dictEnd - (dictPtr + 12));
  for i := 0 to 2 do
  begin
    rep := MEM_readLE32(dictPtr);
    Inc(dictPtr, 4);
    if (rep = 0) or (rep > dictContentSize) then
    begin
      Result := ZSTD_ERROR(ZSTD_error_dictionary_corrupted);
      Exit;
    end;
    entropy.rep[i] := rep;
  end;
  Result := size_t(dictPtr - PByte(dict));
end;

function ZSTD_decompress_insertDictionary(dctx: PZSTD_DCtx; dict: Pointer; dictSize: size_t): size_t;
var
  eSize: size_t;
begin
  if dictSize < 8 then
  begin
    Result := ZSTD_refDictContent(dctx, dict, dictSize);
    Exit;
  end;
  if MEM_readLE32(dict) <> ZSTD_MAGIC_DICTIONARY then
  begin
    Result := ZSTD_refDictContent(dctx, dict, dictSize); { pure content mode }
    Exit;
  end;
  dctx^.dictID := MEM_readLE32(PByte(dict) + ZSTD_FRAMEIDSIZE);

  { load entropy tables }
  eSize := ZSTD_loadDEntropy(dctx^.entropy, dict, dictSize);
  if ERR_isError(eSize) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dictionary_corrupted);
    Exit;
  end;
  dict := PByte(dict) + eSize;
  Dec(dictSize, eSize);
  dctx^.litEntropy := 1;
  dctx^.fseEntropy := 1;

  { reference dictionary content }
  Result := ZSTD_refDictContent(dctx, dict, dictSize);
end;

function ZSTD_decompressBegin(dctx: PZSTD_DCtx): size_t;
begin
  dctx^.expected := ZSTD_startingInputLength(dctx^.format); { dctx->format must be properly set }
  dctx^.stage := ZSTDds_getFrameHeaderSize;
  dctx^.processedCSize := 0;
  dctx^.decodedSize := 0;
  dctx^.previousDstEnd := nil;
  dctx^.prefixStart := nil;
  dctx^.virtualStart := nil;
  dctx^.dictEnd := nil;
  dctx^.entropy.hufTable[0] := HUF_DTableInitValue(ZSTD_HUFFDTABLE_CAPACITY_LOG); { cover both little and big endian }
  dctx^.litEntropy := 0;
  dctx^.fseEntropy := 0;
  dctx^.dictID := 0;
  dctx^.bType := bt_reserved;
  dctx^.isFrameDecompression := 1;
  Move(repStartValue[0], dctx^.entropy.rep[0], SizeOf(repStartValue)); { initial repcodes }
  dctx^.LLTptr := @dctx^.entropy.LLTable[0];
  dctx^.MLTptr := @dctx^.entropy.MLTable[0];
  dctx^.OFTptr := @dctx^.entropy.OFTable[0];
  dctx^.HUFptr := @dctx^.entropy.hufTable[0];
  Result := 0;
end;

function ZSTD_decompressBegin_usingDict(dctx: PZSTD_DCtx; dict: Pointer; dictSize: size_t): size_t;
begin
  ZSTD_decompressBegin(dctx);
  if (dict <> nil) and (dictSize <> 0) then
    if ERR_isError(ZSTD_decompress_insertDictionary(dctx, dict, dictSize)) then
    begin
      Result := ZSTD_ERROR(ZSTD_error_dictionary_corrupted);
      Exit;
    end;
  Result := 0;
end;

procedure ZSTD_copyDDictParameters(dctx: PZSTD_DCtx; ddict: PZSTD_DDict);
begin
  dctx^.dictID := ddict^.dictID;
  dctx^.prefixStart := PByte(ddict^.dictContent);
  dctx^.virtualStart := PByte(ddict^.dictContent);
  dctx^.dictEnd := PByte(ddict^.dictContent) + ddict^.dictSize;
  dctx^.previousDstEnd := dctx^.dictEnd;
  if ddict^.entropyPresent <> 0 then
  begin
    dctx^.litEntropy := 1;
    dctx^.fseEntropy := 1;
    dctx^.LLTptr := @ddict^.entropy.LLTable[0];
    dctx^.MLTptr := @ddict^.entropy.MLTable[0];
    dctx^.OFTptr := @ddict^.entropy.OFTable[0];
    dctx^.HUFptr := @ddict^.entropy.hufTable[0];
    dctx^.entropy.rep[0] := ddict^.entropy.rep[0];
    dctx^.entropy.rep[1] := ddict^.entropy.rep[1];
    dctx^.entropy.rep[2] := ddict^.entropy.rep[2];
  end
  else
  begin
    dctx^.litEntropy := 0;
    dctx^.fseEntropy := 0;
  end;
end;

function ZSTD_decompressBegin_usingDDict(dctx: PZSTD_DCtx; ddict: PZSTD_DDict): size_t;
var
  dictEnd: PByte;
begin
  if ddict <> nil then
  begin
    dictEnd := PByte(ddict^.dictContent) + ddict^.dictSize;
    if dctx^.dictEnd <> dictEnd then dctx^.ddictIsCold := 1 else dctx^.ddictIsCold := 0;
  end;
  ZSTD_decompressBegin(dctx);
  if ddict <> nil then
    ZSTD_copyDDictParameters(dctx, ddict);
  Result := 0;
end;

function ZSTD_getDictID_fromDict(dict: Pointer; dictSize: size_t): U32;
begin
  Result := 0;
  if dictSize < 8 then Exit;
  if MEM_readLE32(dict) <> ZSTD_MAGIC_DICTIONARY then Exit;
  Result := MEM_readLE32(PByte(dict) + ZSTD_FRAMEIDSIZE);
end;

function ZSTD_getDictID_fromFrame(src: Pointer; srcSize: size_t): U32;
var
  zfp: TZSTD_FrameHeader;
begin
  FillChar(zfp, SizeOf(zfp), 0);
  if ERR_isError(ZSTD_getFrameHeader(zfp, src, srcSize)) then
    Result := 0
  else
    Result := zfp.dictID;
end;

function ZSTD_decompress_usingDDict(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t;
  src: Pointer; srcSize: size_t; ddict: PZSTD_DDict): size_t;
begin
  { pass content and size in case legacy frames are encountered }
  Result := ZSTD_decompressMultiFrame(dctx, dst, dstCapacity, src, srcSize, nil, 0, ddict);
end;

{ ======================================================================
  DDict (zstd_ddict.c)
  ====================================================================== }

function ZSTD_DDict_dictContent(ddict: PZSTD_DDict): Pointer;
begin
  Result := ddict^.dictContent;
end;

function ZSTD_DDict_dictSize(ddict: PZSTD_DDict): size_t;
begin
  Result := ddict^.dictSize;
end;

function ZSTD_loadEntropy_intoDDict(ddict: PZSTD_DDict; dictContentType: Integer): size_t;
begin
  ddict^.dictID := 0;
  ddict^.entropyPresent := 0;
  Result := 0;
  if dictContentType = ZSTD_dct_rawContent then Exit;

  if ddict^.dictSize < 8 then
  begin
    if dictContentType = ZSTD_dct_fullDict then
      Result := ZSTD_ERROR(ZSTD_error_dictionary_corrupted); { only accept specification compliant dictionaries }
    Exit; { pure content mode }
  end;
  if MEM_readLE32(ddict^.dictContent) <> ZSTD_MAGIC_DICTIONARY then
  begin
    if dictContentType = ZSTD_dct_fullDict then
      Result := ZSTD_ERROR(ZSTD_error_dictionary_corrupted);
    Exit; { pure content mode }
  end;
  ddict^.dictID := MEM_readLE32(PByte(ddict^.dictContent) + ZSTD_FRAMEIDSIZE);

  { load entropy tables }
  if ERR_isError(ZSTD_loadDEntropy(ddict^.entropy, ddict^.dictContent, ddict^.dictSize)) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dictionary_corrupted);
    Exit;
  end;
  ddict^.entropyPresent := 1;
end;

function ZSTD_initDDict_internal(ddict: PZSTD_DDict; dict: Pointer; dictSize: size_t;
  dictLoadMethod, dictContentType: Integer): size_t;
var
  internalBuffer: Pointer;
begin
  if (dictLoadMethod = ZSTD_dlm_byRef) or (dict = nil) or (dictSize = 0) then
  begin
    ddict^.dictBuffer := nil;
    ddict^.dictContent := dict;
    if dict = nil then dictSize := 0;
  end
  else
  begin
    GetMem(internalBuffer, dictSize);
    ddict^.dictBuffer := internalBuffer;
    ddict^.dictContent := internalBuffer;
    if internalBuffer = nil then
    begin
      Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
      Exit;
    end;
    Move(dict^, internalBuffer^, dictSize);
  end;
  ddict^.dictSize := dictSize;
  ddict^.entropy.hufTable[0] := HUF_DTableInitValue(ZSTD_HUFFDTABLE_CAPACITY_LOG); { cover both little and big endian }

  { parse dictionary content }
  Result := ZSTD_loadEntropy_intoDDict(ddict, dictContentType);
end;

function ZSTD_createDDict_advanced(dict: Pointer; dictSize: size_t; dictLoadMethod, dictContentType: Integer): PZSTD_DDict;
var
  ddict: PZSTD_DDict;
begin
  GetMem(ddict, SizeOf(TZSTD_DDict));
  if ddict = nil then
  begin
    Result := nil;
    Exit;
  end;
  FillChar(ddict^, SizeOf(TZSTD_DDict), 0);
  if ERR_isError(ZSTD_initDDict_internal(ddict, dict, dictSize, dictLoadMethod, dictContentType)) then
  begin
    ZSTD_freeDDict(ddict);
    Result := nil;
    Exit;
  end;
  Result := ddict;
end;

function ZSTD_createDDict(dict: Pointer; dictSize: size_t): PZSTD_DDict;
begin
  Result := ZSTD_createDDict_advanced(dict, dictSize, ZSTD_dlm_byCopy, ZSTD_dct_auto);
end;

function ZSTD_createDDict_byReference(dictBuffer: Pointer; dictSize: size_t): PZSTD_DDict;
begin
  Result := ZSTD_createDDict_advanced(dictBuffer, dictSize, ZSTD_dlm_byRef, ZSTD_dct_auto);
end;

function ZSTD_freeDDict(ddict: PZSTD_DDict): size_t;
begin
  Result := 0;
  if ddict = nil then Exit; { support free on NULL }
  if ddict^.dictBuffer <> nil then
    FreeMem(ddict^.dictBuffer);
  FreeMem(ddict);
end;

function ZSTD_sizeof_DDict(ddict: PZSTD_DDict): size_t;
begin
  if ddict = nil then
    Result := 0
  else if ddict^.dictBuffer <> nil then
    Result := SizeOf(TZSTD_DDict) + ddict^.dictSize
  else
    Result := SizeOf(TZSTD_DDict);
end;

function ZSTD_getDictID_fromDDict(ddict: PZSTD_DDict): U32;
begin
  if ddict = nil then Result := 0
  else Result := ddict^.dictID;
end;

{ ======================================================================
  Streaming decompression
  ====================================================================== }

function ZSTD_createDStream: PZSTD_DStream;
begin
  Result := ZSTD_createDCtx;
end;

function ZSTD_freeDStream(zds: PZSTD_DStream): size_t;
begin
  Result := ZSTD_freeDCtx(zds);
end;

function ZSTD_DStreamInSize: size_t;
begin
  Result := ZSTD_BLOCKSIZE_MAX + ZSTD_BLOCKHEADERSIZE;
end;

function ZSTD_DStreamOutSize: size_t;
begin
  Result := ZSTD_BLOCKSIZE_MAX;
end;

function ZSTD_DCtx_loadDictionary_advanced(dctx: PZSTD_DCtx; dict: Pointer; dictSize: size_t;
  dictLoadMethod, dictContentType: Integer): size_t;
begin
  if dctx^.streamStage <> zdss_init then
  begin
    Result := ZSTD_ERROR(ZSTD_error_stage_wrong);
    Exit;
  end;
  ZSTD_clearDict(dctx);
  if (dict <> nil) and (dictSize <> 0) then
  begin
    dctx^.ddictLocal := ZSTD_createDDict_advanced(dict, dictSize, dictLoadMethod, dictContentType);
    if dctx^.ddictLocal = nil then
    begin
      Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
      Exit;
    end;
    dctx^.ddict := dctx^.ddictLocal;
    dctx^.dictUses := ZSTD_use_indefinitely;
  end;
  Result := 0;
end;

function ZSTD_DCtx_loadDictionary_byReference(dctx: PZSTD_DCtx; dict: Pointer; dictSize: size_t): size_t;
begin
  Result := ZSTD_DCtx_loadDictionary_advanced(dctx, dict, dictSize, ZSTD_dlm_byRef, ZSTD_dct_auto);
end;

function ZSTD_DCtx_loadDictionary(dctx: PZSTD_DCtx; dict: Pointer; dictSize: size_t): size_t;
begin
  Result := ZSTD_DCtx_loadDictionary_advanced(dctx, dict, dictSize, ZSTD_dlm_byCopy, ZSTD_dct_auto);
end;

function ZSTD_DCtx_refPrefix_advanced(dctx: PZSTD_DCtx; prefix: Pointer; prefixSize: size_t; dictContentType: Integer): size_t;
begin
  Result := ZSTD_DCtx_loadDictionary_advanced(dctx, prefix, prefixSize, ZSTD_dlm_byRef, dictContentType);
  if ERR_isError(Result) then Exit;
  dctx^.dictUses := ZSTD_use_once;
  Result := 0;
end;

function ZSTD_DCtx_refPrefix(dctx: PZSTD_DCtx; prefix: Pointer; prefixSize: size_t): size_t;
begin
  Result := ZSTD_DCtx_refPrefix_advanced(dctx, prefix, prefixSize, ZSTD_dct_rawContent);
end;

function ZSTD_DCtx_refDDict(dctx: PZSTD_DCtx; ddict: PZSTD_DDict): size_t;
begin
  if dctx^.streamStage <> zdss_init then
  begin
    Result := ZSTD_ERROR(ZSTD_error_stage_wrong);
    Exit;
  end;
  ZSTD_clearDict(dctx);
  if ddict <> nil then
  begin
    dctx^.ddict := ddict;
    dctx^.dictUses := ZSTD_use_indefinitely;
  end;
  Result := 0;
end;

function ZSTD_DCtx_reset(dctx: PZSTD_DCtx; reset: Integer): size_t;
begin
  if (reset = ZSTD_reset_session_only) or (reset = ZSTD_reset_session_and_parameters) then
  begin
    dctx^.streamStage := zdss_init;
    dctx^.noForwardProgress := 0;
    dctx^.isFrameDecompression := 1;
  end;
  if (reset = ZSTD_reset_parameters) or (reset = ZSTD_reset_session_and_parameters) then
  begin
    if dctx^.streamStage <> zdss_init then
    begin
      Result := ZSTD_ERROR(ZSTD_error_stage_wrong);
      Exit;
    end;
    ZSTD_clearDict(dctx);
    ZSTD_DCtx_resetParameters(dctx);
  end;
  Result := 0;
end;

function ZSTD_initDStream_usingDict(zds: PZSTD_DStream; dict: Pointer; dictSize: size_t): size_t;
begin
  Result := ZSTD_DCtx_reset(zds, ZSTD_reset_session_only);
  if ERR_isError(Result) then Exit;
  Result := ZSTD_DCtx_loadDictionary(zds, dict, dictSize);
  if ERR_isError(Result) then Exit;
  Result := ZSTD_startingInputLength(zds^.format);
end;

function ZSTD_initDStream(zds: PZSTD_DStream): size_t;
begin
  Result := ZSTD_DCtx_reset(zds, ZSTD_reset_session_only);
  if ERR_isError(Result) then Exit;
  Result := ZSTD_DCtx_refDDict(zds, nil);
  if ERR_isError(Result) then Exit;
  Result := ZSTD_startingInputLength(zds^.format);
end;

function ZSTD_initDStream_usingDDict(zds: PZSTD_DStream; ddict: PZSTD_DDict): size_t;
begin
  Result := ZSTD_DCtx_reset(zds, ZSTD_reset_session_only);
  if ERR_isError(Result) then Exit;
  Result := ZSTD_DCtx_refDDict(zds, ddict);
  if ERR_isError(Result) then Exit;
  Result := ZSTD_startingInputLength(zds^.format);
end;

function ZSTD_resetDStream(zds: PZSTD_DStream): size_t;
begin
  Result := ZSTD_DCtx_reset(zds, ZSTD_reset_session_only);
  if ERR_isError(Result) then Exit;
  Result := ZSTD_startingInputLength(zds^.format);
end;

function ZSTD_DCtx_setMaxWindowSize(dctx: PZSTD_DCtx; maxWindowSize: size_t): size_t;
var
  bounds: TZSTD_bounds;
  min, max: size_t;
begin
  bounds := ZSTD_dParam_getBounds(ZSTD_d_windowLogMax);
  min := size_t(1) shl bounds.lowerBound;
  max := size_t(1) shl bounds.upperBound;
  if dctx^.streamStage <> zdss_init then
  begin
    Result := ZSTD_ERROR(ZSTD_error_stage_wrong);
    Exit;
  end;
  if (maxWindowSize < min) or (maxWindowSize > max) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_parameter_outOfBound);
    Exit;
  end;
  dctx^.maxWindowSize := maxWindowSize;
  Result := 0;
end;

function ZSTD_DCtx_setFormat(dctx: PZSTD_DCtx; format: Integer): size_t;
begin
  Result := ZSTD_DCtx_setParameter(dctx, ZSTD_d_format, format);
end;

function ZSTD_dParam_getBounds(dParam: Integer): TZSTD_bounds;
begin
  Result.error := 0;
  Result.lowerBound := 0;
  Result.upperBound := 0;
  case dParam of
    ZSTD_d_windowLogMax:
      begin
        Result.lowerBound := ZSTD_WINDOWLOG_ABSOLUTEMIN;
        Result.upperBound := ZSTD_WINDOWLOG_MAX;
      end;
    ZSTD_d_format:
      begin
        Result.lowerBound := ZSTD_f_zstd1;
        Result.upperBound := ZSTD_f_zstd1_magicless;
      end;
    ZSTD_d_stableOutBuffer:
      begin
        Result.lowerBound := ZSTD_bm_buffered;
        Result.upperBound := ZSTD_bm_stable;
      end;
    ZSTD_d_forceIgnoreChecksum, ZSTD_d_disableHuffmanAssembly:
      begin
        Result.lowerBound := 0;
        Result.upperBound := 1;
      end;
    ZSTD_d_refMultipleDDicts:
      begin
        Result.lowerBound := 0;
        Result.upperBound := 0; { multiple DDicts not supported by this port }
      end;
    ZSTD_d_maxBlockSize:
      begin
        Result.lowerBound := ZSTD_BLOCKSIZE_MAX_MIN;
        Result.upperBound := ZSTD_BLOCKSIZE_MAX;
      end;
  else
    Result.error := ZSTD_ERROR(ZSTD_error_parameter_unsupported);
  end;
end;

function ZSTD_dParam_withinBounds(dParam: Integer; value: Integer): Boolean;
var
  bounds: TZSTD_bounds;
begin
  bounds := ZSTD_dParam_getBounds(dParam);
  Result := (not ERR_isError(bounds.error)) and (value >= bounds.lowerBound) and (value <= bounds.upperBound);
end;

function ZSTD_DCtx_getParameter(dctx: PZSTD_DCtx; dParam: Integer; var value: Integer): size_t;
begin
  Result := 0;
  case dParam of
    ZSTD_d_windowLogMax: value := Integer(ZSTD_highbit32(U32(dctx^.maxWindowSize)));
    ZSTD_d_format: value := dctx^.format;
    ZSTD_d_stableOutBuffer: value := dctx^.outBufferMode;
    ZSTD_d_forceIgnoreChecksum: value := dctx^.forceIgnoreChecksum;
    ZSTD_d_refMultipleDDicts: value := 0;
    ZSTD_d_disableHuffmanAssembly: value := 0;
    ZSTD_d_maxBlockSize: value := dctx^.maxBlockSizeParam;
  else
    Result := ZSTD_ERROR(ZSTD_error_parameter_unsupported);
  end;
end;

function ZSTD_DCtx_setParameter(dctx: PZSTD_DCtx; dParam: Integer; value: Integer): size_t;
begin
  if dctx^.streamStage <> zdss_init then
  begin
    Result := ZSTD_ERROR(ZSTD_error_stage_wrong);
    Exit;
  end;
  Result := 0;
  case dParam of
    ZSTD_d_windowLogMax:
      begin
        if value = 0 then value := ZSTD_WINDOWLOG_LIMIT_DEFAULT;
        if not ZSTD_dParam_withinBounds(dParam, value) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_parameter_outOfBound);
          Exit;
        end;
        dctx^.maxWindowSize := size_t(1) shl value;
      end;
    ZSTD_d_format:
      begin
        if not ZSTD_dParam_withinBounds(dParam, value) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_parameter_outOfBound);
          Exit;
        end;
        dctx^.format := value;
      end;
    ZSTD_d_stableOutBuffer:
      begin
        if not ZSTD_dParam_withinBounds(dParam, value) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_parameter_outOfBound);
          Exit;
        end;
        dctx^.outBufferMode := value;
      end;
    ZSTD_d_forceIgnoreChecksum:
      begin
        if not ZSTD_dParam_withinBounds(dParam, value) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_parameter_outOfBound);
          Exit;
        end;
        dctx^.forceIgnoreChecksum := value;
      end;
    ZSTD_d_refMultipleDDicts:
      begin
        if value <> 0 then
          Result := ZSTD_ERROR(ZSTD_error_parameter_unsupported);
      end;
    ZSTD_d_disableHuffmanAssembly:
      begin
        if not ZSTD_dParam_withinBounds(dParam, value) then
          Result := ZSTD_ERROR(ZSTD_error_parameter_outOfBound);
        { no assembly in this port : nothing to do }
      end;
    ZSTD_d_maxBlockSize:
      begin
        if (value <> 0) and not ZSTD_dParam_withinBounds(dParam, value) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_parameter_outOfBound);
          Exit;
        end;
        dctx^.maxBlockSizeParam := value;
      end;
  else
    Result := ZSTD_ERROR(ZSTD_error_parameter_unsupported);
  end;
end;

function ZSTD_sizeof_DStream(zds: PZSTD_DStream): size_t;
begin
  Result := ZSTD_sizeof_DCtx(zds);
end;

function ZSTD_decodingBufferSize_internal(windowSize, frameContentSize: UInt64; blockSizeMax: size_t): size_t;
var
  blockSize: size_t;
  neededRBSize, neededSize: UInt64;
begin
  if windowSize < ZSTD_BLOCKSIZE_MAX then blockSize := size_t(windowSize) else blockSize := ZSTD_BLOCKSIZE_MAX;
  if blockSizeMax < blockSize then blockSize := blockSizeMax;
  { We need blockSize + WILDCOPY_OVERLENGTH worth of buffer so that if a block
    ends at windowSize + WILDCOPY_OVERLENGTH + 1 bytes, we can start writing
    the block at the beginning of the output buffer, and maintain a full window.
    We need another blockSize worth of buffer so that we can store split
    literals at the end of the block without overwriting the extDict window. }
  neededRBSize := windowSize + UInt64(blockSize) * 2 + WILDCOPY_OVERLENGTH * 2;
  if frameContentSize < neededRBSize then neededSize := frameContentSize else neededSize := neededRBSize;
  if UInt64(size_t(neededSize)) <> neededSize then
  begin
    Result := ZSTD_ERROR(ZSTD_error_frameParameter_windowTooLarge);
    Exit;
  end;
  Result := size_t(neededSize);
end;

function ZSTD_decodingBufferSize_min(windowSize, frameContentSize: UInt64): size_t;
begin
  Result := ZSTD_decodingBufferSize_internal(windowSize, frameContentSize, ZSTD_BLOCKSIZE_MAX);
end;

function ZSTD_estimateDStreamSize(windowSize: size_t): size_t;
var
  blockSize, inBuffSize, outBuffSize: size_t;
begin
  blockSize := ZSTD_MIN(windowSize, ZSTD_BLOCKSIZE_MAX);
  inBuffSize := blockSize; { no block can be larger }
  outBuffSize := ZSTD_decodingBufferSize_min(windowSize, ZSTD_CONTENTSIZE_UNKNOWN);
  Result := ZSTD_estimateDCtxSize + inBuffSize + outBuffSize;
end;

function ZSTD_DCtx_isOverflow(zds: PZSTD_DStream; neededInBuffSize, neededOutBuffSize: size_t): Boolean;
begin
  Result := (zds^.inBuffSize + zds^.outBuffSize) >= (neededInBuffSize + neededOutBuffSize) * ZSTD_WORKSPACETOOLARGE_FACTOR;
end;

procedure ZSTD_DCtx_updateOversizedDuration(zds: PZSTD_DStream; neededInBuffSize, neededOutBuffSize: size_t);
begin
  if ZSTD_DCtx_isOverflow(zds, neededInBuffSize, neededOutBuffSize) then
    Inc(zds^.oversizedDuration)
  else
    zds^.oversizedDuration := 0;
end;

function ZSTD_DCtx_isOversizedTooLong(zds: PZSTD_DStream): Boolean;
begin
  Result := zds^.oversizedDuration >= ZSTD_WORKSPACETOOLARGE_MAXDURATION;
end;

{ Checks that the output buffer hasn't changed if ZSTD_obm_stable is used. }
function ZSTD_checkOutBuffer(zds: PZSTD_DStream; const output: TZSTD_outBuffer): size_t;
begin
  Result := 0;
  { No requirement when ZSTD_obm_stable is not enabled. }
  if zds^.outBufferMode <> ZSTD_bm_stable then Exit;
  { Any buffer is allowed in zdss_init, this must be the same for every other call until
    the context is reset. }
  if zds^.streamStage = zdss_init then Exit;
  { The buffer must match our expectation exactly. }
  if (zds^.expectedOutBuffer.dst = output.dst) and (zds^.expectedOutBuffer.pos = output.pos)
    and (zds^.expectedOutBuffer.size = output.size) then Exit;
  Result := ZSTD_ERROR(ZSTD_error_dstBuffer_wrong);
end;

{ Calls ZSTD_decompressContinue() with the right parameters for ZSTD_decompressStream()
  and updates the stage and the output buffer state. }
function ZSTD_decompressContinueStream(zds: PZSTD_DStream; var op: PByte; oend: PByte;
  src: Pointer; srcSize: size_t): size_t;
var
  isSkipFrame: Boolean;
  dstSize, decodedSize: size_t;
begin
  isSkipFrame := ZSTD_isSkipFrame(zds);
  if zds^.outBufferMode = ZSTD_bm_buffered then
  begin
    if isSkipFrame then dstSize := 0 else dstSize := zds^.outBuffSize - zds^.outStart;
    decodedSize := ZSTD_decompressContinue(zds, zds^.outBuff + zds^.outStart, dstSize, src, srcSize);
    if ERR_isError(decodedSize) then
    begin
      Result := decodedSize;
      Exit;
    end;
    if (decodedSize = 0) and not isSkipFrame then
      zds^.streamStage := zdss_read
    else
    begin
      zds^.outEnd := zds^.outStart + decodedSize;
      zds^.streamStage := zdss_flush;
    end;
  end
  else
  begin
    { Write directly into the output buffer }
    if isSkipFrame then dstSize := 0 else dstSize := size_t(oend - op);
    decodedSize := ZSTD_decompressContinue(zds, op, dstSize, src, srcSize);
    if ERR_isError(decodedSize) then
    begin
      Result := decodedSize;
      Exit;
    end;
    Inc(op, decodedSize);
    { Flushing is not needed. }
    zds^.streamStage := zdss_read;
  end;
  Result := 0;
end;

function ZSTD_decompressStream(zds: PZSTD_DStream; var output: TZSTD_outBuffer; var input: TZSTD_inBuffer): size_t;
var
  src, istart, iend, ip: PByte;
  dst, ostart, oend, op: PByte;
  someMoreWork: Boolean;
  hSize, toLoad, remainingInput, cSize, decompressedSize, r: size_t;
  neededInBuffSize, neededOutBuffSize, bufferSize: size_t;
  neededInSize, loadedSize, toFlushSize, flushedSize, nextSrcSizeHint: size_t;
  tooSmall, tooLarge, isSkipFrame: Boolean;
begin
  src := PByte(input.src);
  if input.pos <> 0 then istart := src + input.pos else istart := src;
  if input.size <> 0 then iend := src + input.size else iend := src;
  ip := istart;
  dst := PByte(output.dst);
  if output.pos <> 0 then ostart := dst + output.pos else ostart := dst;
  if output.size <> 0 then oend := dst + output.size else oend := dst;
  op := ostart;
  someMoreWork := True;

  if input.pos > input.size then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong); { forbidden }
    Exit;
  end;
  if output.pos > output.size then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall); { forbidden }
    Exit;
  end;
  r := ZSTD_checkOutBuffer(zds, output);
  if ERR_isError(r) then
  begin
    Result := r;
    Exit;
  end;

  while someMoreWork do
  begin
    case zds^.streamStage of
      zdss_init, zdss_loadHeader:
        begin
          if zds^.streamStage = zdss_init then
          begin
            { transparent reset }
            zds^.streamStage := zdss_loadHeader;
            zds^.lhSize := 0;
            zds^.inPos := 0;
            zds^.outStart := 0;
            zds^.outEnd := 0;
            zds^.hostageByte := 0;
            zds^.expectedOutBuffer := output;
          end;

          { zdss_loadHeader }
          hSize := ZSTD_getFrameHeader_advanced(zds^.fParams, @zds^.headerBuffer[0], zds^.lhSize, zds^.format);
          if ERR_isError(hSize) then
          begin
            Result := hSize; { error }
            Exit;
          end;
          if hSize <> 0 then
          begin
            { need more input }
            toLoad := hSize - zds^.lhSize; { if hSize!=0, hSize > zds->lhSize }
            remainingInput := size_t(iend - ip);
            if toLoad > remainingInput then
            begin
              { not enough input to load full header }
              if remainingInput > 0 then
              begin
                Move(ip^, zds^.headerBuffer[zds^.lhSize], remainingInput);
                Inc(zds^.lhSize, remainingInput);
              end;
              input.pos := input.size;
              { check first few bytes }
              r := ZSTD_getFrameHeader_advanced(zds^.fParams, @zds^.headerBuffer[0], zds^.lhSize, zds^.format);
              if ERR_isError(r) then
              begin
                Result := r;
                Exit;
              end;
              { remaining header bytes + next block header }
              Result := (ZSTD_MAX(ZSTD_frameHeaderSizeMin(zds^.format), hSize) - zds^.lhSize) + ZSTD_BLOCKHEADERSIZE;
              Exit;
            end;
            Move(ip^, zds^.headerBuffer[zds^.lhSize], toLoad);
            zds^.lhSize := hSize;
            Inc(ip, toLoad);
            Continue; { break out of switch => loop again }
          end;

          { check for single-pass mode opportunity }
          if (zds^.fParams.frameContentSize <> ZSTD_CONTENTSIZE_UNKNOWN)
            and (zds^.fParams.frameType <> ZSTD_skippableFrame)
            and (UInt64(size_t(oend - op)) >= zds^.fParams.frameContentSize) then
          begin
            cSize := ZSTD_findFrameCompressedSize_advanced(istart, size_t(iend - istart), zds^.format);
            if cSize <= size_t(iend - istart) then
            begin
              { shortcut : using single-pass mode }
              decompressedSize := ZSTD_decompress_usingDDict(zds, op, size_t(oend - op), istart, cSize, ZSTD_getDDict(zds));
              if ERR_isError(decompressedSize) then
              begin
                Result := decompressedSize;
                Exit;
              end;
              ip := istart + cSize;
              if op <> nil then Inc(op, decompressedSize);
              zds^.expected := 0;
              zds^.streamStage := zdss_init;
              someMoreWork := False;
              Continue;
            end;
          end;

          { Check output buffer is large enough for ZSTD_odm_stable. }
          if (zds^.outBufferMode = ZSTD_bm_stable)
            and (zds^.fParams.frameType <> ZSTD_skippableFrame)
            and (zds^.fParams.frameContentSize <> ZSTD_CONTENTSIZE_UNKNOWN)
            and (UInt64(size_t(oend - op)) < zds^.fParams.frameContentSize) then
          begin
            Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
            Exit;
          end;

          { Consume header (see ZSTDds_decodeFrameHeader) }
          r := ZSTD_decompressBegin_usingDDict(zds, ZSTD_getDDict(zds));
          if ERR_isError(r) then
          begin
            Result := r;
            Exit;
          end;

          if (zds^.format = ZSTD_f_zstd1)
            and ((MEM_readLE32(@zds^.headerBuffer[0]) and ZSTD_MAGIC_SKIPPABLE_MASK) = ZSTD_MAGIC_SKIPPABLE_START) then
          begin
            { skippable frame }
            zds^.expected := MEM_readLE32(@zds^.headerBuffer[ZSTD_FRAMEIDSIZE]);
            zds^.stage := ZSTDds_skipFrame;
          end
          else
          begin
            r := ZSTD_decodeFrameHeader(zds, @zds^.headerBuffer[0], zds^.lhSize);
            if ERR_isError(r) then
            begin
              Result := r;
              Exit;
            end;
            zds^.expected := ZSTD_BLOCKHEADERSIZE;
            zds^.stage := ZSTDds_decodeBlockHeader;
          end;

          { control buffer memory usage }
          if zds^.fParams.windowSize < (UInt64(1) shl ZSTD_WINDOWLOG_ABSOLUTEMIN) then
            zds^.fParams.windowSize := UInt64(1) shl ZSTD_WINDOWLOG_ABSOLUTEMIN;
          if zds^.fParams.windowSize > zds^.maxWindowSize then
          begin
            Result := ZSTD_ERROR(ZSTD_error_frameParameter_windowTooLarge);
            Exit;
          end;
          if zds^.maxBlockSizeParam <> 0 then
            zds^.fParams.blockSizeMax := U32(ZSTD_MIN(zds^.fParams.blockSizeMax, U32(zds^.maxBlockSizeParam)));

          { Adapt buffer sizes to frame header instructions }
          neededInBuffSize := ZSTD_MAX(zds^.fParams.blockSizeMax, 4 { frame checksum });
          if zds^.outBufferMode = ZSTD_bm_buffered then
          begin
            neededOutBuffSize := ZSTD_decodingBufferSize_internal(zds^.fParams.windowSize,
              zds^.fParams.frameContentSize, zds^.fParams.blockSizeMax);
            if ERR_isError(neededOutBuffSize) then
            begin
              Result := neededOutBuffSize;
              Exit;
            end;
          end
          else
            neededOutBuffSize := 0;

          ZSTD_DCtx_updateOversizedDuration(zds, neededInBuffSize, neededOutBuffSize);
          tooSmall := (zds^.inBuffSize < neededInBuffSize) or (zds^.outBuffSize < neededOutBuffSize);
          tooLarge := ZSTD_DCtx_isOversizedTooLong(zds);
          if tooSmall or tooLarge then
          begin
            bufferSize := neededInBuffSize + neededOutBuffSize;
            if zds^.inBuff <> nil then
              FreeMem(zds^.inBuff);
            zds^.inBuffSize := 0;
            zds^.outBuffSize := 0;
            GetMem(zds^.inBuff, bufferSize);
            if zds^.inBuff = nil then
            begin
              Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
              Exit;
            end;
            zds^.inBuffSize := neededInBuffSize;
            zds^.outBuff := zds^.inBuff + zds^.inBuffSize;
            zds^.outBuffSize := neededOutBuffSize;
          end;
          zds^.streamStage := zdss_read;
          { fall-through into zdss_read on next loop iteration }
        end;

      zdss_read, zdss_load:
        begin
          if zds^.streamStage = zdss_read then
          begin
            neededInSize := ZSTD_nextSrcSizeToDecompressWithInputSize(zds, size_t(iend - ip));
            if neededInSize = 0 then
            begin
              { end of frame }
              zds^.streamStage := zdss_init;
              someMoreWork := False;
              Continue;
            end;
            if size_t(iend - ip) >= neededInSize then
            begin
              { decode directly from src }
              r := ZSTD_decompressContinueStream(zds, op, oend, ip, neededInSize);
              if ERR_isError(r) then
              begin
                Result := r;
                Exit;
              end;
              Inc(ip, neededInSize);
              { Function modifies the stage so we must break }
              Continue;
            end;
            if ip = iend then
            begin
              someMoreWork := False; { no more input }
              Continue;
            end;
            zds^.streamStage := zdss_load;
          end;

          { zdss_load }
          neededInSize := ZSTD_nextSrcSizeToDecompress(zds);
          toLoad := neededInSize - zds^.inPos;
          isSkipFrame := ZSTD_isSkipFrame(zds);
          if isSkipFrame then
            loadedSize := ZSTD_MIN(toLoad, size_t(iend - ip))
          else
          begin
            if toLoad > zds^.inBuffSize - zds^.inPos then
            begin
              Result := ZSTD_ERROR(ZSTD_error_corruption_detected); { should never happen }
              Exit;
            end;
            loadedSize := ZSTD_limitCopy(zds^.inBuff + zds^.inPos, toLoad, ip, size_t(iend - ip));
          end;
          if loadedSize <> 0 then
          begin
            { ip may be NULL }
            Inc(ip, loadedSize);
            Inc(zds^.inPos, loadedSize);
          end;
          if loadedSize < toLoad then
          begin
            someMoreWork := False; { not enough input, wait for more }
            Continue;
          end;

          { decode loaded input }
          zds^.inPos := 0; { input is consumed }
          r := ZSTD_decompressContinueStream(zds, op, oend, zds^.inBuff, neededInSize);
          if ERR_isError(r) then
          begin
            Result := r;
            Exit;
          end;
          { Function modifies the stage so we must break }
        end;

      zdss_flush:
        begin
          toFlushSize := zds^.outEnd - zds^.outStart;
          flushedSize := ZSTD_limitCopy(op, size_t(oend - op), zds^.outBuff + zds^.outStart, toFlushSize);
          if op <> nil then Inc(op, flushedSize);
          Inc(zds^.outStart, flushedSize);
          if flushedSize = toFlushSize then
          begin
            { flush completed }
            zds^.streamStage := zdss_read;
            if (UInt64(zds^.outBuffSize) < zds^.fParams.frameContentSize)
              and (zds^.outStart + zds^.fParams.blockSizeMax > zds^.outBuffSize) then
            begin
              zds^.outStart := 0;
              zds^.outEnd := 0;
            end;
            Continue;
          end;
          { cannot complete flush }
          someMoreWork := False;
        end;
    else
      Result := ZSTD_ERROR(ZSTD_error_GENERIC); { impossible }
      Exit;
    end;
  end;

  { result }
  input.pos := size_t(ip - PByte(input.src));
  output.pos := size_t(op - PByte(output.dst));

  { Update the expected output buffer for ZSTD_obm_stable. }
  zds^.expectedOutBuffer := output;

  if (ip = istart) and (op = ostart) then
  begin
    { no forward progress }
    Inc(zds^.noForwardProgress);
    if zds^.noForwardProgress >= ZSTD_NO_FORWARD_PROGRESS_MAX then
    begin
      if op = oend then
      begin
        Result := ZSTD_ERROR(ZSTD_error_noForwardProgress_destFull);
        Exit;
      end;
      if ip = iend then
      begin
        Result := ZSTD_ERROR(ZSTD_error_noForwardProgress_inputEmpty);
        Exit;
      end;
    end;
  end
  else
    zds^.noForwardProgress := 0;

  nextSrcSizeHint := ZSTD_nextSrcSizeToDecompress(zds);
  if nextSrcSizeHint = 0 then
  begin
    { frame fully decoded }
    if zds^.outEnd = zds^.outStart then
    begin
      { output fully flushed }
      if zds^.hostageByte <> 0 then
      begin
        if input.pos >= input.size then
        begin
          { can't release hostage (not present) }
          zds^.streamStage := zdss_read;
          Result := 1;
          Exit;
        end;
        Inc(input.pos); { release hostage }
      end;
      { zds->hostageByte==0 => nothing to do }
      Result := 0;
      Exit;
    end;
    { zds->outEnd > zds->outStart : output not fully flushed }
    if zds^.hostageByte = 0 then
    begin
      Dec(input.pos); { note : pos > 0, otherwise, impossible to finish reading last block }
      zds^.hostageByte := 1;
    end;
    Result := 1;
    Exit;
  end;
  { nextSrcSizeHint > 0 : preload header of next block }
  if ZSTD_nextInputTypeIsBlock(zds) then
    Inc(nextSrcSizeHint, ZSTD_BLOCKHEADERSIZE);
  Dec(nextSrcSizeHint, zds^.inPos); { part already loaded }
  Result := nextSrcSizeHint;
end;

function ZSTD_decompressStream_simpleArgs(dctx: PZSTD_DCtx; dst: Pointer; dstCapacity: size_t; var dstPos: size_t;
  src: Pointer; srcSize: size_t; var srcPos: size_t): size_t;
var
  output: TZSTD_outBuffer;
  input: TZSTD_inBuffer;
begin
  output.dst := dst;
  output.size := dstCapacity;
  output.pos := dstPos;
  input.src := src;
  input.size := srcSize;
  input.pos := srcPos;
  Result := ZSTD_decompressStream(dctx, output, input);
  dstPos := output.pos;
  srcPos := input.pos;
end;

{ ======================================================================
  Default sequence tables : generated at startup with the reference
  normalized distributions, identical to the static tables in the C code
  (except the header's unused fastMode flag).
  ====================================================================== }

procedure InitDefaultTables;
begin
  ZSTD_buildFSETable(@LL_defaultDTable[0], @LL_defaultNorm[0], MaxLL, @LL_base[0], @LL_bits[0], LL_DEFAULTNORMLOG);
  ZSTD_buildFSETable(@OF_defaultDTable[0], @OF_defaultNorm[0], DefaultMaxOff, @OF_base[0], @OF_bits[0], OF_DEFAULTNORMLOG);
  ZSTD_buildFSETable(@ML_defaultDTable[0], @ML_defaultNorm[0], MaxML, @ML_base[0], @ML_bits[0], ML_DEFAULTNORMLOG);
end;

initialization
  InitDefaultTables;

end.
