{ ZstdCompressInternal.pas - Pure Pascal port of zstd 1.5.7
  Shared compressor types and inline helpers.

  Port of: lib/compress/zstd_compress_internal.h (types, window management,
           hashing, ZSTD_count, sequence store helpers).

  Copyright (c) Meta Platforms, Inc. and affiliates (original C code, BSD).
  Pascal translation for Delphi (XE2+) and Free Pascal (Delphi mode). }
unit ZstdCompressInternal;

{$I ZstdDefines.inc}

interface

uses
  ZstdCommon, ZstdEntropyEnc;

const
  { ZSTD_strategy }
  ZSTD_fast = 1;
  ZSTD_dfast = 2;
  ZSTD_greedy = 3;
  ZSTD_lazy = 4;
  ZSTD_lazy2 = 5;
  ZSTD_btlazy2 = 6;
  ZSTD_btopt = 7;
  ZSTD_btultra = 8;
  ZSTD_btultra2 = 9;

  { ZSTD_ParamSwitch_e }
  ZSTD_ps_auto = 0;
  ZSTD_ps_enable = 1;
  ZSTD_ps_disable = 2;

  { ZSTD_bufferMode_e }
  ZSTD_bm_buffered = 0;
  ZSTD_bm_stable = 1;

  { ZSTD_dictAttachPref_e }
  ZSTD_dictDefaultAttach = 0;
  ZSTD_dictForceAttach = 1;
  ZSTD_dictForceCopy = 2;
  ZSTD_dictForceLoad = 3;

  { ZSTD_EndDirective }
  ZSTD_e_continue = 0;
  ZSTD_e_flush = 1;
  ZSTD_e_end = 2;

  { SymbolEncodingType_e }
  set_basic = 0;
  set_rle = 1;
  set_compressed = 2;
  set_repeat = 3;

  { blockType_e }
  bt_raw = 0;
  bt_rle = 1;
  bt_compressed = 2;
  bt_reserved = 3;

  { ZSTD_longLengthType_e }
  ZSTD_llt_none = 0;
  ZSTD_llt_literalLength = 1;
  ZSTD_llt_matchLength = 2;

  { ZSTD_dictMode_e }
  ZSTD_noDict = 0;
  ZSTD_extDict = 1;
  ZSTD_dictMatchState = 2;
  ZSTD_dedicatedDictSearch = 3;

  { ZSTD_dictTableLoadMethod_e / ZSTD_tableFillPurpose_e }
  ZSTD_dtlm_fast = 0;
  ZSTD_dtlm_full = 1;
  ZSTD_tfp_forCCtx = 0;
  ZSTD_tfp_forCDict = 1;

  ZSTD_CLEVEL_DEFAULT = 3;
  ZSTD_MAX_CLEVEL = 22;

  ZSTD_WINDOWLOG_MIN = 10;
  ZSTD_HASHLOG_MIN = 6;
{$IFDEF CPU64BITS}
  ZSTD_CHAINLOG_MAX = 30;
{$ELSE}
  ZSTD_CHAINLOG_MAX = 29;
{$ENDIF}
  ZSTD_HASHLOG_MAX = 30; { MIN(ZSTD_WINDOWLOG_MAX, 30) }
  ZSTD_CHAINLOG_MIN = ZSTD_HASHLOG_MIN;
  ZSTD_SEARCHLOG_MAX = ZSTD_WINDOWLOG_MAX - 1;
  ZSTD_SEARCHLOG_MIN = 1;
  ZSTD_MINMATCH_MAX = 7;
  ZSTD_MINMATCH_MIN = 3;
  ZSTD_TARGETLENGTH_MAX = ZSTD_BLOCKSIZE_MAX;
  ZSTD_TARGETLENGTH_MIN = 0;
  ZSTD_STRATEGY_MIN = ZSTD_fast;
  ZSTD_STRATEGY_MAX = ZSTD_btultra2;
  ZSTD_BLOCKSIZE_MAX_MIN = 1 shl 10;
  ZSTD_OVERLAPLOG_MIN = 0;
  ZSTD_OVERLAPLOG_MAX = 9;
  ZSTD_LDM_HASHLOG_MIN = ZSTD_HASHLOG_MIN;
  ZSTD_LDM_HASHLOG_MAX = ZSTD_HASHLOG_MAX;
  ZSTD_LDM_MINMATCH_MIN = 4;
  ZSTD_LDM_MINMATCH_MAX = 4096;
  ZSTD_LDM_BUCKETSIZELOG_MIN = 1;
  ZSTD_LDM_BUCKETSIZELOG_MAX = 8;
  ZSTD_LDM_HASHRATELOG_MIN = 0;
  ZSTD_LDM_HASHRATELOG_MAX = ZSTD_WINDOWLOG_MAX - ZSTD_HASHLOG_MIN;
  ZSTD_LDM_DEFAULT_WINDOW_LOG = 27; { ZSTD_WINDOWLOG_LIMIT_DEFAULT }
  ZSTD_TARGETCBLOCKSIZE_MIN = 1340;
  ZSTD_TARGETCBLOCKSIZE_MAX = ZSTD_BLOCKSIZE_MAX;
  ZSTD_SRCSIZEHINT_MIN = 0;
  ZSTD_SRCSIZEHINT_MAX = MaxInt;
  ZSTD_BLOCKSPLITTER_LEVEL_MAX = 6;

  kSearchStrength = 8;
  HASH_READ_SIZE = 8;
  ZSTD_DUBT_UNSORTED_MARK = 1;
  ZSTD_WINDOW_START_INDEX = 2;
  ZSTD_ROW_HASH_CACHE_SIZE = 8;
  ZSTD_ROW_HASH_TAG_BITS = 8;
  ZSTD_SHORT_CACHE_TAG_BITS = 8;
  ZSTD_SHORT_CACHE_TAG_MASK = (1 shl ZSTD_SHORT_CACHE_TAG_BITS) - 1;
  ZSTD_HASHLOG3_MAX = 17;
  ZSTD_OPT_NUM = 1 shl 12;
  ZSTD_OPT_SIZE = ZSTD_OPT_NUM + 3;
  Litbits = 8;
  LitHufLog = 11;
  MaxLit = (1 shl Litbits) - 1;
  ZSTD_MAX_HUF_HEADER_SIZE = 128;
  ZSTD_MAX_FSE_HEADERS_SIZE = ((MaxML + 1) * MLFSELog + (MaxLL + 1) * LLFSELog + (MaxOff + 1) * OffFSELog + 7) div 8;
  LDM_BATCH_SIZE = 64;

  { ZSTD_CURRENT_MAX : the reference library is the 64-bit build; the
    32-bit build of zstd uses 2000 MB.  We follow the native word size. }
{$IFDEF CPU64BITS}
  ZSTD_CURRENT_MAX = U32(3500) * (1 shl 20);
{$ELSE}
  ZSTD_CURRENT_MAX = U32(2000) * (1 shl 20);
{$ENDIF}
  ZSTD_CHUNKSIZE_MAX = U32($FFFFFFFF) - ZSTD_CURRENT_MAX;

  { FSE CTable sizes (in U32) }
  FSE_CTABLE_OF_SIZE = 1 + (1 shl (OffFSELog - 1)) + ((MaxOff + 1) * 2);
  FSE_CTABLE_ML_SIZE = 1 + (1 shl (MLFSELog - 1)) + ((MaxML + 1) * 2);
  FSE_CTABLE_LL_SIZE = 1 + (1 shl (LLFSELog - 1)) + ((MaxLL + 1) * 2);
  HUF_CTABLE_SIZE_ST_255 = 255 + 2;

  prime3bytes = U32(506832829);
  prime4bytes = U32(2654435761);
  prime5bytes = UInt64(889523592379);
  prime6bytes = UInt64(227718039650203);
  prime7bytes = UInt64(58295818150454627);
  prime8bytes = UInt64($CF1BBCDCB7A56463);

type
  PZSTD_compressionParameters = ^TZSTD_compressionParameters;
  TZSTD_compressionParameters = record
    windowLog: U32;
    chainLog: U32;
    hashLog: U32;
    searchLog: U32;
    minMatch: U32;
    targetLength: U32;
    strategy: Integer;
  end;

  TZSTD_frameParameters = record
    contentSizeFlag: Integer;
    checksumFlag: Integer;
    noDictIDFlag: Integer;
  end;

  TZSTD_parameters = record
    cParams: TZSTD_compressionParameters;
    fParams: TZSTD_frameParameters;
  end;

  { ---- entropy tables ---- }
  PZSTD_hufCTables = ^TZSTD_hufCTables;
  TZSTD_hufCTables = record
    CTable: array[0..HUF_CTABLE_SIZE_ST_255 - 1] of HUF_CElt;
    repeatMode: Integer;
  end;

  PZSTD_fseCTables = ^TZSTD_fseCTables;
  TZSTD_fseCTables = record
    offcodeCTable: array[0..FSE_CTABLE_OF_SIZE - 1] of U32;
    matchlengthCTable: array[0..FSE_CTABLE_ML_SIZE - 1] of U32;
    litlengthCTable: array[0..FSE_CTABLE_LL_SIZE - 1] of U32;
    offcode_repeatMode: Integer;
    matchlength_repeatMode: Integer;
    litlength_repeatMode: Integer;
  end;

  PZSTD_entropyCTables = ^TZSTD_entropyCTables;
  TZSTD_entropyCTables = record
    huf: TZSTD_hufCTables;
    fse: TZSTD_fseCTables;
  end;

  PZSTD_compressedBlockState = ^TZSTD_compressedBlockState;
  TZSTD_compressedBlockState = record
    entropy: TZSTD_entropyCTables;
    rep: array[0..ZSTD_REP_NUM - 1] of U32;
  end;

  TRepcodes = record
    rep: array[0..ZSTD_REP_NUM - 1] of U32;
  end;

  { ---- sequence store ---- }
  PSeqDef = ^TSeqDef;
  TSeqDef = packed record
    offBase: U32;
    litLength: U16;
    mlBase: U16;
  end;

  PSeqStore = ^TSeqStore;
  TSeqStore = record
    sequencesStart: PSeqDef;
    sequences: PSeqDef;
    litStart: PByte;
    lit: PByte;
    llCode: PByte;
    mlCode: PByte;
    ofCode: PByte;
    maxNbSeq: size_t;
    maxNbLit: size_t;
    longLengthType: Integer;
    longLengthPos: U32;
  end;

  TZSTD_SequenceLength = record
    litLength: U32;
    matchLength: U32;
  end;

  { ---- entropy metadata (superblock / block splitter) ---- }
  TZSTD_hufCTablesMetadata = record
    hType: Integer;
    hufDesBuffer: array[0..ZSTD_MAX_HUF_HEADER_SIZE - 1] of Byte;
    hufDesSize: size_t;
  end;

  TZSTD_fseCTablesMetadata = record
    llType: Integer;
    ofType: Integer;
    mlType: Integer;
    fseTablesBuffer: array[0..ZSTD_MAX_FSE_HEADERS_SIZE - 1] of Byte;
    fseTablesSize: size_t;
    lastCountSize: size_t;
  end;

  PZSTD_entropyCTablesMetadata = ^TZSTD_entropyCTablesMetadata;
  TZSTD_entropyCTablesMetadata = record
    hufMetadata: TZSTD_hufCTablesMetadata;
    fseMetadata: TZSTD_fseCTablesMetadata;
  end;

  { ---- optimal parser state ---- }
  PZSTD_match = ^TZSTD_match;
  TZSTD_match = record
    off: U32;
    len: U32;
  end;

  PRawSeq = ^TRawSeq;
  TRawSeq = record
    offset: U32;
    litLength: U32;
    matchLength: U32;
  end;

  PRawSeqStore = ^TRawSeqStore;
  TRawSeqStore = record
    seq: PRawSeq;
    pos: size_t;
    posInSequence: size_t;
    size: size_t;
    capacity: size_t;
  end;

  PZSTD_optimal = ^TZSTD_optimal;
  TZSTD_optimal = record
    price: Integer;
    off: U32;
    mlen: U32;
    litlen: U32;
    rep: array[0..ZSTD_REP_NUM - 1] of U32;
  end;

  TOptState = record
    litFreq: PU32;
    litLengthFreq: PU32;
    matchLengthFreq: PU32;
    offCodeFreq: PU32;
    matchTable: PZSTD_match;
    priceTable: PZSTD_optimal;
    litSum: U32;
    litLengthSum: U32;
    matchLengthSum: U32;
    offCodeSum: U32;
    litSumBasePrice: U32;
    litLengthSumBasePrice: U32;
    matchLengthSumBasePrice: U32;
    offCodeSumBasePrice: U32;
    priceType: Integer; { zop_dynamic=0, zop_predef }
    symbolCosts: PZSTD_entropyCTables;
    literalCompressionMode: Integer;
  end;

  { ---- window ---- }
  PZSTD_window = ^TZSTD_window;
  TZSTD_window = record
    nextSrc: PByte;
    base: PByte;
    dictBase: PByte;
    dictLimit: U32;
    lowLimit: U32;
    nbOverflowCorrections: U32;
  end;

  PZSTD_MatchState = ^TZSTD_MatchState;
  TZSTD_MatchState = record
    window: TZSTD_window;
    loadedDictEnd: U32;
    nextToUpdate: U32;
    hashLog3: U32;
    rowHashLog: U32;
    tagTable: PByte;
    hashCache: array[0..ZSTD_ROW_HASH_CACHE_SIZE - 1] of U32;
    hashSalt: UInt64;
    hashSaltEntropy: U32;
    hashTable: PU32;
    hashTable3: PU32;
    chainTable: PU32;
    forceNonContiguous: Integer;
    dedicatedDictSearch: Integer;
    opt: TOptState;
    dictMatchState: PZSTD_MatchState;
    cParams: TZSTD_compressionParameters;
    ldmSeqStore: PRawSeqStore;
    prefetchCDictTables: Integer;
    lazySkipping: Integer;
  end;

  { ---- long distance matching ---- }
  PLdmEntry = ^TLdmEntry;
  TLdmEntry = record
    offset: U32;
    checksum: U32;
  end;

  TLdmMatchCandidate = record
    split: PByte;
    hash: U32;
    checksum: U32;
    bucket: PLdmEntry;
  end;

  PLdmState = ^TLdmState;
  TLdmState = record
    window: TZSTD_window;
    hashTable: PLdmEntry;
    loadedDictEnd: U32;
    bucketOffsets: PByte;
    splitIndices: array[0..LDM_BATCH_SIZE - 1] of size_t;
    matchCandidates: array[0..LDM_BATCH_SIZE - 1] of TLdmMatchCandidate;
  end;

  PLdmParams = ^TLdmParams;
  TLdmParams = record
    enableLdm: Integer;
    hashLog: U32;
    bucketSizeLog: U32;
    minMatchLength: U32;
    hashRateLog: U32;
    windowLog: U32;
  end;

  { ---- compression parameters ---- }
  PZSTD_CCtx_params = ^TZSTD_CCtx_params;
  TZSTD_CCtx_params = record
    format: Integer;
    cParams: TZSTD_compressionParameters;
    fParams: TZSTD_frameParameters;
    compressionLevel: Integer;
    forceWindow: Integer;
    targetCBlockSize: size_t;
    srcSizeHint: Integer;
    attachDictPref: Integer;
    literalCompressionMode: Integer;
    nbWorkers: Integer;
    jobSize: size_t;
    overlapLog: Integer;
    rsyncable: Integer;
    ldmParams: TLdmParams;
    enableDedicatedDictSearch: Integer;
    inBufferMode: Integer;
    outBufferMode: Integer;
    blockDelimiters: Integer;
    validateSequences: Integer;
    postBlockSplitter: Integer;
    preBlockSplitter_level: Integer;
    maxBlockSize: size_t;
    useRowMatchFinder: Integer;
    deterministicRefPrefix: Integer;
    prefetchCDictTables: Integer;
    enableMatchFinderFallback: Integer;
    searchForExternalRepcodes: Integer;
  end;

  TZSTD_BlockCompressor = function(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
    src: Pointer; srcSize: size_t): size_t;

{ ---- memory ---- }
function MEM_read16(p: Pointer): U16; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function MEM_read32(p: Pointer): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function MEM_read64(p: Pointer): UInt64; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function MEM_readST(p: Pointer): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}

{ ---- prefetch hint (no-op where the compiler has no intrinsic) ---- }
procedure ZSTD_prefetchL1(p: Pointer); {$IFDEF HAS_INLINE}inline;{$ENDIF}

{ ---- codes ---- }
function ZSTD_LLcode(litLength: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_MLcode(mlBase: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}

{ ---- match length ---- }
function ZSTD_count(pIn, pMatch, pInLimit: PByte): size_t;
function ZSTD_count_2segments(ip, match, iEnd, mEnd, iStart: PByte): size_t;

{ ---- hashing ---- }
function ZSTD_hash3Ptr(p: Pointer; h: U32): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_hash3PtrS(p: Pointer; h, s: U32): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_hash4Ptr(p: Pointer; h: U32): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_hash5Ptr(p: Pointer; h: U32): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_hash6Ptr(p: Pointer; h: U32): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_hash7Ptr(p: Pointer; h: U32): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_hash8Ptr(p: Pointer; h: U32): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_hashPtr(p: Pointer; hBits, mls: U32): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_hashPtrSalted(p: Pointer; hBits, mls: U32; hashSalt: UInt64): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}

function ZSTD_ipow(base, exponent: UInt64): UInt64;
function ZSTD_rollingHash_append(hash: UInt64; buf: Pointer; size: size_t): UInt64;
function ZSTD_rollingHash_compute(buf: Pointer; size: size_t): UInt64;
function ZSTD_rollingHash_primePower(length: U32): UInt64;
function ZSTD_rollingHash_rotate(hash: UInt64; toRemove, toAdd: Byte; primePower: UInt64): UInt64; {$IFDEF HAS_INLINE}inline;{$ENDIF}

{ ---- window ---- }
procedure ZSTD_window_clear(var window: TZSTD_window);
function ZSTD_window_isEmpty(const window: TZSTD_window): Boolean;
function ZSTD_window_hasExtDict(const window: TZSTD_window): Boolean; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_matchState_dictMode(ms: PZSTD_MatchState): Integer;
function ZSTD_window_needOverflowCorrection(const window: TZSTD_window; cycleLog, maxDist,
  loadedDictEnd: U32; src, srcEnd: Pointer): Boolean;
function ZSTD_window_correctOverflow(var window: TZSTD_window; cycleLog, maxDist: U32; src: Pointer): U32;
procedure ZSTD_window_enforceMaxDist(var window: TZSTD_window; blockEnd: Pointer; maxDist: U32;
  loadedDictEndPtr: PU32; dictMatchStatePtr: Pointer);
procedure ZSTD_checkDictValidity(const window: TZSTD_window; blockEnd: Pointer; maxDist: U32;
  var loadedDictEnd: U32; var dictMatchState: PZSTD_MatchState);
procedure ZSTD_window_init(var window: TZSTD_window);
function ZSTD_window_update(var window: TZSTD_window; src: Pointer; srcSize: size_t;
  forceNonContiguous: Integer): Boolean;
function ZSTD_getLowestMatchIndex(ms: PZSTD_MatchState; curr, windowLog: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_getLowestPrefixIndex(ms: PZSTD_MatchState; curr, windowLog: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_index_overlap_check(prefixLowestIndex, repIndex: U32): Boolean; {$IFDEF HAS_INLINE}inline;{$ENDIF}

{ ---- sequences ---- }
procedure ZSTD_storeSeqOnly(seqStorePtr: PSeqStore; litLength: size_t; offBase: U32; matchLength: size_t); {$IFDEF HAS_INLINE}inline;{$ENDIF}
procedure ZSTD_storeSeq(seqStorePtr: PSeqStore; litLength: size_t; literals, litLimit: PByte;
  offBase: U32; matchLength: size_t);
procedure ZSTD_updateRep(rep: PU32; offBase, ll0: U32);
function ZSTD_newRep(rep: PU32; offBase, ll0: U32): TRepcodes;
function ZSTD_getSequenceLength(seqStore: PSeqStore; seq: PSeqDef): TZSTD_SequenceLength;
procedure ZSTD_resetSeqStore(ssPtr: PSeqStore);

{ ---- blocks ---- }
function ZSTD_noCompressBlock(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t; lastBlock: U32): size_t;
function ZSTD_rleCompressBlock(dst: Pointer; dstCapacity: size_t; src: Byte; srcSize: size_t; lastBlock: U32): size_t;
function ZSTD_minGain(srcSize: size_t; strat: Integer): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_literalsCompressionIsDisabled(const cctxParams: TZSTD_CCtx_params): Boolean;
function ZSTD_cycleLog(hashLog: U32; strat: Integer): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}

{ ---- tagged indexes (CDict short cache) ---- }
procedure ZSTD_writeTaggedIndex(hashTable: PU32; hashAndTag: size_t; index: U32); {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_comparePackedTags(packedTag1, packedTag2: size_t): Boolean; {$IFDEF HAS_INLINE}inline;{$ENDIF}

const
  OFFBASE_REPCODE1 = 1;
  OFFBASE_REPCODE2 = 2;
  OFFBASE_REPCODE3 = 3;

implementation

const
  ZSTD_WindowDummy: array[0..3] of Byte = (32, 0, 0, 0); { the " " string of the C code }

function MEM_read16(p: Pointer): U16;
begin
  Result := PU16(p)^;
end;

function MEM_read32(p: Pointer): U32;
begin
  Result := PU32(p)^;
end;

function MEM_read64(p: Pointer): UInt64;
begin
  Result := PUInt64(p)^;
end;

function MEM_readST(p: Pointer): size_t;
begin
  Result := PNativeUInt(p)^;
end;

procedure ZSTD_prefetchL1(p: Pointer);
begin
{$IFDEF FPC}
  prefetch(PByte(p)^);
{$ENDIF}
end;

const
  LL_Code: array[0..63] of Byte = (
    0, 1, 2, 3, 4, 5, 6, 7,
    8, 9, 10, 11, 12, 13, 14, 15,
    16, 16, 17, 17, 18, 18, 19, 19,
    20, 20, 20, 20, 21, 21, 21, 21,
    22, 22, 22, 22, 22, 22, 22, 22,
    23, 23, 23, 23, 23, 23, 23, 23,
    24, 24, 24, 24, 24, 24, 24, 24,
    24, 24, 24, 24, 24, 24, 24, 24);
  ML_Code: array[0..127] of Byte = (
    0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
    16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31,
    32, 32, 33, 33, 34, 34, 35, 35, 36, 36, 36, 36, 37, 37, 37, 37,
    38, 38, 38, 38, 38, 38, 38, 38, 39, 39, 39, 39, 39, 39, 39, 39,
    40, 40, 40, 40, 40, 40, 40, 40, 40, 40, 40, 40, 40, 40, 40, 40,
    41, 41, 41, 41, 41, 41, 41, 41, 41, 41, 41, 41, 41, 41, 41, 41,
    42, 42, 42, 42, 42, 42, 42, 42, 42, 42, 42, 42, 42, 42, 42, 42,
    42, 42, 42, 42, 42, 42, 42, 42, 42, 42, 42, 42, 42, 42, 42, 42);

function ZSTD_LLcode(litLength: U32): U32;
begin
  if litLength > 63 then
    Result := ZSTD_highbit32(litLength) + 19
  else
    Result := LL_Code[litLength];
end;

function ZSTD_MLcode(mlBase: U32): U32;
begin
  if mlBase > 127 then
    Result := ZSTD_highbit32(mlBase) + 36
  else
    Result := ML_Code[mlBase];
end;

function ZSTD_count(pIn, pMatch, pInLimit: PByte): size_t;
var
  pStart, pInLoopLimit: PByte;
  diff: size_t;
begin
  pStart := pIn;
  pInLoopLimit := pInLimit - (SizeOf(size_t) - 1);
  if pIn < pInLoopLimit then
  begin
    diff := MEM_readST(pMatch) xor MEM_readST(pIn);
    if diff <> 0 then
    begin
      Result := ZSTD_NbCommonBytes(diff);
      Exit;
    end;
    Inc(pIn, SizeOf(size_t));
    Inc(pMatch, SizeOf(size_t));
    while pIn < pInLoopLimit do
    begin
      diff := MEM_readST(pMatch) xor MEM_readST(pIn);
      if diff = 0 then
      begin
        Inc(pIn, SizeOf(size_t));
        Inc(pMatch, SizeOf(size_t));
        Continue;
      end;
      Inc(pIn, ZSTD_NbCommonBytes(diff));
      Result := size_t(pIn - pStart);
      Exit;
    end;
  end;
{$IFDEF CPU64BITS}
  if (pIn < (pInLimit - 3)) and (MEM_read32(pMatch) = MEM_read32(pIn)) then
  begin
    Inc(pIn, 4);
    Inc(pMatch, 4);
  end;
{$ENDIF}
  if (pIn < (pInLimit - 1)) and (MEM_read16(pMatch) = MEM_read16(pIn)) then
  begin
    Inc(pIn, 2);
    Inc(pMatch, 2);
  end;
  if (pIn < pInLimit) and (pMatch^ = pIn^) then
    Inc(pIn);
  Result := size_t(pIn - pStart);
end;

function ZSTD_count_2segments(ip, match, iEnd, mEnd, iStart: PByte): size_t;
var
  vEnd: PByte;
  matchLength: size_t;
begin
  vEnd := ip + (mEnd - match);
  if vEnd > iEnd then
    vEnd := iEnd;
  matchLength := ZSTD_count(ip, match, vEnd);
  if match + matchLength <> mEnd then
  begin
    Result := matchLength;
    Exit;
  end;
  Result := matchLength + ZSTD_count(ip + matchLength, iStart, iEnd);
end;

{ ---- hashing ---- }

function ZSTD_hash3Ptr(p: Pointer; h: U32): size_t;
begin
  Result := U32(U32(PU32(p)^ shl (32 - 24)) * prime3bytes) shr (32 - h);
end;

function ZSTD_hash3PtrS(p: Pointer; h, s: U32): size_t;
begin
  Result := U32(U32(U32(PU32(p)^ shl (32 - 24)) * prime3bytes) xor s) shr (32 - h);
end;

function ZSTD_hash4Ptr(p: Pointer; h: U32): size_t;
begin
  Result := U32(PU32(p)^ * prime4bytes) shr (32 - h);
end;

function ZSTD_hash5Ptr(p: Pointer; h: U32): size_t;
begin
  Result := size_t(((PUInt64(p)^ shl (64 - 40)) * prime5bytes) shr (64 - h));
end;

function ZSTD_hash6Ptr(p: Pointer; h: U32): size_t;
begin
  Result := size_t(((PUInt64(p)^ shl (64 - 48)) * prime6bytes) shr (64 - h));
end;

function ZSTD_hash7Ptr(p: Pointer; h: U32): size_t;
begin
  Result := size_t(((PUInt64(p)^ shl (64 - 56)) * prime7bytes) shr (64 - h));
end;

function ZSTD_hash8Ptr(p: Pointer; h: U32): size_t;
begin
  Result := size_t((PUInt64(p)^ * prime8bytes) shr (64 - h));
end;

function ZSTD_hashPtr(p: Pointer; hBits, mls: U32): size_t;
begin
  case mls of
    5: Result := ZSTD_hash5Ptr(p, hBits);
    6: Result := ZSTD_hash6Ptr(p, hBits);
    7: Result := ZSTD_hash7Ptr(p, hBits);
    8: Result := ZSTD_hash8Ptr(p, hBits);
  else
    Result := ZSTD_hash4Ptr(p, hBits);
  end;
end;

function ZSTD_hashPtrSalted(p: Pointer; hBits, mls: U32; hashSalt: UInt64): size_t;
begin
  case mls of
    5: Result := size_t((((PUInt64(p)^ shl (64 - 40)) * prime5bytes) xor hashSalt) shr (64 - hBits));
    6: Result := size_t((((PUInt64(p)^ shl (64 - 48)) * prime6bytes) xor hashSalt) shr (64 - hBits));
    7: Result := size_t((((PUInt64(p)^ shl (64 - 56)) * prime7bytes) xor hashSalt) shr (64 - hBits));
    8: Result := size_t(((PUInt64(p)^ * prime8bytes) xor hashSalt) shr (64 - hBits));
  else
    Result := U32(U32(PU32(p)^ * prime4bytes) xor U32(hashSalt)) shr (32 - hBits);
  end;
end;

function ZSTD_ipow(base, exponent: UInt64): UInt64;
var
  power: UInt64;
begin
  power := 1;
  while exponent <> 0 do
  begin
    if (exponent and 1) <> 0 then
      power := power * base;
    exponent := exponent shr 1;
    base := base * base;
  end;
  Result := power;
end;

const
  ZSTD_ROLL_HASH_CHAR_OFFSET = 10;

function ZSTD_rollingHash_append(hash: UInt64; buf: Pointer; size: size_t): UInt64;
var
  pos: size_t;
  istart: PByte;
begin
  istart := buf;
  pos := 0;
  while pos < size do
  begin
    hash := hash * prime8bytes;
    hash := hash + UInt64(istart[pos] + ZSTD_ROLL_HASH_CHAR_OFFSET);
    Inc(pos);
  end;
  Result := hash;
end;

function ZSTD_rollingHash_compute(buf: Pointer; size: size_t): UInt64;
begin
  Result := ZSTD_rollingHash_append(0, buf, size);
end;

function ZSTD_rollingHash_primePower(length: U32): UInt64;
begin
  Result := ZSTD_ipow(prime8bytes, length - 1);
end;

function ZSTD_rollingHash_rotate(hash: UInt64; toRemove, toAdd: Byte; primePower: UInt64): UInt64;
begin
  hash := hash - (UInt64(toRemove + ZSTD_ROLL_HASH_CHAR_OFFSET) * primePower);
  hash := hash * prime8bytes;
  hash := hash + UInt64(toAdd + ZSTD_ROLL_HASH_CHAR_OFFSET);
  Result := hash;
end;

{ ---- window ---- }

procedure ZSTD_window_clear(var window: TZSTD_window);
var
  endT: U32;
begin
  endT := U32(size_t(window.nextSrc - window.base));
  window.lowLimit := endT;
  window.dictLimit := endT;
end;

function ZSTD_window_isEmpty(const window: TZSTD_window): Boolean;
begin
  Result := (window.dictLimit = ZSTD_WINDOW_START_INDEX) and
    (window.lowLimit = ZSTD_WINDOW_START_INDEX) and
    ((window.nextSrc - window.base) = ZSTD_WINDOW_START_INDEX);
end;

function ZSTD_window_hasExtDict(const window: TZSTD_window): Boolean;
begin
  Result := window.lowLimit < window.dictLimit;
end;

function ZSTD_matchState_dictMode(ms: PZSTD_MatchState): Integer;
begin
  if ZSTD_window_hasExtDict(ms^.window) then
    Result := ZSTD_extDict
  else if ms^.dictMatchState <> nil then
  begin
    if ms^.dictMatchState^.dedicatedDictSearch <> 0 then
      Result := ZSTD_dedicatedDictSearch
    else
      Result := ZSTD_dictMatchState;
  end
  else
    Result := ZSTD_noDict;
end;

function ZSTD_window_needOverflowCorrection(const window: TZSTD_window; cycleLog, maxDist,
  loadedDictEnd: U32; src, srcEnd: Pointer): Boolean;
var
  curr: U32;
begin
  curr := U32(size_t(PByte(srcEnd) - window.base));
  Result := curr > ZSTD_CURRENT_MAX;
end;

function ZSTD_window_correctOverflow(var window: TZSTD_window; cycleLog, maxDist: U32; src: Pointer): U32;
var
  cycleSize, cycleMask, curr, currentCycle, currentCycleCorrection, newCurrent, correction: U32;
begin
  cycleSize := U32(1) shl cycleLog;
  cycleMask := cycleSize - 1;
  curr := U32(size_t(PByte(src) - window.base));
  currentCycle := curr and cycleMask;
  if currentCycle < ZSTD_WINDOW_START_INDEX then
  begin
    if cycleSize > ZSTD_WINDOW_START_INDEX then
      currentCycleCorrection := cycleSize
    else
      currentCycleCorrection := ZSTD_WINDOW_START_INDEX;
  end
  else
    currentCycleCorrection := 0;
  if maxDist > cycleSize then
    newCurrent := currentCycle + currentCycleCorrection + maxDist
  else
    newCurrent := currentCycle + currentCycleCorrection + cycleSize;
  correction := curr - newCurrent;
  window.base := window.base + correction;
  window.dictBase := window.dictBase + correction;
  if window.lowLimit < U32(correction + ZSTD_WINDOW_START_INDEX) then
    window.lowLimit := ZSTD_WINDOW_START_INDEX
  else
    Dec(window.lowLimit, correction);
  if window.dictLimit < U32(correction + ZSTD_WINDOW_START_INDEX) then
    window.dictLimit := ZSTD_WINDOW_START_INDEX
  else
    Dec(window.dictLimit, correction);
  Inc(window.nbOverflowCorrections);
  Result := correction;
end;

procedure ZSTD_window_enforceMaxDist(var window: TZSTD_window; blockEnd: Pointer; maxDist: U32;
  loadedDictEndPtr: PU32; dictMatchStatePtr: Pointer);
var
  blockEndIdx, loadedDictEnd, newLowLimit: U32;
begin
  blockEndIdx := U32(size_t(PByte(blockEnd) - window.base));
  if loadedDictEndPtr <> nil then
    loadedDictEnd := loadedDictEndPtr^
  else
    loadedDictEnd := 0;
  if blockEndIdx > U32(maxDist + loadedDictEnd) then
  begin
    newLowLimit := blockEndIdx - maxDist;
    if window.lowLimit < newLowLimit then
      window.lowLimit := newLowLimit;
    if window.dictLimit < window.lowLimit then
      window.dictLimit := window.lowLimit;
    if loadedDictEndPtr <> nil then
      loadedDictEndPtr^ := 0;
    if dictMatchStatePtr <> nil then
      PPointer(dictMatchStatePtr)^ := nil;
  end;
end;

procedure ZSTD_checkDictValidity(const window: TZSTD_window; blockEnd: Pointer; maxDist: U32;
  var loadedDictEnd: U32; var dictMatchState: PZSTD_MatchState);
var
  blockEndIdx: U32;
begin
  blockEndIdx := U32(size_t(PByte(blockEnd) - window.base));
  if (blockEndIdx > U32(loadedDictEnd + maxDist)) or (loadedDictEnd <> window.dictLimit) then
  begin
    loadedDictEnd := 0;
    dictMatchState := nil;
  end;
end;

procedure ZSTD_window_init(var window: TZSTD_window);
begin
  FillChar(window, SizeOf(window), 0);
  window.base := @ZSTD_WindowDummy[0];
  window.dictBase := @ZSTD_WindowDummy[0];
  window.dictLimit := ZSTD_WINDOW_START_INDEX;
  window.lowLimit := ZSTD_WINDOW_START_INDEX;
  window.nextSrc := window.base + ZSTD_WINDOW_START_INDEX;
  window.nbOverflowCorrections := 0;
end;

function ZSTD_window_update(var window: TZSTD_window; src: Pointer; srcSize: size_t;
  forceNonContiguous: Integer): Boolean;
var
  ip: PByte;
  distanceFromBase, highInputIdx: size_t;
  lowLimitMax: U32;
begin
  ip := src;
  Result := True;
  if srcSize = 0 then
    Exit;
  if (ip <> window.nextSrc) or (forceNonContiguous <> 0) then
  begin
    distanceFromBase := size_t(window.nextSrc - window.base);
    window.lowLimit := window.dictLimit;
    window.dictLimit := U32(distanceFromBase);
    window.dictBase := window.base;
    window.base := ip - distanceFromBase;
    if U32(window.dictLimit - window.lowLimit) < HASH_READ_SIZE then
      window.lowLimit := window.dictLimit;
    Result := False;
  end;
  window.nextSrc := ip + srcSize;
  if (ip + srcSize > window.dictBase + window.lowLimit) and
     (ip < window.dictBase + window.dictLimit) then
  begin
    highInputIdx := size_t((ip + srcSize) - window.dictBase);
    if highInputIdx > size_t(window.dictLimit) then
      lowLimitMax := window.dictLimit
    else
      lowLimitMax := U32(highInputIdx);
    window.lowLimit := lowLimitMax;
  end;
end;

function ZSTD_getLowestMatchIndex(ms: PZSTD_MatchState; curr, windowLog: U32): U32;
var
  maxDistance, lowestValid, withinWindow: U32;
begin
  maxDistance := U32(1) shl windowLog;
  lowestValid := ms^.window.lowLimit;
  if U32(curr - lowestValid) > maxDistance then
    withinWindow := curr - maxDistance
  else
    withinWindow := lowestValid;
  if ms^.loadedDictEnd <> 0 then
    Result := lowestValid
  else
    Result := withinWindow;
end;

function ZSTD_getLowestPrefixIndex(ms: PZSTD_MatchState; curr, windowLog: U32): U32;
var
  maxDistance, lowestValid, withinWindow: U32;
begin
  maxDistance := U32(1) shl windowLog;
  lowestValid := ms^.window.dictLimit;
  if U32(curr - lowestValid) > maxDistance then
    withinWindow := curr - maxDistance
  else
    withinWindow := lowestValid;
  if ms^.loadedDictEnd <> 0 then
    Result := lowestValid
  else
    Result := withinWindow;
end;

function ZSTD_index_overlap_check(prefixLowestIndex, repIndex: U32): Boolean;
begin
  Result := U32((prefixLowestIndex - 1) - repIndex) >= 3;
end;

{ ---- sequences ---- }

procedure ZSTD_storeSeqOnly(seqStorePtr: PSeqStore; litLength: size_t; offBase: U32; matchLength: size_t);
var
  mlBase: size_t;
  seq: PSeqDef;
begin
  seq := seqStorePtr^.sequences;
  if litLength > $FFFF then
  begin
    seqStorePtr^.longLengthType := ZSTD_llt_literalLength;
    seqStorePtr^.longLengthPos := U32(seq - seqStorePtr^.sequencesStart);
  end;
  seq^.litLength := U16(litLength);
  seq^.offBase := offBase;
  mlBase := matchLength - MINMATCH;
  if mlBase > $FFFF then
  begin
    seqStorePtr^.longLengthType := ZSTD_llt_matchLength;
    seqStorePtr^.longLengthPos := U32(seq - seqStorePtr^.sequencesStart);
  end;
  seq^.mlBase := U16(mlBase);
  Inc(seqStorePtr^.sequences);
end;

procedure ZSTD_storeSeq(seqStorePtr: PSeqStore; litLength: size_t; literals, litLimit: PByte;
  offBase: U32; matchLength: size_t);
var
  d: PByte;
begin
  d := seqStorePtr^.lit;
  if litLength <= 16 then
  begin
    { literals are always readable up to litLimit; copy exactly }
    while litLength >= 8 do
    begin
      PUInt64(d)^ := PUInt64(literals)^;
      Inc(d, 8); Inc(literals, 8); Dec(litLength, 8);
    end;
    while litLength > 0 do
    begin
      d^ := literals^;
      Inc(d); Inc(literals); Dec(litLength);
    end;
    litLength := size_t(d - seqStorePtr^.lit);
  end
  else
    Move(literals^, d^, litLength);
  Inc(seqStorePtr^.lit, litLength);
  ZSTD_storeSeqOnly(seqStorePtr, litLength, offBase, matchLength);
end;

procedure ZSTD_updateRep(rep: PU32; offBase, ll0: U32);
var
  repCode, currentOffset: U32;
begin
  if offBase > ZSTD_REP_NUM then
  begin
    rep[2] := rep[1];
    rep[1] := rep[0];
    rep[0] := offBase - ZSTD_REP_NUM;
  end
  else
  begin
    repCode := offBase - 1 + ll0;
    if repCode > 0 then
    begin
      if repCode = ZSTD_REP_NUM then
        currentOffset := rep[0] - 1
      else
        currentOffset := rep[repCode];
      if repCode >= 2 then
        rep[2] := rep[1];
      rep[1] := rep[0];
      rep[0] := currentOffset;
    end;
  end;
end;

function ZSTD_newRep(rep: PU32; offBase, ll0: U32): TRepcodes;
begin
  Result.rep[0] := rep[0];
  Result.rep[1] := rep[1];
  Result.rep[2] := rep[2];
  ZSTD_updateRep(@Result.rep[0], offBase, ll0);
end;

function ZSTD_getSequenceLength(seqStore: PSeqStore; seq: PSeqDef): TZSTD_SequenceLength;
begin
  Result.litLength := seq^.litLength;
  Result.matchLength := U32(seq^.mlBase) + MINMATCH;
  if seqStore^.longLengthPos = U32(seq - seqStore^.sequencesStart) then
  begin
    if seqStore^.longLengthType = ZSTD_llt_literalLength then
      Inc(Result.litLength, $10000);
    if seqStore^.longLengthType = ZSTD_llt_matchLength then
      Inc(Result.matchLength, $10000);
  end;
end;

procedure ZSTD_resetSeqStore(ssPtr: PSeqStore);
begin
  ssPtr^.lit := ssPtr^.litStart;
  ssPtr^.sequences := ssPtr^.sequencesStart;
  ssPtr^.longLengthType := ZSTD_llt_none;
end;

{ ---- blocks ---- }

function ZSTD_noCompressBlock(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t; lastBlock: U32): size_t;
var
  cBlockHeader24: U32;
begin
  cBlockHeader24 := lastBlock + (U32(bt_raw) shl 1) + U32(srcSize shl 3);
  if srcSize + ZSTD_BLOCKHEADERSIZE > dstCapacity then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  MEM_writeLE24(dst, cBlockHeader24);
  if srcSize > 0 then
    Move(src^, (PByte(dst) + ZSTD_BLOCKHEADERSIZE)^, srcSize);
  Result := ZSTD_BLOCKHEADERSIZE + srcSize;
end;

function ZSTD_rleCompressBlock(dst: Pointer; dstCapacity: size_t; src: Byte; srcSize: size_t; lastBlock: U32): size_t;
var
  cBlockHeader: U32;
begin
  cBlockHeader := lastBlock + (U32(bt_rle) shl 1) + U32(srcSize shl 3);
  if dstCapacity < 4 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  MEM_writeLE24(dst, cBlockHeader);
  PByte(dst)[3] := src;
  Result := 4;
end;

function ZSTD_minGain(srcSize: size_t; strat: Integer): size_t;
var
  minlog: U32;
begin
  if strat >= ZSTD_btultra then
    minlog := U32(strat) - 1
  else
    minlog := 6;
  Result := (srcSize shr minlog) + 2;
end;

function ZSTD_literalsCompressionIsDisabled(const cctxParams: TZSTD_CCtx_params): Boolean;
begin
  case cctxParams.literalCompressionMode of
    ZSTD_ps_enable: Result := False;
    ZSTD_ps_disable: Result := True;
  else
    Result := (cctxParams.cParams.strategy = ZSTD_fast) and (cctxParams.cParams.targetLength > 0);
  end;
end;

function ZSTD_cycleLog(hashLog: U32; strat: Integer): U32;
begin
  if strat >= ZSTD_btlazy2 then
    Result := hashLog - 1
  else
    Result := hashLog;
end;

procedure ZSTD_writeTaggedIndex(hashTable: PU32; hashAndTag: size_t; index: U32);
begin
  hashTable[hashAndTag shr ZSTD_SHORT_CACHE_TAG_BITS] :=
    (index shl ZSTD_SHORT_CACHE_TAG_BITS) or U32(hashAndTag and ZSTD_SHORT_CACHE_TAG_MASK);
end;

function ZSTD_comparePackedTags(packedTag1, packedTag2: size_t): Boolean;
begin
  Result := (packedTag1 and ZSTD_SHORT_CACHE_TAG_MASK) = (packedTag2 and ZSTD_SHORT_CACHE_TAG_MASK);
end;

end.
