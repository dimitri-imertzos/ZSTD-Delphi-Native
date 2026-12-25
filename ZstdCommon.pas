{ ZstdCommon.pas - Pure Pascal port of zstd 1.5.7 (lib/common)
  Error handling, memory helpers, bit scanning, backward bitstream reader,
  FSE NCount / Huffman stats readers, FSE decoder, XXH64.

  Port of: error_private.c/h, mem.h, bits.h, bitstream.h (decoder side),
           entropy_common.c, fse_decompress.c, xxhash.c (XXH64 only)

  Copyright (c) Meta Platforms, Inc. and affiliates (original C code, BSD).
  Pascal translation for Delphi (XE2+) and Free Pascal (Delphi mode). }
unit ZstdCommon;

{$I ZstdDefines.inc}

interface

type
  size_t = NativeUInt;
  ptrdiff_t = NativeInt;
  U8 = Byte;
  U16 = Word;
  U32 = Cardinal;
  S16 = SmallInt;
  PU16 = ^U16;
  PU32 = ^U32;
  PS16 = ^S16;
  PUInt64 = ^UInt64;

const
  ZSTD_VERSION_MAJOR = 1;
  ZSTD_VERSION_MINOR = 5;
  ZSTD_VERSION_RELEASE = 7;
  ZSTD_VERSION_NUMBER = ZSTD_VERSION_MAJOR * 10000 + ZSTD_VERSION_MINOR * 100 + ZSTD_VERSION_RELEASE;
  ZSTD_VERSION_STRING: PAnsiChar = '1.5.7';

  ZSTD_MAGICNUMBER = $FD2FB528;
  ZSTD_MAGIC_DICTIONARY = $EC30A437;
  ZSTD_MAGIC_SKIPPABLE_START = $184D2A50;
  ZSTD_MAGIC_SKIPPABLE_MASK = $FFFFFFF0;

  ZSTD_BLOCKSIZELOG_MAX = 17;
  ZSTD_BLOCKSIZE_MAX = 1 shl ZSTD_BLOCKSIZELOG_MAX;

  ZSTD_CONTENTSIZE_UNKNOWN = UInt64($FFFFFFFFFFFFFFFF);
  ZSTD_CONTENTSIZE_ERROR = UInt64($FFFFFFFFFFFFFFFE);

  ZSTD_FRAMEIDSIZE = 4;
  ZSTD_BLOCKHEADERSIZE = 3;
  ZSTD_FRAMECHECKSUMSIZE = 4;
  ZSTD_FRAMEHEADERSIZE_PREFIX = 5;
  ZSTD_FRAMEHEADERSIZE_MIN = 6;
  ZSTD_FRAMEHEADERSIZE_MAX = 18;
  ZSTD_SKIPPABLEHEADERSIZE = 8;

  ZSTD_WINDOWLOG_MAX_32 = 30;
  ZSTD_WINDOWLOG_MAX_64 = 31;
{$IFDEF CPU64BITS}
  ZSTD_WINDOWLOG_MAX = ZSTD_WINDOWLOG_MAX_64;
{$ELSE}
  ZSTD_WINDOWLOG_MAX = ZSTD_WINDOWLOG_MAX_32;
{$ENDIF}
  ZSTD_WINDOWLOG_ABSOLUTEMIN = 10;
  ZSTD_WINDOWLOG_LIMIT_DEFAULT = 27;

  ZSTD_REP_NUM = 3;
  MIN_SEQUENCES_SIZE = 1;
  MIN_CBLOCK_SIZE = 2;
  MIN_LITERALS_FOR_4_STREAMS = 6;
  LONGNBSEQ = $7F00;
  MINMATCH = 3;

  MaxML = 52;
  MaxLL = 35;
  MaxOff = 31;
  DefaultMaxOff = 28;
  MaxSeq = 52; { MAX(MaxLL, MaxML) }
  MLFSELog = 9;
  LLFSELog = 9;
  OffFSELog = 8;
  MaxFSELog = 9;
  MaxMLBits = 16;
  MaxLLBits = 16;

  LL_DEFAULTNORMLOG = 6;
  ML_DEFAULTNORMLOG = 6;
  OF_DEFAULTNORMLOG = 5;

  WILDCOPY_OVERLENGTH = 32;
  WILDCOPY_VECLEN = 16;

  { FSE / HUF limits }
  FSE_MAX_MEMORY_USAGE = 14;
  FSE_MAX_TABLELOG = FSE_MAX_MEMORY_USAGE - 2;
  FSE_MIN_TABLELOG = 5;
  FSE_TABLELOG_ABSOLUTE_MAX = 15;
  FSE_MAX_SYMBOL_VALUE = 255;

  HUF_TABLELOG_MAX = 12;
  HUF_TABLELOG_ABSOLUTEMAX = 12;
  HUF_SYMBOLVALUE_MAX = 255;

  { error codes (zstd_errors.h) }
  ZSTD_error_no_error = 0;
  ZSTD_error_GENERIC = 1;
  ZSTD_error_prefix_unknown = 10;
  ZSTD_error_version_unsupported = 12;
  ZSTD_error_frameParameter_unsupported = 14;
  ZSTD_error_frameParameter_windowTooLarge = 16;
  ZSTD_error_corruption_detected = 20;
  ZSTD_error_checksum_wrong = 22;
  ZSTD_error_literals_headerWrong = 24;
  ZSTD_error_dictionary_corrupted = 30;
  ZSTD_error_dictionary_wrong = 32;
  ZSTD_error_dictionaryCreation_failed = 34;
  ZSTD_error_parameter_unsupported = 40;
  ZSTD_error_parameter_combination_unsupported = 41;
  ZSTD_error_parameter_outOfBound = 42;
  ZSTD_error_tableLog_tooLarge = 44;
  ZSTD_error_maxSymbolValue_tooLarge = 46;
  ZSTD_error_maxSymbolValue_tooSmall = 48;
  ZSTD_error_cannotProduce_uncompressedBlock = 49;
  ZSTD_error_stabilityCondition_notRespected = 50;
  ZSTD_error_stage_wrong = 60;
  ZSTD_error_init_missing = 62;
  ZSTD_error_memory_allocation = 64;
  ZSTD_error_workSpace_tooSmall = 66;
  ZSTD_error_dstSize_tooSmall = 70;
  ZSTD_error_srcSize_wrong = 72;
  ZSTD_error_dstBuffer_null = 74;
  ZSTD_error_noForwardProgress_destFull = 80;
  ZSTD_error_noForwardProgress_inputEmpty = 82;
  ZSTD_error_frameIndex_tooLarge = 100;
  ZSTD_error_seekableIO = 102;
  ZSTD_error_dstBuffer_wrong = 104;
  ZSTD_error_srcBuffer_wrong = 105;
  ZSTD_error_sequenceProducer_failed = 106;
  ZSTD_error_externalSequences_invalid = 107;
  ZSTD_error_maxCode = 120;

  repStartValue: array[0..ZSTD_REP_NUM - 1] of U32 = (1, 4, 8);
  ZSTD_fcs_fieldSize: array[0..3] of size_t = (0, 2, 4, 8);
  ZSTD_did_fieldSize: array[0..3] of size_t = (0, 1, 2, 4);

  LL_bits: array[0..MaxLL] of U8 = (
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 2, 2, 3, 3, 4, 6, 7, 8, 9, 10, 11, 12,
    13, 14, 15, 16);
  LL_defaultNorm: array[0..MaxLL] of S16 = (
    4, 3, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1,
    2, 2, 2, 2, 2, 2, 2, 2, 2, 3, 2, 1, 1, 1, 1, 1,
    -1, -1, -1, -1);
  ML_bits: array[0..MaxML] of U8 = (
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    1, 1, 1, 1, 2, 2, 3, 3, 4, 4, 5, 7, 8, 9, 10, 11,
    12, 13, 14, 15, 16);
  ML_defaultNorm: array[0..MaxML] of S16 = (
    1, 4, 3, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, -1, -1,
    -1, -1, -1, -1, -1);
  OF_defaultNorm: array[0..DefaultMaxOff] of S16 = (
    1, 1, 1, 1, 1, 1, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1, -1, -1, -1, -1, -1);

type
  { ---- error helpers ---- }
  TZstdErrorCode = Integer;

  { ---- streaming buffers (same layout as zstd.h ZSTD_inBuffer / ZSTD_outBuffer) ---- }
  PZSTD_inBuffer = ^TZSTD_inBuffer;
  TZSTD_inBuffer = record
    src: Pointer;
    size: size_t;
    pos: size_t;
  end;
  PZSTD_outBuffer = ^TZSTD_outBuffer;
  TZSTD_outBuffer = record
    dst: Pointer;
    size: size_t;
    pos: size_t;
  end;

  TZSTD_bounds = record
    error: size_t;
    lowerBound: Integer;
    upperBound: Integer;
  end;

const
  { ZSTD_ResetDirective }
  ZSTD_reset_session_only = 1;
  ZSTD_reset_parameters = 2;
  ZSTD_reset_session_and_parameters = 3;

  { ZSTD_format_e }
  ZSTD_f_zstd1 = 0;
  ZSTD_f_zstd1_magicless = 1;

  { ZSTD_dictContentType_e }
  ZSTD_dct_auto = 0;
  ZSTD_dct_rawContent = 1;
  ZSTD_dct_fullDict = 2;

  { ZSTD_dictLoadMethod_e }
  ZSTD_dlm_byCopy = 0;
  ZSTD_dlm_byRef = 1;

function ZSTD_ERROR(code: Integer): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ERR_isError(code: size_t): Boolean; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ERR_getErrorCode(code: size_t): TZstdErrorCode; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ERR_getErrorString(code: TZstdErrorCode): PAnsiChar;
function ERR_getErrorName(code: size_t): PAnsiChar;

{ ---- memory helpers (little-endian host assumed: x86, x64, ARM) ---- }
function MEM_readLE16(p: Pointer): U16; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function MEM_readLE24(p: Pointer): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function MEM_readLE32(p: Pointer): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function MEM_readLE64(p: Pointer): UInt64; {$IFDEF HAS_INLINE}inline;{$ENDIF}
procedure MEM_writeLE16(p: Pointer; v: U16); {$IFDEF HAS_INLINE}inline;{$ENDIF}
procedure MEM_writeLE24(p: Pointer; v: U32); {$IFDEF HAS_INLINE}inline;{$ENDIF}
procedure MEM_writeLE32(p: Pointer; v: U32); {$IFDEF HAS_INLINE}inline;{$ENDIF}
procedure MEM_writeLE64(p: Pointer; v: UInt64); {$IFDEF HAS_INLINE}inline;{$ENDIF}

{ ---- bit scanning (tables are public so that the inline functions can be inlined across units) ---- }
const
  DeBruijnBytePos: array[0..31] of U32 = (0, 1, 28, 2, 29, 14, 24, 3,
    30, 22, 20, 15, 25, 17, 4, 8, 31, 27, 13, 23, 21, 19, 16, 7,
    26, 12, 18, 6, 11, 5, 10, 9);
  DeBruijnClz: array[0..31] of U32 = (0, 9, 1, 10, 13, 21, 2, 29,
    11, 14, 16, 18, 22, 25, 3, 30, 8, 12, 20, 28, 15, 17, 24, 7,
    19, 27, 23, 6, 26, 5, 4, 31);
  DeBruijn64: array[0..63] of U32 = (
    0, 1, 48, 2, 57, 49, 28, 3, 61, 58, 50, 42, 38, 29, 17, 4,
    62, 55, 59, 36, 53, 51, 43, 22, 45, 39, 33, 30, 24, 18, 12, 5,
    63, 47, 56, 27, 60, 41, 37, 16, 54, 35, 52, 21, 44, 32, 23, 11,
    46, 26, 40, 15, 34, 20, 31, 10, 25, 14, 19, 9, 13, 8, 7, 6);

function ZSTD_highbit32(val: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_countTrailingZeros32(val: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_countTrailingZeros64(val: UInt64): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_countLeadingZeros64(val: UInt64): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_NbCommonBytes(val: size_t): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}

type
  { ---- backward bitstream reader (bitstream.h) ----
    The bit container is always 64-bit (on Win32 too); this keeps a single
    code path that matches the reference 64-bit decoder exactly. }
  TBitContainer = UInt64;

  TBitDStreamStatus = (BIT_DStream_unfinished = 0, BIT_DStream_endOfBuffer = 1,
    BIT_DStream_completed = 2, BIT_DStream_overflow = 3);

  PBitDStream = ^TBitDStream;
  TBitDStream = record
    bitContainer: TBitContainer;
    bitsConsumed: U32;
    ptr: PByte;
    start: PByte;
    limitPtr: PByte;
  end;

const
  BIT_CONTAINER_BYTES = SizeOf(TBitContainer);
  BIT_CONTAINER_BITS = BIT_CONTAINER_BYTES * 8;

function BIT_initDStream(var bitD: TBitDStream; srcBuffer: Pointer; srcSize: size_t): size_t;
function BIT_lookBits(const bitD: TBitDStream; nbBits: U32): TBitContainer; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function BIT_lookBitsFast(const bitD: TBitDStream; nbBits: U32): TBitContainer; {$IFDEF HAS_INLINE}inline;{$ENDIF}
procedure BIT_skipBits(var bitD: TBitDStream; nbBits: U32); {$IFDEF HAS_INLINE}inline;{$ENDIF}
function BIT_readBits(var bitD: TBitDStream; nbBits: U32): TBitContainer; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function BIT_readBitsFast(var bitD: TBitDStream; nbBits: U32): TBitContainer; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function BIT_reloadDStreamFast(var bitD: TBitDStream): TBitDStreamStatus; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function BIT_reloadDStream(var bitD: TBitDStream): TBitDStreamStatus;
function BIT_endOfDStream(const bitD: TBitDStream): Boolean; {$IFDEF HAS_INLINE}inline;{$ENDIF}

{ ---- FSE ---- }
type
  PFSE_decode_t = ^TFSE_decode_t;
  TFSE_decode_t = packed record
    newState: U16;
    symbol: U8;
    nbBits: U8;
  end;
  TFSE_DTableHeader = packed record
    tableLog: U16;
    fastMode: U16;
  end;

  TFSE_DState = record
    state: size_t;
    table: PFSE_decode_t;
  end;

function FSE_TABLESTEP(tableSize: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}

function FSE_readNCount(normalizedCounter: PS16; var maxSVPtr: U32; var tableLogPtr: U32;
  headerBuffer: Pointer; hbSize: size_t): size_t;

{ Builds a byte-symbol FSE decoding table. dt points to 1 header cell + (1 shl tableLog) cells (4 bytes each). }
function FSE_buildDTable(dt: Pointer; normalizedCounter: PS16; maxSymbolValue, tableLog: U32): size_t;

{ Decompresses FSE-compressed bytes (header + bitstream), max table log maxLog. }
function FSE_decompress_wksp(dst: Pointer; dstCapacity: size_t; cSrc: Pointer; cSrcSize: size_t;
  maxLog: U32): size_t;

{ ---- Huffman stats ---- }
function HUF_readStats(huffWeight: PByte; hwSize: size_t; rankStats: PU32;
  var nbSymbolsPtr: U32; var tableLogPtr: U32; src: Pointer; srcSize: size_t): size_t;

{ ---- XXH64 ---- }
type
  PXXH64_state = ^TXXH64_state;
  TXXH64_state = record
    total_len: UInt64;
    v: array[0..3] of UInt64;
    mem64: array[0..3] of UInt64;
    memsize: U32;
  end;

procedure XXH64_reset(var state: TXXH64_state; seed: UInt64);
procedure XXH64_update(var state: TXXH64_state; input: Pointer; len: size_t);
function XXH64_digest(const state: TXXH64_state): UInt64;
function XXH64(input: Pointer; len: size_t; seed: UInt64): UInt64;

{ ---- misc ---- }
function ZSTD_MIN(a, b: size_t): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_MAX(a, b: size_t): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_limitCopy(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;

implementation

{ ======================================================================
  Errors
  ====================================================================== }

function ZSTD_ERROR(code: Integer): size_t;
begin
  Result := size_t(-ptrdiff_t(code));
end;

function ERR_isError(code: size_t): Boolean;
begin
  Result := code > size_t(-ptrdiff_t(ZSTD_error_maxCode));
end;

function ERR_getErrorCode(code: size_t): TZstdErrorCode;
begin
  if not ERR_isError(code) then
    Result := 0
  else
    Result := TZstdErrorCode(size_t(0) - code);
end;

function ERR_getErrorString(code: TZstdErrorCode): PAnsiChar;
begin
  case code of
    ZSTD_error_no_error: Result := 'No error detected';
    ZSTD_error_GENERIC: Result := 'Error (generic)';
    ZSTD_error_prefix_unknown: Result := 'Unknown frame descriptor';
    ZSTD_error_version_unsupported: Result := 'Version not supported';
    ZSTD_error_frameParameter_unsupported: Result := 'Unsupported frame parameter';
    ZSTD_error_frameParameter_windowTooLarge: Result := 'Frame requires too much memory for decoding';
    ZSTD_error_corruption_detected: Result := 'Data corruption detected';
    ZSTD_error_checksum_wrong: Result := 'Restored data doesn''t match checksum';
    ZSTD_error_literals_headerWrong: Result := 'Header of Literals'' block doesn''t respect format specification';
    ZSTD_error_parameter_unsupported: Result := 'Unsupported parameter';
    ZSTD_error_parameter_combination_unsupported: Result := 'Unsupported combination of parameters';
    ZSTD_error_parameter_outOfBound: Result := 'Parameter is out of bound';
    ZSTD_error_init_missing: Result := 'Context should be init first';
    ZSTD_error_memory_allocation: Result := 'Allocation error : not enough memory';
    ZSTD_error_workSpace_tooSmall: Result := 'workSpace buffer is not large enough';
    ZSTD_error_stage_wrong: Result := 'Operation not authorized at current processing stage';
    ZSTD_error_tableLog_tooLarge: Result := 'tableLog requires too much memory : unsupported';
    ZSTD_error_maxSymbolValue_tooLarge: Result := 'Unsupported max Symbol Value : too large';
    ZSTD_error_maxSymbolValue_tooSmall: Result := 'Specified maxSymbolValue is too small';
    ZSTD_error_cannotProduce_uncompressedBlock: Result := 'This mode cannot generate an uncompressed block';
    ZSTD_error_stabilityCondition_notRespected: Result := 'pledged buffer stability condition is not respected';
    ZSTD_error_dictionary_corrupted: Result := 'Dictionary is corrupted';
    ZSTD_error_dictionary_wrong: Result := 'Dictionary mismatch';
    ZSTD_error_dictionaryCreation_failed: Result := 'Cannot create Dictionary from provided samples';
    ZSTD_error_dstSize_tooSmall: Result := 'Destination buffer is too small';
    ZSTD_error_srcSize_wrong: Result := 'Src size is incorrect';
    ZSTD_error_dstBuffer_null: Result := 'Operation on NULL destination buffer';
    ZSTD_error_noForwardProgress_destFull: Result := 'Operation made no progress over multiple calls, due to output buffer being full';
    ZSTD_error_noForwardProgress_inputEmpty: Result := 'Operation made no progress over multiple calls, due to input being empty';
    ZSTD_error_frameIndex_tooLarge: Result := 'Frame index is too large';
    ZSTD_error_seekableIO: Result := 'An I/O error occurred when reading/seeking';
    ZSTD_error_dstBuffer_wrong: Result := 'Destination buffer is wrong';
    ZSTD_error_srcBuffer_wrong: Result := 'Source buffer is wrong';
    ZSTD_error_sequenceProducer_failed: Result := 'Block-level external sequence producer returned an error code';
    ZSTD_error_externalSequences_invalid: Result := 'External sequences are not valid';
  else
    Result := 'Unspecified error code';
  end;
end;

function ERR_getErrorName(code: size_t): PAnsiChar;
begin
  Result := ERR_getErrorString(ERR_getErrorCode(code));
end;

{ ======================================================================
  Memory
  ====================================================================== }

function MEM_readLE16(p: Pointer): U16;
begin
  Result := PU16(p)^;
end;

function MEM_readLE24(p: Pointer): U32;
begin
  Result := U32(PU16(p)^) + (U32(PByte(p)[2]) shl 16);
end;

function MEM_readLE32(p: Pointer): U32;
begin
  Result := PU32(p)^;
end;

function MEM_readLE64(p: Pointer): UInt64;
begin
  Result := PUInt64(p)^;
end;

procedure MEM_writeLE16(p: Pointer; v: U16);
begin
  PU16(p)^ := v;
end;

procedure MEM_writeLE24(p: Pointer; v: U32);
begin
  PU16(p)^ := U16(v);
  PByte(p)[2] := Byte(v shr 16);
end;

procedure MEM_writeLE32(p: Pointer; v: U32);
begin
  PU32(p)^ := v;
end;

procedure MEM_writeLE64(p: Pointer; v: UInt64);
begin
  PUInt64(p)^ := v;
end;

{ ======================================================================
  Bit scanning (portable De Bruijn versions from bits.h)
  ====================================================================== }


function ZSTD_highbit32(val: U32): U32;
begin
  { val must be <> 0 }
{$IF DEFINED(FPC) AND NOT DEFINED(ZSTD_NO_INTRINSICS)}
  Result := BsrDWord(val);
{$ELSE}
  val := val or (val shr 1);
  val := val or (val shr 2);
  val := val or (val shr 4);
  val := val or (val shr 8);
  val := val or (val shr 16);
  Result := DeBruijnClz[U32(val * $07C4ACDD) shr 27];
{$IFEND}
end;

function ZSTD_countTrailingZeros32(val: U32): U32;
begin
  { val must be <> 0 }
{$IF DEFINED(FPC) AND NOT DEFINED(ZSTD_NO_INTRINSICS)}
  Result := BsfDWord(val);
{$ELSE}
  Result := DeBruijnBytePos[U32((val and U32(-Integer(val))) * $077CB531) shr 27];
{$IFEND}
end;

function ZSTD_countTrailingZeros64(val: UInt64): U32;
{$IF NOT DEFINED(CPU64BITS)}
var
  lo: U32;
{$IFEND}
begin
  { val must be <> 0 }
{$IF DEFINED(FPC) AND NOT DEFINED(ZSTD_NO_INTRINSICS)}
  Result := BsfQWord(val);
{$ELSE}
{$IFDEF CPU64BITS}
  Result := DeBruijn64[((val and (not val + 1)) * UInt64($03F79D71B4CB0A89)) shr 58];
{$ELSE}
  lo := U32(val);
  if lo = 0 then
    Result := 32 + DeBruijnBytePos[U32((U32(val shr 32) and U32(-Integer(U32(val shr 32)))) * $077CB531) shr 27]
  else
    Result := DeBruijnBytePos[U32((lo and U32(-Integer(lo))) * $077CB531) shr 27];
{$ENDIF}
{$IFEND}
end;

function ZSTD_countLeadingZeros64(val: UInt64): U32;
var
  hi: U32;
begin
  hi := U32(val shr 32);
  if hi = 0 then
    Result := 32 + (31 - ZSTD_highbit32(U32(val)))
  else
    Result := 31 - ZSTD_highbit32(hi);
end;

function ZSTD_NbCommonBytes(val: size_t): U32;
begin
{$IFDEF CPU64BITS}
  Result := ZSTD_countTrailingZeros64(val) shr 3;
{$ELSE}
  Result := ZSTD_countTrailingZeros32(val) shr 3;
{$ENDIF}
end;

{ ======================================================================
  Bitstream decoder
  ====================================================================== }

function BIT_initDStream(var bitD: TBitDStream; srcBuffer: Pointer; srcSize: size_t): size_t;
var
  lastByte: Byte;
  src: PByte;
begin
  if srcSize < 1 then
  begin
    FillChar(bitD, SizeOf(bitD), 0);
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  src := PByte(srcBuffer);
  bitD.start := src;
  bitD.limitPtr := bitD.start + BIT_CONTAINER_BYTES;

  if srcSize >= BIT_CONTAINER_BYTES then
  begin
    bitD.ptr := src + srcSize - BIT_CONTAINER_BYTES;
    bitD.bitContainer := PUInt64(bitD.ptr)^;
    lastByte := src[srcSize - 1];
    if lastByte <> 0 then
      bitD.bitsConsumed := 8 - ZSTD_highbit32(lastByte)
    else
      bitD.bitsConsumed := 0;
    if lastByte = 0 then
    begin
      Result := ZSTD_ERROR(ZSTD_error_GENERIC);
      Exit;
    end;
  end
  else
  begin
    bitD.ptr := bitD.start;
    bitD.bitContainer := src[0];
    if srcSize >= 7 then Inc(bitD.bitContainer, TBitContainer(src[6]) shl (BIT_CONTAINER_BITS - 16));
    if srcSize >= 6 then Inc(bitD.bitContainer, TBitContainer(src[5]) shl (BIT_CONTAINER_BITS - 24));
    if srcSize >= 5 then Inc(bitD.bitContainer, TBitContainer(src[4]) shl (BIT_CONTAINER_BITS - 32));
    if srcSize >= 4 then Inc(bitD.bitContainer, TBitContainer(src[3]) shl 24);
    if srcSize >= 3 then Inc(bitD.bitContainer, TBitContainer(src[2]) shl 16);
    if srcSize >= 2 then Inc(bitD.bitContainer, TBitContainer(src[1]) shl 8);
    lastByte := src[srcSize - 1];
    if lastByte <> 0 then
      bitD.bitsConsumed := 8 - ZSTD_highbit32(lastByte)
    else
      bitD.bitsConsumed := 0;
    if lastByte = 0 then
    begin
      Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
      Exit;
    end;
    Inc(bitD.bitsConsumed, U32(BIT_CONTAINER_BYTES - srcSize) * 8);
  end;
  Result := srcSize;
end;

function BIT_lookBits(const bitD: TBitDStream; nbBits: U32): TBitContainer;
begin
  Result := (bitD.bitContainer shr ((BIT_CONTAINER_BITS - bitD.bitsConsumed - nbBits) and (BIT_CONTAINER_BITS - 1)))
    and ((TBitContainer(1) shl nbBits) - 1);
end;

function BIT_lookBitsFast(const bitD: TBitDStream; nbBits: U32): TBitContainer;
begin
  Result := (bitD.bitContainer shl (bitD.bitsConsumed and (BIT_CONTAINER_BITS - 1)))
    shr ((BIT_CONTAINER_BITS - nbBits) and (BIT_CONTAINER_BITS - 1));
end;

procedure BIT_skipBits(var bitD: TBitDStream; nbBits: U32);
begin
  Inc(bitD.bitsConsumed, nbBits);
end;

function BIT_readBits(var bitD: TBitDStream; nbBits: U32): TBitContainer;
begin
  Result := (bitD.bitContainer shr ((BIT_CONTAINER_BITS - bitD.bitsConsumed - nbBits) and (BIT_CONTAINER_BITS - 1)))
    and ((TBitContainer(1) shl nbBits) - 1);
  Inc(bitD.bitsConsumed, nbBits);
end;

function BIT_readBitsFast(var bitD: TBitDStream; nbBits: U32): TBitContainer;
begin
  Result := (bitD.bitContainer shl (bitD.bitsConsumed and (BIT_CONTAINER_BITS - 1)))
    shr ((BIT_CONTAINER_BITS - nbBits) and (BIT_CONTAINER_BITS - 1));
  Inc(bitD.bitsConsumed, nbBits);
end;

function BIT_reloadDStreamFast(var bitD: TBitDStream): TBitDStreamStatus;
begin
  if bitD.ptr < bitD.limitPtr then
  begin
    Result := BIT_DStream_overflow;
    Exit;
  end;
  Dec(bitD.ptr, bitD.bitsConsumed shr 3);
  bitD.bitsConsumed := bitD.bitsConsumed and 7;
  bitD.bitContainer := PUInt64(bitD.ptr)^;
  Result := BIT_DStream_unfinished;
end;

const
  BIT_zeroFilled: UInt64 = 0;

function BIT_reloadDStream(var bitD: TBitDStream): TBitDStreamStatus;
var
  nbBytes: U32;
begin
  if bitD.bitsConsumed > BIT_CONTAINER_BITS then
  begin
    bitD.ptr := PByte(@BIT_zeroFilled);
    Result := BIT_DStream_overflow;
    Exit;
  end;
  if bitD.ptr >= bitD.limitPtr then
  begin
    Dec(bitD.ptr, bitD.bitsConsumed shr 3);
    bitD.bitsConsumed := bitD.bitsConsumed and 7;
    bitD.bitContainer := PUInt64(bitD.ptr)^;
    Result := BIT_DStream_unfinished;
    Exit;
  end;
  if bitD.ptr = bitD.start then
  begin
    if bitD.bitsConsumed < BIT_CONTAINER_BITS then
      Result := BIT_DStream_endOfBuffer
    else
      Result := BIT_DStream_completed;
    Exit;
  end;
  { start < ptr < limitPtr => cautious update }
  nbBytes := bitD.bitsConsumed shr 3;
  Result := BIT_DStream_unfinished;
  if bitD.ptr - nbBytes < bitD.start then
  begin
    nbBytes := U32(bitD.ptr - bitD.start);
    Result := BIT_DStream_endOfBuffer;
  end;
  Dec(bitD.ptr, nbBytes);
  Dec(bitD.bitsConsumed, nbBytes * 8);
  bitD.bitContainer := PUInt64(bitD.ptr)^;
end;

function BIT_endOfDStream(const bitD: TBitDStream): Boolean;
begin
  Result := (bitD.ptr = bitD.start) and (bitD.bitsConsumed = BIT_CONTAINER_BITS);
end;

{ ======================================================================
  FSE NCount reader (entropy_common.c)
  ====================================================================== }

function FSE_TABLESTEP(tableSize: U32): U32;
begin
  Result := (tableSize shr 1) + (tableSize shr 3) + 3;
end;

function FSE_readNCount_body(normalizedCounter: PS16; var maxSVPtr: U32; var tableLogPtr: U32;
  headerBuffer: Pointer; hbSize: size_t): size_t;
var
  istart, iend, ip: PByte;
  nbBits, remaining, threshold, bitCount, repeats, max, count: Integer;
  bitStream: U32;
  charnum, maxSV1: U32;
  previous0: Boolean;
  buffer: array[0..7] of Byte;
  countSize: size_t;
begin
  istart := PByte(headerBuffer);
  iend := istart + hbSize;
  ip := istart;
  charnum := 0;
  maxSV1 := maxSVPtr + 1;
  previous0 := False;

  if hbSize < 8 then
  begin
    FillChar(buffer, SizeOf(buffer), 0);
    Move(headerBuffer^, buffer[0], hbSize);
    countSize := FSE_readNCount_body(normalizedCounter, maxSVPtr, tableLogPtr, @buffer[0], SizeOf(buffer));
    if ERR_isError(countSize) then
    begin
      Result := countSize;
      Exit;
    end;
    if countSize > hbSize then
    begin
      Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
      Exit;
    end;
    Result := countSize;
    Exit;
  end;

  FillChar(normalizedCounter^, (maxSVPtr + 1) * SizeOf(S16), 0);
  bitStream := MEM_readLE32(ip);
  nbBits := Integer(bitStream and $F) + FSE_MIN_TABLELOG;
  if nbBits > FSE_TABLELOG_ABSOLUTE_MAX then
  begin
    Result := ZSTD_ERROR(ZSTD_error_tableLog_tooLarge);
    Exit;
  end;
  bitStream := bitStream shr 4;
  bitCount := 4;
  tableLogPtr := U32(nbBits);
  remaining := (1 shl nbBits) + 1;
  threshold := 1 shl nbBits;
  Inc(nbBits);

  while True do
  begin
    if previous0 then
    begin
      repeats := Integer(ZSTD_countTrailingZeros32((not bitStream) or $80000000) shr 1);
      while repeats >= 12 do
      begin
        Inc(charnum, 3 * 12);
        if ip <= iend - 7 then
          Inc(ip, 3)
        else
        begin
          Dec(bitCount, Integer(8 * (iend - 7 - ip)));
          bitCount := bitCount and 31;
          ip := iend - 4;
        end;
        bitStream := MEM_readLE32(ip) shr bitCount;
        repeats := Integer(ZSTD_countTrailingZeros32((not bitStream) or $80000000) shr 1);
      end;
      Inc(charnum, 3 * U32(repeats));
      bitStream := bitStream shr (2 * repeats);
      Inc(bitCount, 2 * repeats);

      Inc(charnum, bitStream and 3);
      Inc(bitCount, 2);

      if charnum >= maxSV1 then Break;

      if (ip <= iend - 7) or (ip + (bitCount shr 3) <= iend - 4) then
      begin
        Inc(ip, bitCount shr 3);
        bitCount := bitCount and 7;
      end
      else
      begin
        Dec(bitCount, Integer(8 * (iend - 4 - ip)));
        bitCount := bitCount and 31;
        ip := iend - 4;
      end;
      bitStream := MEM_readLE32(ip) shr bitCount;
    end;

    max := (2 * threshold - 1) - remaining;
    if (bitStream and U32(threshold - 1)) < U32(max) then
    begin
      count := Integer(bitStream and U32(threshold - 1));
      Inc(bitCount, nbBits - 1);
    end
    else
    begin
      count := Integer(bitStream and U32(2 * threshold - 1));
      if count >= threshold then Dec(count, max);
      Inc(bitCount, nbBits);
    end;

    Dec(count); { extra accuracy }
    if count >= 0 then
      Dec(remaining, count)
    else
      Inc(remaining, count);
    normalizedCounter[charnum] := S16(count);
    Inc(charnum);
    previous0 := (count = 0);

    if remaining < threshold then
    begin
      if remaining <= 1 then Break;
      nbBits := Integer(ZSTD_highbit32(U32(remaining))) + 1;
      threshold := 1 shl (nbBits - 1);
    end;
    if charnum >= maxSV1 then Break;

    if (ip <= iend - 7) or (ip + (bitCount shr 3) <= iend - 4) then
    begin
      Inc(ip, bitCount shr 3);
      bitCount := bitCount and 7;
    end
    else
    begin
      Dec(bitCount, Integer(8 * (iend - 4 - ip)));
      bitCount := bitCount and 31;
      ip := iend - 4;
    end;
    bitStream := MEM_readLE32(ip) shr bitCount;
  end;

  if remaining <> 1 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  if charnum > maxSV1 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_maxSymbolValue_tooSmall);
    Exit;
  end;
  if bitCount > 32 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  maxSVPtr := charnum - 1;
  Inc(ip, (bitCount + 7) shr 3);
  Result := size_t(ip - istart);
end;

function FSE_readNCount(normalizedCounter: PS16; var maxSVPtr: U32; var tableLogPtr: U32;
  headerBuffer: Pointer; hbSize: size_t): size_t;
begin
  Result := FSE_readNCount_body(normalizedCounter, maxSVPtr, tableLogPtr, headerBuffer, hbSize);
end;

{ ======================================================================
  FSE decoder (fse_decompress.c), byte symbols
  ====================================================================== }

function FSE_buildDTable(dt: Pointer; normalizedCounter: PS16; maxSymbolValue, tableLog: U32): size_t;
var
  tableDecode: PFSE_decode_t;
  symbolNext: array[0..FSE_MAX_SYMBOL_VALUE] of U16;
  spread: array[0..(1 shl FSE_MAX_TABLELOG) + 8 - 1] of Byte;
  maxSV1, tableSize, highThreshold, tableMask, step, s, position, u: U32;
  DTableH: TFSE_DTableHeader;
  largeLimit: S16;
  i, n: Integer;
  pos: size_t;
  sv, add: UInt64;
  symbol: Byte;
  nextState: U32;
begin
  tableDecode := PFSE_decode_t(PByte(dt) + SizeOf(U32));
  maxSV1 := maxSymbolValue + 1;
  tableSize := U32(1) shl tableLog;
  highThreshold := tableSize - 1;

  if maxSymbolValue > FSE_MAX_SYMBOL_VALUE then
  begin
    Result := ZSTD_ERROR(ZSTD_error_maxSymbolValue_tooLarge);
    Exit;
  end;
  if tableLog > FSE_MAX_TABLELOG then
  begin
    Result := ZSTD_ERROR(ZSTD_error_tableLog_tooLarge);
    Exit;
  end;

  DTableH.tableLog := U16(tableLog);
  DTableH.fastMode := 1;
  largeLimit := S16(1 shl (tableLog - 1));
  for s := 0 to maxSV1 - 1 do
  begin
    if normalizedCounter[s] = -1 then
    begin
      tableDecode[highThreshold].symbol := Byte(s);
      Dec(highThreshold);
      symbolNext[s] := 1;
    end
    else
    begin
      if normalizedCounter[s] >= largeLimit then DTableH.fastMode := 0;
      symbolNext[s] := U16(normalizedCounter[s]);
    end;
  end;
  Move(DTableH, dt^, SizeOf(DTableH));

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
      tableDecode[position and tableMask].symbol := spread[s];
      tableDecode[(position + step) and tableMask].symbol := spread[s + 1];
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
      for i := 0 to Integer(normalizedCounter[s]) - 1 do
      begin
        tableDecode[position].symbol := Byte(s);
        position := (position + step) and tableMask;
        while position > highThreshold do
          position := (position + step) and tableMask;
      end;
    end;
    if position <> 0 then
    begin
      Result := ZSTD_ERROR(ZSTD_error_GENERIC);
      Exit;
    end;
  end;

  for u := 0 to tableSize - 1 do
  begin
    symbol := tableDecode[u].symbol;
    nextState := symbolNext[symbol];
    Inc(symbolNext[symbol]);
    tableDecode[u].nbBits := Byte(tableLog - ZSTD_highbit32(nextState));
    tableDecode[u].newState := U16((nextState shl tableDecode[u].nbBits) - tableSize);
  end;
  Result := 0;
end;

procedure FSE_initDState(var DState: TFSE_DState; var bitD: TBitDStream; dt: Pointer); {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  DState.state := size_t(BIT_readBits(bitD, TFSE_DTableHeader(dt^).tableLog));
  BIT_reloadDStream(bitD);
  DState.table := PFSE_decode_t(PByte(dt) + SizeOf(U32));
end;

function FSE_decodeSymbol(var DState: TFSE_DState; var bitD: TBitDStream): Byte; {$IFDEF HAS_INLINE}inline;{$ENDIF}
var
  DInfo: TFSE_decode_t;
begin
  DInfo := DState.table[DState.state];
  Result := DInfo.symbol;
  DState.state := DInfo.newState + size_t(BIT_readBits(bitD, DInfo.nbBits));
end;

function FSE_decompress_usingDTable(dst: Pointer; maxDstSize: size_t; cSrc: Pointer; cSrcSize: size_t;
  dt: Pointer): size_t;
var
  ostart, op, omax, olimit: PByte;
  bitD: TBitDStream;
  state1, state2: TFSE_DState;
  r: size_t;
begin
  ostart := PByte(dst);
  op := ostart;
  omax := op + maxDstSize;
  olimit := omax - 3;

  r := BIT_initDStream(bitD, cSrc, cSrcSize);
  if ERR_isError(r) then
  begin
    Result := r;
    Exit;
  end;
  FSE_initDState(state1, bitD, dt);
  FSE_initDState(state2, bitD, dt);
  if BIT_reloadDStream(bitD) = BIT_DStream_overflow then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;

  { 4 symbols per loop }
  while (BIT_reloadDStream(bitD) = BIT_DStream_unfinished) and (op < olimit) do
  begin
    op[0] := FSE_decodeSymbol(state1, bitD);
    op[1] := FSE_decodeSymbol(state2, bitD);
    op[2] := FSE_decodeSymbol(state1, bitD);
    op[3] := FSE_decodeSymbol(state2, bitD);
    Inc(op, 4);
  end;

  { tail }
  while True do
  begin
    if op > omax - 2 then
    begin
      Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
      Exit;
    end;
    op^ := FSE_decodeSymbol(state1, bitD);
    Inc(op);
    if BIT_reloadDStream(bitD) = BIT_DStream_overflow then
    begin
      op^ := FSE_decodeSymbol(state2, bitD);
      Inc(op);
      Break;
    end;
    if op > omax - 2 then
    begin
      Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
      Exit;
    end;
    op^ := FSE_decodeSymbol(state2, bitD);
    Inc(op);
    if BIT_reloadDStream(bitD) = BIT_DStream_overflow then
    begin
      op^ := FSE_decodeSymbol(state1, bitD);
      Inc(op);
      Break;
    end;
  end;
  Result := size_t(op - ostart);
end;

function FSE_decompress_wksp(dst: Pointer; dstCapacity: size_t; cSrc: Pointer; cSrcSize: size_t;
  maxLog: U32): size_t;
var
  ip: PByte;
  tableLog, maxSymbolValue: U32;
  ncount: array[0..FSE_MAX_SYMBOL_VALUE] of S16;
  dtable: array[0..(1 shl FSE_MAX_TABLELOG)] of U32; { header + cells }
  NCountLength, r: size_t;
begin
  ip := PByte(cSrc);
  maxSymbolValue := FSE_MAX_SYMBOL_VALUE;
  NCountLength := FSE_readNCount(@ncount[0], maxSymbolValue, tableLog, ip, cSrcSize);
  if ERR_isError(NCountLength) then
  begin
    Result := NCountLength;
    Exit;
  end;
  if tableLog > maxLog then
  begin
    Result := ZSTD_ERROR(ZSTD_error_tableLog_tooLarge);
    Exit;
  end;
  Inc(ip, NCountLength);
  Dec(cSrcSize, NCountLength);

  r := FSE_buildDTable(@dtable[0], @ncount[0], maxSymbolValue, tableLog);
  if ERR_isError(r) then
  begin
    Result := r;
    Exit;
  end;
  Result := FSE_decompress_usingDTable(dst, dstCapacity, ip, cSrcSize, @dtable[0]);
end;

{ ======================================================================
  HUF_readStats (entropy_common.c)
  ====================================================================== }

function HUF_readStats(huffWeight: PByte; hwSize: size_t; rankStats: PU32;
  var nbSymbolsPtr: U32; var tableLogPtr: U32; src: Pointer; srcSize: size_t): size_t;
var
  weightTotal, n, tableLog, total, rest, verif, lastWeight: U32;
  ip: PByte;
  iSize, oSize: size_t;
begin
  ip := PByte(src);
  if srcSize = 0 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  iSize := ip[0];

  if iSize >= 128 then
  begin { special header }
    oSize := iSize - 127;
    iSize := (oSize + 1) div 2;
    if iSize + 1 > srcSize then
    begin
      Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
      Exit;
    end;
    if oSize >= hwSize then
    begin
      Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
      Exit;
    end;
    Inc(ip);
    n := 0;
    while n < oSize do
    begin
      huffWeight[n] := ip[n div 2] shr 4;
      huffWeight[n + 1] := ip[n div 2] and 15;
      Inc(n, 2);
    end;
  end
  else
  begin { header compressed with FSE (normal case) }
    if iSize + 1 > srcSize then
    begin
      Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
      Exit;
    end;
    oSize := FSE_decompress_wksp(huffWeight, hwSize - 1, ip + 1, iSize, 6);
    if ERR_isError(oSize) then
    begin
      Result := oSize;
      Exit;
    end;
  end;

  { collect weight stats }
  FillChar(rankStats^, (HUF_TABLELOG_MAX + 1) * SizeOf(U32), 0);
  weightTotal := 0;
  if oSize > 0 then
    for n := 0 to U32(oSize) - 1 do
    begin
      if huffWeight[n] > HUF_TABLELOG_MAX then
      begin
        Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
        Exit;
      end;
      Inc(rankStats[huffWeight[n]]);
      Inc(weightTotal, (U32(1) shl huffWeight[n]) shr 1);
    end;
  if weightTotal = 0 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;

  { get last non-null symbol weight (implied, total must be 2^n) }
  tableLog := ZSTD_highbit32(weightTotal) + 1;
  if tableLog > HUF_TABLELOG_MAX then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  tableLogPtr := tableLog;
  total := U32(1) shl tableLog;
  rest := total - weightTotal;
  verif := U32(1) shl ZSTD_highbit32(rest);
  lastWeight := ZSTD_highbit32(rest) + 1;
  if verif <> rest then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  huffWeight[oSize] := Byte(lastWeight);
  Inc(rankStats[lastWeight]);

  { check tree construction validity }
  if (rankStats[1] < 2) or ((rankStats[1] and 1) <> 0) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;

  nbSymbolsPtr := U32(oSize + 1);
  Result := iSize + 1;
end;

{ ======================================================================
  XXH64
  ====================================================================== }

const
  XXH_PRIME64_1: UInt64 = UInt64($9E3779B185EBCA87);
  XXH_PRIME64_2: UInt64 = UInt64($C2B2AE3D27D4EB4F);
  XXH_PRIME64_3: UInt64 = UInt64($165667B19E3779F9);
  XXH_PRIME64_4: UInt64 = UInt64($85EBCA77C2B2AE63);
  XXH_PRIME64_5: UInt64 = UInt64($27D4EB2F165667C5);

function XXH_rotl64(x: UInt64; r: Integer): UInt64; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  Result := (x shl r) or (x shr (64 - r));
end;

function XXH64_round(acc, input: UInt64): UInt64; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  acc := acc + input * XXH_PRIME64_2;
  acc := XXH_rotl64(acc, 31);
  Result := acc * XXH_PRIME64_1;
end;

function XXH64_mergeRound(acc, val: UInt64): UInt64; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  val := XXH64_round(0, val);
  acc := acc xor val;
  Result := acc * XXH_PRIME64_1 + XXH_PRIME64_4;
end;

procedure XXH64_reset(var state: TXXH64_state; seed: UInt64);
begin
  FillChar(state, SizeOf(state), 0);
  state.v[0] := seed + XXH_PRIME64_1 + XXH_PRIME64_2;
  state.v[1] := seed + XXH_PRIME64_2;
  state.v[2] := seed;
  state.v[3] := seed - XXH_PRIME64_1;
end;

procedure XXH64_update(var state: TXXH64_state; input: Pointer; len: size_t);
var
  p, bEnd, limit: PByte;
  v1, v2, v3, v4: UInt64;
begin
  if (input = nil) or (len = 0) then Exit;
  p := PByte(input);
  bEnd := p + len;
  Inc(state.total_len, len);

  if state.memsize + len < 32 then
  begin { fill in tmp buffer }
    Move(p^, PByte(@state.mem64[0])[state.memsize], len);
    Inc(state.memsize, U32(len));
    Exit;
  end;

  if state.memsize <> 0 then
  begin { tmp buffer is full }
    Move(p^, PByte(@state.mem64[0])[state.memsize], 32 - state.memsize);
    state.v[0] := XXH64_round(state.v[0], state.mem64[0]);
    state.v[1] := XXH64_round(state.v[1], state.mem64[1]);
    state.v[2] := XXH64_round(state.v[2], state.mem64[2]);
    state.v[3] := XXH64_round(state.v[3], state.mem64[3]);
    Inc(p, 32 - state.memsize);
    state.memsize := 0;
  end;

  if p + 32 <= bEnd then
  begin
    limit := bEnd - 32;
    v1 := state.v[0]; v2 := state.v[1]; v3 := state.v[2]; v4 := state.v[3];
    repeat
      v1 := XXH64_round(v1, PUInt64(p)^); Inc(p, 8);
      v2 := XXH64_round(v2, PUInt64(p)^); Inc(p, 8);
      v3 := XXH64_round(v3, PUInt64(p)^); Inc(p, 8);
      v4 := XXH64_round(v4, PUInt64(p)^); Inc(p, 8);
    until p > limit;
    state.v[0] := v1; state.v[1] := v2; state.v[2] := v3; state.v[3] := v4;
  end;

  if p < bEnd then
  begin
    Move(p^, state.mem64[0], size_t(bEnd - p));
    state.memsize := U32(bEnd - p);
  end;
end;

function XXH64_finalize(h: UInt64; p: PByte; len: size_t): UInt64;
var
  k1: UInt64;
begin
  len := len and 31;
  while len >= 8 do
  begin
    k1 := XXH64_round(0, PUInt64(p)^);
    Inc(p, 8);
    h := h xor k1;
    h := XXH_rotl64(h, 27) * XXH_PRIME64_1 + XXH_PRIME64_4;
    Dec(len, 8);
  end;
  if len >= 4 then
  begin
    h := h xor (UInt64(PU32(p)^) * XXH_PRIME64_1);
    Inc(p, 4);
    h := XXH_rotl64(h, 23) * XXH_PRIME64_2 + XXH_PRIME64_3;
    Dec(len, 4);
  end;
  while len > 0 do
  begin
    h := h xor (UInt64(p^) * XXH_PRIME64_5);
    Inc(p);
    h := XXH_rotl64(h, 11) * XXH_PRIME64_1;
    Dec(len);
  end;
  { avalanche }
  h := h xor (h shr 33);
  h := h * XXH_PRIME64_2;
  h := h xor (h shr 29);
  h := h * XXH_PRIME64_3;
  h := h xor (h shr 32);
  Result := h;
end;

function XXH64_digest(const state: TXXH64_state): UInt64;
var
  h64: UInt64;
begin
  if state.total_len >= 32 then
  begin
    h64 := XXH_rotl64(state.v[0], 1) + XXH_rotl64(state.v[1], 7) +
      XXH_rotl64(state.v[2], 12) + XXH_rotl64(state.v[3], 18);
    h64 := XXH64_mergeRound(h64, state.v[0]);
    h64 := XXH64_mergeRound(h64, state.v[1]);
    h64 := XXH64_mergeRound(h64, state.v[2]);
    h64 := XXH64_mergeRound(h64, state.v[3]);
  end
  else
    h64 := state.v[2] { seed } + XXH_PRIME64_5;
  Inc(h64, state.total_len);
  Result := XXH64_finalize(h64, PByte(@state.mem64[0]), size_t(state.total_len));
end;

function XXH64(input: Pointer; len: size_t; seed: UInt64): UInt64;
var
  st: TXXH64_state;
begin
  XXH64_reset(st, seed);
  XXH64_update(st, input, len);
  Result := XXH64_digest(st);
end;

{ ======================================================================
  misc
  ====================================================================== }

function ZSTD_MIN(a, b: size_t): size_t;
begin
  if a < b then Result := a else Result := b;
end;

function ZSTD_MAX(a, b: size_t): size_t;
begin
  if a > b then Result := a else Result := b;
end;

function ZSTD_limitCopy(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_MIN(dstCapacity, srcSize);
  if Result > 0 then
    Move(src^, dst^, Result);
end;

end.
