{ ZSTDLib.pas - native replacement for the C-object based ZSTDLib.pas

  Same unit name, same types and same function names / signatures as the
  original ZSTDLib.pas (zstd 1.5.7 linked from .obj / .o files), but every
  function is implemented in pure Pascal by the units of this port:

    ZstdCommon, ZstdEntropyEnc, ZstdHufDec, ZstdDecompress    (decoder)
    ZstdCompress*, ZstdFast, ZstdDoubleFast, ZstdLazy,
    ZstdOpt, ZstdLdm                                          (compressor)
    ZstdThreading, ZstdMT                                     (nbWorkers >= 1)

  No .obj / .o files, no C runtime, no "libc" unit. ZSTDStream.pas compiles
  unchanged against this unit. Compressed output is byte-identical to the C
  library for the same parameters.

  Differences with the original unit:
  - ZSTD_customMem / ZSTDMT_createCCtx_advanced: custom allocators are
    accepted but ignored (the Pascal memory manager is always used).
  - The internal C entry points ZSTD_selectBlockCompressor,
    ZSTD_resetSeqStore, ZSTD_seqToCodes, ZSTD_loadDEntropy and
    ZSTD_buildBlockEntropyStats are not exported: they take pointers to
    internal C structures whose layout is not reproduced.
  - Extra functions at the end of the interface (marked "additions").
}
unit ZSTDLib;

{$I ZstdDefines.inc}
{$MINENUMSIZE 4}

interface

uses
  ZstdCommon, ZstdCompressInternal, ZstdCompress, ZstdDecompress, ZstdEntropyEnc, ZstdCompressLitSeq
{$IFNDEF ZSTD_NO_MULTITHREAD}
  , ZstdThreading, ZstdMT
{$ENDIF}
  ;

const
  ZSTD_VERSION_MAJOR = 1;
  ZSTD_VERSION_MINOR = 5;
  ZSTD_VERSION_RELEASE = 7;
  ZSTD_VERSION_NUMBER = ZSTD_VERSION_MAJOR * 100 * 100 + ZSTD_VERSION_MINOR *
    100 + ZSTD_VERSION_RELEASE;
  ZSTD_VERSION_STRING = '1.5.7';
  ZSTD_CLEVEL_DEFAULT = 3;
  ZSTD_REP_NUM = 3;

type
  ZSTD_ErrorCode = (ZSTD_error_no_error = 0, ZSTD_error_GENERIC = 1,
    ZSTD_error_prefix_unknown = 10, ZSTD_error_version_unsupported = 12,
    ZSTD_error_frameParameter_unsupported = 14,
    ZSTD_error_frameParameter_windowTooLarge = 16,
    ZSTD_error_corruption_detected = 20, ZSTD_error_checksum_wrong = 22,
    ZSTD_error_dictionary_corrupted = 30, ZSTD_error_dictionary_wrong = 32,
    ZSTD_error_dictionaryCreation_failed = 34,
    ZSTD_error_parameter_unsupported = 40, ZSTD_error_parameter_outOfBound = 42,
    ZSTD_error_tableLog_tooLarge = 44, ZSTD_error_maxSymbolValue_tooLarge = 46,
    ZSTD_error_maxSymbolValue_tooSmall = 48, ZSTD_error_stage_wrong = 60,
    ZSTD_error_init_missing = 62, ZSTD_error_memory_allocation = 64,
    ZSTD_error_workSpace_tooSmall = 66, ZSTD_error_dstSize_tooSmall = 70,
    ZSTD_error_srcSize_wrong = 72, ZSTD_error_dstBuffer_null = 74,
    // following error codes are __NOT STABLE__, they can be removed or changed in future versions
    ZSTD_error_frameIndex_tooLarge = 100, ZSTD_error_seekableIO = 102,
    ZSTD_error_dstBuffer_wrong = 104, ZSTD_error_srcBuffer_wrong = 105,
    ZSTD_error_maxCode = 120
    // never EVER use this value directly, it can change in future versions! Use ZSTD_isError() instead
    );
  ZSTD_strategy = (ZSTD_fast = 1, ZSTD_dfast = 2, ZSTD_greedy = 3,
    ZSTD_lazy = 4, ZSTD_lazy2 = 5, ZSTD_btlazy2 = 6, ZSTD_btopt = 7,
    ZSTD_btultra = 8, ZSTD_btultra2 = 9);
  ZSTD_OptPrice_e = (zop_dynamic = 0, zop_predef);
  ZSTD_literalCompressionMode_e = (ZSTD_lcm_auto = 0,
    { Automatically determine the compression mode based on the compression level.
      Negative compression levels will be uncompressed, and positive compression
      levels will be compressed. }
    ZSTD_lcm_huffman = 1,
    { Always attempt Huffman compression. Uncompressed literals will still be
      emitted if Huffman compression is not profitable. }
    ZSTD_lcm_uncompressed = 2 { Always emit uncompressed literals. }
    );

  optState_t = record
    litFreq: Pointer;         // table of literals statistics, of size 256
    litLengthFreq: Pointer;   // table of litLength statistics, of size (MaxLL+1)
    matchLengthFreq: Pointer; // table of matchLength statistics, of size (MaxML+1)
    offCodeFreq: Pointer;     // table of offCode statistics, of size (MaxOff+1)
    matchTable: Pointer;      // list of found matches, of size ZSTD_OPT_NUM+1
    priceTable: Pointer;      // All positions tracked by optimal parser, of size ZSTD_OPT_NUM+1
    litSum: Cardinal;         // nb of literals
    litLengthSum: Cardinal;   // nb of litLength codes
    matchLengthSum: Cardinal; // nb of matchLength codes
    offCodeSum: Cardinal;     // nb of offset codes
    litSumBasePrice: Cardinal;         // to compare to log2(litfreq)
    litLengthSumBasePrice: Cardinal;   // to compare to log2(llfreq)
    matchLengthSumBasePrice: Cardinal; // to compare to log2(mlfreq)
    offCodeSumBasePrice: Cardinal;     // to compare to log2(offreq)
    priceType: ZSTD_OptPrice_e; // prices can be determined dynamically, or follow a pre-defined cost structure
    symbolCosts: Pointer;       // pre-calculated dictionary statistics
    literalCompressionMode: ZSTD_literalCompressionMode_e;
  end;

  ZSTD_window_t = record
    nextSrc: Pointer;   // next block here to continue on current prefix
    base: Pointer;      // All regular indexes relative to this position
    dictBase: Pointer;  // extDict indexes relative to this position
    dictLimit: Cardinal; // below that point, need extDict
    lowLimit: Cardinal;  // below that point, no more valid data
  end;

  ZSTD_dictMode_e = (ZSTD_noDict = 0, ZSTD_extDict = 1, ZSTD_dictMatchState = 2,
    ZSTD_dedicatedDictSearch = 3);
  ZSTD_allocFunction = function(opaque: Pointer; size: NativeInt): Pointer{$IFDEF WIN32}; cdecl{$ENDIF};
  ZSTD_freeFunction = procedure(opaque, address: Pointer){$IFDEF WIN32}; cdecl{$ENDIF};

  ZSTD_customMem = record
    customAlloc: ZSTD_allocFunction;
    customFree: ZSTD_freeFunction;
    opaque: Pointer;
  end;

  BlockCompressorRepArr = array [0 .. ZSTD_REP_NUM - 1] of Cardinal;
  ZSTD_blockCompressor = function(bs, seqStore: Pointer;
    rep: BlockCompressorRepArr; src: Pointer; srcSize: NativeInt): NativeInt{$IFDEF WIN32}; cdecl{$ENDIF};
  ZSTD_CCtx = Pointer;
  ZSTD_DCtx = Pointer;
  ZSTD_cParameter = (
    { compression parameters
      Note: When compressing with a ZSTD_CDict these parameters are superseded
      by the parameters used to construct the ZSTD_CDict.
      See ZSTD_CCtx_refCDict() for more info (superseded-by-cdict). }
    ZSTD_c_compressionLevel = 100,
    { Set compression parameters according to pre-defined cLevel table.
      Default level is ZSTD_CLEVEL_DEFAULT==3.
      Special: value 0 means default, which is controlled by ZSTD_CLEVEL_DEFAULT. }
    ZSTD_c_windowLog = 101,
    { Maximum allowed back-reference distance, expressed as power of 2.
      Special: value 0 means "use default windowLog".
      Note: Using a windowLog greater than ZSTD_WINDOWLOG_LIMIT_DEFAULT
            requires explicitly allowing such size at streaming decompression stage. }
    ZSTD_c_hashLog = 102,   { Size of the initial probe table, as a power of 2. }
    ZSTD_c_chainLog = 103,  { Size of the multi-probe search table, as a power of 2. }
    ZSTD_c_searchLog = 104, { Number of search attempts, as a power of 2. }
    ZSTD_c_minMatch = 105,  { Minimum size of searched matches. }
    ZSTD_c_targetLength = 106, { Impact of this field depends on strategy. }
    ZSTD_c_strategy = 107,  { See ZSTD_strategy enum definition. }

    { LDM mode parameters }
    ZSTD_c_enableLongDistanceMatching = 160, { Enable long distance matching. }
    ZSTD_c_ldmHashLog = 161,
    ZSTD_c_ldmMinMatch = 162,
    ZSTD_c_ldmBucketSizeLog = 163,
    ZSTD_c_ldmHashRateLog = 164,

    { frame parameters }
    ZSTD_c_contentSizeFlag = 200, { Content size will be written into frame header _whenever known_ (default:1) }
    ZSTD_c_checksumFlag = 201,    { A 32-bits checksum of content is written at end of frame (default:0) }
    ZSTD_c_dictIDFlag = 202,      { When applicable, dictionary's ID is written into frame header (default:1) }

    { multi-threading parameters }
    ZSTD_c_nbWorkers = 400,
    { Select how many threads will be spawned to compress in parallel.
      When nbWorkers >= 1, triggers asynchronous mode when used with ZSTD_compressStream*() :
      ZSTD_compressStream*() consumes input and flush output if possible, but immediately gives back control to caller,
      while compression work is performed in parallel, within worker threads.
      Default value is `0`, aka "single-threaded mode". }
    ZSTD_c_jobSize = 401,
    { Size of a compression job. This value is enforced only when nbWorkers >= 1.
      0 means default, which is dynamically determined based on compression parameters. }
    ZSTD_c_overlapLog = 402,
    { Control the overlap size, as a fraction of window size.
      9: full window;  8: w/2;  7: w/4;  6: w/8;  5:w/16;  4: w/32;  3:w/64;  2:w/128;  1:no overlap;  0:default }

    ZSTD_c_experimentalParam1 = 500, ZSTD_c_experimentalParam2 = 10,
    ZSTD_c_experimentalParam3 = 1000, ZSTD_c_experimentalParam4 = 1001,
    ZSTD_c_experimentalParam5 = 1002, ZSTD_c_experimentalParam6 = 1003,
    ZSTD_c_experimentalParam7 = 1004, ZSTD_c_experimentalParam8 = 1005,
    ZSTD_c_experimentalParam9 = 1006, ZSTD_c_experimentalParam10 = 1007,
    ZSTD_c_experimentalParam11 = 1008, ZSTD_c_experimentalParam12 = 1009,
    { additions : the rest of the zstd 1.5.7 parameter list }
    ZSTD_c_targetCBlockSize = 130,
    ZSTD_c_experimentalParam13 = 1010, ZSTD_c_experimentalParam14 = 1011,
    ZSTD_c_experimentalParam15 = 1012, ZSTD_c_experimentalParam16 = 1013,
    ZSTD_c_experimentalParam17 = 1014, ZSTD_c_experimentalParam18 = 1015,
    ZSTD_c_experimentalParam19 = 1016, ZSTD_c_experimentalParam20 = 1017);

  ZSTD_bounds = record
    error: NativeInt;
    lowerBound, upperBound: integer;
  end;

  ZSTD_ResetDirective = (ZSTD_reset_session_only = 1, ZSTD_reset_parameters = 2,
    ZSTD_reset_session_and_parameters = 3);
  ZSTD_dParameter = (ZSTD_d_windowLogMax = 100,
    { Select a size limit (in power of 2) beyond which
      the streaming API will refuse to allocate memory buffer
      in order to protect the host from unreasonable memory requirements.
      Special: value 0 means "use default maximum windowLog". }
    ZSTD_d_experimentalParam1 = 1000, ZSTD_d_experimentalParam2 = 1001,
    ZSTD_d_experimentalParam3 = 1002);

  ZSTD_inBuffer = record
    src: Pointer;
    size, pos: NativeInt;
  end;

  ZSTD_outBuffer = record
    dst: Pointer;
    size, pos: NativeInt;
  end;

  ZSTD_CStream = ZSTD_CCtx;
  ZSTD_DStream = ZSTD_DCtx;
  ZSTD_EndDirective = (ZSTD_e_continue = 0,
    { collect more data, encoder decides when to output compressed result, for optimal compression ratio }
    ZSTD_e_flush = 1, { flush any data provided so far }
    ZSTD_e_end = 2    { flush any remaining data _and_ close current frame. }
    );
  ZSTD_CDict = Pointer;
  ZSTD_DDict = Pointer;

  // Thread pool type
  ZSTD_threadPool = Pointer;

  // Multithreaded compression context
  ZSTDMT_CCtx = Pointer;

  ZSTD_frameProgression = record
    ingested: UInt64; // nb input bytes read and buffered
    consumed: UInt64; // nb input bytes actually compressed
    produced: UInt64; // nb of compressed bytes generated and buffered
    flushed: UInt64;  // nb of compressed bytes flushed
    currentJobID: Cardinal;    // MT only: latest started job nb
    nbActiveWorkers: Cardinal; // MT only: nb of workers actively compressing
  end;

  ZSTD_dictContentType_e = (ZSTD_dct_auto = 0,
    // dictionary is "full" when starting with ZSTD_MAGIC_DICTIONARY, otherwise it is "rawContent"
    ZSTD_dct_rawContent = 1,
    // ensures dictionary is always loaded as rawContent, even if it starts with ZSTD_MAGIC_DICTIONARY
    ZSTD_dct_fullDict = 2
    // refuses to load a dictionary if it does not respect Zstandard's specification, starting with ZSTD_MAGIC_DICTIONARY
    );

  ZSTD_CCtx_params = Pointer; // Opaque structure for compression parameters

const
  { names of the experimental parameters (zstd.h, ZSTD_STATIC_LINKING_ONLY section) }
  ZSTD_c_rsyncable = ZSTD_c_experimentalParam1;
  ZSTD_c_format = ZSTD_c_experimentalParam2;
  ZSTD_c_forceMaxWindow = ZSTD_c_experimentalParam3;
  ZSTD_c_forceAttachDict = ZSTD_c_experimentalParam4;
  ZSTD_c_literalCompressionMode = ZSTD_c_experimentalParam5;
  ZSTD_c_srcSizeHint = ZSTD_c_experimentalParam7;
  ZSTD_c_enableDedicatedDictSearch = ZSTD_c_experimentalParam8;
  ZSTD_c_stableInBuffer = ZSTD_c_experimentalParam9;
  ZSTD_c_stableOutBuffer = ZSTD_c_experimentalParam10;
  ZSTD_c_blockDelimiters = ZSTD_c_experimentalParam11;
  ZSTD_c_validateSequences = ZSTD_c_experimentalParam12;
  ZSTD_c_splitAfterSequences = ZSTD_c_experimentalParam13;
  ZSTD_c_useRowMatchFinder = ZSTD_c_experimentalParam14;
  ZSTD_c_deterministicRefPrefix = ZSTD_c_experimentalParam15;
  ZSTD_c_prefetchCDictTables = ZSTD_c_experimentalParam16;
  ZSTD_c_enableSeqProducerFallback = ZSTD_c_experimentalParam17;
  ZSTD_c_maxBlockSize = ZSTD_c_experimentalParam18;
  ZSTD_c_repcodeResolution = ZSTD_c_experimentalParam19;
  ZSTD_c_blockSplitterLevel = ZSTD_c_experimentalParam20;

  ZSTD_d_format = ZSTD_d_experimentalParam1;
  ZSTD_d_stableOutBuffer = ZSTD_d_experimentalParam2;
  ZSTD_d_forceIgnoreChecksum = ZSTD_d_experimentalParam3;

  ZSTD_CONTENTSIZE_UNKNOWN = UInt64($FFFFFFFFFFFFFFFF);
  ZSTD_CONTENTSIZE_ERROR = UInt64($FFFFFFFFFFFFFFFE);

function ERR_getErrorString(code: ZSTD_ErrorCode): PAnsiChar;
function ZSTD_fseBitCost(const ctable, count: Pointer; const max: Cardinal): NativeInt;
function ZSTD_crossEntropyCost(const norm: Pointer; accuracyLog: Cardinal;
  const count: Pointer; const max: Cardinal): NativeInt;
function HIST_count_wksp(count, maxSymbolValuePtr, src: Pointer;
  srcSize: NativeInt; workSpace: Pointer; workSpaceSize: NativeInt): NativeInt;
function ZSTD_noCompressLiterals(dst: Pointer; dstCapacity: NativeInt;
  const src: Pointer; srcSize: NativeInt): NativeInt;
function ZSTD_compressRleLiteralsBlock(dst: Pointer; dstCapacity: NativeInt;
  const src: Pointer; srcSize: NativeInt): NativeInt;
function FSE_readNCount_bmi2(normalizedCounter, maxSymbolValuePtr,
  tableLogPtr: Pointer; const rBuffer: Pointer; rBuffSize: NativeInt;
  bmi2: integer): NativeInt;
function ZSTD_getErrorCode(functionResult: NativeInt): ZSTD_ErrorCode;
function HUF_readStats_wksp(huffWeight: Pointer; hwSize: NativeInt;
  rankStats, nbSymbolsPtr, tableLogPtr: Pointer; const src: Pointer;
  srcSize: NativeInt; workSpace: Pointer; wkspSize: NativeInt; bmi2: integer): NativeInt;
function ZSTD_versionNumber: Cardinal;
function ZSTD_versionString: PAnsiChar;
function ZSTD_compress(dst: Pointer; dstCapacity: NativeInt; src: Pointer;
  srcSize: NativeInt; compressionLevel: integer): NativeInt;
function ZSTD_decompress(dst: Pointer; dstCapacity: NativeInt; src: Pointer;
  compressedSize: NativeInt): NativeInt;
function ZSTD_findDecompressedSize(const src: Pointer; srcSize: NativeInt): Int64;
function ZSTD_getFrameContentSize(const src: Pointer; srcSize: NativeInt): UInt64;
function ZSTD_getDecompressedSize(const src: Pointer; srcSize: NativeInt): UInt64;
function ZSTD_findFrameCompressedSize(const src: Pointer; srcSize: NativeInt): NativeInt;
function ZSTD_COMPRESSBOUND(srcSize: NativeInt): NativeInt;
function ZSTD_isError(code: NativeInt): Cardinal; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_getErrorName(code: NativeInt): PAnsiChar;
function ZSTD_minCLevel: integer;
function ZSTD_maxCLevel: integer;
function ZSTD_createCCtx: ZSTD_CCtx;
function ZSTD_freeCCtx(cctx: ZSTD_CCtx): NativeInt;
function ZSTD_compressCCtx(cctx: ZSTD_CCtx; dst: Pointer;
  dstCapacity: NativeInt; src: Pointer; srcSize: NativeInt;
  compressionLevel: integer): NativeInt;
function ZSTD_createDCtx: ZSTD_DCtx;
function ZSTD_freeDCtx(dctx: ZSTD_DCtx): NativeInt;
function ZSTD_decompressDCtx(dctx: ZSTD_CCtx; dst: Pointer;
  dstCapacity: NativeInt; src: Pointer; srcSize: NativeInt): NativeInt;
function ZSTD_cParam_getBounds(cParam: ZSTD_cParameter): ZSTD_bounds;
function ZSTD_CCtx_setParameter(cctx: ZSTD_CCtx; param: ZSTD_cParameter;
  value: integer): NativeInt;
function ZSTD_CCtx_setPledgedSrcSize(cctx: ZSTD_CCtx; pledgedScrSize: UInt64): NativeInt;
function ZSTD_CCtx_reset(cctx: ZSTD_CCtx; reset: ZSTD_ResetDirective): NativeInt;
function ZSTD_compress2(cctx: ZSTD_CCtx; dst: Pointer; dstCapacity: NativeInt;
  src: Pointer; srcSize: NativeInt): NativeInt;
function ZSTD_dParam_getBounds(dParam: ZSTD_dParameter): ZSTD_bounds;
function ZSTD_DCtx_setParameter(dctx: ZSTD_DCtx; param: ZSTD_dParameter;
  value: integer): NativeInt;
function ZSTD_DCtx_reset(dctx: ZSTD_DCtx; reset: ZSTD_ResetDirective): NativeInt;
function ZSTD_createCStream: ZSTD_CStream;
function ZSTD_freeCStream(zsc: ZSTD_CStream): NativeInt;
function ZSTD_compressStream2(cctx: ZSTD_CCtx; var output: ZSTD_outBuffer;
  var input: ZSTD_inBuffer; endOp: ZSTD_EndDirective): NativeInt;
function ZSTD_CStreamInSize: NativeInt;
function ZSTD_CStreamOutSize: NativeInt;
function ZSTD_initCStream(zcs: ZSTD_CStream; compressionLevel: integer): NativeInt;
function ZSTD_compressStream(zcs: ZSTD_CStream; var output: ZSTD_outBuffer;
  var input: ZSTD_inBuffer): NativeInt;
function ZSTD_flushStream(zcs: ZSTD_CStream; var output: ZSTD_outBuffer): NativeInt;
function ZSTD_endStream(zcs: ZSTD_CStream; var output: ZSTD_outBuffer): NativeInt;
function ZSTD_createDStream: ZSTD_DStream;
function ZSTD_freeDStream(zds: ZSTD_DStream): NativeInt;
function ZSTD_initDStream(zds: ZSTD_DStream): NativeInt;
function ZSTD_decompressStream(zds: ZSTD_DStream; var output: ZSTD_outBuffer;
  var input: ZSTD_inBuffer): NativeInt;
function ZSTD_DStreamInSize: NativeInt;
function ZSTD_DStreamOutSize: NativeInt;
function ZSTD_compress_usingDict(ctx: ZSTD_CCtx; dst: Pointer;
  dstCapacity: NativeInt; src: Pointer; srcSize: NativeInt; dict: Pointer;
  dictSize: NativeInt; compressionLevel: integer): NativeInt;
function ZSTD_decompress_usingDict(dctx: ZSTD_DCtx; dst: Pointer;
  dstCapacity: NativeInt; src: Pointer; srcSize: NativeInt; dict: Pointer;
  dictSize: NativeInt): NativeInt;
function ZSTD_createCDict(const dictBuffer: Pointer; dictSize: NativeInt;
  compressionLevel: integer): ZSTD_CDict;
function ZSTD_freeCDict(CDict: ZSTD_CDict): NativeInt;
function ZSTD_compress_usingCDict(cctx: ZSTD_CCtx; dst: Pointer;
  dstCapacity: NativeInt; src: Pointer; srcSize: NativeInt; CDict: ZSTD_CDict): NativeInt;
function ZSTD_createDDict(const dictBuffer: Pointer; dictSize: NativeInt): ZSTD_DDict;
function ZSTD_freeDDict(CDict: ZSTD_DDict): NativeInt;
function ZSTD_decompress_usingDDict(dctx: ZSTD_DCtx; dst: Pointer;
  dstCapacity: NativeInt; src: Pointer; srcSize: NativeInt; ddict: ZSTD_DDict): NativeInt;
function ZSTD_getDictID_fromDict(const dict: Pointer; dictSize: NativeInt): Cardinal;
function ZSTD_getDictID_fromDDict(const dict: ZSTD_DDict; dictSize: NativeInt): Cardinal;
function ZSTD_getDictID_fromFrame(const src: Pointer; srcSize: NativeInt): Cardinal;
function ZSTD_CCtx_loadDictionary(cctx: ZSTD_CCtx; const dict: Pointer;
  dictSize: NativeInt): NativeInt;
function ZSTD_CCtx_refCDict(cctx: ZSTD_CCtx; const CDict: ZSTD_CDict): NativeInt;
function ZSTD_CCtx_refPrefix(cctx: ZSTD_CCtx; const prefix: Pointer;
  prefixSize: NativeInt): NativeInt;
function ZSTD_DCtx_loadDictionary(dctx: ZSTD_DCtx; const dict: Pointer;
  dictSize: NativeInt): NativeInt;
function ZSTD_DCtx_refDDict(dctx: ZSTD_DCtx; const ddict: ZSTD_DDict): NativeInt;
function ZSTD_DCtx_refPrefix(dctx: ZSTD_DCtx; const prefix: Pointer;
  prefixSize: NativeInt): NativeInt;
function ZSTD_sizeof_CCtx(const cctx: ZSTD_CCtx): NativeInt;
function ZSTD_sizeof_DCtx(const dctx: ZSTD_DCtx): NativeInt;
function ZSTD_sizeof_CStream(const zcs: ZSTD_CStream): NativeInt;
function ZSTD_sizeof_DStream(const zds: ZSTD_DStream): NativeInt;
function ZSTD_sizeof_CDict(const CDict: ZSTD_CDict): NativeInt;
function ZSTD_sizeof_DDict(const ddict: ZSTD_DDict): NativeInt;

{ ---- multithreading (zstdmt_compress.h) ---- }
{$IFNDEF ZSTD_NO_MULTITHREAD}
function ZSTDMT_createCCtx(nbWorkers: Cardinal): ZSTDMT_CCtx;
function ZSTDMT_createCCtx_advanced(nbWorkers: Cardinal; cMem: ZSTD_customMem;
  pool: ZSTD_threadPool): ZSTDMT_CCtx;
function ZSTDMT_freeCCtx(mtctx: ZSTDMT_CCtx): NativeInt;
function ZSTDMT_sizeof_CCtx(mtctx: ZSTDMT_CCtx): NativeInt;
function ZSTDMT_compressStream_generic(mtctx: ZSTDMT_CCtx;
  var output: ZSTD_outBuffer; var input: ZSTD_inBuffer;
  endOp: ZSTD_EndDirective): NativeInt;
{ params : a ZSTD_CCtx_params from ZSTD_createCCtxParams (with nbWorkers >= 1) }
function ZSTDMT_initCStream_internal(mtctx: ZSTDMT_CCtx; const dict: Pointer;
  dictSize: NativeInt; dictContentType: ZSTD_dictContentType_e;
  const CDict: ZSTD_CDict; params: ZSTD_CCtx_params; pledgedSrcSize: UInt64): NativeInt;
function ZSTDMT_nextInputSizeHint(const mtctx: ZSTDMT_CCtx): NativeInt;
function ZSTDMT_toFlushNow(mtctx: ZSTDMT_CCtx): NativeInt;
procedure ZSTDMT_updateCParams_whileCompressing(mtctx: ZSTDMT_CCtx;
  const cctxParams: ZSTD_CCtx_params);
function ZSTDMT_getFrameProgression(mtctx: ZSTDMT_CCtx): ZSTD_frameProgression;
{$ENDIF}

{ ---- additions (not in the original ZSTDLib.pas) ---- }
function ZSTD_defaultCLevel: integer;
function ZSTD_CCtx_getParameter(cctx: ZSTD_CCtx; param: ZSTD_cParameter; var value: integer): NativeInt;
function ZSTD_CCtx_loadDictionary_byReference(cctx: ZSTD_CCtx; const dict: Pointer;
  dictSize: NativeInt): NativeInt;
function ZSTD_CCtx_refPrefix_advanced(cctx: ZSTD_CCtx; const prefix: Pointer;
  prefixSize: NativeInt; dictContentType: ZSTD_dictContentType_e): NativeInt;
function ZSTD_DCtx_refPrefix_advanced(dctx: ZSTD_DCtx; const prefix: Pointer;
  prefixSize: NativeInt; dictContentType: ZSTD_dictContentType_e): NativeInt;
function ZSTD_compressStream2_simpleArgs(cctx: ZSTD_CCtx; dst: Pointer; dstCapacity: NativeInt;
  var dstPos: NativeInt; src: Pointer; srcSize: NativeInt; var srcPos: NativeInt;
  endOp: ZSTD_EndDirective): NativeInt;
function ZSTD_initCStream_srcSize(zcs: ZSTD_CStream; compressionLevel: integer;
  pledgedSrcSize: UInt64): NativeInt;
function ZSTD_getFrameProgression(cctx: ZSTD_CCtx): ZSTD_frameProgression;
function ZSTD_toFlushNow(cctx: ZSTD_CCtx): NativeInt;
function ZSTD_createCCtxParams: ZSTD_CCtx_params;
function ZSTD_freeCCtxParams(params: ZSTD_CCtx_params): NativeInt;
function ZSTD_CCtxParams_init(params: ZSTD_CCtx_params; compressionLevel: integer): NativeInt;
function ZSTD_CCtxParams_setParameter(params: ZSTD_CCtx_params; param: ZSTD_cParameter;
  value: integer): NativeInt;
function ZSTD_decompressBound(const src: Pointer; srcSize: NativeInt): UInt64;
function ZSTD_isFrame(const buffer: Pointer; size: NativeInt): Cardinal;
{ a pool of worker threads that several compression contexts can share }
function ZSTD_createThreadPool(numThreads: NativeInt): ZSTD_threadPool;
procedure ZSTD_freeThreadPool(pool: ZSTD_threadPool);
function ZSTD_CCtx_refThreadPool(cctx: ZSTD_CCtx; pool: ZSTD_threadPool): NativeInt;

implementation

{ ======================================================================
  errors / version
  ====================================================================== }

function ZSTD_isError(code: NativeInt): Cardinal;
begin
  Result := Cardinal(Ord(ERR_isError(size_t(code))));
end;

function ZSTD_getErrorName(code: NativeInt): PAnsiChar;
begin
  Result := ERR_getErrorName(size_t(code));
end;

function ZSTD_getErrorCode(functionResult: NativeInt): ZSTD_ErrorCode;
begin
  Result := ZSTD_ErrorCode(ERR_getErrorCode(size_t(functionResult)));
end;

function ERR_getErrorString(code: ZSTD_ErrorCode): PAnsiChar;
begin
  Result := ZstdCommon.ERR_getErrorString(Ord(code));
end;

function ZSTD_versionNumber: Cardinal;
begin
  Result := ZstdCommon.ZSTD_VERSION_NUMBER;
end;

function ZSTD_versionString: PAnsiChar;
begin
  Result := ZstdCommon.ZSTD_VERSION_STRING;
end;

{ ======================================================================
  entropy helpers (C internals that work on plain buffers)
  ====================================================================== }

function ZSTD_fseBitCost(const ctable, count: Pointer; const max: Cardinal): NativeInt;
begin
  Result := NativeInt(ZstdCompressLitSeq.ZSTD_fseBitCost(PU32(ctable), PU32(count), max));
end;

function ZSTD_crossEntropyCost(const norm: Pointer; accuracyLog: Cardinal;
  const count: Pointer; const max: Cardinal): NativeInt;
begin
  Result := NativeInt(ZstdCompressLitSeq.ZSTD_crossEntropyCost(PS16(norm), accuracyLog, PU32(count), max));
end;

function HIST_count_wksp(count, maxSymbolValuePtr, src: Pointer;
  srcSize: NativeInt; workSpace: Pointer; workSpaceSize: NativeInt): NativeInt;
begin
  { the Pascal version needs no workspace }
  Result := NativeInt(ZstdEntropyEnc.HIST_count_wksp(PU32(count), PU32(maxSymbolValuePtr)^, src,
    size_t(srcSize)));
end;

function ZSTD_noCompressLiterals(dst: Pointer; dstCapacity: NativeInt;
  const src: Pointer; srcSize: NativeInt): NativeInt;
begin
  Result := NativeInt(ZstdCompressLitSeq.ZSTD_noCompressLiterals(dst, size_t(dstCapacity), src,
    size_t(srcSize)));
end;

function ZSTD_compressRleLiteralsBlock(dst: Pointer; dstCapacity: NativeInt;
  const src: Pointer; srcSize: NativeInt): NativeInt;
begin
  Result := NativeInt(ZstdCompressLitSeq.ZSTD_compressRleLiteralsBlock(dst, size_t(dstCapacity), src,
    size_t(srcSize)));
end;

function FSE_readNCount_bmi2(normalizedCounter, maxSymbolValuePtr,
  tableLogPtr: Pointer; const rBuffer: Pointer; rBuffSize: NativeInt;
  bmi2: integer): NativeInt;
begin
  Result := NativeInt(ZstdCommon.FSE_readNCount(PS16(normalizedCounter), PU32(maxSymbolValuePtr)^,
    PU32(tableLogPtr)^, rBuffer, size_t(rBuffSize)));
end;

function HUF_readStats_wksp(huffWeight: Pointer; hwSize: NativeInt;
  rankStats, nbSymbolsPtr, tableLogPtr: Pointer; const src: Pointer;
  srcSize: NativeInt; workSpace: Pointer; wkspSize: NativeInt; bmi2: integer): NativeInt;
begin
  Result := NativeInt(ZstdCommon.HUF_readStats(PByte(huffWeight), size_t(hwSize), PU32(rankStats),
    PU32(nbSymbolsPtr)^, PU32(tableLogPtr)^, src, size_t(srcSize)));
end;

{ ======================================================================
  compression
  ====================================================================== }

function ZSTD_compress(dst: Pointer; dstCapacity: NativeInt; src: Pointer;
  srcSize: NativeInt; compressionLevel: integer): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_compress(dst, size_t(dstCapacity), src, size_t(srcSize),
    compressionLevel));
end;

function ZSTD_COMPRESSBOUND(srcSize: NativeInt): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_compressBound(size_t(srcSize)));
end;

function ZSTD_minCLevel: integer;
begin
  Result := ZstdCompress.ZSTD_minCLevel;
end;

function ZSTD_maxCLevel: integer;
begin
  Result := ZstdCompress.ZSTD_maxCLevel;
end;

function ZSTD_defaultCLevel: integer;
begin
  Result := ZstdCompress.ZSTD_defaultCLevel;
end;

function ZSTD_createCCtx: ZSTD_CCtx;
begin
  Result := ZSTD_CCtx(ZstdCompress.ZSTD_createCCtx);
end;

function ZSTD_freeCCtx(cctx: ZSTD_CCtx): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_freeCCtx(PZSTD_CCtx(cctx)));
end;

function ZSTD_compressCCtx(cctx: ZSTD_CCtx; dst: Pointer;
  dstCapacity: NativeInt; src: Pointer; srcSize: NativeInt;
  compressionLevel: integer): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_compressCCtx(PZSTD_CCtx(cctx), dst, size_t(dstCapacity), src,
    size_t(srcSize), compressionLevel));
end;

function ZSTD_cParam_getBounds(cParam: ZSTD_cParameter): ZSTD_bounds;
var
  b: TZSTD_bounds;
begin
  b := ZstdCompress.ZSTD_cParam_getBounds(Ord(cParam));
  Result.error := NativeInt(b.error);
  Result.lowerBound := b.lowerBound;
  Result.upperBound := b.upperBound;
end;

function ZSTD_CCtx_setParameter(cctx: ZSTD_CCtx; param: ZSTD_cParameter;
  value: integer): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_CCtx_setParameter(PZSTD_CCtx(cctx), Ord(param), value));
end;

function ZSTD_CCtx_getParameter(cctx: ZSTD_CCtx; param: ZSTD_cParameter; var value: integer): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_CCtx_getParameter(PZSTD_CCtx(cctx), Ord(param), value));
end;

function ZSTD_CCtx_setPledgedSrcSize(cctx: ZSTD_CCtx; pledgedScrSize: UInt64): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_CCtx_setPledgedSrcSize(PZSTD_CCtx(cctx), pledgedScrSize));
end;

function ZSTD_CCtx_reset(cctx: ZSTD_CCtx; reset: ZSTD_ResetDirective): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_CCtx_reset(PZSTD_CCtx(cctx), Ord(reset)));
end;

function ZSTD_compress2(cctx: ZSTD_CCtx; dst: Pointer; dstCapacity: NativeInt;
  src: Pointer; srcSize: NativeInt): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_compress2(PZSTD_CCtx(cctx), dst, size_t(dstCapacity), src,
    size_t(srcSize)));
end;

function ZSTD_createCStream: ZSTD_CStream;
begin
  Result := ZSTD_CStream(ZstdCompress.ZSTD_createCStream);
end;

function ZSTD_freeCStream(zsc: ZSTD_CStream): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_freeCStream(PZSTD_CCtx(zsc)));
end;

{ ZSTDLib's ZSTD_outBuffer / ZSTD_inBuffer have the same layout as
  TZSTD_outBuffer / TZSTD_inBuffer (pointer, size, pos). }

function ZSTD_compressStream2(cctx: ZSTD_CCtx; var output: ZSTD_outBuffer;
  var input: ZSTD_inBuffer; endOp: ZSTD_EndDirective): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_compressStream2(PZSTD_CCtx(cctx), TZSTD_outBuffer(output),
    TZSTD_inBuffer(input), Ord(endOp)));
end;

function ZSTD_compressStream2_simpleArgs(cctx: ZSTD_CCtx; dst: Pointer; dstCapacity: NativeInt;
  var dstPos: NativeInt; src: Pointer; srcSize: NativeInt; var srcPos: NativeInt;
  endOp: ZSTD_EndDirective): NativeInt;
var
  dp, sp: size_t;
begin
  dp := size_t(dstPos);
  sp := size_t(srcPos);
  Result := NativeInt(ZstdCompress.ZSTD_compressStream2_simpleArgs(PZSTD_CCtx(cctx), dst,
    size_t(dstCapacity), dp, src, size_t(srcSize), sp, Ord(endOp)));
  dstPos := NativeInt(dp);
  srcPos := NativeInt(sp);
end;

function ZSTD_CStreamInSize: NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_CStreamInSize);
end;

function ZSTD_CStreamOutSize: NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_CStreamOutSize);
end;

function ZSTD_initCStream(zcs: ZSTD_CStream; compressionLevel: integer): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_initCStream(PZSTD_CCtx(zcs), compressionLevel));
end;

function ZSTD_initCStream_srcSize(zcs: ZSTD_CStream; compressionLevel: integer;
  pledgedSrcSize: UInt64): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_initCStream_srcSize(PZSTD_CCtx(zcs), compressionLevel,
    pledgedSrcSize));
end;

function ZSTD_compressStream(zcs: ZSTD_CStream; var output: ZSTD_outBuffer;
  var input: ZSTD_inBuffer): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_compressStream(PZSTD_CCtx(zcs), TZSTD_outBuffer(output),
    TZSTD_inBuffer(input)));
end;

function ZSTD_flushStream(zcs: ZSTD_CStream; var output: ZSTD_outBuffer): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_flushStream(PZSTD_CCtx(zcs), TZSTD_outBuffer(output)));
end;

function ZSTD_endStream(zcs: ZSTD_CStream; var output: ZSTD_outBuffer): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_endStream(PZSTD_CCtx(zcs), TZSTD_outBuffer(output)));
end;

function ZSTD_compress_usingDict(ctx: ZSTD_CCtx; dst: Pointer;
  dstCapacity: NativeInt; src: Pointer; srcSize: NativeInt; dict: Pointer;
  dictSize: NativeInt; compressionLevel: integer): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_compress_usingDict(PZSTD_CCtx(ctx), dst, size_t(dstCapacity),
    src, size_t(srcSize), dict, size_t(dictSize), compressionLevel));
end;

function ZSTD_createCDict(const dictBuffer: Pointer; dictSize: NativeInt;
  compressionLevel: integer): ZSTD_CDict;
begin
  Result := ZSTD_CDict(ZstdCompress.ZSTD_createCDict(dictBuffer, size_t(dictSize), compressionLevel));
end;

function ZSTD_freeCDict(CDict: ZSTD_CDict): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_freeCDict(PZSTD_CDict(CDict)));
end;

function ZSTD_compress_usingCDict(cctx: ZSTD_CCtx; dst: Pointer;
  dstCapacity: NativeInt; src: Pointer; srcSize: NativeInt; CDict: ZSTD_CDict): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_compress_usingCDict(PZSTD_CCtx(cctx), dst, size_t(dstCapacity),
    src, size_t(srcSize), PZSTD_CDict(CDict)));
end;

function ZSTD_CCtx_loadDictionary(cctx: ZSTD_CCtx; const dict: Pointer;
  dictSize: NativeInt): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_CCtx_loadDictionary(PZSTD_CCtx(cctx), dict, size_t(dictSize)));
end;

function ZSTD_CCtx_loadDictionary_byReference(cctx: ZSTD_CCtx; const dict: Pointer;
  dictSize: NativeInt): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_CCtx_loadDictionary_byReference(PZSTD_CCtx(cctx), dict,
    size_t(dictSize)));
end;

function ZSTD_CCtx_refCDict(cctx: ZSTD_CCtx; const CDict: ZSTD_CDict): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_CCtx_refCDict(PZSTD_CCtx(cctx), PZSTD_CDict(CDict)));
end;

function ZSTD_CCtx_refPrefix(cctx: ZSTD_CCtx; const prefix: Pointer;
  prefixSize: NativeInt): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_CCtx_refPrefix(PZSTD_CCtx(cctx), prefix, size_t(prefixSize)));
end;

function ZSTD_CCtx_refPrefix_advanced(cctx: ZSTD_CCtx; const prefix: Pointer;
  prefixSize: NativeInt; dictContentType: ZSTD_dictContentType_e): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_CCtx_refPrefix_advanced(PZSTD_CCtx(cctx), prefix,
    size_t(prefixSize), Ord(dictContentType)));
end;

function ZSTD_sizeof_CCtx(const cctx: ZSTD_CCtx): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_sizeof_CCtx(PZSTD_CCtx(cctx)));
end;

function ZSTD_sizeof_CStream(const zcs: ZSTD_CStream): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_sizeof_CCtx(PZSTD_CCtx(zcs)));
end;

function ZSTD_sizeof_CDict(const CDict: ZSTD_CDict): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_sizeof_CDict(PZSTD_CDict(CDict)));
end;

function ConvProgression(const fp: TZSTD_frameProgression): ZSTD_frameProgression;
begin
  Result.ingested := fp.ingested;
  Result.consumed := fp.consumed;
  Result.produced := fp.produced;
  Result.flushed := fp.flushed;
  Result.currentJobID := fp.currentJobID;
  Result.nbActiveWorkers := fp.nbActiveWorkers;
end;

function ZSTD_getFrameProgression(cctx: ZSTD_CCtx): ZSTD_frameProgression;
begin
  Result := ConvProgression(ZstdCompress.ZSTD_getFrameProgression(PZSTD_CCtx(cctx)));
end;

function ZSTD_toFlushNow(cctx: ZSTD_CCtx): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_toFlushNow(PZSTD_CCtx(cctx)));
end;

function ZSTD_createCCtxParams: ZSTD_CCtx_params;
var
  p: PZSTD_CCtx_params;
begin
  New(p);
  FillChar(p^, SizeOf(TZSTD_CCtx_params), 0);
  ZstdCompress.ZSTD_CCtxParams_init(p^, ZSTD_CLEVEL_DEFAULT);
  Result := p;
end;

function ZSTD_freeCCtxParams(params: ZSTD_CCtx_params): NativeInt;
begin
  if params <> nil then Dispose(PZSTD_CCtx_params(params));
  Result := 0;
end;

function ZSTD_CCtxParams_init(params: ZSTD_CCtx_params; compressionLevel: integer): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_CCtxParams_init(PZSTD_CCtx_params(params)^, compressionLevel));
end;

function ZSTD_CCtxParams_setParameter(params: ZSTD_CCtx_params; param: ZSTD_cParameter;
  value: integer): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_CCtxParams_setParameter(PZSTD_CCtx_params(params)^, Ord(param),
    value));
end;

function ZSTD_createThreadPool(numThreads: NativeInt): ZSTD_threadPool;
begin
{$IFNDEF ZSTD_NO_MULTITHREAD}
  Result := ZstdThreading.ZSTD_createThreadPool(size_t(numThreads));
{$ELSE}
  Result := nil;
{$ENDIF}
end;

procedure ZSTD_freeThreadPool(pool: ZSTD_threadPool);
begin
{$IFNDEF ZSTD_NO_MULTITHREAD}
  ZstdThreading.ZSTD_freeThreadPool(PZSTD_threadPool(pool));
{$ENDIF}
end;

function ZSTD_CCtx_refThreadPool(cctx: ZSTD_CCtx; pool: ZSTD_threadPool): NativeInt;
begin
  Result := NativeInt(ZstdCompress.ZSTD_CCtx_refThreadPool(PZSTD_CCtx(cctx), pool));
end;

{ ======================================================================
  multithreading
  ====================================================================== }

{$IFNDEF ZSTD_NO_MULTITHREAD}
function ZSTDMT_createCCtx(nbWorkers: Cardinal): ZSTDMT_CCtx;
begin
  Result := ZstdMT.ZSTDMT_createCCtx_advanced(nbWorkers, nil);
end;

function ZSTDMT_createCCtx_advanced(nbWorkers: Cardinal; cMem: ZSTD_customMem;
  pool: ZSTD_threadPool): ZSTDMT_CCtx;
begin
  { custom allocators are not supported : cMem is ignored }
  Result := ZstdMT.ZSTDMT_createCCtx_advanced(nbWorkers, PZSTD_threadPool(pool));
end;

function ZSTDMT_freeCCtx(mtctx: ZSTDMT_CCtx): NativeInt;
begin
  Result := NativeInt(ZstdMT.ZSTDMT_freeCCtx(mtctx));
end;

function ZSTDMT_sizeof_CCtx(mtctx: ZSTDMT_CCtx): NativeInt;
begin
  Result := NativeInt(ZstdMT.ZSTDMT_sizeof_CCtx(mtctx));
end;

function ZSTDMT_compressStream_generic(mtctx: ZSTDMT_CCtx;
  var output: ZSTD_outBuffer; var input: ZSTD_inBuffer;
  endOp: ZSTD_EndDirective): NativeInt;
begin
  Result := NativeInt(ZstdMT.ZSTDMT_compressStream_generic(mtctx, TZSTD_outBuffer(output),
    TZSTD_inBuffer(input), Ord(endOp)));
end;

function ZSTDMT_initCStream_internal(mtctx: ZSTDMT_CCtx; const dict: Pointer;
  dictSize: NativeInt; dictContentType: ZSTD_dictContentType_e;
  const CDict: ZSTD_CDict; params: ZSTD_CCtx_params; pledgedSrcSize: UInt64): NativeInt;
begin
  if params = nil then
  begin
    Result := NativeInt(ZstdCommon.ZSTD_ERROR(ZstdCommon.ZSTD_error_GENERIC));
    Exit;
  end;
  Result := NativeInt(ZstdMT.ZSTDMT_initCStream_internal(mtctx, dict, size_t(dictSize),
    Ord(dictContentType), PZSTD_CDict(CDict), PZSTD_CCtx_params(params)^, pledgedSrcSize));
end;

function ZSTDMT_nextInputSizeHint(const mtctx: ZSTDMT_CCtx): NativeInt;
begin
  Result := NativeInt(ZstdMT.ZSTDMT_nextInputSizeHint(mtctx));
end;

function ZSTDMT_toFlushNow(mtctx: ZSTDMT_CCtx): NativeInt;
begin
  Result := NativeInt(ZstdMT.ZSTDMT_toFlushNow(mtctx));
end;

procedure ZSTDMT_updateCParams_whileCompressing(mtctx: ZSTDMT_CCtx;
  const cctxParams: ZSTD_CCtx_params);
begin
  if cctxParams <> nil then
    ZstdMT.ZSTDMT_updateCParams_whileCompressing(mtctx, PZSTD_CCtx_params(cctxParams)^);
end;

function ZSTDMT_getFrameProgression(mtctx: ZSTDMT_CCtx): ZSTD_frameProgression;
begin
  Result := ConvProgression(ZstdMT.ZSTDMT_getFrameProgression(mtctx));
end;
{$ENDIF}

{ ======================================================================
  decompression
  ZSTDLib's ZSTD_dParameter : ZSTD_d_windowLogMax = 100,
  experimentalParam1 = 1000 (format), 2 = 1001 (stableOutBuffer),
  3 = 1002 (forceIgnoreChecksum). The ordinal values are the C API values,
  which ZstdDecompress uses directly.
  ====================================================================== }

function ZSTD_decompress(dst: Pointer; dstCapacity: NativeInt; src: Pointer;
  compressedSize: NativeInt): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_decompress(dst, size_t(dstCapacity), src, size_t(compressedSize)));
end;

function ZSTD_decompressDCtx(dctx: ZSTD_CCtx; dst: Pointer;
  dstCapacity: NativeInt; src: Pointer; srcSize: NativeInt): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_decompressDCtx(PZSTD_DCtx(dctx), dst, size_t(dstCapacity),
    src, size_t(srcSize)));
end;

function ZSTD_decompress_usingDict(dctx: ZSTD_DCtx; dst: Pointer;
  dstCapacity: NativeInt; src: Pointer; srcSize: NativeInt; dict: Pointer;
  dictSize: NativeInt): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_decompress_usingDict(PZSTD_DCtx(dctx), dst, size_t(dstCapacity),
    src, size_t(srcSize), dict, size_t(dictSize)));
end;

function ZSTD_getFrameContentSize(const src: Pointer; srcSize: NativeInt): UInt64;
begin
  Result := ZstdDecompress.ZSTD_getFrameContentSize(src, size_t(srcSize));
end;

function ZSTD_getDecompressedSize(const src: Pointer; srcSize: NativeInt): UInt64;
begin
  Result := ZstdDecompress.ZSTD_getDecompressedSize(src, size_t(srcSize));
end;

function ZSTD_findDecompressedSize(const src: Pointer; srcSize: NativeInt): Int64;
begin
  Result := Int64(ZstdDecompress.ZSTD_findDecompressedSize(src, size_t(srcSize)));
end;

function ZSTD_findFrameCompressedSize(const src: Pointer; srcSize: NativeInt): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_findFrameCompressedSize(src, size_t(srcSize)));
end;

function ZSTD_decompressBound(const src: Pointer; srcSize: NativeInt): UInt64;
begin
  Result := ZstdDecompress.ZSTD_decompressBound(src, size_t(srcSize));
end;

function ZSTD_isFrame(const buffer: Pointer; size: NativeInt): Cardinal;
begin
  Result := ZstdDecompress.ZSTD_isFrame(buffer, size_t(size));
end;

function ZSTD_getDictID_fromDict(const dict: Pointer; dictSize: NativeInt): Cardinal;
begin
  Result := ZstdDecompress.ZSTD_getDictID_fromDict(dict, size_t(dictSize));
end;

function ZSTD_getDictID_fromDDict(const dict: ZSTD_DDict; dictSize: NativeInt): Cardinal;
begin
  Result := ZstdDecompress.ZSTD_getDictID_fromDDict(PZSTD_DDict(dict));
end;

function ZSTD_getDictID_fromFrame(const src: Pointer; srcSize: NativeInt): Cardinal;
begin
  Result := ZstdDecompress.ZSTD_getDictID_fromFrame(src, size_t(srcSize));
end;

function ZSTD_createDCtx: ZSTD_DCtx;
begin
  Result := ZSTD_DCtx(ZstdDecompress.ZSTD_createDCtx);
end;

function ZSTD_freeDCtx(dctx: ZSTD_DCtx): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_freeDCtx(PZSTD_DCtx(dctx)));
end;

function ZSTD_dParam_getBounds(dParam: ZSTD_dParameter): ZSTD_bounds;
var
  b: TZSTD_bounds;
begin
  b := ZstdDecompress.ZSTD_dParam_getBounds(Ord(dParam));
  Result.error := NativeInt(b.error);
  Result.lowerBound := b.lowerBound;
  Result.upperBound := b.upperBound;
end;

function ZSTD_DCtx_setParameter(dctx: ZSTD_DCtx; param: ZSTD_dParameter;
  value: Integer): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_DCtx_setParameter(PZSTD_DCtx(dctx), Ord(param), value));
end;

function ZSTD_DCtx_reset(dctx: ZSTD_DCtx; reset: ZSTD_ResetDirective): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_DCtx_reset(PZSTD_DCtx(dctx), Ord(reset)));
end;

function ZSTD_DCtx_loadDictionary(dctx: ZSTD_DCtx; const dict: Pointer;
  dictSize: NativeInt): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_DCtx_loadDictionary(PZSTD_DCtx(dctx), dict, size_t(dictSize)));
end;

function ZSTD_DCtx_refDDict(dctx: ZSTD_DCtx; const ddict: ZSTD_DDict): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_DCtx_refDDict(PZSTD_DCtx(dctx), PZSTD_DDict(ddict)));
end;

function ZSTD_DCtx_refPrefix(dctx: ZSTD_DCtx; const prefix: Pointer;
  prefixSize: NativeInt): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_DCtx_refPrefix(PZSTD_DCtx(dctx), prefix, size_t(prefixSize)));
end;

function ZSTD_DCtx_refPrefix_advanced(dctx: ZSTD_DCtx; const prefix: Pointer;
  prefixSize: NativeInt; dictContentType: ZSTD_dictContentType_e): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_DCtx_refPrefix_advanced(PZSTD_DCtx(dctx), prefix,
    size_t(prefixSize), Ord(dictContentType)));
end;

function ZSTD_sizeof_DCtx(const dctx: ZSTD_DCtx): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_sizeof_DCtx(PZSTD_DCtx(dctx)));
end;

function ZSTD_createDStream: ZSTD_DStream;
begin
  Result := ZSTD_DStream(ZstdDecompress.ZSTD_createDStream);
end;

function ZSTD_freeDStream(zds: ZSTD_DStream): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_freeDStream(PZSTD_DStream(zds)));
end;

function ZSTD_initDStream(zds: ZSTD_DStream): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_initDStream(PZSTD_DStream(zds)));
end;

function ZSTD_decompressStream(zds: ZSTD_DStream; var output: ZSTD_outBuffer;
  var input: ZSTD_inBuffer): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_decompressStream(PZSTD_DStream(zds),
    TZSTD_outBuffer(output), TZSTD_inBuffer(input)));
end;

function ZSTD_DStreamInSize: NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_DStreamInSize);
end;

function ZSTD_DStreamOutSize: NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_DStreamOutSize);
end;

function ZSTD_sizeof_DStream(const zds: ZSTD_DStream): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_sizeof_DStream(PZSTD_DStream(zds)));
end;

function ZSTD_createDDict(const dictBuffer: Pointer; dictSize: NativeInt): ZSTD_DDict;
begin
  Result := ZSTD_DDict(ZstdDecompress.ZSTD_createDDict(dictBuffer, size_t(dictSize)));
end;

function ZSTD_freeDDict(CDict: ZSTD_DDict): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_freeDDict(PZSTD_DDict(CDict)));
end;

function ZSTD_decompress_usingDDict(dctx: ZSTD_DCtx; dst: Pointer;
  dstCapacity: NativeInt; src: Pointer; srcSize: NativeInt; ddict: ZSTD_DDict): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_decompress_usingDDict(PZSTD_DCtx(dctx), dst, size_t(dstCapacity),
    src, size_t(srcSize), PZSTD_DDict(ddict)));
end;

function ZSTD_sizeof_DDict(const ddict: ZSTD_DDict): NativeInt;
begin
  Result := NativeInt(ZstdDecompress.ZSTD_sizeof_DDict(PZSTD_DDict(ddict)));
end;

end.
