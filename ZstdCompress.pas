{ ZstdCompress.pas - Pure Pascal port of zstd 1.5.7 lib/compress/zstd_compress.c
  (compression context, parameters, block / frame writer, dictionaries,
   streaming API)

  Copyright (c) Meta Platforms, Inc. and affiliates (original C code, BSD).
  Pascal translation for Delphi (XE2+) and Free Pascal (Delphi mode). }
unit ZstdCompress;

{$I ZstdDefines.inc}

interface

uses
  ZstdCommon, ZstdEntropyEnc, ZstdCompressInternal, ZstdCompressLitSeq,
  ZstdFast, ZstdDoubleFast, ZstdLazy, ZstdOpt, ZstdLdm;

const
  { ZSTD_cParameter }
  ZSTD_c_compressionLevel = 100;
  ZSTD_c_windowLog = 101;
  ZSTD_c_hashLog = 102;
  ZSTD_c_chainLog = 103;
  ZSTD_c_searchLog = 104;
  ZSTD_c_minMatch = 105;
  ZSTD_c_targetLength = 106;
  ZSTD_c_strategy = 107;
  ZSTD_c_targetCBlockSize = 130;
  ZSTD_c_enableLongDistanceMatching = 160;
  ZSTD_c_ldmHashLog = 161;
  ZSTD_c_ldmMinMatch = 162;
  ZSTD_c_ldmBucketSizeLog = 163;
  ZSTD_c_ldmHashRateLog = 164;
  ZSTD_c_contentSizeFlag = 200;
  ZSTD_c_checksumFlag = 201;
  ZSTD_c_dictIDFlag = 202;
  ZSTD_c_nbWorkers = 400;
  ZSTD_c_jobSize = 401;
  ZSTD_c_overlapLog = 402;
  ZSTD_c_rsyncable = 500;               { experimentalParam1 }
  ZSTD_c_format = 10;                   { experimentalParam2 }
  ZSTD_c_forceMaxWindow = 1000;         { experimentalParam3 }
  ZSTD_c_forceAttachDict = 1001;        { experimentalParam4 }
  ZSTD_c_literalCompressionMode = 1002; { experimentalParam5 }
  ZSTD_c_srcSizeHint = 1004;            { experimentalParam7 }
  ZSTD_c_enableDedicatedDictSearch = 1005; { experimentalParam8 }
  ZSTD_c_stableInBuffer = 1006;         { experimentalParam9 }
  ZSTD_c_stableOutBuffer = 1007;        { experimentalParam10 }
  ZSTD_c_blockDelimiters = 1008;        { experimentalParam11 }
  ZSTD_c_validateSequences = 1009;      { experimentalParam12 }
  ZSTD_c_splitAfterSequences = 1010;    { experimentalParam13 }
  ZSTD_c_useRowMatchFinder = 1011;      { experimentalParam14 }
  ZSTD_c_deterministicRefPrefix = 1012; { experimentalParam15 }
  ZSTD_c_prefetchCDictTables = 1013;    { experimentalParam16 }
  ZSTD_c_enableSeqProducerFallback = 1014; { experimentalParam17 }
  ZSTD_c_maxBlockSize = 1015;           { experimentalParam18 }
  ZSTD_c_repcodeResolution = 1016;      { experimentalParam19 }
  ZSTD_c_blockSplitterLevel = 1017;     { experimentalParam20 }

  ZSTD_MAX_NB_BLOCK_SPLITS = 196;
  ZSTDMT_JOBSIZE_MIN = 512 * 1024;
{$IFDEF CPU64BITS}
  ZSTDMT_NBWORKERS_MAX = 256;
  ZSTDMT_JOBSIZE_MAX = 1024 * 1024 * 1024;
{$ELSE}
  ZSTDMT_NBWORKERS_MAX = 64;
  ZSTDMT_JOBSIZE_MAX = 512 * 1024 * 1024;
{$ENDIF}

type
  TZBuf = record
    p: Pointer;
    cap: size_t;
  end;

  PZSTD_CDict = ^TZSTD_CDict;
  TZSTD_CDict = record
    dictContent: Pointer;
    dictContentSize: size_t;
    dictContentType: Integer;
    matchState: TZSTD_MatchState;
    cBlockState: TZSTD_compressedBlockState;
    dictID: U32;
    compressionLevel: Integer;
    useRowMatchFinder: Integer;
    { allocations }
    bufContent, bufHash, bufChain, bufTag: TZBuf;
  end;

  TZSTD_localDict = record
    dictBuffer: Pointer;
    dict: Pointer;
    dictSize: size_t;
    dictContentType: Integer;
    cdict: PZSTD_CDict;
  end;

  TZSTD_prefixDict = record
    dict: Pointer;
    dictSize: size_t;
    dictContentType: Integer;
  end;

  TZSTD_blockSplitCtx = record
    fullSeqStoreChunk: TSeqStore;
    firstHalfSeqStore: TSeqStore;
    secondHalfSeqStore: TSeqStore;
    currSeqStore: TSeqStore;
    nextSeqStore: TSeqStore;
    partitions: array[0..ZSTD_MAX_NB_BLOCK_SPLITS - 1] of U32;
    entropyMetadata: TZSTD_entropyCTablesMetadata;
  end;

  { progression of the current frame (ZSTD_getFrameProgression) }
  TZSTD_frameProgression = record
    ingested: UInt64;       { nb input bytes read and buffered }
    consumed: UInt64;       { nb input bytes actually compressed }
    produced: UInt64;       { nb of compressed bytes generated and buffered }
    flushed: UInt64;        { nb of compressed bytes flushed : not provided; can be tracked from caller side }
    currentJobID: Cardinal; { MT only : latest started job nb }
    nbActiveWorkers: Cardinal; { MT only : nb of workers actively compressing at probe time }
  end;

  PZSTD_CCtx = ^TZSTD_CCtx;
  TZSTD_CCtx = record
    stage: Integer;
    cParamsChanged: Integer;
    bmi2: Integer;
    requestedParams: TZSTD_CCtx_params;
    appliedParams: TZSTD_CCtx_params;
    simpleApiParams: TZSTD_CCtx_params;
    dictID: U32;
    dictContentSize: size_t;
    blockSizeMax: size_t;
    pledgedSrcSizePlusOne: UInt64;
    consumedSrcSize: UInt64;
    producedCSize: UInt64;
    xxhState: TXXH64_state;
    isFirstBlock: Integer;
    initialized: Integer;
    seqStore: TSeqStore;
    ldmState: TLdmState;
    ldmSequences: PRawSeq;
    maxNbLdmSequences: size_t;
    externSeqStore: TRawSeqStore;
    prevCBlock: PZSTD_compressedBlockState;
    nextCBlock: PZSTD_compressedBlockState;
    matchState: TZSTD_MatchState;
    bufferedPolicy: Integer;
    inBuff: PByte;
    inBuffSize: size_t;
    inToCompress: size_t;
    inBuffPos: size_t;
    inBuffTarget: size_t;
    outBuff: PByte;
    outBuffSize: size_t;
    outBuffContentSize: size_t;
    outBuffFlushedSize: size_t;
    streamStage: Integer;
    frameEnded: U32;
    expectedInBuffer: TZSTD_inBuffer;
    stableIn_notConsumed: size_t;
    expectedOutBufferSize: size_t;
    localDict: TZSTD_localDict;
    cdict: PZSTD_CDict;
    prefixDict: TZSTD_prefixDict;
    blockSplitCtx: TZSTD_blockSplitCtx;
    { block states (C: two objects inside the workspace) }
    blockStates: array[0..1] of TZSTD_compressedBlockState;
    { allocations (C: one cwksp workspace) }
    bufHash, bufChain, bufHash3, bufTag: TZBuf;
    bufOptLit, bufOptLL, bufOptML, bufOptOff, bufOptMatch, bufOptPrice: TZBuf;
    bufSeq, bufLit, bufLLCode, bufMLCode, bufOFCode: TZBuf;
    bufIn, bufOut: TZBuf;
    bufLdmHash, bufLdmSeq, bufLdmBucket: TZBuf;
    { emulation of the cwksp sizing policy (index reset decisions) }
    wsSize: size_t;
    wsUsed: size_t;
    wsOversizedDuration: Integer;
    { multithreading (ZstdMT) }
    mtctx: Pointer;  { PZSTDMT_CCtx }
    pool: Pointer;   { PZSTD_threadPool, shared pool set by ZSTD_CCtx_refThreadPool }
  end;

  PZSTD_CStream = PZSTD_CCtx;

{ ---- general ---- }
function ZSTD_compressBound(srcSize: size_t): size_t;
function ZSTD_maxCLevel: Integer;
function ZSTD_minCLevel: Integer;
function ZSTD_defaultCLevel: Integer;

{ ---- context ---- }
function ZSTD_createCCtx: PZSTD_CCtx;
function ZSTD_freeCCtx(cctx: PZSTD_CCtx): size_t;
function ZSTD_sizeof_CCtx(cctx: PZSTD_CCtx): size_t;

{ ---- parameters ---- }
function ZSTD_cParam_getBounds(param: Integer): TZSTD_bounds;
function ZSTD_CCtx_setParameter(cctx: PZSTD_CCtx; param: Integer; value: Integer): size_t;
function ZSTD_CCtx_getParameter(cctx: PZSTD_CCtx; param: Integer; var value: Integer): size_t;
function ZSTD_CCtxParams_setParameter(var CCtxParams: TZSTD_CCtx_params; param: Integer; value: Integer): size_t;
function ZSTD_CCtxParams_getParameter(const CCtxParams: TZSTD_CCtx_params; param: Integer; var value: Integer): size_t;
function ZSTD_CCtxParams_init(var cctxParams: TZSTD_CCtx_params; compressionLevel: Integer): size_t;
function ZSTD_CCtx_setPledgedSrcSize(cctx: PZSTD_CCtx; pledgedSrcSize: UInt64): size_t;
function ZSTD_CCtx_reset(cctx: PZSTD_CCtx; reset: Integer): size_t;
function ZSTD_CCtx_setCParams(cctx: PZSTD_CCtx; const cparams: TZSTD_compressionParameters): size_t;
function ZSTD_CCtx_setFParams(cctx: PZSTD_CCtx; const fparams: TZSTD_frameParameters): size_t;
function ZSTD_CCtx_setParams(cctx: PZSTD_CCtx; const params: TZSTD_parameters): size_t;
function ZSTD_checkCParams(const cParams: TZSTD_compressionParameters): size_t;
function ZSTD_adjustCParams(cPar: TZSTD_compressionParameters; srcSize: UInt64; dictSize: size_t): TZSTD_compressionParameters;
function ZSTD_getCParams(compressionLevel: Integer; srcSizeHint: UInt64; dictSize: size_t): TZSTD_compressionParameters;
function ZSTD_getParams(compressionLevel: Integer; srcSizeHint: UInt64; dictSize: size_t): TZSTD_parameters;

{ ---- dictionaries ---- }
function ZSTD_CCtx_loadDictionary_advanced(cctx: PZSTD_CCtx; dict: Pointer; dictSize: size_t;
  dictLoadMethod, dictContentType: Integer): size_t;
function ZSTD_CCtx_loadDictionary_byReference(cctx: PZSTD_CCtx; dict: Pointer; dictSize: size_t): size_t;
function ZSTD_CCtx_loadDictionary(cctx: PZSTD_CCtx; dict: Pointer; dictSize: size_t): size_t;
function ZSTD_CCtx_refCDict(cctx: PZSTD_CCtx; cdict: PZSTD_CDict): size_t;
function ZSTD_CCtx_refPrefix(cctx: PZSTD_CCtx; prefix: Pointer; prefixSize: size_t): size_t;
function ZSTD_CCtx_refPrefix_advanced(cctx: PZSTD_CCtx; prefix: Pointer; prefixSize: size_t;
  dictContentType: Integer): size_t;

function ZSTD_createCDict(dict: Pointer; dictSize: size_t; compressionLevel: Integer): PZSTD_CDict;
function ZSTD_createCDict_byReference(dict: Pointer; dictSize: size_t; compressionLevel: Integer): PZSTD_CDict;
function ZSTD_createCDict_advanced(dictBuffer: Pointer; dictSize: size_t; dictLoadMethod,
  dictContentType: Integer; const cParams: TZSTD_compressionParameters): PZSTD_CDict;
function ZSTD_createCDict_advanced2(dict: Pointer; dictSize: size_t; dictLoadMethod,
  dictContentType: Integer; const originalCctxParams: TZSTD_CCtx_params): PZSTD_CDict;
function ZSTD_freeCDict(cdict: PZSTD_CDict): size_t;
function ZSTD_sizeof_CDict(cdict: PZSTD_CDict): size_t;
function ZSTD_getDictID_fromCDict(cdict: PZSTD_CDict): U32;
function ZSTD_getCParamsFromCDict(cdict: PZSTD_CDict): TZSTD_compressionParameters;

{ ---- simple / advanced one-shot ---- }
function ZSTD_compress(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t;
  compressionLevel: Integer): size_t;
function ZSTD_compressCCtx(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t; compressionLevel: Integer): size_t;
function ZSTD_compress_usingDict(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t; dict: Pointer; dictSize: size_t; compressionLevel: Integer): size_t;
function ZSTD_compress_advanced(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t; dict: Pointer; dictSize: size_t; const params: TZSTD_parameters): size_t;
function ZSTD_compress_usingCDict(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t; cdict: PZSTD_CDict): size_t;
function ZSTD_compress_usingCDict_advanced(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t;
  src: Pointer; srcSize: size_t; cdict: PZSTD_CDict; const fParams: TZSTD_frameParameters): size_t;
function ZSTD_compress2(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t): size_t;

{ ---- buffer-less ---- }
function ZSTD_compressBegin(cctx: PZSTD_CCtx; compressionLevel: Integer): size_t;
function ZSTD_compressBegin_usingDict(cctx: PZSTD_CCtx; dict: Pointer; dictSize: size_t;
  compressionLevel: Integer): size_t;
function ZSTD_compressBegin_advanced(cctx: PZSTD_CCtx; dict: Pointer; dictSize: size_t;
  const params: TZSTD_parameters; pledgedSrcSize: UInt64): size_t;
function ZSTD_compressBegin_usingCDict(cctx: PZSTD_CCtx; cdict: PZSTD_CDict): size_t;
function ZSTD_compressContinue(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t): size_t;
function ZSTD_compressEnd(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t): size_t;
function ZSTD_getBlockSize(cctx: PZSTD_CCtx): size_t;
function ZSTD_compressBlock(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t): size_t;

{ ---- streaming ---- }
function ZSTD_createCStream: PZSTD_CCtx;
function ZSTD_freeCStream(zcs: PZSTD_CCtx): size_t;
function ZSTD_CStreamInSize: size_t;
function ZSTD_CStreamOutSize: size_t;
function ZSTD_initCStream(zcs: PZSTD_CCtx; compressionLevel: Integer): size_t;
function ZSTD_initCStream_srcSize(zcs: PZSTD_CCtx; compressionLevel: Integer; pss: UInt64): size_t;
function ZSTD_initCStream_usingDict(zcs: PZSTD_CCtx; dict: Pointer; dictSize: size_t;
  compressionLevel: Integer): size_t;
function ZSTD_initCStream_usingCDict(zcs: PZSTD_CCtx; cdict: PZSTD_CDict): size_t;
function ZSTD_initCStream_advanced(zcs: PZSTD_CCtx; dict: Pointer; dictSize: size_t;
  const params: TZSTD_parameters; pss: UInt64): size_t;
function ZSTD_resetCStream(zcs: PZSTD_CCtx; pss: UInt64): size_t;
function ZSTD_compressStream(zcs: PZSTD_CCtx; var output: TZSTD_outBuffer; var input: TZSTD_inBuffer): size_t;
function ZSTD_compressStream2(cctx: PZSTD_CCtx; var output: TZSTD_outBuffer; var input: TZSTD_inBuffer;
  endOp: Integer): size_t;
function ZSTD_compressStream2_simpleArgs(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t;
  var dstPos: size_t; src: Pointer; srcSize: size_t; var srcPos: size_t; endOp: Integer): size_t;
function ZSTD_flushStream(zcs: PZSTD_CCtx; var output: TZSTD_outBuffer): size_t;
function ZSTD_endStream(zcs: PZSTD_CCtx; var output: TZSTD_outBuffer): size_t;

function ZSTD_writeSkippableFrame(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t;
  magicVariant: U32): size_t;

{ ---- progression / multithreading ---- }
function ZSTD_getFrameProgression(cctx: PZSTD_CCtx): TZSTD_frameProgression;
function ZSTD_toFlushNow(cctx: PZSTD_CCtx): size_t;
{ pool: a PZSTD_threadPool from ZstdThreading.ZSTD_createThreadPool, or nil }
function ZSTD_CCtx_refThreadPool(cctx: PZSTD_CCtx; pool: Pointer): size_t;

{ internal, exported for the other compressor units }
procedure ZSTD_reset_compressedBlockState(bs: PZSTD_compressedBlockState);
function ZSTD_loadCEntropy(bs: PZSTD_compressedBlockState; dict: Pointer; dictSize: size_t): size_t;
function ZSTD_seqToCodes(seqStorePtr: PSeqStore): Integer;
{ internal, exported for ZstdMT }
function ZSTD_compressBegin_advanced_internal(cctx: PZSTD_CCtx; dict: Pointer; dictSize: size_t;
  dictContentType, dtlm: Integer; cdict: PZSTD_CDict; const params: TZSTD_CCtx_params;
  pledgedSrcSize: UInt64): size_t;
procedure ZSTD_referenceExternalSequences(cctx: PZSTD_CCtx; seq: PRawSeq; nbSeq: size_t);
procedure ZSTD_invalidateRepCodes(cctx: PZSTD_CCtx);
function ZSTD_writeLastEmptyBlock(dst: Pointer; dstCapacity: size_t): size_t;
function ZSTD_getCParamsFromCCtxParams(const CCtxParams: TZSTD_CCtx_params; srcSizeHint: UInt64;
  dictSize: size_t; mode: Integer): TZSTD_compressionParameters;
procedure ZSTD_ldm_adjustParameters(var params: TLdmParams; const cParams: TZSTD_compressionParameters);
function ZSTD_ldm_getMaxNbSeq(const params: TLdmParams; maxChunkSize: size_t): size_t;

implementation

{$IFNDEF ZSTD_NO_MULTITHREAD}
uses
  ZstdThreading, ZstdMT;
{$ENDIF}

const
  ZSTD_NO_CLEVEL = 0;
  ZSTD_USE_CDICT_PARAMS_SRCSIZE_CUTOFF = 128 * 1024;
  ZSTD_USE_CDICT_PARAMS_DICTSIZE_MULTIPLIER = 6;
  ZSTD_INDEXOVERFLOW_MARGIN = 16 * 1024 * 1024;
  SUSPECT_UNCOMPRESSIBLE_LITERAL_RATIO = 20;

  { ZSTD_compressionStage_e }
  ZSTDcs_created = 0;
  ZSTDcs_init = 1;
  ZSTDcs_ongoing = 2;
  ZSTDcs_ending = 3;

  { ZSTD_cStreamStage }
  zcss_init = 0;
  zcss_load = 1;
  zcss_flush = 2;

  { ZSTD_buffered_policy_e }
  ZSTDb_not_buffered = 0;
  ZSTDb_buffered = 1;

  { ZSTD_compResetPolicy_e }
  ZSTDcrp_makeClean = 0;
  ZSTDcrp_leaveDirty = 1;

  { ZSTD_indexResetPolicy_e }
  ZSTDirp_continue = 0;
  ZSTDirp_reset = 1;

  { ZSTD_resetTarget_e }
  ZSTD_resetTarget_CDict = 0;
  ZSTD_resetTarget_CCtx = 1;

  { ZSTD_CParamMode_e }
  ZSTD_cpm_noAttachDict = 0;
  ZSTD_cpm_attachDict = 1;
  ZSTD_cpm_createCDict = 2;
  ZSTD_cpm_unknown = 3;

  { ZSTD_BuildSeqStore_e }
  ZSTDbss_compress = 0;
  ZSTDbss_noCompress = 1;

  { sizes of the C structures (64-bit build), used for the workspace sizing emulation }
  C_SIZEOF_BLOCKSTATE = 5632;
  C_TMP_WORKSPACE_SIZE = 8920;
  C_HUF_WORKSPACE_SIZE = (8 shl 10) + 512;
  C_WORKSPACETOOLARGE_FACTOR = 3;
  C_WORKSPACETOOLARGE_MAXDURATION = 128;

  LDM_BUCKET_SIZE_LOG = 4;
  LDM_MIN_MATCH_LENGTH = 64;

  ZSTD_defaultCParameters: array[0..3, 0..ZSTD_MAX_CLEVEL, 0..6] of Integer = (
  ( { "default" - for any srcSize > 256 KB }
    ( 19, 12, 13, 1, 6, 1, ZSTD_fast ),
    ( 19, 13, 14, 1, 7, 0, ZSTD_fast ),
    ( 20, 15, 16, 1, 6, 0, ZSTD_fast ),
    ( 21, 16, 17, 1, 5, 0, ZSTD_dfast ),
    ( 21, 18, 18, 1, 5, 0, ZSTD_dfast ),
    ( 21, 18, 19, 3, 5, 2, ZSTD_greedy ),
    ( 21, 18, 19, 3, 5, 4, ZSTD_lazy ),
    ( 21, 19, 20, 4, 5, 8, ZSTD_lazy ),
    ( 21, 19, 20, 4, 5, 16, ZSTD_lazy2 ),
    ( 22, 20, 21, 4, 5, 16, ZSTD_lazy2 ),
    ( 22, 21, 22, 5, 5, 16, ZSTD_lazy2 ),
    ( 22, 21, 22, 6, 5, 16, ZSTD_lazy2 ),
    ( 22, 22, 23, 6, 5, 32, ZSTD_lazy2 ),
    ( 22, 22, 22, 4, 5, 32, ZSTD_btlazy2 ),
    ( 22, 22, 23, 5, 5, 32, ZSTD_btlazy2 ),
    ( 22, 23, 23, 6, 5, 32, ZSTD_btlazy2 ),
    ( 22, 22, 22, 5, 5, 48, ZSTD_btopt ),
    ( 23, 23, 22, 5, 4, 64, ZSTD_btopt ),
    ( 23, 23, 22, 6, 3, 64, ZSTD_btultra ),
    ( 23, 24, 22, 7, 3, 256, ZSTD_btultra2 ),
    ( 25, 25, 23, 7, 3, 256, ZSTD_btultra2 ),
    ( 26, 26, 24, 7, 3, 512, ZSTD_btultra2 ),
    ( 27, 27, 25, 9, 3, 999, ZSTD_btultra2 )
  ),
  ( { for srcSize <= 256 KB }
    ( 18, 12, 13, 1, 5, 1, ZSTD_fast ),
    ( 18, 13, 14, 1, 6, 0, ZSTD_fast ),
    ( 18, 14, 14, 1, 5, 0, ZSTD_dfast ),
    ( 18, 16, 16, 1, 4, 0, ZSTD_dfast ),
    ( 18, 16, 17, 3, 5, 2, ZSTD_greedy ),
    ( 18, 17, 18, 5, 5, 2, ZSTD_greedy ),
    ( 18, 18, 19, 3, 5, 4, ZSTD_lazy ),
    ( 18, 18, 19, 4, 4, 4, ZSTD_lazy ),
    ( 18, 18, 19, 4, 4, 8, ZSTD_lazy2 ),
    ( 18, 18, 19, 5, 4, 8, ZSTD_lazy2 ),
    ( 18, 18, 19, 6, 4, 8, ZSTD_lazy2 ),
    ( 18, 18, 19, 5, 4, 12, ZSTD_btlazy2 ),
    ( 18, 19, 19, 7, 4, 12, ZSTD_btlazy2 ),
    ( 18, 18, 19, 4, 4, 16, ZSTD_btopt ),
    ( 18, 18, 19, 4, 3, 32, ZSTD_btopt ),
    ( 18, 18, 19, 6, 3, 128, ZSTD_btopt ),
    ( 18, 19, 19, 6, 3, 128, ZSTD_btultra ),
    ( 18, 19, 19, 8, 3, 256, ZSTD_btultra ),
    ( 18, 19, 19, 6, 3, 128, ZSTD_btultra2 ),
    ( 18, 19, 19, 8, 3, 256, ZSTD_btultra2 ),
    ( 18, 19, 19, 10, 3, 512, ZSTD_btultra2 ),
    ( 18, 19, 19, 12, 3, 512, ZSTD_btultra2 ),
    ( 18, 19, 19, 13, 3, 999, ZSTD_btultra2 )
  ),
  ( { for srcSize <= 128 KB }
    ( 17, 12, 12, 1, 5, 1, ZSTD_fast ),
    ( 17, 12, 13, 1, 6, 0, ZSTD_fast ),
    ( 17, 13, 15, 1, 5, 0, ZSTD_fast ),
    ( 17, 15, 16, 2, 5, 0, ZSTD_dfast ),
    ( 17, 17, 17, 2, 4, 0, ZSTD_dfast ),
    ( 17, 16, 17, 3, 4, 2, ZSTD_greedy ),
    ( 17, 16, 17, 3, 4, 4, ZSTD_lazy ),
    ( 17, 16, 17, 3, 4, 8, ZSTD_lazy2 ),
    ( 17, 16, 17, 4, 4, 8, ZSTD_lazy2 ),
    ( 17, 16, 17, 5, 4, 8, ZSTD_lazy2 ),
    ( 17, 16, 17, 6, 4, 8, ZSTD_lazy2 ),
    ( 17, 17, 17, 5, 4, 8, ZSTD_btlazy2 ),
    ( 17, 18, 17, 7, 4, 12, ZSTD_btlazy2 ),
    ( 17, 18, 17, 3, 4, 12, ZSTD_btopt ),
    ( 17, 18, 17, 4, 3, 32, ZSTD_btopt ),
    ( 17, 18, 17, 6, 3, 256, ZSTD_btopt ),
    ( 17, 18, 17, 6, 3, 128, ZSTD_btultra ),
    ( 17, 18, 17, 8, 3, 256, ZSTD_btultra ),
    ( 17, 18, 17, 10, 3, 512, ZSTD_btultra ),
    ( 17, 18, 17, 5, 3, 256, ZSTD_btultra2 ),
    ( 17, 18, 17, 7, 3, 512, ZSTD_btultra2 ),
    ( 17, 18, 17, 9, 3, 512, ZSTD_btultra2 ),
    ( 17, 18, 17, 11, 3, 999, ZSTD_btultra2 )
  ),
  ( { for srcSize <= 16 KB }
    ( 14, 12, 13, 1, 5, 1, ZSTD_fast ),
    ( 14, 14, 15, 1, 5, 0, ZSTD_fast ),
    ( 14, 14, 15, 1, 4, 0, ZSTD_fast ),
    ( 14, 14, 15, 2, 4, 0, ZSTD_dfast ),
    ( 14, 14, 14, 4, 4, 2, ZSTD_greedy ),
    ( 14, 14, 14, 3, 4, 4, ZSTD_lazy ),
    ( 14, 14, 14, 4, 4, 8, ZSTD_lazy2 ),
    ( 14, 14, 14, 6, 4, 8, ZSTD_lazy2 ),
    ( 14, 14, 14, 8, 4, 8, ZSTD_lazy2 ),
    ( 14, 15, 14, 5, 4, 8, ZSTD_btlazy2 ),
    ( 14, 15, 14, 9, 4, 8, ZSTD_btlazy2 ),
    ( 14, 15, 14, 3, 4, 12, ZSTD_btopt ),
    ( 14, 15, 14, 4, 3, 24, ZSTD_btopt ),
    ( 14, 15, 14, 5, 3, 32, ZSTD_btultra ),
    ( 14, 15, 15, 6, 3, 64, ZSTD_btultra ),
    ( 14, 15, 15, 7, 3, 256, ZSTD_btultra ),
    ( 14, 15, 15, 5, 3, 48, ZSTD_btultra2 ),
    ( 14, 15, 15, 6, 3, 128, ZSTD_btultra2 ),
    ( 14, 15, 15, 7, 3, 256, ZSTD_btultra2 ),
    ( 14, 15, 15, 8, 3, 256, ZSTD_btultra2 ),
    ( 14, 15, 15, 8, 3, 512, ZSTD_btultra2 ),
    ( 14, 15, 15, 9, 3, 512, ZSTD_btultra2 ),
    ( 14, 15, 15, 10, 3, 999, ZSTD_btultra2 )
  ));

{ ======================================================================
  small helpers
  ====================================================================== }

function FwdErr(var res: size_t; v: size_t): Boolean; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  Result := ERR_isError(v);
  if Result then
    res := v;
end;

function MinSz(a, b: size_t): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if a < b then Result := a else Result := b;
end;

function MaxSz(a, b: size_t): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if a > b then Result := a else Result := b;
end;

function MinU32(a, b: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if a < b then Result := a else Result := b;
end;

function MaxU32(a, b: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if a > b then Result := a else Result := b;
end;

function BoundedU32(lo, v, hi: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if v < lo then Result := lo
  else if v > hi then Result := hi
  else Result := v;
end;

function ZAlloc(size: size_t): Pointer;
begin
  Result := nil;
  if size = 0 then
    Exit;
  try
    GetMem(Result, size);
  except
    Result := nil;
  end;
end;

procedure ZFree(var p: Pointer);
begin
  if p <> nil then
  begin
    FreeMem(p);
    p := nil;
  end;
end;

procedure ZBuf_free(var b: TZBuf);
begin
  ZFree(b.p);
  b.cap := 0;
end;

{ Ensures the buffer holds at least size bytes.  Returns -1 on allocation
  failure, 1 if new memory was allocated, 0 if the old buffer was kept. }
function ZBuf_reserve(var b: TZBuf; size: size_t): Integer;
begin
  if size <= b.cap then
  begin
    if b.p = nil then
    begin
      { size = 0 and nothing allocated yet }
      Result := 0;
      Exit;
    end;
    Result := 0;
    Exit;
  end;
  ZBuf_free(b);
  b.p := ZAlloc(size);
  if b.p = nil then
  begin
    Result := -1;
    Exit;
  end;
  b.cap := size;
  Result := 1;
end;

function cwksp_align(size, align: size_t): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  Result := (size + align - 1) and not (align - 1);
end;

function cwksp_aligned64(size: size_t): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  Result := cwksp_align(size, 64);
end;

{ ======================================================================
  general
  ====================================================================== }

function ZSTD_compressBoundRaw(srcSize: size_t): size_t;
begin
  { (srcSize) + ((srcSize)>>8) + (((srcSize) < (128<<10)) ? (((128<<10) - (srcSize)) >> 11) : 0) }
{$IFNDEF CPU64BITS}
  if srcSize >= $FF00FF00 then
  begin
    Result := 0;
    Exit;
  end;
{$ENDIF}
  Result := srcSize + (srcSize shr 8);
  if srcSize < (128 shl 10) then
    Inc(Result, ((128 shl 10) - srcSize) shr 11);
end;

function ZSTD_compressBound(srcSize: size_t): size_t;
begin
  Result := ZSTD_compressBoundRaw(srcSize);
  if Result = 0 then
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
end;

function ZSTD_maxCLevel: Integer;
begin
  Result := ZSTD_MAX_CLEVEL;
end;

function ZSTD_minCLevel: Integer;
begin
  Result := -ZSTD_TARGETLENGTH_MAX;
end;

function ZSTD_defaultCLevel: Integer;
begin
  Result := ZSTD_CLEVEL_DEFAULT;
end;

{ ======================================================================
  parameter resolution
  ====================================================================== }

function ZSTD_rowMatchFinderSupported(strategy: Integer): Boolean;
begin
  Result := (strategy >= ZSTD_greedy) and (strategy <= ZSTD_lazy2);
end;

function ZSTD_rowMatchFinderUsed(strategy, mode: Integer): Boolean;
begin
  Result := ZSTD_rowMatchFinderSupported(strategy) and (mode = ZSTD_ps_enable);
end;

function ZSTD_resolveRowMatchFinderMode(mode: Integer; const cParams: TZSTD_compressionParameters): Integer;
begin
  if mode <> ZSTD_ps_auto then
  begin
    Result := mode;
    Exit;
  end;
  Result := ZSTD_ps_disable;
  if not ZSTD_rowMatchFinderSupported(cParams.strategy) then
    Exit;
  if cParams.windowLog > 14 then
    Result := ZSTD_ps_enable;
end;

function ZSTD_resolveBlockSplitterMode(mode: Integer; const cParams: TZSTD_compressionParameters): Integer;
begin
  if mode <> ZSTD_ps_auto then
    Result := mode
  else if (cParams.strategy >= ZSTD_btopt) and (cParams.windowLog >= 17) then
    Result := ZSTD_ps_enable
  else
    Result := ZSTD_ps_disable;
end;

function ZSTD_allocateChainTable(strategy, useRowMatchFinder: Integer; forDDSDict: Boolean): Boolean;
begin
  Result := forDDSDict or ((strategy <> ZSTD_fast) and not ZSTD_rowMatchFinderUsed(strategy, useRowMatchFinder));
end;

function ZSTD_resolveEnableLdm(mode: Integer; const cParams: TZSTD_compressionParameters): Integer;
begin
  if mode <> ZSTD_ps_auto then
    Result := mode
  else if (cParams.strategy >= ZSTD_btopt) and (cParams.windowLog >= 27) then
    Result := ZSTD_ps_enable
  else
    Result := ZSTD_ps_disable;
end;

function ZSTD_resolveMaxBlockSize(maxBlockSize: size_t): size_t;
begin
  if maxBlockSize = 0 then
    Result := ZSTD_BLOCKSIZE_MAX
  else
    Result := maxBlockSize;
end;

function ZSTD_resolveExternalRepcodeSearch(value, cLevel: Integer): Integer;
begin
  if value <> ZSTD_ps_auto then
    Result := value
  else if cLevel < 10 then
    Result := ZSTD_ps_disable
  else
    Result := ZSTD_ps_enable;
end;

function ZSTD_CDictIndicesAreTagged(const cParams: TZSTD_compressionParameters): Boolean;
begin
  Result := (cParams.strategy = ZSTD_fast) or (cParams.strategy = ZSTD_dfast);
end;

procedure ZSTD_ldm_adjustParameters(var params: TLdmParams; const cParams: TZSTD_compressionParameters);
begin
  params.windowLog := cParams.windowLog;
  if params.hashRateLog = 0 then
  begin
    if params.hashLog > 0 then
    begin
      if params.windowLog > params.hashLog then
        params.hashRateLog := params.windowLog - params.hashLog;
    end
    else
      params.hashRateLog := 7 - U32(cParams.strategy div 3);
  end;
  if params.hashLog = 0 then
    params.hashLog := U32(BoundedU32(ZSTD_HASHLOG_MIN, U32(params.windowLog - params.hashRateLog), ZSTD_HASHLOG_MAX));
  if params.minMatchLength = 0 then
  begin
    params.minMatchLength := LDM_MIN_MATCH_LENGTH;
    if cParams.strategy >= ZSTD_btultra then
      params.minMatchLength := params.minMatchLength div 2;
  end;
  if params.bucketSizeLog = 0 then
    params.bucketSizeLog := BoundedU32(LDM_BUCKET_SIZE_LOG, U32(cParams.strategy), ZSTD_LDM_BUCKETSIZELOG_MAX);
  params.bucketSizeLog := MinU32(params.bucketSizeLog, params.hashLog);
end;

function ZSTD_ldm_getTableSize(const params: TLdmParams): size_t;
var
  ldmHSize, ldmBucketSizeLog, ldmBucketSize: size_t;
begin
  if params.enableLdm <> ZSTD_ps_enable then
  begin
    Result := 0;
    Exit;
  end;
  ldmHSize := size_t(1) shl params.hashLog;
  ldmBucketSizeLog := MinU32(params.bucketSizeLog, params.hashLog);
  ldmBucketSize := size_t(1) shl (params.hashLog - ldmBucketSizeLog);
  Result := ldmBucketSize + ldmHSize * SizeOf(TLdmEntry);
end;

function ZSTD_ldm_getMaxNbSeq(const params: TLdmParams; maxChunkSize: size_t): size_t;
begin
  if params.enableLdm = ZSTD_ps_enable then
    Result := maxChunkSize div params.minMatchLength
  else
    Result := 0;
end;

{ ======================================================================
  CCtx params
  ====================================================================== }

function ZSTD_CCtxParams_init(var cctxParams: TZSTD_CCtx_params; compressionLevel: Integer): size_t;
begin
  FillChar(cctxParams, SizeOf(cctxParams), 0);
  cctxParams.compressionLevel := compressionLevel;
  cctxParams.fParams.contentSizeFlag := 1;
  Result := 0;
end;

procedure ZSTD_CCtxParams_init_internal(var cctxParams: TZSTD_CCtx_params; const params: TZSTD_parameters;
  compressionLevel: Integer);
begin
  FillChar(cctxParams, SizeOf(cctxParams), 0);
  cctxParams.cParams := params.cParams;
  cctxParams.fParams := params.fParams;
  cctxParams.compressionLevel := compressionLevel;
  cctxParams.useRowMatchFinder := ZSTD_resolveRowMatchFinderMode(cctxParams.useRowMatchFinder, params.cParams);
  cctxParams.postBlockSplitter := ZSTD_resolveBlockSplitterMode(cctxParams.postBlockSplitter, params.cParams);
  cctxParams.ldmParams.enableLdm := ZSTD_resolveEnableLdm(cctxParams.ldmParams.enableLdm, params.cParams);
  cctxParams.maxBlockSize := ZSTD_resolveMaxBlockSize(cctxParams.maxBlockSize);
  cctxParams.searchForExternalRepcodes := ZSTD_resolveExternalRepcodeSearch(cctxParams.searchForExternalRepcodes, compressionLevel);
end;

procedure ZSTD_CCtxParams_setZstdParams(var cctxParams: TZSTD_CCtx_params; const params: TZSTD_parameters);
begin
  cctxParams.cParams := params.cParams;
  cctxParams.fParams := params.fParams;
  cctxParams.compressionLevel := ZSTD_NO_CLEVEL;
end;

function MakeBounds(lo, hi: Integer): TZSTD_bounds;
begin
  Result.error := 0;
  Result.lowerBound := lo;
  Result.upperBound := hi;
end;

function ZSTD_cParam_getBounds(param: Integer): TZSTD_bounds;
begin
  case param of
    ZSTD_c_compressionLevel: Result := MakeBounds(ZSTD_minCLevel, ZSTD_maxCLevel);
    ZSTD_c_windowLog: Result := MakeBounds(ZSTD_WINDOWLOG_MIN, ZSTD_WINDOWLOG_MAX);
    ZSTD_c_hashLog: Result := MakeBounds(ZSTD_HASHLOG_MIN, ZSTD_HASHLOG_MAX);
    ZSTD_c_chainLog: Result := MakeBounds(ZSTD_CHAINLOG_MIN, ZSTD_CHAINLOG_MAX);
    ZSTD_c_searchLog: Result := MakeBounds(ZSTD_SEARCHLOG_MIN, ZSTD_SEARCHLOG_MAX);
    ZSTD_c_minMatch: Result := MakeBounds(ZSTD_MINMATCH_MIN, ZSTD_MINMATCH_MAX);
    ZSTD_c_targetLength: Result := MakeBounds(ZSTD_TARGETLENGTH_MIN, ZSTD_TARGETLENGTH_MAX);
    ZSTD_c_strategy: Result := MakeBounds(ZSTD_STRATEGY_MIN, ZSTD_STRATEGY_MAX);
    ZSTD_c_contentSizeFlag, ZSTD_c_checksumFlag, ZSTD_c_dictIDFlag: Result := MakeBounds(0, 1);
    ZSTD_c_nbWorkers: Result := MakeBounds(0, ZSTDMT_NBWORKERS_MAX);
    ZSTD_c_jobSize: Result := MakeBounds(0, ZSTDMT_JOBSIZE_MAX);
    ZSTD_c_overlapLog: Result := MakeBounds(ZSTD_OVERLAPLOG_MIN, ZSTD_OVERLAPLOG_MAX);
    ZSTD_c_enableDedicatedDictSearch: Result := MakeBounds(0, 1);
    ZSTD_c_enableLongDistanceMatching: Result := MakeBounds(ZSTD_ps_auto, ZSTD_ps_disable);
    ZSTD_c_ldmHashLog: Result := MakeBounds(ZSTD_LDM_HASHLOG_MIN, ZSTD_LDM_HASHLOG_MAX);
    ZSTD_c_ldmMinMatch: Result := MakeBounds(ZSTD_LDM_MINMATCH_MIN, ZSTD_LDM_MINMATCH_MAX);
    ZSTD_c_ldmBucketSizeLog: Result := MakeBounds(ZSTD_LDM_BUCKETSIZELOG_MIN, ZSTD_LDM_BUCKETSIZELOG_MAX);
    ZSTD_c_ldmHashRateLog: Result := MakeBounds(ZSTD_LDM_HASHRATELOG_MIN, ZSTD_LDM_HASHRATELOG_MAX);
    ZSTD_c_rsyncable: Result := MakeBounds(0, 1);
    ZSTD_c_forceMaxWindow: Result := MakeBounds(0, 1);
    ZSTD_c_format: Result := MakeBounds(ZSTD_f_zstd1, ZSTD_f_zstd1_magicless);
    ZSTD_c_forceAttachDict: Result := MakeBounds(ZSTD_dictDefaultAttach, ZSTD_dictForceLoad);
    ZSTD_c_literalCompressionMode: Result := MakeBounds(ZSTD_ps_auto, ZSTD_ps_disable);
    ZSTD_c_targetCBlockSize: Result := MakeBounds(ZSTD_TARGETCBLOCKSIZE_MIN, ZSTD_TARGETCBLOCKSIZE_MAX);
    ZSTD_c_srcSizeHint: Result := MakeBounds(ZSTD_SRCSIZEHINT_MIN, ZSTD_SRCSIZEHINT_MAX);
    ZSTD_c_stableInBuffer, ZSTD_c_stableOutBuffer: Result := MakeBounds(ZSTD_bm_buffered, ZSTD_bm_stable);
    ZSTD_c_blockDelimiters: Result := MakeBounds(0, 1);
    ZSTD_c_validateSequences: Result := MakeBounds(0, 1);
    ZSTD_c_splitAfterSequences: Result := MakeBounds(ZSTD_ps_auto, ZSTD_ps_disable);
    ZSTD_c_blockSplitterLevel: Result := MakeBounds(0, ZSTD_BLOCKSPLITTER_LEVEL_MAX);
    ZSTD_c_useRowMatchFinder: Result := MakeBounds(ZSTD_ps_auto, ZSTD_ps_disable);
    ZSTD_c_deterministicRefPrefix: Result := MakeBounds(0, 1);
    ZSTD_c_prefetchCDictTables: Result := MakeBounds(ZSTD_ps_auto, ZSTD_ps_disable);
    ZSTD_c_enableSeqProducerFallback: Result := MakeBounds(0, 1);
    ZSTD_c_maxBlockSize: Result := MakeBounds(ZSTD_BLOCKSIZE_MAX_MIN, ZSTD_BLOCKSIZE_MAX);
    ZSTD_c_repcodeResolution: Result := MakeBounds(ZSTD_ps_auto, ZSTD_ps_disable);
  else
    Result := MakeBounds(0, 0);
    Result.error := ZSTD_ERROR(ZSTD_error_parameter_unsupported);
  end;
end;

function ZSTD_cParam_withinBounds(cParam: Integer; value: Integer): Boolean;
var
  bounds: TZSTD_bounds;
begin
  bounds := ZSTD_cParam_getBounds(cParam);
  Result := (not ERR_isError(bounds.error)) and (value >= bounds.lowerBound) and (value <= bounds.upperBound);
end;

function ZSTD_cParam_clampBounds(cParam: Integer; var value: Integer): size_t;
var
  bounds: TZSTD_bounds;
begin
  bounds := ZSTD_cParam_getBounds(cParam);
  if ERR_isError(bounds.error) then
  begin
    Result := bounds.error;
    Exit;
  end;
  if value < bounds.lowerBound then value := bounds.lowerBound;
  if value > bounds.upperBound then value := bounds.upperBound;
  Result := 0;
end;

function ZSTD_isUpdateAuthorized(param: Integer): Boolean;
begin
  case param of
    ZSTD_c_compressionLevel, ZSTD_c_hashLog, ZSTD_c_chainLog, ZSTD_c_searchLog,
    ZSTD_c_minMatch, ZSTD_c_targetLength, ZSTD_c_strategy, ZSTD_c_blockSplitterLevel:
      Result := True;
  else
    Result := False;
  end;
end;

function BoundErr: size_t;
begin
  Result := ZSTD_ERROR(ZSTD_error_parameter_outOfBound);
end;

function ZSTD_CCtxParams_setParameter(var CCtxParams: TZSTD_CCtx_params; param: Integer; value: Integer): size_t;
var
  err: size_t;
begin
  case param of
    ZSTD_c_format:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_format, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.format := value;
        Result := size_t(CCtxParams.format);
      end;
    ZSTD_c_compressionLevel:
      begin
        err := ZSTD_cParam_clampBounds(param, value);
        if ERR_isError(err) then begin Result := err; Exit; end;
        if value = 0 then
          CCtxParams.compressionLevel := ZSTD_CLEVEL_DEFAULT
        else
          CCtxParams.compressionLevel := value;
        if CCtxParams.compressionLevel >= 0 then
          Result := size_t(CCtxParams.compressionLevel)
        else
          Result := 0;
      end;
    ZSTD_c_windowLog:
      begin
        if (value <> 0) and not ZSTD_cParam_withinBounds(ZSTD_c_windowLog, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.cParams.windowLog := U32(value);
        Result := CCtxParams.cParams.windowLog;
      end;
    ZSTD_c_hashLog:
      begin
        if (value <> 0) and not ZSTD_cParam_withinBounds(ZSTD_c_hashLog, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.cParams.hashLog := U32(value);
        Result := CCtxParams.cParams.hashLog;
      end;
    ZSTD_c_chainLog:
      begin
        if (value <> 0) and not ZSTD_cParam_withinBounds(ZSTD_c_chainLog, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.cParams.chainLog := U32(value);
        Result := CCtxParams.cParams.chainLog;
      end;
    ZSTD_c_searchLog:
      begin
        if (value <> 0) and not ZSTD_cParam_withinBounds(ZSTD_c_searchLog, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.cParams.searchLog := U32(value);
        Result := size_t(value);
      end;
    ZSTD_c_minMatch:
      begin
        if (value <> 0) and not ZSTD_cParam_withinBounds(ZSTD_c_minMatch, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.cParams.minMatch := U32(value);
        Result := CCtxParams.cParams.minMatch;
      end;
    ZSTD_c_targetLength:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_targetLength, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.cParams.targetLength := U32(value);
        Result := CCtxParams.cParams.targetLength;
      end;
    ZSTD_c_strategy:
      begin
        if (value <> 0) and not ZSTD_cParam_withinBounds(ZSTD_c_strategy, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.cParams.strategy := value;
        Result := size_t(CCtxParams.cParams.strategy);
      end;
    ZSTD_c_contentSizeFlag:
      begin
        CCtxParams.fParams.contentSizeFlag := Ord(value <> 0);
        Result := size_t(CCtxParams.fParams.contentSizeFlag);
      end;
    ZSTD_c_checksumFlag:
      begin
        CCtxParams.fParams.checksumFlag := Ord(value <> 0);
        Result := size_t(CCtxParams.fParams.checksumFlag);
      end;
    ZSTD_c_dictIDFlag:
      begin
        CCtxParams.fParams.noDictIDFlag := Ord(value = 0);
        Result := size_t(Ord(CCtxParams.fParams.noDictIDFlag = 0));
      end;
    ZSTD_c_forceMaxWindow:
      begin
        CCtxParams.forceWindow := Ord(value <> 0);
        Result := size_t(CCtxParams.forceWindow);
      end;
    ZSTD_c_forceAttachDict:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_forceAttachDict, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.attachDictPref := value;
        Result := size_t(CCtxParams.attachDictPref);
      end;
    ZSTD_c_literalCompressionMode:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_literalCompressionMode, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.literalCompressionMode := value;
        Result := size_t(CCtxParams.literalCompressionMode);
      end;
    ZSTD_c_nbWorkers:
      begin
{$IFDEF ZSTD_NO_MULTITHREAD}
        if value <> 0 then begin Result := ZSTD_ERROR(ZSTD_error_parameter_unsupported); Exit; end;
{$ENDIF}
        err := ZSTD_cParam_clampBounds(param, value);
        if ERR_isError(err) then begin Result := err; Exit; end;
        CCtxParams.nbWorkers := value;
        Result := size_t(CCtxParams.nbWorkers);
      end;
    ZSTD_c_jobSize:
      begin
{$IFDEF ZSTD_NO_MULTITHREAD}
        if value <> 0 then begin Result := ZSTD_ERROR(ZSTD_error_parameter_unsupported); Exit; end;
{$ENDIF}
        if (value <> 0) and (value < ZSTDMT_JOBSIZE_MIN) then
          value := ZSTDMT_JOBSIZE_MIN;
        err := ZSTD_cParam_clampBounds(param, value);
        if ERR_isError(err) then begin Result := err; Exit; end;
        CCtxParams.jobSize := size_t(value);
        Result := CCtxParams.jobSize;
      end;
    ZSTD_c_overlapLog:
      begin
{$IFDEF ZSTD_NO_MULTITHREAD}
        if value <> 0 then begin Result := ZSTD_ERROR(ZSTD_error_parameter_unsupported); Exit; end;
{$ENDIF}
        err := ZSTD_cParam_clampBounds(ZSTD_c_overlapLog, value);
        if ERR_isError(err) then begin Result := err; Exit; end;
        CCtxParams.overlapLog := value;
        Result := size_t(CCtxParams.overlapLog);
      end;
    ZSTD_c_rsyncable:
      begin
{$IFDEF ZSTD_NO_MULTITHREAD}
        if value <> 0 then begin Result := ZSTD_ERROR(ZSTD_error_parameter_unsupported); Exit; end;
{$ENDIF}
        err := ZSTD_cParam_clampBounds(ZSTD_c_overlapLog, value);
        if ERR_isError(err) then begin Result := err; Exit; end;
        CCtxParams.rsyncable := value;
        Result := size_t(CCtxParams.rsyncable);
      end;
    ZSTD_c_enableDedicatedDictSearch:
      begin
        CCtxParams.enableDedicatedDictSearch := Ord(value <> 0);
        Result := size_t(CCtxParams.enableDedicatedDictSearch);
      end;
    ZSTD_c_enableLongDistanceMatching:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_enableLongDistanceMatching, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.ldmParams.enableLdm := value;
        Result := size_t(CCtxParams.ldmParams.enableLdm);
      end;
    ZSTD_c_ldmHashLog:
      begin
        if (value <> 0) and not ZSTD_cParam_withinBounds(ZSTD_c_ldmHashLog, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.ldmParams.hashLog := U32(value);
        Result := CCtxParams.ldmParams.hashLog;
      end;
    ZSTD_c_ldmMinMatch:
      begin
        if (value <> 0) and not ZSTD_cParam_withinBounds(ZSTD_c_ldmMinMatch, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.ldmParams.minMatchLength := U32(value);
        Result := CCtxParams.ldmParams.minMatchLength;
      end;
    ZSTD_c_ldmBucketSizeLog:
      begin
        if (value <> 0) and not ZSTD_cParam_withinBounds(ZSTD_c_ldmBucketSizeLog, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.ldmParams.bucketSizeLog := U32(value);
        Result := CCtxParams.ldmParams.bucketSizeLog;
      end;
    ZSTD_c_ldmHashRateLog:
      begin
        if (value <> 0) and not ZSTD_cParam_withinBounds(ZSTD_c_ldmHashRateLog, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.ldmParams.hashRateLog := U32(value);
        Result := CCtxParams.ldmParams.hashRateLog;
      end;
    ZSTD_c_targetCBlockSize:
      begin
        if value <> 0 then
        begin
          if value < ZSTD_TARGETCBLOCKSIZE_MIN then
            value := ZSTD_TARGETCBLOCKSIZE_MIN;
          if not ZSTD_cParam_withinBounds(ZSTD_c_targetCBlockSize, value) then begin Result := BoundErr; Exit; end;
        end;
        CCtxParams.targetCBlockSize := U32(value);
        Result := CCtxParams.targetCBlockSize;
      end;
    ZSTD_c_srcSizeHint:
      begin
        if (value <> 0) and not ZSTD_cParam_withinBounds(ZSTD_c_srcSizeHint, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.srcSizeHint := value;
        Result := size_t(CCtxParams.srcSizeHint);
      end;
    ZSTD_c_stableInBuffer:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_stableInBuffer, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.inBufferMode := value;
        Result := size_t(CCtxParams.inBufferMode);
      end;
    ZSTD_c_stableOutBuffer:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_stableOutBuffer, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.outBufferMode := value;
        Result := size_t(CCtxParams.outBufferMode);
      end;
    ZSTD_c_blockDelimiters:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_blockDelimiters, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.blockDelimiters := value;
        Result := size_t(CCtxParams.blockDelimiters);
      end;
    ZSTD_c_validateSequences:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_validateSequences, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.validateSequences := value;
        Result := size_t(CCtxParams.validateSequences);
      end;
    ZSTD_c_splitAfterSequences:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_splitAfterSequences, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.postBlockSplitter := value;
        Result := size_t(CCtxParams.postBlockSplitter);
      end;
    ZSTD_c_blockSplitterLevel:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_blockSplitterLevel, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.preBlockSplitter_level := value;
        Result := size_t(CCtxParams.preBlockSplitter_level);
      end;
    ZSTD_c_useRowMatchFinder:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_useRowMatchFinder, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.useRowMatchFinder := value;
        Result := size_t(CCtxParams.useRowMatchFinder);
      end;
    ZSTD_c_deterministicRefPrefix:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_deterministicRefPrefix, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.deterministicRefPrefix := Ord(value <> 0);
        Result := size_t(CCtxParams.deterministicRefPrefix);
      end;
    ZSTD_c_prefetchCDictTables:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_prefetchCDictTables, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.prefetchCDictTables := value;
        Result := size_t(CCtxParams.prefetchCDictTables);
      end;
    ZSTD_c_enableSeqProducerFallback:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_enableSeqProducerFallback, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.enableMatchFinderFallback := value;
        Result := size_t(CCtxParams.enableMatchFinderFallback);
      end;
    ZSTD_c_maxBlockSize:
      begin
        if (value <> 0) and not ZSTD_cParam_withinBounds(ZSTD_c_maxBlockSize, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.maxBlockSize := size_t(value);
        Result := CCtxParams.maxBlockSize;
      end;
    ZSTD_c_repcodeResolution:
      begin
        if not ZSTD_cParam_withinBounds(ZSTD_c_repcodeResolution, value) then begin Result := BoundErr; Exit; end;
        CCtxParams.searchForExternalRepcodes := value;
        Result := size_t(CCtxParams.searchForExternalRepcodes);
      end;
  else
    Result := ZSTD_ERROR(ZSTD_error_parameter_unsupported);
  end;
end;

function ZSTD_CCtx_setParameter(cctx: PZSTD_CCtx; param: Integer; value: Integer): size_t;
begin
  if cctx^.streamStage <> zcss_init then
  begin
    if ZSTD_isUpdateAuthorized(param) then
      cctx^.cParamsChanged := 1
    else
    begin
      Result := ZSTD_ERROR(ZSTD_error_stage_wrong);
      Exit;
    end;
  end;
  case param of
    ZSTD_c_nbWorkers, ZSTD_c_compressionLevel, ZSTD_c_windowLog, ZSTD_c_hashLog, ZSTD_c_chainLog,
    ZSTD_c_searchLog, ZSTD_c_minMatch, ZSTD_c_targetLength, ZSTD_c_strategy, ZSTD_c_ldmHashRateLog,
    ZSTD_c_format, ZSTD_c_contentSizeFlag, ZSTD_c_checksumFlag, ZSTD_c_dictIDFlag, ZSTD_c_forceMaxWindow,
    ZSTD_c_forceAttachDict, ZSTD_c_literalCompressionMode, ZSTD_c_jobSize, ZSTD_c_overlapLog,
    ZSTD_c_rsyncable, ZSTD_c_enableDedicatedDictSearch, ZSTD_c_enableLongDistanceMatching,
    ZSTD_c_ldmHashLog, ZSTD_c_ldmMinMatch, ZSTD_c_ldmBucketSizeLog, ZSTD_c_targetCBlockSize,
    ZSTD_c_srcSizeHint, ZSTD_c_stableInBuffer, ZSTD_c_stableOutBuffer, ZSTD_c_blockDelimiters,
    ZSTD_c_validateSequences, ZSTD_c_splitAfterSequences, ZSTD_c_blockSplitterLevel,
    ZSTD_c_useRowMatchFinder, ZSTD_c_deterministicRefPrefix, ZSTD_c_prefetchCDictTables,
    ZSTD_c_enableSeqProducerFallback, ZSTD_c_maxBlockSize, ZSTD_c_repcodeResolution:
      ;
  else
    Result := ZSTD_ERROR(ZSTD_error_parameter_unsupported);
    Exit;
  end;
  Result := ZSTD_CCtxParams_setParameter(cctx^.requestedParams, param, value);
end;

function ZSTD_CCtxParams_getParameter(const CCtxParams: TZSTD_CCtx_params; param: Integer; var value: Integer): size_t;
begin
  Result := 0;
  case param of
    ZSTD_c_format: value := CCtxParams.format;
    ZSTD_c_compressionLevel: value := CCtxParams.compressionLevel;
    ZSTD_c_windowLog: value := Integer(CCtxParams.cParams.windowLog);
    ZSTD_c_hashLog: value := Integer(CCtxParams.cParams.hashLog);
    ZSTD_c_chainLog: value := Integer(CCtxParams.cParams.chainLog);
    ZSTD_c_searchLog: value := Integer(CCtxParams.cParams.searchLog);
    ZSTD_c_minMatch: value := Integer(CCtxParams.cParams.minMatch);
    ZSTD_c_targetLength: value := Integer(CCtxParams.cParams.targetLength);
    ZSTD_c_strategy: value := CCtxParams.cParams.strategy;
    ZSTD_c_contentSizeFlag: value := CCtxParams.fParams.contentSizeFlag;
    ZSTD_c_checksumFlag: value := CCtxParams.fParams.checksumFlag;
    ZSTD_c_dictIDFlag: value := Ord(CCtxParams.fParams.noDictIDFlag = 0);
    ZSTD_c_forceMaxWindow: value := CCtxParams.forceWindow;
    ZSTD_c_forceAttachDict: value := CCtxParams.attachDictPref;
    ZSTD_c_literalCompressionMode: value := CCtxParams.literalCompressionMode;
    ZSTD_c_nbWorkers: value := CCtxParams.nbWorkers;
    ZSTD_c_jobSize: value := Integer(CCtxParams.jobSize);
    ZSTD_c_overlapLog: value := CCtxParams.overlapLog;
    ZSTD_c_rsyncable: value := CCtxParams.rsyncable;
    ZSTD_c_enableDedicatedDictSearch: value := CCtxParams.enableDedicatedDictSearch;
    ZSTD_c_enableLongDistanceMatching: value := CCtxParams.ldmParams.enableLdm;
    ZSTD_c_ldmHashLog: value := Integer(CCtxParams.ldmParams.hashLog);
    ZSTD_c_ldmMinMatch: value := Integer(CCtxParams.ldmParams.minMatchLength);
    ZSTD_c_ldmBucketSizeLog: value := Integer(CCtxParams.ldmParams.bucketSizeLog);
    ZSTD_c_ldmHashRateLog: value := Integer(CCtxParams.ldmParams.hashRateLog);
    ZSTD_c_targetCBlockSize: value := Integer(CCtxParams.targetCBlockSize);
    ZSTD_c_srcSizeHint: value := CCtxParams.srcSizeHint;
    ZSTD_c_stableInBuffer: value := CCtxParams.inBufferMode;
    ZSTD_c_stableOutBuffer: value := CCtxParams.outBufferMode;
    ZSTD_c_blockDelimiters: value := CCtxParams.blockDelimiters;
    ZSTD_c_validateSequences: value := CCtxParams.validateSequences;
    ZSTD_c_splitAfterSequences: value := CCtxParams.postBlockSplitter;
    ZSTD_c_blockSplitterLevel: value := CCtxParams.preBlockSplitter_level;
    ZSTD_c_useRowMatchFinder: value := CCtxParams.useRowMatchFinder;
    ZSTD_c_deterministicRefPrefix: value := CCtxParams.deterministicRefPrefix;
    ZSTD_c_prefetchCDictTables: value := CCtxParams.prefetchCDictTables;
    ZSTD_c_enableSeqProducerFallback: value := CCtxParams.enableMatchFinderFallback;
    ZSTD_c_maxBlockSize: value := Integer(CCtxParams.maxBlockSize);
    ZSTD_c_repcodeResolution: value := CCtxParams.searchForExternalRepcodes;
  else
    Result := ZSTD_ERROR(ZSTD_error_parameter_unsupported);
  end;
end;

function ZSTD_CCtx_getParameter(cctx: PZSTD_CCtx; param: Integer; var value: Integer): size_t;
begin
  Result := ZSTD_CCtxParams_getParameter(cctx^.requestedParams, param, value);
end;

function ZSTD_checkCParams(const cParams: TZSTD_compressionParameters): size_t;
begin
  if not ZSTD_cParam_withinBounds(ZSTD_c_windowLog, Integer(cParams.windowLog)) or
     not ZSTD_cParam_withinBounds(ZSTD_c_chainLog, Integer(cParams.chainLog)) or
     not ZSTD_cParam_withinBounds(ZSTD_c_hashLog, Integer(cParams.hashLog)) or
     not ZSTD_cParam_withinBounds(ZSTD_c_searchLog, Integer(cParams.searchLog)) or
     not ZSTD_cParam_withinBounds(ZSTD_c_minMatch, Integer(cParams.minMatch)) or
     not ZSTD_cParam_withinBounds(ZSTD_c_targetLength, Integer(cParams.targetLength)) or
     not ZSTD_cParam_withinBounds(ZSTD_c_strategy, cParams.strategy) then
    Result := BoundErr
  else
    Result := 0;
end;

function ZSTD_CCtx_setCParams(cctx: PZSTD_CCtx; const cparams: TZSTD_compressionParameters): size_t;
begin
  if FwdErr(Result, ZSTD_checkCParams(cparams)) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setParameter(cctx, ZSTD_c_windowLog, Integer(cparams.windowLog))) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setParameter(cctx, ZSTD_c_chainLog, Integer(cparams.chainLog))) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setParameter(cctx, ZSTD_c_hashLog, Integer(cparams.hashLog))) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setParameter(cctx, ZSTD_c_searchLog, Integer(cparams.searchLog))) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setParameter(cctx, ZSTD_c_minMatch, Integer(cparams.minMatch))) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setParameter(cctx, ZSTD_c_targetLength, Integer(cparams.targetLength))) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setParameter(cctx, ZSTD_c_strategy, cparams.strategy)) then Exit;
  Result := 0;
end;

function ZSTD_CCtx_setFParams(cctx: PZSTD_CCtx; const fparams: TZSTD_frameParameters): size_t;
begin
  if FwdErr(Result, ZSTD_CCtx_setParameter(cctx, ZSTD_c_contentSizeFlag, Ord(fparams.contentSizeFlag <> 0))) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setParameter(cctx, ZSTD_c_checksumFlag, Ord(fparams.checksumFlag <> 0))) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setParameter(cctx, ZSTD_c_dictIDFlag, Ord(fparams.noDictIDFlag = 0))) then Exit;
  Result := 0;
end;

function ZSTD_CCtx_setParams(cctx: PZSTD_CCtx; const params: TZSTD_parameters): size_t;
begin
  if FwdErr(Result, ZSTD_checkCParams(params.cParams)) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setFParams(cctx, params.fParams)) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setCParams(cctx, params.cParams)) then Exit;
  Result := 0;
end;

function ZSTD_CCtx_setPledgedSrcSize(cctx: PZSTD_CCtx; pledgedSrcSize: UInt64): size_t;
begin
  if cctx^.streamStage <> zcss_init then
  begin
    Result := ZSTD_ERROR(ZSTD_error_stage_wrong);
    Exit;
  end;
  cctx^.pledgedSrcSizePlusOne := pledgedSrcSize + 1;
  Result := 0;
end;

{ ======================================================================
  cParams computation
  ====================================================================== }

function ZSTD_clampCParams(cParams: TZSTD_compressionParameters): TZSTD_compressionParameters;

  procedure ClampU(param: Integer; var v: U32);
  var
    b: TZSTD_bounds;
  begin
    b := ZSTD_cParam_getBounds(param);
    if Integer(v) < b.lowerBound then v := U32(b.lowerBound)
    else if Integer(v) > b.upperBound then v := U32(b.upperBound);
  end;

var
  b: TZSTD_bounds;
begin
  ClampU(ZSTD_c_windowLog, cParams.windowLog);
  ClampU(ZSTD_c_chainLog, cParams.chainLog);
  ClampU(ZSTD_c_hashLog, cParams.hashLog);
  ClampU(ZSTD_c_searchLog, cParams.searchLog);
  ClampU(ZSTD_c_minMatch, cParams.minMatch);
  ClampU(ZSTD_c_targetLength, cParams.targetLength);
  b := ZSTD_cParam_getBounds(ZSTD_c_strategy);
  if cParams.strategy < b.lowerBound then cParams.strategy := b.lowerBound
  else if cParams.strategy > b.upperBound then cParams.strategy := b.upperBound;
  Result := cParams;
end;

function ZSTD_dictAndWindowLog(windowLog: U32; srcSize, dictSize: UInt64): U32;
var
  maxWindowSize, windowSize, dictAndWindowSize: UInt64;
begin
  maxWindowSize := UInt64(1) shl ZSTD_WINDOWLOG_MAX;
  if dictSize = 0 then
  begin
    Result := windowLog;
    Exit;
  end;
  windowSize := UInt64(1) shl windowLog;
  dictAndWindowSize := dictSize + windowSize;
  if windowSize >= dictSize + srcSize then
    Result := windowLog
  else if dictAndWindowSize >= maxWindowSize then
    Result := ZSTD_WINDOWLOG_MAX
  else
    Result := ZSTD_highbit32(U32(dictAndWindowSize) - 1) + 1;
end;

function ZSTD_adjustCParams_internal(cPar: TZSTD_compressionParameters; srcSize: UInt64; dictSize: size_t;
  mode: Integer; useRowMatchFinder: Integer): TZSTD_compressionParameters;
const
  minSrcSize = 513;
  maxWindowResize = UInt64(1) shl (ZSTD_WINDOWLOG_MAX - 1);
  hashSizeMin = 1 shl ZSTD_HASHLOG_MIN;
var
  tSize, srcLog, dictAndWindowLog, cycleLog, rowLog, maxRowHashLog, maxHashLog, maxShortCacheHashLog: U32;
begin
  case mode of
    ZSTD_cpm_createCDict:
      if (dictSize <> 0) and (srcSize = ZSTD_CONTENTSIZE_UNKNOWN) then
        srcSize := minSrcSize;
    ZSTD_cpm_attachDict:
      dictSize := 0;
  end;

  { resize windowLog if input is small enough, to use less memory }
  if (srcSize <= maxWindowResize) and (UInt64(dictSize) <= maxWindowResize) then
  begin
    tSize := U32(srcSize + dictSize);
    if tSize < hashSizeMin then
      srcLog := ZSTD_HASHLOG_MIN
    else
      srcLog := ZSTD_highbit32(tSize - 1) + 1;
    if cPar.windowLog > srcLog then
      cPar.windowLog := srcLog;
  end;
  if srcSize <> ZSTD_CONTENTSIZE_UNKNOWN then
  begin
    dictAndWindowLog := ZSTD_dictAndWindowLog(cPar.windowLog, srcSize, dictSize);
    cycleLog := ZSTD_cycleLog(cPar.chainLog, cPar.strategy);
    if cPar.hashLog > dictAndWindowLog + 1 then
      cPar.hashLog := dictAndWindowLog + 1;
    if cycleLog > dictAndWindowLog then
      cPar.chainLog := cPar.chainLog - (cycleLog - dictAndWindowLog);
  end;

  if cPar.windowLog < ZSTD_WINDOWLOG_ABSOLUTEMIN then
    cPar.windowLog := ZSTD_WINDOWLOG_ABSOLUTEMIN;

  if (mode = ZSTD_cpm_createCDict) and ZSTD_CDictIndicesAreTagged(cPar) then
  begin
    maxShortCacheHashLog := 32 - ZSTD_SHORT_CACHE_TAG_BITS;
    if cPar.hashLog > maxShortCacheHashLog then
      cPar.hashLog := maxShortCacheHashLog;
    if cPar.chainLog > maxShortCacheHashLog then
      cPar.chainLog := maxShortCacheHashLog;
  end;

  if useRowMatchFinder = ZSTD_ps_auto then
    useRowMatchFinder := ZSTD_ps_enable;
  if ZSTD_rowMatchFinderUsed(cPar.strategy, useRowMatchFinder) then
  begin
    rowLog := BoundedU32(4, cPar.searchLog, 6);
    maxRowHashLog := 32 - ZSTD_ROW_HASH_TAG_BITS;
    maxHashLog := maxRowHashLog + rowLog;
    if cPar.hashLog > maxHashLog then
      cPar.hashLog := maxHashLog;
  end;
  Result := cPar;
end;

function ZSTD_adjustCParams(cPar: TZSTD_compressionParameters; srcSize: UInt64; dictSize: size_t): TZSTD_compressionParameters;
begin
  cPar := ZSTD_clampCParams(cPar);
  if srcSize = 0 then
    srcSize := ZSTD_CONTENTSIZE_UNKNOWN;
  Result := ZSTD_adjustCParams_internal(cPar, srcSize, dictSize, ZSTD_cpm_unknown, ZSTD_ps_auto);
end;

function ZSTD_getCParamRowSize(srcSizeHint: UInt64; dictSize: size_t; mode: Integer): UInt64;
var
  unknown: Boolean;
  addedSize: size_t;
begin
  if mode = ZSTD_cpm_attachDict then
    dictSize := 0;
  unknown := srcSizeHint = ZSTD_CONTENTSIZE_UNKNOWN;
  if unknown and (dictSize > 0) then addedSize := 500 else addedSize := 0;
  if unknown and (dictSize = 0) then
    Result := ZSTD_CONTENTSIZE_UNKNOWN
  else
    Result := srcSizeHint + dictSize + addedSize;
end;

function ZSTD_getCParams_internal(compressionLevel: Integer; srcSizeHint: UInt64; dictSize: size_t;
  mode: Integer): TZSTD_compressionParameters;
var
  rSize: UInt64;
  tableID: U32;
  row, clamped: Integer;
  cp: TZSTD_compressionParameters;
begin
  rSize := ZSTD_getCParamRowSize(srcSizeHint, dictSize, mode);
  tableID := Ord(rSize <= 256 * 1024) + Ord(rSize <= 128 * 1024) + Ord(rSize <= 16 * 1024);
  if compressionLevel = 0 then row := ZSTD_CLEVEL_DEFAULT
  else if compressionLevel < 0 then row := 0
  else if compressionLevel > ZSTD_MAX_CLEVEL then row := ZSTD_MAX_CLEVEL
  else row := compressionLevel;
  cp.windowLog := U32(ZSTD_defaultCParameters[tableID, row, 0]);
  cp.chainLog := U32(ZSTD_defaultCParameters[tableID, row, 1]);
  cp.hashLog := U32(ZSTD_defaultCParameters[tableID, row, 2]);
  cp.searchLog := U32(ZSTD_defaultCParameters[tableID, row, 3]);
  cp.minMatch := U32(ZSTD_defaultCParameters[tableID, row, 4]);
  cp.targetLength := U32(ZSTD_defaultCParameters[tableID, row, 5]);
  cp.strategy := ZSTD_defaultCParameters[tableID, row, 6];
  if compressionLevel < 0 then
  begin
    clamped := compressionLevel;
    if clamped < ZSTD_minCLevel then
      clamped := ZSTD_minCLevel;
    cp.targetLength := U32(-clamped);
  end;
  Result := ZSTD_adjustCParams_internal(cp, srcSizeHint, dictSize, mode, ZSTD_ps_auto);
end;

function ZSTD_getCParams(compressionLevel: Integer; srcSizeHint: UInt64; dictSize: size_t): TZSTD_compressionParameters;
begin
  if srcSizeHint = 0 then
    srcSizeHint := ZSTD_CONTENTSIZE_UNKNOWN;
  Result := ZSTD_getCParams_internal(compressionLevel, srcSizeHint, dictSize, ZSTD_cpm_unknown);
end;

function ZSTD_getParams_internal(compressionLevel: Integer; srcSizeHint: UInt64; dictSize: size_t;
  mode: Integer): TZSTD_parameters;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.cParams := ZSTD_getCParams_internal(compressionLevel, srcSizeHint, dictSize, mode);
  Result.fParams.contentSizeFlag := 1;
end;

function ZSTD_getParams(compressionLevel: Integer; srcSizeHint: UInt64; dictSize: size_t): TZSTD_parameters;
begin
  if srcSizeHint = 0 then
    srcSizeHint := ZSTD_CONTENTSIZE_UNKNOWN;
  Result := ZSTD_getParams_internal(compressionLevel, srcSizeHint, dictSize, ZSTD_cpm_unknown);
end;

procedure ZSTD_overrideCParams(var cParams: TZSTD_compressionParameters; const overrides: TZSTD_compressionParameters);
begin
  if overrides.windowLog <> 0 then cParams.windowLog := overrides.windowLog;
  if overrides.hashLog <> 0 then cParams.hashLog := overrides.hashLog;
  if overrides.chainLog <> 0 then cParams.chainLog := overrides.chainLog;
  if overrides.searchLog <> 0 then cParams.searchLog := overrides.searchLog;
  if overrides.minMatch <> 0 then cParams.minMatch := overrides.minMatch;
  if overrides.targetLength <> 0 then cParams.targetLength := overrides.targetLength;
  if overrides.strategy <> 0 then cParams.strategy := overrides.strategy;
end;

function ZSTD_getCParamsFromCCtxParams(const CCtxParams: TZSTD_CCtx_params; srcSizeHint: UInt64;
  dictSize: size_t; mode: Integer): TZSTD_compressionParameters;
var
  cParams: TZSTD_compressionParameters;
begin
  if (srcSizeHint = ZSTD_CONTENTSIZE_UNKNOWN) and (CCtxParams.srcSizeHint > 0) then
    srcSizeHint := UInt64(CCtxParams.srcSizeHint);
  cParams := ZSTD_getCParams_internal(CCtxParams.compressionLevel, srcSizeHint, dictSize, mode);
  if CCtxParams.ldmParams.enableLdm = ZSTD_ps_enable then
    cParams.windowLog := ZSTD_LDM_DEFAULT_WINDOW_LOG;
  ZSTD_overrideCParams(cParams, CCtxParams.cParams);
  Result := ZSTD_adjustCParams_internal(cParams, srcSizeHint, dictSize, mode, CCtxParams.useRowMatchFinder);
end;

{ ======================================================================
  workspace sizing (emulates the C cwksp accounting so that index resets
  happen at the same moments as in the reference library)
  ====================================================================== }

function ZSTD_sizeof_matchState(const cParams: TZSTD_compressionParameters; useRowMatchFinder: Integer;
  enableDedicatedDictSearch: Boolean; forCCtx: Boolean): size_t;
var
  chainSize, hSize, h3Size, tableSpace, optPotentialSpace, lazyAdditionalSpace, optSpace: size_t;
  hashLog3: U32;
begin
  if ZSTD_allocateChainTable(cParams.strategy, useRowMatchFinder, enableDedicatedDictSearch and not forCCtx) then
    chainSize := size_t(1) shl cParams.chainLog
  else
    chainSize := 0;
  hSize := size_t(1) shl cParams.hashLog;
  if forCCtx and (cParams.minMatch = 3) then
    hashLog3 := MinU32(ZSTD_HASHLOG3_MAX, cParams.windowLog)
  else
    hashLog3 := 0;
  if hashLog3 <> 0 then h3Size := size_t(1) shl hashLog3 else h3Size := 0;
  tableSpace := chainSize * 4 + hSize * 4 + h3Size * 4;
  optPotentialSpace := cwksp_aligned64((MaxML + 1) * 4) + cwksp_aligned64((MaxLL + 1) * 4) +
    cwksp_aligned64((MaxOff + 1) * 4) + cwksp_aligned64((1 shl Litbits) * 4) +
    cwksp_aligned64(ZSTD_OPT_SIZE * 8) + cwksp_aligned64(ZSTD_OPT_SIZE * 28);
  if ZSTD_rowMatchFinderUsed(cParams.strategy, useRowMatchFinder) then
    lazyAdditionalSpace := cwksp_aligned64(hSize)
  else
    lazyAdditionalSpace := 0;
  if forCCtx and (cParams.strategy >= ZSTD_btopt) then
    optSpace := optPotentialSpace
  else
    optSpace := 0;
  Result := tableSpace + optSpace + 128 + lazyAdditionalSpace;
end;

function ZSTD_maxNbSeq(blockSize: size_t; minMatch: U32): size_t;
begin
  if minMatch = 3 then
    Result := blockSize div 3
  else
    Result := blockSize div 4;
end;

function ZSTD_estimateCCtxSize_internal(const cParams: TZSTD_compressionParameters; const ldmParams: TLdmParams;
  useRowMatchFinder: Integer; buffInSize, buffOutSize: size_t; pledgedSrcSize: UInt64; maxBlockSize: size_t): size_t;
var
  windowSize, blockSize, maxNbSeq, tokenSpace, matchStateSize, ldmSpace, maxNbLdmSeq, ldmSeqSpace: size_t;
  w: UInt64;
begin
  w := UInt64(1) shl cParams.windowLog;
  if pledgedSrcSize < w then w := pledgedSrcSize;
  if w < 1 then w := 1;
  windowSize := size_t(w);
  blockSize := MinSz(ZSTD_resolveMaxBlockSize(maxBlockSize), windowSize);
  maxNbSeq := ZSTD_maxNbSeq(blockSize, cParams.minMatch);
  tokenSpace := (WILDCOPY_OVERLENGTH + blockSize) + cwksp_aligned64(maxNbSeq * 8) + 3 * maxNbSeq;
  matchStateSize := ZSTD_sizeof_matchState(cParams, useRowMatchFinder, False, True);
  ldmSpace := ZSTD_ldm_getTableSize(ldmParams);
  maxNbLdmSeq := ZSTD_ldm_getMaxNbSeq(ldmParams, blockSize);
  if ldmParams.enableLdm = ZSTD_ps_enable then
    ldmSeqSpace := cwksp_aligned64(maxNbLdmSeq * 12)
  else
    ldmSeqSpace := 0;
  Result := C_TMP_WORKSPACE_SIZE + 2 * C_SIZEOF_BLOCKSTATE + ldmSpace + ldmSeqSpace + matchStateSize +
    tokenSpace + buffInSize + buffOutSize;
end;

{ ======================================================================
  context creation
  ====================================================================== }

procedure ZSTD_clearAllDicts(cctx: PZSTD_CCtx);
begin
  ZFree(cctx^.localDict.dictBuffer);
  ZSTD_freeCDict(cctx^.localDict.cdict);
  FillChar(cctx^.localDict, SizeOf(cctx^.localDict), 0);
  FillChar(cctx^.prefixDict, SizeOf(cctx^.prefixDict), 0);
  cctx^.cdict := nil;
end;

function ZSTD_CCtx_reset(cctx: PZSTD_CCtx; reset: Integer): size_t;
begin
  if (reset = ZSTD_reset_session_only) or (reset = ZSTD_reset_session_and_parameters) then
  begin
    cctx^.streamStage := zcss_init;
    cctx^.pledgedSrcSizePlusOne := 0;
  end;
  if (reset = ZSTD_reset_parameters) or (reset = ZSTD_reset_session_and_parameters) then
  begin
    if cctx^.streamStage <> zcss_init then
    begin
      Result := ZSTD_ERROR(ZSTD_error_stage_wrong);
      Exit;
    end;
    ZSTD_clearAllDicts(cctx);
    Result := ZSTD_CCtxParams_init(cctx^.requestedParams, ZSTD_CLEVEL_DEFAULT);
    Exit;
  end;
  Result := 0;
end;

function ZSTD_createCCtx: PZSTD_CCtx;
begin
  Result := ZAlloc(SizeOf(TZSTD_CCtx));
  if Result = nil then
    Exit;
  FillChar(Result^, SizeOf(TZSTD_CCtx), 0);
  Result^.prevCBlock := @Result^.blockStates[0];
  Result^.nextCBlock := @Result^.blockStates[1];
  ZSTD_CCtx_reset(Result, ZSTD_reset_parameters);
end;

procedure ZSTD_freeCCtxBuffers(cctx: PZSTD_CCtx);
begin
  ZBuf_free(cctx^.bufHash);
  ZBuf_free(cctx^.bufChain);
  ZBuf_free(cctx^.bufHash3);
  ZBuf_free(cctx^.bufTag);
  ZBuf_free(cctx^.bufOptLit);
  ZBuf_free(cctx^.bufOptLL);
  ZBuf_free(cctx^.bufOptML);
  ZBuf_free(cctx^.bufOptOff);
  ZBuf_free(cctx^.bufOptMatch);
  ZBuf_free(cctx^.bufOptPrice);
  ZBuf_free(cctx^.bufSeq);
  ZBuf_free(cctx^.bufLit);
  ZBuf_free(cctx^.bufLLCode);
  ZBuf_free(cctx^.bufMLCode);
  ZBuf_free(cctx^.bufOFCode);
  ZBuf_free(cctx^.bufIn);
  ZBuf_free(cctx^.bufOut);
  ZBuf_free(cctx^.bufLdmHash);
  ZBuf_free(cctx^.bufLdmSeq);
  ZBuf_free(cctx^.bufLdmBucket);
end;

function ZSTD_freeCCtx(cctx: PZSTD_CCtx): size_t;
begin
  Result := 0;
  if cctx = nil then
    Exit;
  ZSTD_clearAllDicts(cctx);
{$IFNDEF ZSTD_NO_MULTITHREAD}
  ZSTDMT_freeCCtx(cctx^.mtctx);
  cctx^.mtctx := nil;
{$ENDIF}
  ZSTD_freeCCtxBuffers(cctx);
  FreeMem(cctx);
end;

function ZSTD_sizeof_CCtx(cctx: PZSTD_CCtx): size_t;
begin
  if cctx = nil then
  begin
    Result := 0;
    Exit;
  end;
  Result := SizeOf(TZSTD_CCtx) + cctx^.bufHash.cap + cctx^.bufChain.cap + cctx^.bufHash3.cap +
    cctx^.bufTag.cap + cctx^.bufOptLit.cap + cctx^.bufOptLL.cap + cctx^.bufOptML.cap +
    cctx^.bufOptOff.cap + cctx^.bufOptMatch.cap + cctx^.bufOptPrice.cap + cctx^.bufSeq.cap +
    cctx^.bufLit.cap + cctx^.bufLLCode.cap + cctx^.bufMLCode.cap + cctx^.bufOFCode.cap +
    cctx^.bufIn.cap + cctx^.bufOut.cap + cctx^.bufLdmHash.cap + cctx^.bufLdmSeq.cap +
    cctx^.bufLdmBucket.cap + ZSTD_sizeof_CDict(cctx^.localDict.cdict)
{$IFNDEF ZSTD_NO_MULTITHREAD}
    + ZSTDMT_sizeof_CCtx(cctx^.mtctx)
{$ENDIF}
    ;
  if cctx^.localDict.dictBuffer <> nil then
    Inc(Result, cctx^.localDict.dictSize);
end;

{ ======================================================================
  match state reset
  ====================================================================== }

procedure ZSTD_reset_compressedBlockState(bs: PZSTD_compressedBlockState);
var
  i: Integer;
begin
  for i := 0 to ZSTD_REP_NUM - 1 do
    bs^.rep[i] := repStartValue[i];
  bs^.entropy.huf.repeatMode := HUF_repeat_none;
  bs^.entropy.fse.offcode_repeatMode := FSE_repeat_none;
  bs^.entropy.fse.matchlength_repeatMode := FSE_repeat_none;
  bs^.entropy.fse.litlength_repeatMode := FSE_repeat_none;
end;

procedure ZSTD_invalidateMatchState(ms: PZSTD_MatchState);
begin
  ZSTD_window_clear(ms^.window);
  ms^.nextToUpdate := ms^.window.dictLimit;
  ms^.loadedDictEnd := 0;
  ms^.opt.litLengthSum := 0;
  ms^.dictMatchState := nil;
end;

function rotr64(v: UInt64; c: U32): UInt64; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  Result := (v shr c) or (v shl (64 - c));
end;

function ZSTD_bitmix(val, len: UInt64): UInt64;
begin
  val := val xor (rotr64(val, 49) xor rotr64(val, 24));
  val := val * UInt64($9FB21C651E98DF25);
  val := val xor ((val shr 35) + len);
  val := val * UInt64($9FB21C651E98DF25);
  Result := val xor (val shr 28);
end;

procedure ZSTD_advanceHashSalt(ms: PZSTD_MatchState);
begin
  ms^.hashSalt := ZSTD_bitmix(ms^.hashSalt, 8) xor ZSTD_bitmix(UInt64(ms^.hashSaltEntropy), 4);
end;

{ Reserves one table: zero-filled when freshly allocated or when the
  workspace tables are considered dirty. }
{ True when (1 shl log2) elements of elemSize bytes cannot be addressed (32-bit targets) }
function TableTooLarge(log2: U32; elemSize: U32): Boolean;
begin
  Result := (UInt64(1) shl log2) * elemSize > UInt64(High(NativeUInt) shr 1);
end;

function ReserveTable(var b: TZBuf; bytes: size_t; zero: Boolean; var failed: Boolean): Pointer;
var
  r: Integer;
begin
  Result := nil;
  if bytes = 0 then
    Exit;
  r := ZBuf_reserve(b, bytes);
  if r < 0 then
  begin
    failed := True;
    Exit;
  end;
  if zero or (r = 1) then
    FillChar(b.p^, bytes, 0);
  Result := b.p;
end;

function ReserveBuffer(var b: TZBuf; bytes: size_t; var failed: Boolean): Pointer;
begin
  Result := nil;
  if bytes = 0 then
    Exit;
  if ZBuf_reserve(b, bytes) < 0 then
  begin
    failed := True;
    Exit;
  end;
  Result := b.p;
end;

{ CCtx variant of ZSTD_reset_matchState }
function ZSTD_reset_matchState_CCtx(zc: PZSTD_CCtx; const cParams: TZSTD_compressionParameters;
  useRowMatchFinder, crp, forceResetIndex: Integer): size_t;
var
  ms: PZSTD_MatchState;
  chainSize, hSize, h3Size: size_t;
  hashLog3, rowLog: U32;
  failed, zero: Boolean;
  r: Integer;
begin
  ms := @zc^.matchState;
  if ZSTD_allocateChainTable(cParams.strategy, useRowMatchFinder, False) then
    chainSize := size_t(1) shl cParams.chainLog
  else
    chainSize := 0;
  hSize := size_t(1) shl cParams.hashLog;
  if cParams.minMatch = 3 then
    hashLog3 := MinU32(ZSTD_HASHLOG3_MAX, cParams.windowLog)
  else
    hashLog3 := 0;
  if hashLog3 <> 0 then h3Size := size_t(1) shl hashLog3 else h3Size := 0;

  if TableTooLarge(cParams.hashLog, 4) or TableTooLarge(cParams.chainLog, 4) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;

  if forceResetIndex = ZSTDirp_reset then
    ZSTD_window_init(ms^.window);

  ms^.hashLog3 := hashLog3;
  ms^.lazySkipping := 0;

  ZSTD_invalidateMatchState(ms);

  failed := False;
  zero := (forceResetIndex = ZSTDirp_reset) and (crp <> ZSTDcrp_leaveDirty);
  ms^.hashTable := ReserveTable(zc^.bufHash, hSize * 4, zero, failed);
  ms^.chainTable := ReserveTable(zc^.bufChain, chainSize * 4, zero, failed);
  ms^.hashTable3 := ReserveTable(zc^.bufHash3, h3Size * 4, zero, failed);
  if failed then
  begin
    Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;

  if ZSTD_rowMatchFinderUsed(cParams.strategy, useRowMatchFinder) then
  begin
    { tag table: "init once" memory in C - zeroed on first allocation only }
    r := ZBuf_reserve(zc^.bufTag, hSize);
    if r < 0 then
    begin
      Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
      Exit;
    end;
    if r = 1 then
      FillChar(zc^.bufTag.p^, hSize, 0);
    ms^.tagTable := zc^.bufTag.p;
    ZSTD_advanceHashSalt(ms);
    rowLog := BoundedU32(4, cParams.searchLog, 6);
    ms^.rowHashLog := cParams.hashLog - rowLog;
  end;

  if cParams.strategy >= ZSTD_btopt then
  begin
    ms^.opt.litFreq := ReserveBuffer(zc^.bufOptLit, (1 shl Litbits) * SizeOf(U32), failed);
    ms^.opt.litLengthFreq := ReserveBuffer(zc^.bufOptLL, (MaxLL + 1) * SizeOf(U32), failed);
    ms^.opt.matchLengthFreq := ReserveBuffer(zc^.bufOptML, (MaxML + 1) * SizeOf(U32), failed);
    ms^.opt.offCodeFreq := ReserveBuffer(zc^.bufOptOff, (MaxOff + 1) * SizeOf(U32), failed);
    ms^.opt.matchTable := ReserveBuffer(zc^.bufOptMatch, ZSTD_OPT_SIZE * SizeOf(TZSTD_match), failed);
    ms^.opt.priceTable := ReserveBuffer(zc^.bufOptPrice, ZSTD_OPT_SIZE * SizeOf(TZSTD_optimal), failed);
    if failed then
    begin
      Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
      Exit;
    end;
  end;

  ms^.cParams := cParams;
  Result := 0;
end;

function ZSTD_indexTooCloseToMax(const w: TZSTD_window): Boolean;
begin
  Result := size_t(w.nextSrc - w.base) > (ZSTD_CURRENT_MAX - ZSTD_INDEXOVERFLOW_MARGIN);
end;

function ZSTD_dictTooBig(loadedDictSize: size_t): Boolean;
begin
  Result := loadedDictSize > ZSTD_CHUNKSIZE_MAX;
end;

procedure ZSTD_referenceExternalSequences(cctx: PZSTD_CCtx; seq: PRawSeq; nbSeq: size_t);
begin
  cctx^.externSeqStore.seq := seq;
  cctx^.externSeqStore.size := nbSeq;
  cctx^.externSeqStore.capacity := nbSeq;
  cctx^.externSeqStore.pos := 0;
  cctx^.externSeqStore.posInSequence := 0;
end;

{ ZSTD_invalidateRepCodes() :
  ensures next compression will not use repcodes from previous block.
  Note : only works with regular variant;
         do not use with extDict variant ! }
procedure ZSTD_invalidateRepCodes(cctx: PZSTD_CCtx);
var
  i: Integer;
begin
  for i := 0 to ZSTD_REP_NUM - 1 do
    cctx^.prevCBlock^.rep[i] := 0;
end;

function ZSTD_resetCCtx_internal(zc: PZSTD_CCtx; const params: TZSTD_CCtx_params; pledgedSrcSize: UInt64;
  loadedDictSize: size_t; crp, zbuff: Integer): size_t;
var
  p: PZSTD_CCtx_params;
  windowSize, blockSize, maxNbSeq, buffOutSize, buffInSize, maxNbLdmSeq, neededSpace, ldmHSize, numBuckets: size_t;
  w: UInt64;
  needsIndexReset: Integer;
  workspaceTooSmall, workspaceWasteful, failed: Boolean;
  err: size_t;
begin
  zc^.isFirstBlock := 1;
  zc^.appliedParams := params;
  p := @zc^.appliedParams;
  if p^.ldmParams.enableLdm = ZSTD_ps_enable then
    ZSTD_ldm_adjustParameters(p^.ldmParams, p^.cParams);

  w := UInt64(1) shl p^.cParams.windowLog;
  if pledgedSrcSize < w then w := pledgedSrcSize;
  if w < 1 then w := 1;
  windowSize := size_t(w);
  blockSize := MinSz(p^.maxBlockSize, windowSize);
  maxNbSeq := ZSTD_maxNbSeq(blockSize, p^.cParams.minMatch);
  if (zbuff = ZSTDb_buffered) and (p^.outBufferMode = ZSTD_bm_buffered) then
    buffOutSize := ZSTD_compressBound(blockSize) + 1
  else
    buffOutSize := 0;
  if (zbuff = ZSTDb_buffered) and (p^.inBufferMode = ZSTD_bm_buffered) then
    buffInSize := windowSize + blockSize
  else
    buffInSize := 0;
  maxNbLdmSeq := ZSTD_ldm_getMaxNbSeq(p^.ldmParams, blockSize);

  if ZSTD_indexTooCloseToMax(zc^.matchState.window) or ZSTD_dictTooBig(loadedDictSize) or (zc^.initialized = 0) then
    needsIndexReset := ZSTDirp_reset
  else
    needsIndexReset := ZSTDirp_continue;

  neededSpace := ZSTD_estimateCCtxSize_internal(p^.cParams, p^.ldmParams, p^.useRowMatchFinder,
    buffInSize, buffOutSize, pledgedSrcSize, p^.maxBlockSize);

  { cwksp policy emulation }
  Inc(zc^.wsOversizedDuration); { ZSTD_cwksp_bump_oversized_duration(ws, 0) always increments }
  workspaceTooSmall := zc^.wsSize < neededSpace;
  workspaceWasteful := ((zc^.wsSize - zc^.wsUsed) >= neededSpace * C_WORKSPACETOOLARGE_FACTOR) and
    (zc^.wsOversizedDuration > C_WORKSPACETOOLARGE_MAXDURATION);
  if workspaceTooSmall or workspaceWasteful then
  begin
    needsIndexReset := ZSTDirp_reset;
    zc^.wsSize := neededSpace;
    zc^.wsOversizedDuration := 0;
    if workspaceWasteful then
      ZSTD_freeCCtxBuffers(zc); { give the memory back, as C does }
  end;
  zc^.wsUsed := neededSpace - 128;

  zc^.matchState.cParams := p^.cParams;
  zc^.matchState.prefetchCDictTables := Ord(p^.prefetchCDictTables = ZSTD_ps_enable);
  zc^.pledgedSrcSizePlusOne := pledgedSrcSize + 1;
  zc^.consumedSrcSize := 0;
  zc^.producedCSize := 0;
  if pledgedSrcSize = ZSTD_CONTENTSIZE_UNKNOWN then
    zc^.appliedParams.fParams.contentSizeFlag := 0;
  zc^.blockSizeMax := blockSize;

  XXH64_reset(zc^.xxhState, 0);
  zc^.stage := ZSTDcs_init;
  zc^.dictID := 0;
  zc^.dictContentSize := 0;

  ZSTD_reset_compressedBlockState(zc^.prevCBlock);

  err := ZSTD_reset_matchState_CCtx(zc, p^.cParams, p^.useRowMatchFinder, crp, needsIndexReset);
  if ERR_isError(err) then
  begin
    Result := err;
    Exit;
  end;

  failed := False;
  zc^.seqStore.sequencesStart := ReserveBuffer(zc^.bufSeq, maxNbSeq * SizeOf(TSeqDef) + SizeOf(TSeqDef), failed);

  if (p^.ldmParams.enableLdm = ZSTD_ps_enable) and TableTooLarge(p^.ldmParams.hashLog, SizeOf(TLdmEntry)) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;
  if p^.ldmParams.enableLdm = ZSTD_ps_enable then
  begin
    ldmHSize := size_t(1) shl p^.ldmParams.hashLog;
    zc^.ldmState.hashTable := ReserveTable(zc^.bufLdmHash, ldmHSize * SizeOf(TLdmEntry), True, failed);
    zc^.ldmSequences := ReserveBuffer(zc^.bufLdmSeq, maxNbLdmSeq * SizeOf(TRawSeq) + SizeOf(TRawSeq), failed);
    zc^.maxNbLdmSequences := maxNbLdmSeq;
    ZSTD_window_init(zc^.ldmState.window);
    zc^.ldmState.loadedDictEnd := 0;
  end;

  zc^.seqStore.litStart := ReserveBuffer(zc^.bufLit, blockSize + WILDCOPY_OVERLENGTH, failed);
  zc^.seqStore.maxNbLit := blockSize;

  zc^.bufferedPolicy := zbuff;
  zc^.inBuffSize := buffInSize;
  zc^.inBuff := ReserveBuffer(zc^.bufIn, buffInSize, failed);
  zc^.outBuffSize := buffOutSize;
  zc^.outBuff := ReserveBuffer(zc^.bufOut, buffOutSize, failed);

  if p^.ldmParams.enableLdm = ZSTD_ps_enable then
  begin
    numBuckets := size_t(1) shl (p^.ldmParams.hashLog - p^.ldmParams.bucketSizeLog);
    zc^.ldmState.bucketOffsets := ReserveTable(zc^.bufLdmBucket, numBuckets, True, failed);
  end;

  ZSTD_referenceExternalSequences(zc, nil, 0);
  zc^.seqStore.maxNbSeq := maxNbSeq;
  zc^.seqStore.llCode := ReserveBuffer(zc^.bufLLCode, maxNbSeq + 1, failed);
  zc^.seqStore.mlCode := ReserveBuffer(zc^.bufMLCode, maxNbSeq + 1, failed);
  zc^.seqStore.ofCode := ReserveBuffer(zc^.bufOFCode, maxNbSeq + 1, failed);
  if failed then
  begin
    Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;

  zc^.initialized := 1;
  Result := 0;
end;

{ ======================================================================
  CDict attach / copy
  ====================================================================== }

const
  attachDictSizeCutoffs: array[0..ZSTD_STRATEGY_MAX] of size_t = (
    8 * 1024, 8 * 1024, 16 * 1024, 32 * 1024, 32 * 1024, 32 * 1024, 32 * 1024, 32 * 1024, 8 * 1024, 8 * 1024);

function ZSTD_shouldAttachDict(cdict: PZSTD_CDict; const params: TZSTD_CCtx_params; pledgedSrcSize: UInt64): Boolean;
var
  cutoff: size_t;
begin
  cutoff := attachDictSizeCutoffs[cdict^.matchState.cParams.strategy];
  Result := (cdict^.matchState.dedicatedDictSearch <> 0) or
    (((pledgedSrcSize <= cutoff) or (pledgedSrcSize = ZSTD_CONTENTSIZE_UNKNOWN) or
      (params.attachDictPref = ZSTD_dictForceAttach)) and
     (params.attachDictPref <> ZSTD_dictForceCopy) and (params.forceWindow = 0));
end;

function ZSTD_resetCCtx_byAttachingCDict(cctx: PZSTD_CCtx; cdict: PZSTD_CDict; params: TZSTD_CCtx_params;
  pledgedSrcSize: UInt64; zbuff: Integer): size_t;
var
  adjusted: TZSTD_compressionParameters;
  windowLog, cdictEnd, cdictLen: U32;
begin
  adjusted := cdict^.matchState.cParams;
  windowLog := params.cParams.windowLog;
  params.cParams := ZSTD_adjustCParams_internal(adjusted, pledgedSrcSize, cdict^.dictContentSize,
    ZSTD_cpm_attachDict, params.useRowMatchFinder);
  params.cParams.windowLog := windowLog;
  params.useRowMatchFinder := cdict^.useRowMatchFinder;
  if FwdErr(Result, ZSTD_resetCCtx_internal(cctx, params, pledgedSrcSize, 0, ZSTDcrp_makeClean, zbuff)) then Exit;

  cdictEnd := U32(size_t(cdict^.matchState.window.nextSrc - cdict^.matchState.window.base));
  cdictLen := cdictEnd - cdict^.matchState.window.dictLimit;
  if cdictLen <> 0 then
  begin
    cctx^.matchState.dictMatchState := @cdict^.matchState;
    { prep working match state so dict matches never have negative indices }
    if cctx^.matchState.window.dictLimit < cdictEnd then
    begin
      cctx^.matchState.window.nextSrc := cctx^.matchState.window.base + cdictEnd;
      ZSTD_window_clear(cctx^.matchState.window);
    end;
    cctx^.matchState.loadedDictEnd := cctx^.matchState.window.dictLimit;
  end;

  cctx^.dictID := cdict^.dictID;
  cctx^.dictContentSize := cdict^.dictContentSize;
  cctx^.prevCBlock^ := cdict^.cBlockState;
  Result := 0;
end;

procedure ZSTD_copyCDictTableIntoCCtx(dst, src: PU32; tableSize: size_t; const cParams: TZSTD_compressionParameters);
var
  i: size_t;
begin
  if ZSTD_CDictIndicesAreTagged(cParams) then
  begin
    for i := 0 to tableSize - 1 do
      dst[i] := src[i] shr ZSTD_SHORT_CACHE_TAG_BITS;
  end
  else
    Move(src^, dst^, tableSize * SizeOf(U32));
end;

function ZSTD_resetCCtx_byCopyingCDict(cctx: PZSTD_CCtx; cdict: PZSTD_CDict; params: TZSTD_CCtx_params;
  pledgedSrcSize: UInt64; zbuff: Integer): size_t;
var
  cdict_cParams: PZSTD_compressionParameters;
  windowLog: U32;
  chainSize, hSize, h3Size: size_t;
begin
  cdict_cParams := @cdict^.matchState.cParams;
  windowLog := params.cParams.windowLog;
  params.cParams := cdict_cParams^;
  params.cParams.windowLog := windowLog;
  params.useRowMatchFinder := cdict^.useRowMatchFinder;
  if FwdErr(Result, ZSTD_resetCCtx_internal(cctx, params, pledgedSrcSize, 0, ZSTDcrp_leaveDirty, zbuff)) then Exit;

  if ZSTD_allocateChainTable(cdict_cParams^.strategy, cdict^.useRowMatchFinder, False) then
    chainSize := size_t(1) shl cdict_cParams^.chainLog
  else
    chainSize := 0;
  hSize := size_t(1) shl cdict_cParams^.hashLog;
  ZSTD_copyCDictTableIntoCCtx(cctx^.matchState.hashTable, cdict^.matchState.hashTable, hSize, cdict_cParams^);
  if ZSTD_allocateChainTable(cctx^.appliedParams.cParams.strategy, cctx^.appliedParams.useRowMatchFinder, False) then
    ZSTD_copyCDictTableIntoCCtx(cctx^.matchState.chainTable, cdict^.matchState.chainTable, chainSize, cdict_cParams^);
  if ZSTD_rowMatchFinderUsed(cdict_cParams^.strategy, cdict^.useRowMatchFinder) then
  begin
    Move(cdict^.matchState.tagTable^, cctx^.matchState.tagTable^, hSize);
    cctx^.matchState.hashSalt := cdict^.matchState.hashSalt;
  end;

  if cctx^.matchState.hashLog3 <> 0 then
    h3Size := size_t(1) shl cctx^.matchState.hashLog3
  else
    h3Size := 0;
  if h3Size > 0 then
    FillChar(cctx^.matchState.hashTable3^, h3Size * SizeOf(U32), 0);

  cctx^.matchState.window := cdict^.matchState.window;
  cctx^.matchState.nextToUpdate := cdict^.matchState.nextToUpdate;
  cctx^.matchState.loadedDictEnd := cdict^.matchState.loadedDictEnd;

  cctx^.dictID := cdict^.dictID;
  cctx^.dictContentSize := cdict^.dictContentSize;
  cctx^.prevCBlock^ := cdict^.cBlockState;
  Result := 0;
end;

function ZSTD_resetCCtx_usingCDict(cctx: PZSTD_CCtx; cdict: PZSTD_CDict; const params: TZSTD_CCtx_params;
  pledgedSrcSize: UInt64; zbuff: Integer): size_t;
begin
  if ZSTD_shouldAttachDict(cdict, params, pledgedSrcSize) then
    Result := ZSTD_resetCCtx_byAttachingCDict(cctx, cdict, params, pledgedSrcSize, zbuff)
  else
    Result := ZSTD_resetCCtx_byCopyingCDict(cctx, cdict, params, pledgedSrcSize, zbuff);
end;

{ ======================================================================
  index reduction
  ====================================================================== }

procedure ZSTD_reduceTable_internal(table: PU32; size, reducerValue: U32; preserveMark: Boolean);
var
  cellNb: U32;
  reducerThreshold: U32;
begin
  reducerThreshold := reducerValue + ZSTD_WINDOW_START_INDEX;
  for cellNb := 0 to size - 1 do
  begin
    if preserveMark and (table[cellNb] = ZSTD_DUBT_UNSORTED_MARK) then
      table[cellNb] := ZSTD_DUBT_UNSORTED_MARK
    else if table[cellNb] < reducerThreshold then
      table[cellNb] := 0
    else
      table[cellNb] := table[cellNb] - reducerValue;
  end;
end;

procedure ZSTD_reduceIndex(ms: PZSTD_MatchState; const params: TZSTD_CCtx_params; reducerValue: U32);
var
  hSize, chainSize, h3Size: U32;
begin
  hSize := U32(1) shl params.cParams.hashLog;
  ZSTD_reduceTable_internal(ms^.hashTable, hSize, reducerValue, False);
  if ZSTD_allocateChainTable(params.cParams.strategy, params.useRowMatchFinder, ms^.dedicatedDictSearch <> 0) then
  begin
    chainSize := U32(1) shl params.cParams.chainLog;
    ZSTD_reduceTable_internal(ms^.chainTable, chainSize, reducerValue, params.cParams.strategy = ZSTD_btlazy2);
  end;
  if ms^.hashLog3 <> 0 then
  begin
    h3Size := U32(1) shl ms^.hashLog3;
    ZSTD_reduceTable_internal(ms^.hashTable3, h3Size, reducerValue, False);
  end;
end;

procedure ZSTD_overflowCorrectIfNeeded(ms: PZSTD_MatchState; const params: TZSTD_CCtx_params; ip, iend: Pointer);
var
  cycleLog, maxDist, correction: U32;
begin
  cycleLog := ZSTD_cycleLog(params.cParams.chainLog, params.cParams.strategy);
  maxDist := U32(1) shl params.cParams.windowLog;
  if ZSTD_window_needOverflowCorrection(ms^.window, cycleLog, maxDist, ms^.loadedDictEnd, ip, iend) then
  begin
    correction := ZSTD_window_correctOverflow(ms^.window, cycleLog, maxDist, ip);
    ZSTD_reduceIndex(ms, params, correction);
    if ms^.nextToUpdate < correction then
      ms^.nextToUpdate := 0
    else
      Dec(ms^.nextToUpdate, correction);
    ms^.loadedDictEnd := 0;
    ms^.dictMatchState := nil;
  end;
end;

{ ======================================================================
  sequences -> codes, entropy coding of a block
  ====================================================================== }

function ZSTD_seqToCodes(seqStorePtr: PSeqStore): Integer;
var
  sequences: PSeqDef;
  llCodeTable, ofCodeTable, mlCodeTable: PByte;
  nbSeq, u: U32;
begin
  sequences := seqStorePtr^.sequencesStart;
  llCodeTable := seqStorePtr^.llCode;
  ofCodeTable := seqStorePtr^.ofCode;
  mlCodeTable := seqStorePtr^.mlCode;
  nbSeq := U32(seqStorePtr^.sequences - seqStorePtr^.sequencesStart);
  if nbSeq > 0 then
    for u := 0 to nbSeq - 1 do
    begin
      llCodeTable[u] := Byte(ZSTD_LLcode(sequences[u].litLength));
      ofCodeTable[u] := Byte(ZSTD_highbit32(sequences[u].offBase));
      mlCodeTable[u] := Byte(ZSTD_MLcode(sequences[u].mlBase));
    end;
  if seqStorePtr^.longLengthType = ZSTD_llt_literalLength then
    llCodeTable[seqStorePtr^.longLengthPos] := MaxLL;
  if seqStorePtr^.longLengthType = ZSTD_llt_matchLength then
    mlCodeTable[seqStorePtr^.longLengthPos] := MaxML;
  Result := 0; { longOffsets: never with a 64-bit bit container }
end;

type
  TZSTD_symbolEncodingTypeStats = record
    LLtype: U32;
    Offtype: U32;
    MLtype: U32;
    size: size_t;
    lastCountSize: size_t;
    longOffsets: Integer;
  end;

function ZSTD_buildSequencesStatistics(seqStorePtr: PSeqStore; nbSeq: size_t;
  prevEntropy, nextEntropy: PZSTD_fseCTables; dst, dstEnd: PByte; strategy: Integer;
  countWorkspace: PU32): TZSTD_symbolEncodingTypeStats;
var
  ostart, oend, op: PByte;
  ofCodeTable, llCodeTable, mlCodeTable: PByte;
  max: U32;
  mostFrequent, countSize: size_t;
  defaultPolicy: Integer;
begin
  ostart := dst;
  oend := dstEnd;
  op := ostart;
  ofCodeTable := seqStorePtr^.ofCode;
  llCodeTable := seqStorePtr^.llCode;
  mlCodeTable := seqStorePtr^.mlCode;
  Result.lastCountSize := 0;
  Result.longOffsets := ZSTD_seqToCodes(seqStorePtr);

  { build CTable for Literal Lengths }
  max := MaxLL;
  mostFrequent := HIST_countFast_wksp(countWorkspace, max, llCodeTable, nbSeq);
  nextEntropy^.litlength_repeatMode := prevEntropy^.litlength_repeatMode;
  Result.LLtype := ZSTD_selectEncodingType(@nextEntropy^.litlength_repeatMode, countWorkspace, max,
    mostFrequent, nbSeq, LLFSELog, @prevEntropy^.litlengthCTable[0], @LL_defaultNorm[0],
    LL_DEFAULTNORMLOG, ZSTD_defaultAllowed, strategy);
  countSize := ZSTD_buildCTable(op, size_t(oend - op), @nextEntropy^.litlengthCTable[0], LLFSELog,
    Result.LLtype, countWorkspace, max, llCodeTable, nbSeq, @LL_defaultNorm[0], LL_DEFAULTNORMLOG, MaxLL,
    @prevEntropy^.litlengthCTable[0], SizeOf(prevEntropy^.litlengthCTable));
  if ERR_isError(countSize) then
  begin
    Result.size := countSize;
    Exit;
  end;
  if Result.LLtype = set_compressed then
    Result.lastCountSize := countSize;
  Inc(op, countSize);

  { build CTable for Offsets }
  max := MaxOff;
  mostFrequent := HIST_countFast_wksp(countWorkspace, max, ofCodeTable, nbSeq);
  if max <= DefaultMaxOff then defaultPolicy := ZSTD_defaultAllowed else defaultPolicy := ZSTD_defaultDisallowed;
  nextEntropy^.offcode_repeatMode := prevEntropy^.offcode_repeatMode;
  Result.Offtype := ZSTD_selectEncodingType(@nextEntropy^.offcode_repeatMode, countWorkspace, max,
    mostFrequent, nbSeq, OffFSELog, @prevEntropy^.offcodeCTable[0], @OF_defaultNorm[0],
    OF_DEFAULTNORMLOG, defaultPolicy, strategy);
  countSize := ZSTD_buildCTable(op, size_t(oend - op), @nextEntropy^.offcodeCTable[0], OffFSELog,
    Result.Offtype, countWorkspace, max, ofCodeTable, nbSeq, @OF_defaultNorm[0], OF_DEFAULTNORMLOG, DefaultMaxOff,
    @prevEntropy^.offcodeCTable[0], SizeOf(prevEntropy^.offcodeCTable));
  if ERR_isError(countSize) then
  begin
    Result.size := countSize;
    Exit;
  end;
  if Result.Offtype = set_compressed then
    Result.lastCountSize := countSize;
  Inc(op, countSize);

  { build CTable for MatchLengths }
  max := MaxML;
  mostFrequent := HIST_countFast_wksp(countWorkspace, max, mlCodeTable, nbSeq);
  nextEntropy^.matchlength_repeatMode := prevEntropy^.matchlength_repeatMode;
  Result.MLtype := ZSTD_selectEncodingType(@nextEntropy^.matchlength_repeatMode, countWorkspace, max,
    mostFrequent, nbSeq, MLFSELog, @prevEntropy^.matchlengthCTable[0], @ML_defaultNorm[0],
    ML_DEFAULTNORMLOG, ZSTD_defaultAllowed, strategy);
  countSize := ZSTD_buildCTable(op, size_t(oend - op), @nextEntropy^.matchlengthCTable[0], MLFSELog,
    Result.MLtype, countWorkspace, max, mlCodeTable, nbSeq, @ML_defaultNorm[0], ML_DEFAULTNORMLOG, MaxML,
    @prevEntropy^.matchlengthCTable[0], SizeOf(prevEntropy^.matchlengthCTable));
  if ERR_isError(countSize) then
  begin
    Result.size := countSize;
    Exit;
  end;
  if Result.MLtype = set_compressed then
    Result.lastCountSize := countSize;
  Inc(op, countSize);
  Result.size := size_t(op - ostart);
end;

function ZSTD_entropyCompressSeqStore_internal(dst: Pointer; dstCapacity: size_t; literals: Pointer;
  litSize: size_t; seqStorePtr: PSeqStore; prevEntropy, nextEntropy: PZSTD_entropyCTables;
  const cctxParams: TZSTD_CCtx_params; bmi2: Integer): size_t;
var
  strategy: Integer;
  count: array[0..MaxSeq] of U32;
  sequences: PSeqDef;
  nbSeq, cSize, lastCountSize, bitstreamSize: size_t;
  ostart, oend, op, seqHead: PByte;
  suspectUncompressible: Boolean;
  stats: TZSTD_symbolEncodingTypeStats;
  longOffsets: Integer;
begin
  strategy := cctxParams.cParams.strategy;
  sequences := seqStorePtr^.sequencesStart;
  nbSeq := size_t(seqStorePtr^.sequences - seqStorePtr^.sequencesStart);
  ostart := dst;
  oend := ostart + dstCapacity;
  op := ostart;

  { Compress literals }
  suspectUncompressible := (nbSeq = 0) or (litSize div nbSeq >= SUSPECT_UNCOMPRESSIBLE_LITERAL_RATIO);
  cSize := ZSTD_compressLiterals(op, dstCapacity, literals, litSize, @prevEntropy^.huf, @nextEntropy^.huf,
    cctxParams.cParams.strategy, ZSTD_literalsCompressionIsDisabled(cctxParams), suspectUncompressible, bmi2);
  if FwdErr(Result, cSize) then Exit;
  Inc(op, cSize);

  { Sequences Header }
  if (oend - op) < 3 + 1 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  if nbSeq < 128 then
  begin
    op^ := Byte(nbSeq);
    Inc(op);
  end
  else if nbSeq < LONGNBSEQ then
  begin
    op[0] := Byte((nbSeq shr 8) + $80);
    op[1] := Byte(nbSeq);
    Inc(op, 2);
  end
  else
  begin
    op[0] := $FF;
    MEM_writeLE16(op + 1, U16(nbSeq - LONGNBSEQ));
    Inc(op, 3);
  end;
  if nbSeq = 0 then
  begin
    { Copy the old tables over as if we repeated them }
    nextEntropy^.fse := prevEntropy^.fse;
    Result := size_t(op - ostart);
    Exit;
  end;

  seqHead := op;
  Inc(op);
  stats := ZSTD_buildSequencesStatistics(seqStorePtr, nbSeq, @prevEntropy^.fse, @nextEntropy^.fse, op, oend,
    strategy, @count[0]);
  if FwdErr(Result, stats.size) then Exit;
  seqHead^ := Byte((stats.LLtype shl 6) + (stats.Offtype shl 4) + (stats.MLtype shl 2));
  lastCountSize := stats.lastCountSize;
  Inc(op, stats.size);
  longOffsets := stats.longOffsets;

  bitstreamSize := ZSTD_encodeSequences(op, size_t(oend - op),
    @nextEntropy^.fse.matchlengthCTable[0], seqStorePtr^.mlCode,
    @nextEntropy^.fse.offcodeCTable[0], seqStorePtr^.ofCode,
    @nextEntropy^.fse.litlengthCTable[0], seqStorePtr^.llCode,
    sequences, nbSeq, longOffsets);
  if FwdErr(Result, bitstreamSize) then Exit;
  Inc(op, bitstreamSize);
  { zstd versions <= 1.3.4 mistakenly report corruption when FSE_readNCount() receives a
    buffer < 4 bytes; emit an uncompressed block in that case }
  if (lastCountSize <> 0) and ((lastCountSize + bitstreamSize) < 4) then
  begin
    Result := 0;
    Exit;
  end;
  Result := size_t(op - ostart);
end;

function ZSTD_entropyCompressSeqStore_wExtLitBuffer(dst: Pointer; dstCapacity: size_t; literals: Pointer;
  litSize, blockSize: size_t; seqStorePtr: PSeqStore; prevEntropy, nextEntropy: PZSTD_entropyCTables;
  const cctxParams: TZSTD_CCtx_params; bmi2: Integer): size_t;
var
  cSize, maxCSize: size_t;
begin
  cSize := ZSTD_entropyCompressSeqStore_internal(dst, dstCapacity, literals, litSize, seqStorePtr,
    prevEntropy, nextEntropy, cctxParams, bmi2);
  if cSize = 0 then
  begin
    Result := 0;
    Exit;
  end;
  { When srcSize <= dstCapacity, there is enough space to write a raw uncompressed block. }
  if (cSize = ZSTD_ERROR(ZSTD_error_dstSize_tooSmall)) and (blockSize <= dstCapacity) then
  begin
    Result := 0;
    Exit;
  end;
  if FwdErr(Result, cSize) then Exit;
  { Check compressibility }
  maxCSize := blockSize - ZSTD_minGain(blockSize, cctxParams.cParams.strategy);
  if cSize >= maxCSize then
  begin
    Result := 0;
    Exit;
  end;
  Result := cSize;
end;

function ZSTD_entropyCompressSeqStore(seqStorePtr: PSeqStore; prevEntropy, nextEntropy: PZSTD_entropyCTables;
  const cctxParams: TZSTD_CCtx_params; dst: Pointer; dstCapacity, srcSize: size_t; bmi2: Integer): size_t;
begin
  Result := ZSTD_entropyCompressSeqStore_wExtLitBuffer(dst, dstCapacity, seqStorePtr^.litStart,
    size_t(seqStorePtr^.lit - seqStorePtr^.litStart), srcSize, seqStorePtr, prevEntropy, nextEntropy,
    cctxParams, bmi2);
end;

{ ======================================================================
  block compressor selection
  ====================================================================== }

function ZSTD_selectBlockCompressor(strat, useRowMatchFinder, dictMode: Integer): TZSTD_BlockCompressor;
begin
  Result := nil;
  case strat of
    ZSTD_fast:
      case dictMode of
        ZSTD_noDict: Result := ZSTD_compressBlock_fast;
        ZSTD_extDict: Result := ZSTD_compressBlock_fast_extDict;
        ZSTD_dictMatchState: Result := ZSTD_compressBlock_fast_dictMatchState;
      end;
    ZSTD_dfast:
      case dictMode of
        ZSTD_noDict: Result := ZSTD_compressBlock_doubleFast;
        ZSTD_extDict: Result := ZSTD_compressBlock_doubleFast_extDict;
        ZSTD_dictMatchState: Result := ZSTD_compressBlock_doubleFast_dictMatchState;
      end;
    ZSTD_greedy:
      if ZSTD_rowMatchFinderUsed(strat, useRowMatchFinder) then
        case dictMode of
          ZSTD_noDict: Result := ZSTD_compressBlock_greedy_row;
          ZSTD_extDict: Result := ZSTD_compressBlock_greedy_extDict_row;
          ZSTD_dictMatchState: Result := ZSTD_compressBlock_greedy_dictMatchState_row;
        end
      else
        case dictMode of
          ZSTD_noDict: Result := ZSTD_compressBlock_greedy;
          ZSTD_extDict: Result := ZSTD_compressBlock_greedy_extDict;
          ZSTD_dictMatchState: Result := ZSTD_compressBlock_greedy_dictMatchState;
        end;
    ZSTD_lazy:
      if ZSTD_rowMatchFinderUsed(strat, useRowMatchFinder) then
        case dictMode of
          ZSTD_noDict: Result := ZSTD_compressBlock_lazy_row;
          ZSTD_extDict: Result := ZSTD_compressBlock_lazy_extDict_row;
          ZSTD_dictMatchState: Result := ZSTD_compressBlock_lazy_dictMatchState_row;
        end
      else
        case dictMode of
          ZSTD_noDict: Result := ZSTD_compressBlock_lazy;
          ZSTD_extDict: Result := ZSTD_compressBlock_lazy_extDict;
          ZSTD_dictMatchState: Result := ZSTD_compressBlock_lazy_dictMatchState;
        end;
    ZSTD_lazy2:
      if ZSTD_rowMatchFinderUsed(strat, useRowMatchFinder) then
        case dictMode of
          ZSTD_noDict: Result := ZSTD_compressBlock_lazy2_row;
          ZSTD_extDict: Result := ZSTD_compressBlock_lazy2_extDict_row;
          ZSTD_dictMatchState: Result := ZSTD_compressBlock_lazy2_dictMatchState_row;
        end
      else
        case dictMode of
          ZSTD_noDict: Result := ZSTD_compressBlock_lazy2;
          ZSTD_extDict: Result := ZSTD_compressBlock_lazy2_extDict;
          ZSTD_dictMatchState: Result := ZSTD_compressBlock_lazy2_dictMatchState;
        end;
    ZSTD_btlazy2:
      case dictMode of
        ZSTD_noDict: Result := ZSTD_compressBlock_btlazy2;
        ZSTD_extDict: Result := ZSTD_compressBlock_btlazy2_extDict;
        ZSTD_dictMatchState: Result := ZSTD_compressBlock_btlazy2_dictMatchState;
      end;
    ZSTD_btopt:
      case dictMode of
        ZSTD_noDict: Result := ZSTD_compressBlock_btopt;
        ZSTD_extDict: Result := ZSTD_compressBlock_btopt_extDict;
        ZSTD_dictMatchState: Result := ZSTD_compressBlock_btopt_dictMatchState;
      end;
    ZSTD_btultra:
      case dictMode of
        ZSTD_noDict: Result := ZSTD_compressBlock_btultra;
        ZSTD_extDict: Result := ZSTD_compressBlock_btultra_extDict;
        ZSTD_dictMatchState: Result := ZSTD_compressBlock_btultra_dictMatchState;
      end;
    ZSTD_btultra2:
      case dictMode of
        ZSTD_noDict: Result := ZSTD_compressBlock_btultra2;
        ZSTD_extDict: Result := ZSTD_compressBlock_btultra_extDict;
        ZSTD_dictMatchState: Result := ZSTD_compressBlock_btultra_dictMatchState;
      end;
  end;
end;

procedure ZSTD_storeLastLiterals(seqStorePtr: PSeqStore; anchor: PByte; lastLLSize: size_t);
begin
  if lastLLSize > 0 then
    Move(anchor^, seqStorePtr^.lit^, lastLLSize);
  Inc(seqStorePtr^.lit, lastLLSize);
end;

function ZSTD_buildSeqStore(zc: PZSTD_CCtx; src: Pointer; srcSize: size_t): size_t;
var
  ms: PZSTD_MatchState;
  base, istart: PByte;
  curr: U32;
  dictMode, i: Integer;
  lastLLSize: size_t;
  blockCompressor: TZSTD_BlockCompressor;
  ldmSeqStore: TRawSeqStore;
begin
  ms := @zc^.matchState;
  if srcSize < MIN_CBLOCK_SIZE + ZSTD_BLOCKHEADERSIZE + 1 + 1 then
  begin
    if zc^.appliedParams.cParams.strategy >= ZSTD_btopt then
      ZSTD_ldm_skipRawSeqStoreBytes(@zc^.externSeqStore, srcSize)
    else
      ZSTD_ldm_skipSequences(@zc^.externSeqStore, srcSize, zc^.appliedParams.cParams.minMatch);
    Result := ZSTDbss_noCompress; { don't even attempt compression below a certain srcSize }
    Exit;
  end;
  ZSTD_resetSeqStore(@zc^.seqStore);
  ms^.opt.symbolCosts := @zc^.prevCBlock^.entropy;
  ms^.opt.literalCompressionMode := zc^.appliedParams.literalCompressionMode;

  base := ms^.window.base;
  istart := src;
  curr := U32(size_t(istart - base));
  if curr > U32(ms^.nextToUpdate + 384) then
    ms^.nextToUpdate := curr - MinU32(192, U32(curr - ms^.nextToUpdate - 384));

  dictMode := ZSTD_matchState_dictMode(ms);
  for i := 0 to ZSTD_REP_NUM - 1 do
    zc^.nextCBlock^.rep[i] := zc^.prevCBlock^.rep[i];

  blockCompressor := ZSTD_selectBlockCompressor(zc^.appliedParams.cParams.strategy,
    zc^.appliedParams.useRowMatchFinder, dictMode);
  if not Assigned(blockCompressor) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_parameter_unsupported);
    Exit;
  end;
  if zc^.externSeqStore.pos < zc^.externSeqStore.size then
    { Updates ldmSeqStore.pos }
    lastLLSize := ZSTD_ldm_blockCompress(@zc^.externSeqStore, ms, @zc^.seqStore, @zc^.nextCBlock^.rep[0],
      blockCompressor, src, srcSize)
  else if zc^.appliedParams.ldmParams.enableLdm = ZSTD_ps_enable then
  begin
    FillChar(ldmSeqStore, SizeOf(ldmSeqStore), 0);
    ldmSeqStore.seq := zc^.ldmSequences;
    ldmSeqStore.capacity := zc^.maxNbLdmSequences;
    { Updates ldmSeqStore.size }
    if FwdErr(Result, ZSTD_ldm_generateSequences(@zc^.ldmState, @ldmSeqStore, zc^.appliedParams.ldmParams,
      src, srcSize)) then Exit;
    { Updates ldmSeqStore.pos }
    lastLLSize := ZSTD_ldm_blockCompress(@ldmSeqStore, ms, @zc^.seqStore, @zc^.nextCBlock^.rep[0],
      blockCompressor, src, srcSize);
  end
  else
  begin
    ms^.ldmSeqStore := nil;
    lastLLSize := blockCompressor(ms, @zc^.seqStore, @zc^.nextCBlock^.rep[0], src, srcSize);
  end;
  ZSTD_storeLastLiterals(@zc^.seqStore, PByte(src) + srcSize - lastLLSize, lastLLSize);
  Result := ZSTDbss_compress;
end;

function ZSTD_isRLE(src: PByte; length: size_t): Boolean;
var
  value: Byte;
  i: size_t;
begin
  value := src[0];
  for i := 1 to length - 1 do
    if src[i] <> value then
    begin
      Result := False;
      Exit;
    end;
  Result := True;
end;

procedure ZSTD_blockState_confirmRepcodesAndEntropyTables(zc: PZSTD_CCtx);
var
  tmp: PZSTD_compressedBlockState;
begin
  tmp := zc^.prevCBlock;
  zc^.prevCBlock := zc^.nextCBlock;
  zc^.nextCBlock := tmp;
end;

function ZSTD_compressBlock_internal(zc: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t; frame: U32): size_t;
const
  rleMaxLength = 25;
var
  cSize, bss: size_t;
  ip, op: PByte;
begin
  ip := src;
  op := dst;
  bss := ZSTD_buildSeqStore(zc, src, srcSize);
  if FwdErr(Result, bss) then Exit;
  if bss = ZSTDbss_noCompress then
    cSize := 0
  else
  begin
    cSize := ZSTD_entropyCompressSeqStore(@zc^.seqStore, @zc^.prevCBlock^.entropy, @zc^.nextCBlock^.entropy,
      zc^.appliedParams, dst, dstCapacity, srcSize, zc^.bmi2);
    if (frame <> 0) and (zc^.isFirstBlock = 0) and (cSize < rleMaxLength) and ZSTD_isRLE(ip, srcSize) then
    begin
      cSize := 1;
      op[0] := ip[0];
    end;
  end;
  if (not ERR_isError(cSize)) and (cSize > 1) then
    ZSTD_blockState_confirmRepcodesAndEntropyTables(zc);
  { We check that dictionaries have offset codes available for the first block. After the first
    block, the offcode table might not have large enough codes to represent the offsets in the data. }
  if zc^.prevCBlock^.entropy.fse.offcode_repeatMode = FSE_repeat_valid then
    zc^.prevCBlock^.entropy.fse.offcode_repeatMode := FSE_repeat_check;
  Result := cSize;
end;

{ ======================================================================
  block entropy statistics and size estimation (block splitter, superblock)
  ====================================================================== }

const
  COMPRESS_LITERALS_SIZE_MIN = 63;
  MIN_SEQUENCES_BLOCK_SPLITTING = 300;

function ZSTD_buildBlockEntropyStats_literals(src: Pointer; srcSize: size_t; prevHuf, nextHuf: PZSTD_hufCTables;
  var hufMetadata: TZSTD_hufCTablesMetadata; literalsCompressionIsDisabled: Boolean; hufFlags: Integer): size_t;
var
  countWksp: array[0..HUF_SYMBOLVALUE_MAX] of U32;
  maxSymbolValue, huffLog: U32;
  repeat_: Integer;
  minLitSize, largest, maxBits, newCSize, hSize, oldCSize: size_t;
begin
  maxSymbolValue := HUF_SYMBOLVALUE_MAX;
  huffLog := LitHufLog;
  repeat_ := prevHuf^.repeatMode;

  nextHuf^ := prevHuf^;

  if literalsCompressionIsDisabled then
  begin
    hufMetadata.hType := set_basic;
    Result := 0;
    Exit;
  end;

  { small ? don't even attempt compression (speed opt) }
  if prevHuf^.repeatMode = HUF_repeat_valid then minLitSize := 6 else minLitSize := COMPRESS_LITERALS_SIZE_MIN;
  if srcSize <= minLitSize then
  begin
    hufMetadata.hType := set_basic;
    Result := 0;
    Exit;
  end;

  { Scan input and build symbol stats }
  largest := HIST_count_wksp(@countWksp[0], maxSymbolValue, src, srcSize);
  if FwdErr(Result, largest) then Exit;
  if largest = srcSize then
  begin
    { only one literal symbol }
    hufMetadata.hType := set_rle;
    Result := 0;
    Exit;
  end;
  if largest <= (srcSize shr 7) + 4 then
  begin
    { heuristic: likely not compressible }
    hufMetadata.hType := set_basic;
    Result := 0;
    Exit;
  end;

  { Validate the previous Huffman table }
  if (repeat_ = HUF_repeat_check) and not HUF_validateCTable(@prevHuf^.CTable[0], @countWksp[0], maxSymbolValue) then
    repeat_ := HUF_repeat_none;

  { Build Huffman Tree }
  FillChar(nextHuf^.CTable, SizeOf(nextHuf^.CTable), 0);
  huffLog := HUF_optimalTableLog(huffLog, srcSize, maxSymbolValue, @nextHuf^.CTable[0], @countWksp[0], hufFlags);
  maxBits := HUF_buildCTable_wksp(@nextHuf^.CTable[0], @countWksp[0], maxSymbolValue, huffLog);
  if FwdErr(Result, maxBits) then Exit;
  huffLog := U32(maxBits);

  { Build and write the CTable }
  newCSize := HUF_estimateCompressedSize(@nextHuf^.CTable[0], @countWksp[0], maxSymbolValue);
  hSize := HUF_writeCTable_wksp(@hufMetadata.hufDesBuffer[0], SizeOf(hufMetadata.hufDesBuffer),
    @nextHuf^.CTable[0], maxSymbolValue, huffLog);
  { Check against repeating the previous CTable }
  if repeat_ <> HUF_repeat_none then
  begin
    oldCSize := HUF_estimateCompressedSize(@prevHuf^.CTable[0], @countWksp[0], maxSymbolValue);
    if (oldCSize < srcSize) and ((oldCSize <= hSize + newCSize) or (hSize + 12 >= srcSize)) then
    begin
      nextHuf^ := prevHuf^;
      hufMetadata.hType := set_repeat;
      Result := 0;
      Exit;
    end;
  end;
  if newCSize + hSize >= srcSize then
  begin
    nextHuf^ := prevHuf^;
    hufMetadata.hType := set_basic;
    Result := 0;
    Exit;
  end;
  hufMetadata.hType := set_compressed;
  nextHuf^.repeatMode := HUF_repeat_check;
  Result := hSize;
end;

function ZSTD_buildBlockEntropyStats_sequences(seqStorePtr: PSeqStore; prevEntropy, nextEntropy: PZSTD_fseCTables;
  const cctxParams: TZSTD_CCtx_params; var fseMetadata: TZSTD_fseCTablesMetadata): size_t;
var
  nbSeq: size_t;
  ostart, oend: PByte;
  countWorkspace: array[0..MaxSeq] of U32;
  stats: TZSTD_symbolEncodingTypeStats;
begin
  nbSeq := size_t(seqStorePtr^.sequences - seqStorePtr^.sequencesStart);
  ostart := @fseMetadata.fseTablesBuffer[0];
  oend := ostart + SizeOf(fseMetadata.fseTablesBuffer);
  if nbSeq <> 0 then
    stats := ZSTD_buildSequencesStatistics(seqStorePtr, nbSeq, prevEntropy, nextEntropy, ostart, oend,
      cctxParams.cParams.strategy, @countWorkspace[0])
  else
  begin
    stats.LLtype := set_basic;
    stats.Offtype := set_basic;
    stats.MLtype := set_basic;
    stats.size := 0;
    stats.lastCountSize := 0;
    stats.longOffsets := 0;
    nextEntropy^.litlength_repeatMode := FSE_repeat_none;
    nextEntropy^.offcode_repeatMode := FSE_repeat_none;
    nextEntropy^.matchlength_repeatMode := FSE_repeat_none;
  end;
  if FwdErr(Result, stats.size) then Exit;
  fseMetadata.llType := stats.LLtype;
  fseMetadata.ofType := stats.Offtype;
  fseMetadata.mlType := stats.MLtype;
  fseMetadata.lastCountSize := stats.lastCountSize;
  Result := stats.size;
end;

function ZSTD_buildBlockEntropyStats(seqStorePtr: PSeqStore; prevEntropy, nextEntropy: PZSTD_entropyCTables;
  const cctxParams: TZSTD_CCtx_params; var entropyMetadata: TZSTD_entropyCTablesMetadata): size_t;
var
  litSize: size_t;
  hufFlags: Integer;
begin
  litSize := size_t(seqStorePtr^.lit - seqStorePtr^.litStart);
  if cctxParams.cParams.strategy >= ZSTD_btultra then hufFlags := HUF_flags_optimalDepth else hufFlags := 0;
  entropyMetadata.hufMetadata.hufDesSize := ZSTD_buildBlockEntropyStats_literals(seqStorePtr^.litStart, litSize,
    @prevEntropy^.huf, @nextEntropy^.huf, entropyMetadata.hufMetadata,
    ZSTD_literalsCompressionIsDisabled(cctxParams), hufFlags);
  if FwdErr(Result, entropyMetadata.hufMetadata.hufDesSize) then Exit;
  entropyMetadata.fseMetadata.fseTablesSize := ZSTD_buildBlockEntropyStats_sequences(seqStorePtr,
    @prevEntropy^.fse, @nextEntropy^.fse, cctxParams, entropyMetadata.fseMetadata);
  if FwdErr(Result, entropyMetadata.fseMetadata.fseTablesSize) then Exit;
  Result := 0;
end;

{ Returns the size estimate for the literals section (header + content) of a block }
function ZSTD_estimateBlockSize_literal(literals: PByte; litSize: size_t; huf: PZSTD_hufCTables;
  const hufMetadata: TZSTD_hufCTablesMetadata; writeEntropy: Boolean): size_t;
var
  countWksp: array[0..HUF_SYMBOLVALUE_MAX] of U32;
  maxSymbolValue: U32;
  literalSectionHeaderSize, largest, cLitSizeEstimate: size_t;
  singleStream: Boolean;
begin
  maxSymbolValue := HUF_SYMBOLVALUE_MAX;
  literalSectionHeaderSize := 3 + Ord(litSize >= 1024) + Ord(litSize >= 16 * 1024);
  singleStream := litSize < 256;
  if hufMetadata.hType = set_basic then
    Result := litSize
  else if hufMetadata.hType = set_rle then
    Result := 1
  else if (hufMetadata.hType = set_compressed) or (hufMetadata.hType = set_repeat) then
  begin
    largest := HIST_count_wksp(@countWksp[0], maxSymbolValue, literals, litSize);
    if ERR_isError(largest) then
    begin
      Result := litSize;
      Exit;
    end;
    cLitSizeEstimate := HUF_estimateCompressedSize(@huf^.CTable[0], @countWksp[0], maxSymbolValue);
    if writeEntropy then Inc(cLitSizeEstimate, hufMetadata.hufDesSize);
    if not singleStream then Inc(cLitSizeEstimate, 6); { multi-stream huffman uses 6-byte jump table }
    Result := cLitSizeEstimate + literalSectionHeaderSize;
  end
  else
    Result := 0; { should not be here }
end;

{ Returns the size estimate for the FSE-compressed symbols (of, ml, ll) of a block }
function ZSTD_estimateBlockSize_symbolType(typ: Integer; codeTable: PByte; nbSeq: size_t; maxCode: U32;
  fseCTable: PU32; additionalBits: PByte; defaultNorm: PS16; defaultNormLog, defaultMax: U32): size_t;
var
  countWksp: array[0..MaxSeq] of U32;
  ctp, ctEnd: PByte;
  cSymbolTypeSizeEstimateInBits: size_t;
  max: U32;
begin
  ctp := codeTable;
  ctEnd := ctp + nbSeq;
  cSymbolTypeSizeEstimateInBits := 0;
  max := maxCode;
  HIST_countFast_wksp(@countWksp[0], max, codeTable, nbSeq); { can't fail }
  if typ = set_basic then
    { We selected this encoding type, so it must be valid. }
    cSymbolTypeSizeEstimateInBits := ZSTD_crossEntropyCost(defaultNorm, defaultNormLog, @countWksp[0], max)
  else if typ = set_rle then
    cSymbolTypeSizeEstimateInBits := 0
  else if (typ = set_compressed) or (typ = set_repeat) then
    cSymbolTypeSizeEstimateInBits := ZSTD_fseBitCost(fseCTable, @countWksp[0], max);
  if ERR_isError(cSymbolTypeSizeEstimateInBits) then
  begin
    Result := nbSeq * 10;
    Exit;
  end;
  while ctp < ctEnd do
  begin
    if additionalBits <> nil then
      Inc(cSymbolTypeSizeEstimateInBits, additionalBits[ctp^])
    else
      Inc(cSymbolTypeSizeEstimateInBits, ctp^); { for offset, offset code is also the number of additional bits }
    Inc(ctp);
  end;
  Result := cSymbolTypeSizeEstimateInBits shr 3;
end;

{ Returns the size estimate for the sequences section (header + content) of a block }
function ZSTD_estimateBlockSize_sequences(ofCodeTable, llCodeTable, mlCodeTable: PByte; nbSeq: size_t;
  fseTables: PZSTD_fseCTables; const fseMetadata: TZSTD_fseCTablesMetadata; writeEntropy: Boolean): size_t;
var
  sequencesSectionHeaderSize, cSeqSizeEstimate: size_t;
begin
  sequencesSectionHeaderSize := 1 { seqHead } + 1 { min seqSize size } + Ord(nbSeq >= 128) + Ord(nbSeq >= LONGNBSEQ);
  cSeqSizeEstimate := 0;
  Inc(cSeqSizeEstimate, ZSTD_estimateBlockSize_symbolType(fseMetadata.ofType, ofCodeTable, nbSeq, MaxOff,
    @fseTables^.offcodeCTable[0], nil, @OF_defaultNorm[0], OF_DEFAULTNORMLOG, DefaultMaxOff));
  Inc(cSeqSizeEstimate, ZSTD_estimateBlockSize_symbolType(fseMetadata.llType, llCodeTable, nbSeq, MaxLL,
    @fseTables^.litlengthCTable[0], @LL_bits[0], @LL_defaultNorm[0], LL_DEFAULTNORMLOG, MaxLL));
  Inc(cSeqSizeEstimate, ZSTD_estimateBlockSize_symbolType(fseMetadata.mlType, mlCodeTable, nbSeq, MaxML,
    @fseTables^.matchlengthCTable[0], @ML_bits[0], @ML_defaultNorm[0], ML_DEFAULTNORMLOG, MaxML));
  if writeEntropy then Inc(cSeqSizeEstimate, fseMetadata.fseTablesSize);
  Result := cSeqSizeEstimate + sequencesSectionHeaderSize;
end;

{ Returns the size estimate for a given stream of literals, of, ll, ml }
function ZSTD_estimateBlockSize(literals: PByte; litSize: size_t; ofCodeTable, llCodeTable, mlCodeTable: PByte;
  nbSeq: size_t; entropy: PZSTD_entropyCTables; const entropyMetadata: TZSTD_entropyCTablesMetadata;
  writeLitEntropy, writeSeqEntropy: Boolean): size_t;
var
  literalsSize, seqSize: size_t;
begin
  literalsSize := ZSTD_estimateBlockSize_literal(literals, litSize, @entropy^.huf, entropyMetadata.hufMetadata,
    writeLitEntropy);
  seqSize := ZSTD_estimateBlockSize_sequences(ofCodeTable, llCodeTable, mlCodeTable, nbSeq, @entropy^.fse,
    entropyMetadata.fseMetadata, writeSeqEntropy);
  Result := seqSize + literalsSize + ZSTD_BLOCKHEADERSIZE;
end;

{ Builds entropy statistics and uses them for blocksize estimation. }
function ZSTD_buildEntropyStatisticsAndEstimateSubBlockSize(seqStore: PSeqStore; zc: PZSTD_CCtx): size_t;
var
  em: PZSTD_entropyCTablesMetadata;
begin
  em := @zc^.blockSplitCtx.entropyMetadata;
  if FwdErr(Result, ZSTD_buildBlockEntropyStats(seqStore, @zc^.prevCBlock^.entropy, @zc^.nextCBlock^.entropy,
    zc^.appliedParams, em^)) then Exit;
  Result := ZSTD_estimateBlockSize(seqStore^.litStart, size_t(seqStore^.lit - seqStore^.litStart),
    seqStore^.ofCode, seqStore^.llCode, seqStore^.mlCode,
    size_t(seqStore^.sequences - seqStore^.sequencesStart),
    @zc^.nextCBlock^.entropy, em^, em^.hufMetadata.hType = set_compressed, True);
end;

{ Returns literals bytes represented in a seqStore }
function ZSTD_countSeqStoreLiteralsBytes(seqStore: PSeqStore): size_t;
var
  nbSeqs, i: size_t;
begin
  Result := 0;
  nbSeqs := size_t(seqStore^.sequences - seqStore^.sequencesStart);
  if nbSeqs = 0 then Exit;
  for i := 0 to nbSeqs - 1 do
  begin
    Inc(Result, seqStore^.sequencesStart[i].litLength);
    if (i = seqStore^.longLengthPos) and (seqStore^.longLengthType = ZSTD_llt_literalLength) then
      Inc(Result, $10000);
  end;
end;

{ Returns match bytes represented in a seqStore }
function ZSTD_countSeqStoreMatchBytes(seqStore: PSeqStore): size_t;
var
  nbSeqs, i: size_t;
begin
  Result := 0;
  nbSeqs := size_t(seqStore^.sequences - seqStore^.sequencesStart);
  if nbSeqs = 0 then Exit;
  for i := 0 to nbSeqs - 1 do
  begin
    Inc(Result, size_t(seqStore^.sequencesStart[i].mlBase) + MINMATCH);
    if (i = seqStore^.longLengthPos) and (seqStore^.longLengthType = ZSTD_llt_matchLength) then
      Inc(Result, $10000);
  end;
end;

{ Derives the seqStore that is a chunk of the originalSeqStore from [startIdx, endIdx). }
procedure ZSTD_deriveSeqStoreChunk(resultSeqStore, originalSeqStore: PSeqStore; startIdx, endIdx: size_t);
begin
  resultSeqStore^ := originalSeqStore^;
  if startIdx > 0 then
  begin
    resultSeqStore^.sequences := originalSeqStore^.sequencesStart + startIdx;
    Inc(resultSeqStore^.litStart, ZSTD_countSeqStoreLiteralsBytes(resultSeqStore));
  end;

  { Move longLengthPos into the correct position if necessary }
  if originalSeqStore^.longLengthType <> ZSTD_llt_none then
  begin
    if (originalSeqStore^.longLengthPos < startIdx) or (originalSeqStore^.longLengthPos > endIdx) then
      resultSeqStore^.longLengthType := ZSTD_llt_none
    else
      Dec(resultSeqStore^.longLengthPos, U32(startIdx));
  end;
  resultSeqStore^.sequencesStart := originalSeqStore^.sequencesStart + startIdx;
  resultSeqStore^.sequences := originalSeqStore^.sequencesStart + endIdx;
  if endIdx <> size_t(originalSeqStore^.sequences - originalSeqStore^.sequencesStart) then
    resultSeqStore^.lit := resultSeqStore^.litStart + ZSTD_countSeqStoreLiteralsBytes(resultSeqStore);
  { else: This accounts for possible last literals if the derived chunk reaches the end of the block }
  Inc(resultSeqStore^.llCode, startIdx);
  Inc(resultSeqStore^.mlCode, startIdx);
  Inc(resultSeqStore^.ofCode, startIdx);
end;

{ Returns the raw offset represented by the combination of offBase, ll0, and repcode history. }
function ZSTD_resolveRepcodeToRawOffset(rep: PU32; offBase, ll0: U32): U32;
var
  adjustedRepCode: U32;
begin
  adjustedRepCode := offBase - 1 + ll0;
  if adjustedRepCode = ZSTD_REP_NUM then
    Result := rep[0] - 1
  else
    Result := rep[adjustedRepCode];
end;

{ ZSTD_seqStore_resolveOffCodes() reconciles any possible divergences in offset history that may arise
  due to emission of RLE/raw blocks that disturb the offset history. }
procedure ZSTD_seqStore_resolveOffCodes(var dRepcodes, cRepcodes: TRepcodes; seqStore: PSeqStore; nbSeq: U32);
var
  idx, longLitLenIdx, ll0, offBase, dRawOffset, cRawOffset: U32;
  seq: PSeqDef;
begin
  if seqStore^.longLengthType = ZSTD_llt_literalLength then
    longLitLenIdx := seqStore^.longLengthPos
  else
    longLitLenIdx := nbSeq;
  idx := 0;
  while idx < nbSeq do
  begin
    seq := seqStore^.sequencesStart + idx;
    ll0 := Ord((seq^.litLength = 0) and (idx <> longLitLenIdx));
    offBase := seq^.offBase;
    if (offBase >= 1) and (offBase <= ZSTD_REP_NUM) then
    begin
      dRawOffset := ZSTD_resolveRepcodeToRawOffset(@dRepcodes.rep[0], offBase, ll0);
      cRawOffset := ZSTD_resolveRepcodeToRawOffset(@cRepcodes.rep[0], offBase, ll0);
      { Adjust simulated decompression repcode history if we come across a mismatch. Replace
        the repcode with the offset it actually references, determined by the compression
        repcode history. }
      if dRawOffset <> cRawOffset then
        seq^.offBase := cRawOffset + ZSTD_REP_NUM;
    end;
    { Compression repcode history is always updated with values directly from the unmodified seqStore.
      Decompression repcode history may use modified seq->offset value taken from compression repcode history. }
    ZSTD_updateRep(@dRepcodes.rep[0], seq^.offBase, ll0);
    ZSTD_updateRep(@cRepcodes.rep[0], offBase, ll0);
    Inc(idx);
  end;
end;

{ ZSTD_compressSeqStore_singleBlock():
  Compresses a seqStore into a block with a block header, into the buffer dst. }
function ZSTD_compressSeqStore_singleBlock(zc: PZSTD_CCtx; seqStore: PSeqStore; var dRep, cRep: TRepcodes;
  dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t; lastBlock, isPartition: U32): size_t;
const
  rleMaxLength = 25;
var
  op, ip: PByte;
  cSize, cSeqsSize: size_t;
  dRepOriginal: TRepcodes;
begin
  op := dst;
  ip := src;
  dRepOriginal := dRep;
  if isPartition <> 0 then
    ZSTD_seqStore_resolveOffCodes(dRep, cRep, seqStore, U32(seqStore^.sequences - seqStore^.sequencesStart));

  if dstCapacity < ZSTD_BLOCKHEADERSIZE then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  cSeqsSize := ZSTD_entropyCompressSeqStore(seqStore, @zc^.prevCBlock^.entropy, @zc^.nextCBlock^.entropy,
    zc^.appliedParams, op + ZSTD_BLOCKHEADERSIZE, dstCapacity - ZSTD_BLOCKHEADERSIZE, srcSize, zc^.bmi2);
  if FwdErr(Result, cSeqsSize) then Exit;

  if (zc^.isFirstBlock = 0) and (cSeqsSize < rleMaxLength) and ZSTD_isRLE(src, srcSize) then
    { We don't want to emit our first block as a RLE even if it qualifies because
      doing so will cause the decoder (cli only) to throw a "should consume all input error." }
    cSeqsSize := 1;

  if cSeqsSize = 0 then
  begin
    cSize := ZSTD_noCompressBlock(op, dstCapacity, ip, srcSize, lastBlock);
    if FwdErr(Result, cSize) then Exit;
    dRep := dRepOriginal; { reset simulated decompression repcode history }
  end
  else if cSeqsSize = 1 then
  begin
    cSize := ZSTD_rleCompressBlock(op, dstCapacity, ip^, srcSize, lastBlock);
    if FwdErr(Result, cSize) then Exit;
    dRep := dRepOriginal; { reset simulated decompression repcode history }
  end
  else
  begin
    ZSTD_blockState_confirmRepcodesAndEntropyTables(zc);
    if cSeqsSize = 1 then
      MEM_writeLE24(op, lastBlock + (U32(bt_rle) shl 1) + U32(srcSize shl 3))
    else
      MEM_writeLE24(op, lastBlock + (U32(bt_compressed) shl 1) + U32(cSeqsSize shl 3));
    cSize := ZSTD_BLOCKHEADERSIZE + cSeqsSize;
  end;

  if zc^.prevCBlock^.entropy.fse.offcode_repeatMode = FSE_repeat_valid then
    zc^.prevCBlock^.entropy.fse.offcode_repeatMode := FSE_repeat_check;
  Result := cSize;
end;

{ Helper function to perform the recursive search for block splits. }
procedure ZSTD_deriveBlockSplitsHelper(var splitIdx: size_t; startIdx, endIdx: size_t; zc: PZSTD_CCtx;
  origSeqStore: PSeqStore);
var
  fullSeqStoreChunk, firstHalfSeqStore, secondHalfSeqStore: PSeqStore;
  estimatedOriginalSize, estimatedFirstHalfSize, estimatedSecondHalfSize, midIdx: size_t;
begin
  fullSeqStoreChunk := @zc^.blockSplitCtx.fullSeqStoreChunk;
  firstHalfSeqStore := @zc^.blockSplitCtx.firstHalfSeqStore;
  secondHalfSeqStore := @zc^.blockSplitCtx.secondHalfSeqStore;
  midIdx := (startIdx + endIdx) div 2;

  if (endIdx - startIdx < MIN_SEQUENCES_BLOCK_SPLITTING) or (splitIdx >= ZSTD_MAX_NB_BLOCK_SPLITS) then
    Exit;
  ZSTD_deriveSeqStoreChunk(fullSeqStoreChunk, origSeqStore, startIdx, endIdx);
  ZSTD_deriveSeqStoreChunk(firstHalfSeqStore, origSeqStore, startIdx, midIdx);
  ZSTD_deriveSeqStoreChunk(secondHalfSeqStore, origSeqStore, midIdx, endIdx);
  estimatedOriginalSize := ZSTD_buildEntropyStatisticsAndEstimateSubBlockSize(fullSeqStoreChunk, zc);
  estimatedFirstHalfSize := ZSTD_buildEntropyStatisticsAndEstimateSubBlockSize(firstHalfSeqStore, zc);
  estimatedSecondHalfSize := ZSTD_buildEntropyStatisticsAndEstimateSubBlockSize(secondHalfSeqStore, zc);
  if ERR_isError(estimatedOriginalSize) or ERR_isError(estimatedFirstHalfSize) or
     ERR_isError(estimatedSecondHalfSize) then
    Exit;
  if estimatedFirstHalfSize + estimatedSecondHalfSize < estimatedOriginalSize then
  begin
    ZSTD_deriveBlockSplitsHelper(splitIdx, startIdx, midIdx, zc, origSeqStore);
    zc^.blockSplitCtx.partitions[splitIdx] := U32(midIdx);
    Inc(splitIdx);
    ZSTD_deriveBlockSplitsHelper(splitIdx, midIdx, endIdx, zc, origSeqStore);
  end;
end;

{ Base recursive function. Populates a table with intra-block partition indices that can improve compression ratio.
  Returns the number of splits made (which equals the size of the partition table - 1). }
function ZSTD_deriveBlockSplits(zc: PZSTD_CCtx; nbSeq: U32): size_t;
var
  idx: size_t;
begin
  idx := 0;
  if nbSeq <= 4 then
  begin
    Result := 0; { Refuse to try and split anything with less than 4 sequences }
    Exit;
  end;
  ZSTD_deriveBlockSplitsHelper(idx, 0, nbSeq, zc, @zc^.seqStore);
  zc^.blockSplitCtx.partitions[idx] := nbSeq;
  Result := idx;
end;

{ ZSTD_compressBlock_splitBlock():
  Attempts to split a given block into multiple blocks to improve compression ratio. }
function ZSTD_compressBlock_splitBlock_internal(zc: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  blockSize: size_t; lastBlock, nbSeq: U32): size_t;
var
  cSize, i, srcBytesTotal, numSplits, cSizeChunk, srcBytes: size_t;
  ip, op: PByte;
  nextSeqStore, currSeqStore: PSeqStore;
  dRep, cRep: TRepcodes;
  lastPartition: Boolean;
  lastBlockEntireSrc: U32;
begin
  cSize := 0;
  ip := src;
  op := dst;
  srcBytesTotal := 0;
  nextSeqStore := @zc^.blockSplitCtx.nextSeqStore;
  currSeqStore := @zc^.blockSplitCtx.currSeqStore;
  numSplits := ZSTD_deriveBlockSplits(zc, nbSeq);

  { If a block is split and some partitions are emitted as RLE/uncompressed, then repcode history
    may become invalid. In order to reconcile potentially invalid repcodes, we keep track of two
    separate repcode histories that simulate repcode history on compression and decompression side,
    and use the histories to determine whether we must replace a particular repcode with its raw offset. }
  dRep.rep[0] := zc^.prevCBlock^.rep[0];
  dRep.rep[1] := zc^.prevCBlock^.rep[1];
  dRep.rep[2] := zc^.prevCBlock^.rep[2];
  cRep := dRep;
  FillChar(nextSeqStore^, SizeOf(TSeqStore), 0);

  if numSplits = 0 then
  begin
    Result := ZSTD_compressSeqStore_singleBlock(zc, @zc^.seqStore, dRep, cRep, op, dstCapacity, ip, blockSize,
      lastBlock, 0);
    Exit;
  end;

  ZSTD_deriveSeqStoreChunk(currSeqStore, @zc^.seqStore, 0, zc^.blockSplitCtx.partitions[0]);
  for i := 0 to numSplits do
  begin
    lastPartition := i = numSplits;
    lastBlockEntireSrc := 0;
    srcBytes := ZSTD_countSeqStoreLiteralsBytes(currSeqStore) + ZSTD_countSeqStoreMatchBytes(currSeqStore);
    Inc(srcBytesTotal, srcBytes);
    if lastPartition then
    begin
      { This is the final partition, need to account for possible last literals }
      Inc(srcBytes, blockSize - srcBytesTotal);
      lastBlockEntireSrc := lastBlock;
    end
    else
      ZSTD_deriveSeqStoreChunk(nextSeqStore, @zc^.seqStore, zc^.blockSplitCtx.partitions[i],
        zc^.blockSplitCtx.partitions[i + 1]);

    cSizeChunk := ZSTD_compressSeqStore_singleBlock(zc, currSeqStore, dRep, cRep, op, dstCapacity, ip, srcBytes,
      lastBlockEntireSrc, 1);
    if FwdErr(Result, cSizeChunk) then Exit;

    Inc(ip, srcBytes);
    Inc(op, cSizeChunk);
    Dec(dstCapacity, cSizeChunk);
    Inc(cSize, cSizeChunk);
    currSeqStore^ := nextSeqStore^;
  end;
  { cRep and dRep may have diverged during the compression.
    If so, we use the dRep repcodes for the next block. }
  zc^.prevCBlock^.rep[0] := dRep.rep[0];
  zc^.prevCBlock^.rep[1] := dRep.rep[1];
  zc^.prevCBlock^.rep[2] := dRep.rep[2];
  Result := cSize;
end;

function ZSTD_compressBlock_splitBlock(zc: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t; lastBlock: U32): size_t;
var
  nbSeq: U32;
  bss: size_t;
begin
  bss := ZSTD_buildSeqStore(zc, src, srcSize);
  if FwdErr(Result, bss) then Exit;
  if bss = ZSTDbss_noCompress then
  begin
    if zc^.prevCBlock^.entropy.fse.offcode_repeatMode = FSE_repeat_valid then
      zc^.prevCBlock^.entropy.fse.offcode_repeatMode := FSE_repeat_check;
    Result := ZSTD_noCompressBlock(dst, dstCapacity, src, srcSize, lastBlock);
    Exit;
  end;
  nbSeq := U32(zc^.seqStore.sequences - zc^.seqStore.sequencesStart);
  Result := ZSTD_compressBlock_splitBlock_internal(zc, dst, dstCapacity, src, srcSize, lastBlock, nbSeq);
end;

{ ======================================================================
  Superblock (targetCBlockSize) - port of zstd_compress_superblock.c
  ====================================================================== }

function ZSTD_compressSubBlock_literal(hufTable: PHUF_CElt; const hufMetadata: TZSTD_hufCTablesMetadata;
  literals: PByte; litSize: size_t; dst: Pointer; dstSize: size_t; bmi2: Integer; writeEntropy: Boolean;
  var entropyWritten: Boolean): size_t;
var
  header, lhSize, cLitSize, cSize: size_t;
  ostart, oend, op: PByte;
  singleStream: Boolean;
  hType, flags: Integer;
  lhc: U32;
begin
  if writeEntropy then header := 200 else header := 0;
  lhSize := 3 + Ord(litSize >= (1024 - header)) + Ord(litSize >= (16 * 1024 - header));
  ostart := dst;
  oend := ostart + dstSize;
  op := ostart + lhSize;
  singleStream := lhSize = 3;
  if writeEntropy then hType := hufMetadata.hType else hType := set_repeat;
  cLitSize := 0;
  entropyWritten := False;
  if (litSize = 0) or (hufMetadata.hType = set_basic) then
  begin
    Result := ZSTD_noCompressLiterals(dst, dstSize, literals, litSize);
    Exit;
  end
  else if hufMetadata.hType = set_rle then
  begin
    Result := ZSTD_compressRleLiteralsBlock(dst, dstSize, literals, litSize);
    Exit;
  end;

  if writeEntropy and (hufMetadata.hType = set_compressed) then
  begin
    Move(hufMetadata.hufDesBuffer[0], op^, hufMetadata.hufDesSize);
    Inc(op, hufMetadata.hufDesSize);
    Inc(cLitSize, hufMetadata.hufDesSize);
  end;

  if bmi2 <> 0 then flags := HUF_flags_bmi2 else flags := 0;
  if singleStream then
    cSize := HUF_compress1X_usingCTable(op, size_t(oend - op), literals, litSize, hufTable, flags)
  else
    cSize := HUF_compress4X_usingCTable(op, size_t(oend - op), literals, litSize, hufTable, flags);
  Inc(op, cSize);
  Inc(cLitSize, cSize);
  if (cSize = 0) or ERR_isError(cSize) then
  begin
    Result := 0;
    Exit;
  end;
  { If we expand and we aren't writing a header then emit uncompressed }
  if (not writeEntropy) and (cLitSize >= litSize) then
  begin
    Result := ZSTD_noCompressLiterals(dst, dstSize, literals, litSize);
    Exit;
  end;
  { If we are writing headers then allow expansion that doesn't change our header size. }
  if lhSize < size_t(3 + Ord(cLitSize >= 1024) + Ord(cLitSize >= 16 * 1024)) then
  begin
    Result := ZSTD_noCompressLiterals(dst, dstSize, literals, litSize);
    Exit;
  end;

  { Build header }
  case lhSize of
    3:
      begin
        lhc := U32(hType) + (U32(Ord(not singleStream)) shl 2) + (U32(litSize) shl 4) + (U32(cLitSize) shl 14);
        MEM_writeLE24(ostart, lhc);
      end;
    4:
      begin
        lhc := U32(hType) + (2 shl 2) + (U32(litSize) shl 4) + (U32(cLitSize) shl 18);
        MEM_writeLE32(ostart, lhc);
      end;
    5:
      begin
        lhc := U32(hType) + (3 shl 2) + (U32(litSize) shl 4) + (U32(cLitSize) shl 22);
        MEM_writeLE32(ostart, lhc);
        ostart[4] := Byte(cLitSize shr 10);
      end;
  end;
  entropyWritten := True;
  Result := size_t(op - ostart);
end;

function ZSTD_seqDecompressedSize(seqStore: PSeqStore; sequences: PSeqDef; nbSeqs, litSize: size_t): size_t;
var
  matchLengthSum, n: size_t;
begin
  matchLengthSum := 0;
  if nbSeqs > 0 then
    for n := 0 to nbSeqs - 1 do
      Inc(matchLengthSum, ZSTD_getSequenceLength(seqStore, sequences + n).matchLength);
  Result := matchLengthSum + litSize;
end;

function ZSTD_compressSubBlock_sequences(fseTables: PZSTD_fseCTables; const fseMetadata: TZSTD_fseCTablesMetadata;
  sequences: PSeqDef; nbSeq: size_t; llCode, mlCode, ofCode: PByte; dst: Pointer; dstCapacity: size_t;
  writeEntropy: Boolean; var entropyWritten: Boolean): size_t;
var
  ostart, oend, op, seqHead: PByte;
  bitstreamSize: size_t;
begin
  ostart := dst;
  oend := ostart + dstCapacity;
  op := ostart;
  entropyWritten := False;
  { Sequences Header }
  if (oend - op) < 3 + 1 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  if nbSeq < 128 then
  begin
    op^ := Byte(nbSeq);
    Inc(op);
  end
  else if nbSeq < LONGNBSEQ then
  begin
    op[0] := Byte((nbSeq shr 8) + $80);
    op[1] := Byte(nbSeq);
    Inc(op, 2);
  end
  else
  begin
    op[0] := $FF;
    MEM_writeLE16(op + 1, U16(nbSeq - LONGNBSEQ));
    Inc(op, 3);
  end;
  if nbSeq = 0 then
  begin
    Result := size_t(op - ostart);
    Exit;
  end;

  { seqHead : flags for FSE encoding type }
  seqHead := op;
  Inc(op);

  if writeEntropy then
  begin
    seqHead^ := Byte((U32(fseMetadata.llType) shl 6) + (U32(fseMetadata.ofType) shl 4) + (U32(fseMetadata.mlType) shl 2));
    Move(fseMetadata.fseTablesBuffer[0], op^, fseMetadata.fseTablesSize);
    Inc(op, fseMetadata.fseTablesSize);
  end
  else
    seqHead^ := Byte((set_repeat shl 6) + (set_repeat shl 4) + (set_repeat shl 2));

  bitstreamSize := ZSTD_encodeSequences(op, size_t(oend - op), @fseTables^.matchlengthCTable[0], mlCode,
    @fseTables^.offcodeCTable[0], ofCode, @fseTables^.litlengthCTable[0], llCode, sequences, nbSeq, 0);
  if FwdErr(Result, bitstreamSize) then Exit;
  Inc(op, bitstreamSize);
  { zstd versions <= 1.3.4 mistakenly report corruption when FSE_readNCount() receives a buffer < 4 bytes. }
  if writeEntropy and (fseMetadata.lastCountSize <> 0) and (fseMetadata.lastCountSize + bitstreamSize < 4) then
  begin
    Result := 0;
    Exit;
  end;
  { zstd versions <= 1.4.0 mistakenly report error when sequences section body size is less than 3 bytes. }
  if op - seqHead < 4 then
  begin
    Result := 0;
    Exit;
  end;
  entropyWritten := True;
  Result := size_t(op - ostart);
end;

function ZSTD_compressSubBlock(entropy: PZSTD_entropyCTables; const entropyMetadata: TZSTD_entropyCTablesMetadata;
  sequences: PSeqDef; nbSeq: size_t; literals: PByte; litSize: size_t; llCode, mlCode, ofCode: PByte;
  dst: Pointer; dstCapacity: size_t; bmi2: Integer; writeLitEntropy, writeSeqEntropy: Boolean;
  var litEntropyWritten, seqEntropyWritten: Boolean; lastBlock: U32): size_t;
var
  ostart, oend, op: PByte;
  cLitSize, cSeqSize, cSize: size_t;
begin
  ostart := dst;
  oend := ostart + dstCapacity;
  op := ostart + ZSTD_BLOCKHEADERSIZE;
  cLitSize := ZSTD_compressSubBlock_literal(@entropy^.huf.CTable[0], entropyMetadata.hufMetadata, literals,
    litSize, op, size_t(oend - op), bmi2, writeLitEntropy, litEntropyWritten);
  if FwdErr(Result, cLitSize) then Exit;
  if cLitSize = 0 then
  begin
    Result := 0;
    Exit;
  end;
  Inc(op, cLitSize);
  cSeqSize := ZSTD_compressSubBlock_sequences(@entropy^.fse, entropyMetadata.fseMetadata, sequences, nbSeq,
    llCode, mlCode, ofCode, op, size_t(oend - op), writeSeqEntropy, seqEntropyWritten);
  if FwdErr(Result, cSeqSize) then Exit;
  if cSeqSize = 0 then
  begin
    Result := 0;
    Exit;
  end;
  Inc(op, cSeqSize);
  { Write block header }
  cSize := size_t(op - ostart) - ZSTD_BLOCKHEADERSIZE;
  MEM_writeLE24(ostart, lastBlock + (U32(bt_compressed) shl 1) + U32(cSize shl 3));
  Result := size_t(op - ostart);
end;

function ZSTD_estimateSubBlockSize_literal(literals: PByte; litSize: size_t; huf: PZSTD_hufCTables;
  const hufMetadata: TZSTD_hufCTablesMetadata; writeEntropy: Boolean): size_t;
var
  countWksp: array[0..255] of U32;
  maxSymbolValue: U32;
  largest, cLitSizeEstimate: size_t;
begin
  maxSymbolValue := 255;
  if hufMetadata.hType = set_basic then
    Result := litSize
  else if hufMetadata.hType = set_rle then
    Result := 1
  else if (hufMetadata.hType = set_compressed) or (hufMetadata.hType = set_repeat) then
  begin
    largest := HIST_count_wksp(@countWksp[0], maxSymbolValue, literals, litSize);
    if ERR_isError(largest) then
    begin
      Result := litSize;
      Exit;
    end;
    cLitSizeEstimate := HUF_estimateCompressedSize(@huf^.CTable[0], @countWksp[0], maxSymbolValue);
    if writeEntropy then Inc(cLitSizeEstimate, hufMetadata.hufDesSize);
    Result := cLitSizeEstimate + 3;
  end
  else
    Result := 0;
end;

function ZSTD_estimateSubBlockSize_symbolType(typ: Integer; codeTable: PByte; maxCode: U32; nbSeq: size_t;
  fseCTable: PU32; additionalBits: PByte; defaultNorm: PS16; defaultNormLog, defaultMax: U32): size_t;
var
  countWksp: array[0..MaxSeq] of U32;
  ctp, ctEnd: PByte;
  bits: size_t;
  max: U32;
begin
  ctp := codeTable;
  ctEnd := ctp + nbSeq;
  bits := 0;
  max := maxCode;
  HIST_countFast_wksp(@countWksp[0], max, codeTable, nbSeq); { can't fail }
  if typ = set_basic then
  begin
    { We selected this encoding type, so it must be valid. }
    if max <= defaultMax then
      bits := ZSTD_crossEntropyCost(defaultNorm, defaultNormLog, @countWksp[0], max)
    else
      bits := ZSTD_ERROR(ZSTD_error_GENERIC);
  end
  else if typ = set_rle then
    bits := 0
  else if (typ = set_compressed) or (typ = set_repeat) then
    bits := ZSTD_fseBitCost(fseCTable, @countWksp[0], max);
  if ERR_isError(bits) then
  begin
    Result := nbSeq * 10;
    Exit;
  end;
  while ctp < ctEnd do
  begin
    if additionalBits <> nil then
      Inc(bits, additionalBits[ctp^])
    else
      Inc(bits, ctp^); { for offset, offset code is also the number of additional bits }
    Inc(ctp);
  end;
  Result := bits div 8;
end;

function ZSTD_estimateSubBlockSize_sequences(ofCodeTable, llCodeTable, mlCodeTable: PByte; nbSeq: size_t;
  fseTables: PZSTD_fseCTables; const fseMetadata: TZSTD_fseCTablesMetadata; writeEntropy: Boolean): size_t;
const
  sequencesSectionHeaderSize = 3; { Use hard coded size of 3 bytes }
var
  cSeqSizeEstimate: size_t;
begin
  if nbSeq = 0 then
  begin
    Result := sequencesSectionHeaderSize;
    Exit;
  end;
  cSeqSizeEstimate := ZSTD_estimateSubBlockSize_symbolType(fseMetadata.ofType, ofCodeTable, MaxOff, nbSeq,
    @fseTables^.offcodeCTable[0], nil, @OF_defaultNorm[0], OF_DEFAULTNORMLOG, DefaultMaxOff);
  Inc(cSeqSizeEstimate, ZSTD_estimateSubBlockSize_symbolType(fseMetadata.llType, llCodeTable, MaxLL, nbSeq,
    @fseTables^.litlengthCTable[0], @LL_bits[0], @LL_defaultNorm[0], LL_DEFAULTNORMLOG, MaxLL));
  Inc(cSeqSizeEstimate, ZSTD_estimateSubBlockSize_symbolType(fseMetadata.mlType, mlCodeTable, MaxML, nbSeq,
    @fseTables^.matchlengthCTable[0], @ML_bits[0], @ML_defaultNorm[0], ML_DEFAULTNORMLOG, MaxML));
  if writeEntropy then Inc(cSeqSizeEstimate, fseMetadata.fseTablesSize);
  Result := cSeqSizeEstimate + sequencesSectionHeaderSize;
end;

function ZSTD_needSequenceEntropyTables(const fseMetadata: TZSTD_fseCTablesMetadata): Boolean;
begin
  Result := (fseMetadata.llType = set_compressed) or (fseMetadata.llType = set_rle) or
    (fseMetadata.mlType = set_compressed) or (fseMetadata.mlType = set_rle) or
    (fseMetadata.ofType = set_compressed) or (fseMetadata.ofType = set_rle);
end;

function countLiterals(seqStore: PSeqStore; sp: PSeqDef; seqCount: size_t): size_t;
var
  n: size_t;
begin
  Result := 0;
  if seqCount > 0 then
    for n := 0 to seqCount - 1 do
      Inc(Result, ZSTD_getSequenceLength(seqStore, sp + n).litLength);
end;

const
  BYTESCALE = 256;

function sizeBlockSequences(sp: PSeqDef; nbSeqs, targetBudget, avgLitCost, avgSeqCost: size_t;
  firstSubBlock: Boolean): size_t;
var
  n, budget, inSize, currentCost: size_t;
begin
  budget := 0;
  { entropy headers }
  if firstSubBlock then Inc(budget, 120 * BYTESCALE); { generous estimate }
  { first sequence => at least one sequence }
  Inc(budget, size_t(sp[0].litLength) * avgLitCost + avgSeqCost);
  if budget > targetBudget then
  begin
    Result := 1;
    Exit;
  end;
  inSize := size_t(sp[0].litLength) + (size_t(sp[0].mlBase) + MINMATCH);

  { loop over sequences }
  n := 1;
  while n < nbSeqs do
  begin
    currentCost := size_t(sp[n].litLength) * avgLitCost + avgSeqCost;
    Inc(budget, currentCost);
    Inc(inSize, size_t(sp[n].litLength) + (size_t(sp[n].mlBase) + MINMATCH));
    { stop when sub-block budget is reached }
    if (budget > targetBudget) and (budget < inSize * BYTESCALE) then
      Break;
    Inc(n);
  end;
  Result := n;
end;

function ZSTD_compressSubBlock_multi(seqStorePtr: PSeqStore; prevCBlock, nextCBlock: PZSTD_compressedBlockState;
  const entropyMetadata: TZSTD_entropyCTablesMetadata; const cctxParams: TZSTD_CCtx_params; dst: Pointer;
  dstCapacity: size_t; src: Pointer; srcSize: size_t; bmi2: Integer; lastBlock: U32): size_t;
var
  sstart, send, sp, seq: PSeqDef;
  nbSeqs, nbLiterals, targetCBlockSize, estLitSize, estBlockSize, avgLitCost, avgSeqCost, nbSubBlocks: size_t;
  n, avgBlockBudget, blockBudgetSupp, seqCount, litSize, decompressedSize, cSize, rSize: size_t;
  lstart, lend, lp, ip, iend, ostart, oend, op, llCodePtr, mlCodePtr, ofCodePtr: PByte;
  writeLitEntropy, writeSeqEntropy, litEntropyWritten, seqEntropyWritten: Boolean;
  rep: TRepcodes;
begin
  sstart := seqStorePtr^.sequencesStart;
  send := seqStorePtr^.sequences;
  sp := sstart; { tracks progresses within seqStorePtr->sequences }
  nbSeqs := size_t(send - sstart);
  lstart := seqStorePtr^.litStart;
  lend := seqStorePtr^.lit;
  lp := lstart;
  nbLiterals := size_t(lend - lstart);
  ip := src;
  iend := ip + srcSize;
  ostart := dst;
  oend := ostart + dstCapacity;
  op := ostart;
  llCodePtr := seqStorePtr^.llCode;
  mlCodePtr := seqStorePtr^.mlCode;
  ofCodePtr := seqStorePtr^.ofCode;
  targetCBlockSize := MaxSz(ZSTD_TARGETCBLOCKSIZE_MIN, cctxParams.targetCBlockSize);
  writeLitEntropy := entropyMetadata.hufMetadata.hType = set_compressed;
  writeSeqEntropy := True;

  { let's start by a general estimation for the full block }
  if nbSeqs > 0 then
  begin
    estLitSize := ZSTD_estimateSubBlockSize_literal(lp, nbLiterals, @nextCBlock^.entropy.huf,
      entropyMetadata.hufMetadata, writeLitEntropy);
    estBlockSize := ZSTD_estimateSubBlockSize_sequences(ofCodePtr, llCodePtr, mlCodePtr, nbSeqs,
      @nextCBlock^.entropy.fse, entropyMetadata.fseMetadata, writeSeqEntropy) + estLitSize + ZSTD_BLOCKHEADERSIZE;
    { quick estimation }
    if nbLiterals <> 0 then
      avgLitCost := (estLitSize * BYTESCALE) div nbLiterals
    else
      avgLitCost := BYTESCALE;
    avgSeqCost := ((estBlockSize - estLitSize) * BYTESCALE) div nbSeqs;
    nbSubBlocks := MaxSz((estBlockSize + (targetCBlockSize div 2)) div targetCBlockSize, 1);
    blockBudgetSupp := 0;
    avgBlockBudget := (estBlockSize * BYTESCALE) div nbSubBlocks;
    { simplification: if estimates states that the full superblock doesn't compress, just bail out immediately
      this will result in the production of a single uncompressed block covering @srcSize. }
    if estBlockSize > srcSize then
    begin
      Result := 0;
      Exit;
    end;

    { compress and write sub-blocks }
    n := 0;
    while n < nbSubBlocks - 1 do
    begin
      { determine nb of sequences for current sub-block + nbLiterals from next sequence }
      seqCount := sizeBlockSequences(sp, size_t(send - sp), avgBlockBudget + blockBudgetSupp, avgLitCost,
        avgSeqCost, n = 0);
      { if reached last sequence : break to last sub-block (simplification) }
      if sp + seqCount = send then
        Break;
      { compress sub-block }
      litEntropyWritten := False;
      seqEntropyWritten := False;
      litSize := countLiterals(seqStorePtr, sp, seqCount);
      decompressedSize := ZSTD_seqDecompressedSize(seqStorePtr, sp, seqCount, litSize);
      cSize := ZSTD_compressSubBlock(@nextCBlock^.entropy, entropyMetadata, sp, seqCount, lp, litSize,
        llCodePtr, mlCodePtr, ofCodePtr, op, size_t(oend - op), bmi2, writeLitEntropy, writeSeqEntropy,
        litEntropyWritten, seqEntropyWritten, 0);
      if FwdErr(Result, cSize) then Exit;

      { check compressibility, update state components }
      if (cSize > 0) and (cSize < decompressedSize) then
      begin
        Inc(ip, decompressedSize);
        Inc(lp, litSize);
        Inc(op, cSize);
        Inc(llCodePtr, seqCount);
        Inc(mlCodePtr, seqCount);
        Inc(ofCodePtr, seqCount);
        { Entropy only needs to be written once }
        if litEntropyWritten then writeLitEntropy := False;
        if seqEntropyWritten then writeSeqEntropy := False;
        Inc(sp, seqCount);
        blockBudgetSupp := 0;
      end;
      { otherwise : do not compress yet, coalesce current sub-block with following one }
      Inc(n);
    end;
  end; { if (nbSeqs > 0) }

  { write last block }
  litEntropyWritten := False;
  seqEntropyWritten := False;
  litSize := size_t(lend - lp);
  seqCount := size_t(send - sp);
  decompressedSize := ZSTD_seqDecompressedSize(seqStorePtr, sp, seqCount, litSize);
  cSize := ZSTD_compressSubBlock(@nextCBlock^.entropy, entropyMetadata, sp, seqCount, lp, litSize,
    llCodePtr, mlCodePtr, ofCodePtr, op, size_t(oend - op), bmi2, writeLitEntropy, writeSeqEntropy,
    litEntropyWritten, seqEntropyWritten, lastBlock);
  if FwdErr(Result, cSize) then Exit;

  { update pointers, the nb of literals borrowed from next sequence must be preserved }
  if (cSize > 0) and (cSize < decompressedSize) then
  begin
    Inc(ip, decompressedSize);
    Inc(lp, litSize);
    Inc(op, cSize);
    Inc(llCodePtr, seqCount);
    Inc(mlCodePtr, seqCount);
    Inc(ofCodePtr, seqCount);
    if litEntropyWritten then writeLitEntropy := False;
    if seqEntropyWritten then writeSeqEntropy := False;
    Inc(sp, seqCount);
  end;

  if writeLitEntropy then
    nextCBlock^.entropy.huf := prevCBlock^.entropy.huf;
  if writeSeqEntropy and ZSTD_needSequenceEntropyTables(entropyMetadata.fseMetadata) then
  begin
    { If we haven't written our entropy tables, then we've violated our contract and
      must emit an uncompressed block. }
    Result := 0;
    Exit;
  end;

  if ip < iend then
  begin
    { some data left : last part of the block sent uncompressed }
    rSize := size_t(iend - ip);
    cSize := ZSTD_noCompressBlock(op, size_t(oend - op), ip, rSize, lastBlock);
    if FwdErr(Result, cSize) then Exit;
    Inc(op, cSize);
    { We have to regenerate the repcodes because we've skipped some sequences }
    if sp < send then
    begin
      rep.rep[0] := prevCBlock^.rep[0];
      rep.rep[1] := prevCBlock^.rep[1];
      rep.rep[2] := prevCBlock^.rep[2];
      seq := sstart;
      while seq < sp do
      begin
        ZSTD_updateRep(@rep.rep[0], seq^.offBase, Ord(ZSTD_getSequenceLength(seqStorePtr, seq).litLength = 0));
        Inc(seq);
      end;
      nextCBlock^.rep[0] := rep.rep[0];
      nextCBlock^.rep[1] := rep.rep[1];
      nextCBlock^.rep[2] := rep.rep[2];
    end;
  end;
  Result := size_t(op - ostart);
end;

function ZSTD_compressSuperBlock(zc: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t;
  lastBlock: U32): size_t;
var
  entropyMetadata: TZSTD_entropyCTablesMetadata;
begin
  if FwdErr(Result, ZSTD_buildBlockEntropyStats(@zc^.seqStore, @zc^.prevCBlock^.entropy,
    @zc^.nextCBlock^.entropy, zc^.appliedParams, entropyMetadata)) then Exit;
  Result := ZSTD_compressSubBlock_multi(@zc^.seqStore, zc^.prevCBlock, zc^.nextCBlock, entropyMetadata,
    zc^.appliedParams, dst, dstCapacity, src, srcSize, zc^.bmi2, lastBlock);
end;

function ZSTD_maybeRLE(seqStore: PSeqStore): Boolean;
begin
  Result := (size_t(seqStore^.sequences - seqStore^.sequencesStart) < 4) and
    (size_t(seqStore^.lit - seqStore^.litStart) < 10);
end;

function ZSTD_compressBlock_targetCBlockSize_body(zc: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize, bss: size_t; lastBlock: U32): size_t;
var
  cSize, maxCSize: size_t;
begin
  if bss = ZSTDbss_compress then
  begin
    if (zc^.isFirstBlock = 0) and ZSTD_maybeRLE(@zc^.seqStore) and ZSTD_isRLE(src, srcSize) then
    begin
      Result := ZSTD_rleCompressBlock(dst, dstCapacity, PByte(src)^, srcSize, lastBlock);
      Exit;
    end;
    { Attempt superblock compression.
      Note that compressed size of ZSTD_compressSuperBlock() is not bound by the
      standard ZSTD_compressBound(). This is a problem, because even if we have
      space now, taking an extra byte now could cause us to run out of space later
      and violate ZSTD_compressBound(). }
    cSize := ZSTD_compressSuperBlock(zc, dst, dstCapacity, src, srcSize, lastBlock);
    if cSize <> ZSTD_ERROR(ZSTD_error_dstSize_tooSmall) then
    begin
      maxCSize := srcSize - ZSTD_minGain(srcSize, zc^.appliedParams.cParams.strategy);
      if FwdErr(Result, cSize) then Exit;
      if (cSize <> 0) and (cSize < maxCSize + ZSTD_BLOCKHEADERSIZE) then
      begin
        ZSTD_blockState_confirmRepcodesAndEntropyTables(zc);
        Result := cSize;
        Exit;
      end;
    end;
  end;
  { Superblock compression failed, attempt to emit a single no compress block. }
  Result := ZSTD_noCompressBlock(dst, dstCapacity, src, srcSize, lastBlock);
end;

function ZSTD_compressBlock_targetCBlockSize(zc: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t; lastBlock: U32): size_t;
var
  bss: size_t;
begin
  bss := ZSTD_buildSeqStore(zc, src, srcSize);
  if FwdErr(Result, bss) then Exit;
  Result := ZSTD_compressBlock_targetCBlockSize_body(zc, dst, dstCapacity, src, srcSize, bss, lastBlock);
  if ERR_isError(Result) then Exit;
  if zc^.prevCBlock^.entropy.fse.offcode_repeatMode = FSE_repeat_valid then
    zc^.prevCBlock^.entropy.fse.offcode_repeatMode := FSE_repeat_check;
end;

function ZSTD_optimalBlockSize(cctx: PZSTD_CCtx; src: Pointer; srcSize, blockSizeMax: size_t; splitLevel: Integer;
  strat: Integer; savings: Int64): size_t;
const
  splitLevels: array[0..9] of Integer = (0, 0, 1, 2, 2, 3, 3, 4, 4, 4);
begin
  if (srcSize < 128 * 1024) or (blockSizeMax < 128 * 1024) then
  begin
    Result := MinSz(srcSize, blockSizeMax);
    Exit;
  end;
  if savings < 3 then
  begin
    Result := 128 * 1024;
    Exit;
  end;
  if splitLevel = 1 then
  begin
    Result := 128 * 1024;
    Exit;
  end;
  if splitLevel = 0 then
    splitLevel := splitLevels[strat]
  else
    Dec(splitLevel, 2);
  Result := ZSTD_splitBlock(src, blockSizeMax, splitLevel);
end;

function ZSTD_compress_frameChunk(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t; lastFrameChunk: U32): size_t;
var
  blockSizeMax, remaining, blockSize, cSize: size_t;
  ip, ostart, op: PByte;
  maxDist, lastBlock, cBlockHeader: U32;
  savings: Int64;
  ms: PZSTD_MatchState;
begin
  blockSizeMax := cctx^.blockSizeMax;
  remaining := srcSize;
  ip := src;
  ostart := dst;
  op := ostart;
  maxDist := U32(1) shl cctx^.appliedParams.cParams.windowLog;
  savings := Int64(cctx^.consumedSrcSize) - Int64(cctx^.producedCSize);

  if (cctx^.appliedParams.fParams.checksumFlag <> 0) and (srcSize <> 0) then
    XXH64_update(cctx^.xxhState, src, srcSize);

  while remaining <> 0 do
  begin
    ms := @cctx^.matchState;
    blockSize := ZSTD_optimalBlockSize(cctx, ip, remaining, blockSizeMax,
      cctx^.appliedParams.preBlockSplitter_level, cctx^.appliedParams.cParams.strategy, savings);
    lastBlock := lastFrameChunk and U32(Ord(blockSize = remaining));

    if dstCapacity < ZSTD_BLOCKHEADERSIZE + MIN_CBLOCK_SIZE + 1 then
    begin
      Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
      Exit;
    end;

    ZSTD_overflowCorrectIfNeeded(ms, cctx^.appliedParams, ip, ip + blockSize);
    ZSTD_checkDictValidity(ms^.window, ip + blockSize, maxDist, ms^.loadedDictEnd, ms^.dictMatchState);
    ZSTD_window_enforceMaxDist(ms^.window, ip, maxDist, @ms^.loadedDictEnd, @ms^.dictMatchState);

    { Ensure hash/chain table insertion resumes no sooner than lowlimit }
    if ms^.nextToUpdate < ms^.window.lowLimit then
      ms^.nextToUpdate := ms^.window.lowLimit;

    if cctx^.appliedParams.targetCBlockSize <> 0 then
    begin
      cSize := ZSTD_compressBlock_targetCBlockSize(cctx, op, dstCapacity, ip, blockSize, lastBlock);
      if FwdErr(Result, cSize) then Exit;
    end
    else if cctx^.appliedParams.postBlockSplitter = ZSTD_ps_enable then
    begin
      cSize := ZSTD_compressBlock_splitBlock(cctx, op, dstCapacity, ip, blockSize, lastBlock);
      if FwdErr(Result, cSize) then Exit;
    end
    else
    begin
      cSize := ZSTD_compressBlock_internal(cctx, op + ZSTD_BLOCKHEADERSIZE, dstCapacity - ZSTD_BLOCKHEADERSIZE,
        ip, blockSize, 1);
      if FwdErr(Result, cSize) then Exit;
      if cSize = 0 then
      begin
        { block is not compressible }
        cSize := ZSTD_noCompressBlock(op, dstCapacity, ip, blockSize, lastBlock);
        if FwdErr(Result, cSize) then Exit;
      end
      else
      begin
        if cSize = 1 then
          cBlockHeader := lastBlock + (U32(bt_rle) shl 1) + U32(blockSize shl 3)
        else
          cBlockHeader := lastBlock + (U32(bt_compressed) shl 1) + U32(cSize shl 3);
        MEM_writeLE24(op, cBlockHeader);
        Inc(cSize, ZSTD_BLOCKHEADERSIZE);
      end;
    end;

    savings := savings + Int64(blockSize) - Int64(cSize);
    Inc(ip, blockSize);
    Dec(remaining, blockSize);
    Inc(op, cSize);
    Dec(dstCapacity, cSize);
    cctx^.isFirstBlock := 0;
  end;

  if (lastFrameChunk <> 0) and (op > ostart) then
    cctx^.stage := ZSTDcs_ending;
  Result := size_t(op - ostart);
end;

function ZSTD_writeFrameHeader(dst: Pointer; dstCapacity: size_t; const params: TZSTD_CCtx_params;
  pledgedSrcSize: UInt64; dictID: U32): size_t;
var
  op: PByte;
  dictIDSizeCodeLength, dictIDSizeCode, checksumFlag, windowSize, singleSegment, fcsCode: U32;
  windowLogByte, frameHeaderDescriptionByte: Byte;
  pos: size_t;
begin
  op := dst;
  dictIDSizeCodeLength := U32(Ord(dictID > 0)) + U32(Ord(dictID >= 256)) + U32(Ord(dictID >= 65536));
  if params.fParams.noDictIDFlag <> 0 then dictIDSizeCode := 0 else dictIDSizeCode := dictIDSizeCodeLength;
  checksumFlag := Ord(params.fParams.checksumFlag > 0);
  windowSize := U32(1) shl params.cParams.windowLog;
  singleSegment := Ord((params.fParams.contentSizeFlag <> 0) and (UInt64(windowSize) >= pledgedSrcSize));
  windowLogByte := Byte((params.cParams.windowLog - ZSTD_WINDOWLOG_ABSOLUTEMIN) shl 3);
  if params.fParams.contentSizeFlag <> 0 then
    fcsCode := U32(Ord(pledgedSrcSize >= 256)) + U32(Ord(pledgedSrcSize >= 65536 + 256)) +
      U32(Ord(pledgedSrcSize >= $FFFFFFFF))
  else
    fcsCode := 0;
  frameHeaderDescriptionByte := Byte(dictIDSizeCode + (checksumFlag shl 2) + (singleSegment shl 5) + (fcsCode shl 6));
  pos := 0;

  if dstCapacity < ZSTD_FRAMEHEADERSIZE_MAX then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  if params.format = ZSTD_f_zstd1 then
  begin
    MEM_writeLE32(dst, ZSTD_MAGICNUMBER);
    pos := 4;
  end;
  op[pos] := frameHeaderDescriptionByte;
  Inc(pos);
  if singleSegment = 0 then
  begin
    op[pos] := windowLogByte;
    Inc(pos);
  end;
  case dictIDSizeCode of
    1: begin op[pos] := Byte(dictID); Inc(pos); end;
    2: begin MEM_writeLE16(op + pos, U16(dictID)); Inc(pos, 2); end;
    3: begin MEM_writeLE32(op + pos, dictID); Inc(pos, 4); end;
  end;
  case fcsCode of
    0: if singleSegment <> 0 then begin op[pos] := Byte(pledgedSrcSize); Inc(pos); end;
    1: begin MEM_writeLE16(op + pos, U16(pledgedSrcSize - 256)); Inc(pos, 2); end;
    2: begin MEM_writeLE32(op + pos, U32(pledgedSrcSize)); Inc(pos, 4); end;
    3: begin MEM_writeLE64(op + pos, UInt64(pledgedSrcSize)); Inc(pos, 8); end;
  end;
  Result := pos;
end;

{ ZSTD_writeLastEmptyBlock() :
  output an empty Block with end-of-frame mark to complete a frame
  @return : size of data written into `dst` (== ZSTD_blockHeaderSize (defined in zstd_internal.h))
            or an error code if `dstCapacity` is too small (<ZSTD_blockHeaderSize) }
function ZSTD_writeLastEmptyBlock(dst: Pointer; dstCapacity: size_t): size_t;
begin
  if dstCapacity < ZSTD_BLOCKHEADERSIZE then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  MEM_writeLE24(dst, 1 { lastBlock } + (U32(bt_raw) shl 1)); { 0 size }
  Result := ZSTD_BLOCKHEADERSIZE;
end;

function ZSTD_writeSkippableFrame(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t;
  magicVariant: U32): size_t;
var
  op: PByte;
begin
  op := dst;
  if dstCapacity < srcSize + ZSTD_SKIPPABLEHEADERSIZE then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  if UInt64(srcSize) > $FFFFFFFF then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  if magicVariant > 15 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_parameter_outOfBound);
    Exit;
  end;
  MEM_writeLE32(op, U32(ZSTD_MAGIC_SKIPPABLE_START + magicVariant));
  MEM_writeLE32(op + 4, U32(srcSize));
  if srcSize > 0 then
    Move(src^, (op + 8)^, srcSize);
  Result := srcSize + ZSTD_SKIPPABLEHEADERSIZE;
end;

function ZSTD_compressContinue_internal(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t; frame, lastFrameChunk: U32): size_t;
var
  ms: PZSTD_MatchState;
  fhSize, cSize: size_t;
begin
  ms := @cctx^.matchState;
  fhSize := 0;
  if cctx^.stage = ZSTDcs_created then
  begin
    Result := ZSTD_ERROR(ZSTD_error_stage_wrong);
    Exit;
  end;
  if (frame <> 0) and (cctx^.stage = ZSTDcs_init) then
  begin
    fhSize := ZSTD_writeFrameHeader(dst, dstCapacity, cctx^.appliedParams, cctx^.pledgedSrcSizePlusOne - 1,
      cctx^.dictID);
    if FwdErr(Result, fhSize) then Exit;
    Dec(dstCapacity, fhSize);
    dst := PByte(dst) + fhSize;
    cctx^.stage := ZSTDcs_ongoing;
  end;

  if srcSize = 0 then
  begin
    Result := fhSize; { do not generate an empty block }
    Exit;
  end;

  if not ZSTD_window_update(ms^.window, src, srcSize, ms^.forceNonContiguous) then
  begin
    ms^.forceNonContiguous := 0;
    ms^.nextToUpdate := ms^.window.dictLimit;
  end;
  if cctx^.appliedParams.ldmParams.enableLdm = ZSTD_ps_enable then
    ZSTD_window_update(cctx^.ldmState.window, src, srcSize, 0);

  if frame = 0 then
    { overflow check and correction for block mode }
    ZSTD_overflowCorrectIfNeeded(ms, cctx^.appliedParams, src, PByte(src) + srcSize);

  if frame <> 0 then
    cSize := ZSTD_compress_frameChunk(cctx, dst, dstCapacity, src, srcSize, lastFrameChunk)
  else
    cSize := ZSTD_compressBlock_internal(cctx, dst, dstCapacity, src, srcSize, 0);
  if FwdErr(Result, cSize) then Exit;
  Inc(cctx^.consumedSrcSize, srcSize);
  Inc(cctx^.producedCSize, cSize + fhSize);
  if cctx^.pledgedSrcSizePlusOne <> 0 then
    if cctx^.consumedSrcSize + 1 > cctx^.pledgedSrcSizePlusOne then
    begin
      Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
      Exit;
    end;
  Result := cSize + fhSize;
end;

function ZSTD_compressContinue(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t): size_t;
begin
  Result := ZSTD_compressContinue_internal(cctx, dst, dstCapacity, src, srcSize, 1, 0);
end;

function ZSTD_getBlockSize(cctx: PZSTD_CCtx): size_t;
begin
  Result := MinSz(cctx^.appliedParams.maxBlockSize, size_t(1) shl cctx^.appliedParams.cParams.windowLog);
end;

function ZSTD_compressBlock(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t): size_t;
begin
  if srcSize > ZSTD_getBlockSize(cctx) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  Result := ZSTD_compressContinue_internal(cctx, dst, dstCapacity, src, srcSize, 0, 0);
end;

{ ======================================================================
  dictionary loading
  ====================================================================== }

function ZSTD_loadDictionaryContent(ms: PZSTD_MatchState; ls: PLdmState; const params: TZSTD_CCtx_params;
  src: Pointer; srcSize: size_t; dtlm, tfp: Integer): size_t;
var
  ip, iend: PByte;
  loadLdmDict: Boolean;
  maxDictSize, shortCacheMaxDictSize: U32;
begin
  ip := src;
  iend := ip + srcSize;
  loadLdmDict := (params.ldmParams.enableLdm = ZSTD_ps_enable) and (ls <> nil);

  maxDictSize := ZSTD_CURRENT_MAX - ZSTD_WINDOW_START_INDEX;
  if ZSTD_CDictIndicesAreTagged(params.cParams) and (tfp = ZSTD_tfp_forCDict) then
  begin
    { Some dictionary matchfinders in zstd use "short cache", which treats the lower
      ZSTD_SHORT_CACHE_TAG_BITS of each hash table entry as a tag. }
    shortCacheMaxDictSize := (U32(1) shl (32 - ZSTD_SHORT_CACHE_TAG_BITS)) - ZSTD_WINDOW_START_INDEX;
    maxDictSize := MinU32(maxDictSize, shortCacheMaxDictSize);
  end;
  if srcSize > maxDictSize then
  begin
    ip := iend - maxDictSize;
    src := ip;
    srcSize := maxDictSize;
  end;

  ZSTD_window_update(ms^.window, src, srcSize, 0);

  if loadLdmDict then
  begin
    ZSTD_window_update(ls^.window, src, srcSize, 0);
    if params.forceWindow <> 0 then
      ls^.loadedDictEnd := 0
    else
      ls^.loadedDictEnd := U32(size_t(iend - ls^.window.base));
    ZSTD_ldm_fillHashTable(ls, ip, iend, params.ldmParams);
  end;

  { If the dict is larger than we can reasonably index in our tables, only load the suffix. }
  maxDictSize := U32(1) shl MinU32(MaxU32(params.cParams.hashLog + 3, params.cParams.chainLog + 1), 31);
  if srcSize > maxDictSize then
  begin
    ip := iend - maxDictSize;
    src := ip;
    srcSize := maxDictSize;
  end;

  ms^.nextToUpdate := U32(size_t(ip - ms^.window.base));
  if params.forceWindow <> 0 then
    ms^.loadedDictEnd := 0
  else
    ms^.loadedDictEnd := U32(size_t(iend - ms^.window.base));
  ms^.forceNonContiguous := params.deterministicRefPrefix;

  if srcSize <= HASH_READ_SIZE then
  begin
    Result := 0;
    Exit;
  end;

  ZSTD_overflowCorrectIfNeeded(ms, params, ip, iend);

  case params.cParams.strategy of
    ZSTD_fast:
      ZSTD_fillHashTable(ms, iend, dtlm, tfp);
    ZSTD_dfast:
      ZSTD_fillDoubleHashTable(ms, iend, dtlm, tfp);
    ZSTD_greedy, ZSTD_lazy, ZSTD_lazy2:
      if params.useRowMatchFinder = ZSTD_ps_enable then
      begin
        FillChar(ms^.tagTable^, size_t(1) shl params.cParams.hashLog, 0);
        ZSTD_row_update(ms, iend - HASH_READ_SIZE);
      end
      else
        ZSTD_insertAndFindFirstIndex(ms, iend - HASH_READ_SIZE);
    ZSTD_btlazy2, ZSTD_btopt, ZSTD_btultra, ZSTD_btultra2:
      ZSTD_updateTree(ms, iend - HASH_READ_SIZE, iend);
  else
    begin
      { TODO: lazy / bt match finders }
      Result := ZSTD_ERROR(ZSTD_error_parameter_unsupported);
      Exit;
    end;
  end;

  ms^.nextToUpdate := U32(size_t(iend - ms^.window.base));
  Result := 0;
end;

function ZSTD_dictNCountRepeat(normalizedCounter: PS16; dictMaxSymbolValue, maxSymbolValue: U32): Integer;
var
  s: U32;
begin
  if dictMaxSymbolValue < maxSymbolValue then
  begin
    Result := FSE_repeat_check;
    Exit;
  end;
  for s := 0 to maxSymbolValue do
    if normalizedCounter[s] = 0 then
    begin
      Result := FSE_repeat_check;
      Exit;
    end;
  Result := FSE_repeat_valid;
end;

function ZSTD_loadCEntropy(bs: PZSTD_compressedBlockState; dict: Pointer; dictSize: size_t): size_t;
var
  offcodeNCount: array[0..MaxOff] of S16;
  matchlengthNCount: array[0..MaxML] of S16;
  litlengthNCount: array[0..MaxLL] of S16;
  offcodeMaxValue, maxSymbolValue, hasZeroWeights, offcodeLog: U32;
  matchlengthMaxValue, matchlengthLog, litlengthMaxValue, litlengthLog, offcodeMax, maxOffset, u: U32;
  dictPtr, dictEnd: PByte;
  hufHeaderSize, offcodeHeaderSize, matchlengthHeaderSize, litlengthHeaderSize, dictContentSize: size_t;
  corrupted: size_t;
begin
  corrupted := ZSTD_ERROR(ZSTD_error_dictionary_corrupted);
  offcodeMaxValue := MaxOff;
  dictPtr := dict;
  dictEnd := dictPtr + dictSize;
  Inc(dictPtr, 8); { skip magic num and dict ID }
  bs^.entropy.huf.repeatMode := HUF_repeat_check;

  maxSymbolValue := 255;
  hasZeroWeights := 1;
  hufHeaderSize := HUF_readCTable(@bs^.entropy.huf.CTable[0], maxSymbolValue, dictPtr,
    size_t(dictEnd - dictPtr), hasZeroWeights);
  { We only set the loaded table as valid if it contains all non-zero weights. }
  if (hasZeroWeights = 0) and (maxSymbolValue = 255) then
    bs^.entropy.huf.repeatMode := HUF_repeat_valid;
  if ERR_isError(hufHeaderSize) then begin Result := corrupted; Exit; end;
  Inc(dictPtr, hufHeaderSize);

  offcodeHeaderSize := FSE_readNCount(@offcodeNCount[0], offcodeMaxValue, offcodeLog, dictPtr, size_t(dictEnd - dictPtr));
  if ERR_isError(offcodeHeaderSize) then begin Result := corrupted; Exit; end;
  if offcodeLog > OffFSELog then begin Result := corrupted; Exit; end;
  { fill all offset symbols to avoid garbage at end of table }
  if ERR_isError(FSE_buildCTable_wksp(@bs^.entropy.fse.offcodeCTable[0], @offcodeNCount[0], MaxOff, offcodeLog)) then
  begin
    Result := corrupted;
    Exit;
  end;
  Inc(dictPtr, offcodeHeaderSize);

  matchlengthMaxValue := MaxML;
  matchlengthHeaderSize := FSE_readNCount(@matchlengthNCount[0], matchlengthMaxValue, matchlengthLog, dictPtr,
    size_t(dictEnd - dictPtr));
  if ERR_isError(matchlengthHeaderSize) then begin Result := corrupted; Exit; end;
  if matchlengthLog > MLFSELog then begin Result := corrupted; Exit; end;
  if ERR_isError(FSE_buildCTable_wksp(@bs^.entropy.fse.matchlengthCTable[0], @matchlengthNCount[0],
    matchlengthMaxValue, matchlengthLog)) then
  begin
    Result := corrupted;
    Exit;
  end;
  bs^.entropy.fse.matchlength_repeatMode := ZSTD_dictNCountRepeat(@matchlengthNCount[0], matchlengthMaxValue, MaxML);
  Inc(dictPtr, matchlengthHeaderSize);

  litlengthMaxValue := MaxLL;
  litlengthHeaderSize := FSE_readNCount(@litlengthNCount[0], litlengthMaxValue, litlengthLog, dictPtr,
    size_t(dictEnd - dictPtr));
  if ERR_isError(litlengthHeaderSize) then begin Result := corrupted; Exit; end;
  if litlengthLog > LLFSELog then begin Result := corrupted; Exit; end;
  if ERR_isError(FSE_buildCTable_wksp(@bs^.entropy.fse.litlengthCTable[0], @litlengthNCount[0],
    litlengthMaxValue, litlengthLog)) then
  begin
    Result := corrupted;
    Exit;
  end;
  bs^.entropy.fse.litlength_repeatMode := ZSTD_dictNCountRepeat(@litlengthNCount[0], litlengthMaxValue, MaxLL);
  Inc(dictPtr, litlengthHeaderSize);

  if dictPtr + 12 > dictEnd then begin Result := corrupted; Exit; end;
  bs^.rep[0] := MEM_readLE32(dictPtr + 0);
  bs^.rep[1] := MEM_readLE32(dictPtr + 4);
  bs^.rep[2] := MEM_readLE32(dictPtr + 8);
  Inc(dictPtr, 12);

  dictContentSize := size_t(dictEnd - dictPtr);
  offcodeMax := MaxOff;
  if UInt64(dictContentSize) <= UInt64($FFFFFFFF) - 128 * 1024 then
  begin
    maxOffset := U32(dictContentSize) + 128 * 1024; { The maximum offset that must be supported }
    offcodeMax := ZSTD_highbit32(maxOffset); { Calculate minimum offset code required to represent maxOffset }
  end;
  { All offset values <= dictContentSize + 128 KB must be representable for a valid table }
  bs^.entropy.fse.offcode_repeatMode := ZSTD_dictNCountRepeat(@offcodeNCount[0], offcodeMaxValue,
    MinU32(offcodeMax, MaxOff));

  { All repCodes must be <= dictContentSize and != 0 }
  for u := 0 to 2 do
  begin
    if bs^.rep[u] = 0 then begin Result := corrupted; Exit; end;
    if bs^.rep[u] > dictContentSize then begin Result := corrupted; Exit; end;
  end;
  Result := size_t(dictPtr - PByte(dict));
end;

function ZSTD_loadZstdDictionary(bs: PZSTD_compressedBlockState; ms: PZSTD_MatchState;
  const params: TZSTD_CCtx_params; dict: Pointer; dictSize: size_t; dtlm, tfp: Integer): size_t;
var
  dictPtr, dictEnd: PByte;
  dictID, eSize, dictContentSize: size_t;
begin
  dictPtr := dict;
  dictEnd := dictPtr + dictSize;
  if params.fParams.noDictIDFlag <> 0 then
    dictID := 0
  else
    dictID := MEM_readLE32(dictPtr + 4);
  eSize := ZSTD_loadCEntropy(bs, dict, dictSize);
  if FwdErr(Result, eSize) then Exit;
  Inc(dictPtr, eSize);
  dictContentSize := size_t(dictEnd - dictPtr);
  if FwdErr(Result, ZSTD_loadDictionaryContent(ms, nil, params, dictPtr, dictContentSize, dtlm, tfp)) then Exit;
  Result := dictID;
end;

function ZSTD_compress_insertDictionary(bs: PZSTD_compressedBlockState; ms: PZSTD_MatchState; ls: PLdmState;
  const params: TZSTD_CCtx_params; dict: Pointer; dictSize: size_t; dictContentType, dtlm, tfp: Integer): size_t;
begin
  if (dict = nil) or (dictSize < 8) then
  begin
    if dictContentType = ZSTD_dct_fullDict then
      Result := ZSTD_ERROR(ZSTD_error_dictionary_wrong)
    else
      Result := 0;
    Exit;
  end;

  ZSTD_reset_compressedBlockState(bs);

  { dict restricted modes }
  if dictContentType = ZSTD_dct_rawContent then
  begin
    Result := ZSTD_loadDictionaryContent(ms, ls, params, dict, dictSize, dtlm, tfp);
    Exit;
  end;

  if MEM_readLE32(dict) <> ZSTD_MAGIC_DICTIONARY then
  begin
    if dictContentType = ZSTD_dct_auto then
    begin
      Result := ZSTD_loadDictionaryContent(ms, ls, params, dict, dictSize, dtlm, tfp);
      Exit;
    end;
    if dictContentType = ZSTD_dct_fullDict then
    begin
      Result := ZSTD_ERROR(ZSTD_error_dictionary_wrong);
      Exit;
    end;
  end;

  { dict as full zstd dictionary }
  Result := ZSTD_loadZstdDictionary(bs, ms, params, dict, dictSize, dtlm, tfp);
end;

function ZSTD_compressBegin_internal(cctx: PZSTD_CCtx; dict: Pointer; dictSize: size_t; dictContentType,
  dtlm: Integer; cdict: PZSTD_CDict; const params: TZSTD_CCtx_params; pledgedSrcSize: UInt64;
  zbuff: Integer): size_t;
var
  dictContentSize, dictID: size_t;
begin
  if cdict <> nil then
    dictContentSize := cdict^.dictContentSize
  else
    dictContentSize := dictSize;

  if (cdict <> nil) and (cdict^.dictContentSize > 0) and
     ((pledgedSrcSize < ZSTD_USE_CDICT_PARAMS_SRCSIZE_CUTOFF) or
      (pledgedSrcSize < UInt64(cdict^.dictContentSize) * ZSTD_USE_CDICT_PARAMS_DICTSIZE_MULTIPLIER) or
      (pledgedSrcSize = ZSTD_CONTENTSIZE_UNKNOWN) or (cdict^.compressionLevel = 0)) and
     (params.attachDictPref <> ZSTD_dictForceLoad) then
  begin
    Result := ZSTD_resetCCtx_usingCDict(cctx, cdict, params, pledgedSrcSize, zbuff);
    Exit;
  end;

  if FwdErr(Result, ZSTD_resetCCtx_internal(cctx, params, pledgedSrcSize, dictContentSize,
    ZSTDcrp_makeClean, zbuff)) then Exit;

  if cdict <> nil then
    dictID := ZSTD_compress_insertDictionary(cctx^.prevCBlock, @cctx^.matchState, @cctx^.ldmState,
      cctx^.appliedParams, cdict^.dictContent, cdict^.dictContentSize, cdict^.dictContentType, dtlm,
      ZSTD_tfp_forCCtx)
  else
    dictID := ZSTD_compress_insertDictionary(cctx^.prevCBlock, @cctx^.matchState, @cctx^.ldmState,
      cctx^.appliedParams, dict, dictSize, dictContentType, dtlm, ZSTD_tfp_forCCtx);
  if FwdErr(Result, dictID) then Exit;
  cctx^.dictID := U32(dictID);
  cctx^.dictContentSize := dictContentSize;
  Result := 0;
end;

function ZSTD_compressBegin_advanced_internal(cctx: PZSTD_CCtx; dict: Pointer; dictSize: size_t;
  dictContentType, dtlm: Integer; cdict: PZSTD_CDict; const params: TZSTD_CCtx_params;
  pledgedSrcSize: UInt64): size_t;
begin
  if FwdErr(Result, ZSTD_checkCParams(params.cParams)) then Exit;
  Result := ZSTD_compressBegin_internal(cctx, dict, dictSize, dictContentType, dtlm, cdict, params,
    pledgedSrcSize, ZSTDb_not_buffered);
end;

function ZSTD_compressBegin_advanced(cctx: PZSTD_CCtx; dict: Pointer; dictSize: size_t;
  const params: TZSTD_parameters; pledgedSrcSize: UInt64): size_t;
var
  cctxParams: TZSTD_CCtx_params;
begin
  ZSTD_CCtxParams_init_internal(cctxParams, params, ZSTD_NO_CLEVEL);
  Result := ZSTD_compressBegin_advanced_internal(cctx, dict, dictSize, ZSTD_dct_auto, ZSTD_dtlm_fast, nil,
    cctxParams, pledgedSrcSize);
end;

function ZSTD_compressBegin_usingDict(cctx: PZSTD_CCtx; dict: Pointer; dictSize: size_t;
  compressionLevel: Integer): size_t;
var
  cctxParams: TZSTD_CCtx_params;
  params: TZSTD_parameters;
  lvl: Integer;
begin
  params := ZSTD_getParams_internal(compressionLevel, ZSTD_CONTENTSIZE_UNKNOWN, dictSize, ZSTD_cpm_noAttachDict);
  if compressionLevel = 0 then lvl := ZSTD_CLEVEL_DEFAULT else lvl := compressionLevel;
  ZSTD_CCtxParams_init_internal(cctxParams, params, lvl);
  Result := ZSTD_compressBegin_internal(cctx, dict, dictSize, ZSTD_dct_auto, ZSTD_dtlm_fast, nil, cctxParams,
    ZSTD_CONTENTSIZE_UNKNOWN, ZSTDb_not_buffered);
end;

function ZSTD_compressBegin(cctx: PZSTD_CCtx; compressionLevel: Integer): size_t;
begin
  Result := ZSTD_compressBegin_usingDict(cctx, nil, 0, compressionLevel);
end;

function ZSTD_writeEpilogue(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t): size_t;
var
  ostart, op: PByte;
  fhSize: size_t;
  cBlockHeader24, checksum: U32;
begin
  ostart := dst;
  op := ostart;
  if cctx^.stage = ZSTDcs_created then
  begin
    Result := ZSTD_ERROR(ZSTD_error_stage_wrong);
    Exit;
  end;

  { special case : empty frame }
  if cctx^.stage = ZSTDcs_init then
  begin
    fhSize := ZSTD_writeFrameHeader(dst, dstCapacity, cctx^.appliedParams, 0, 0);
    if FwdErr(Result, fhSize) then Exit;
    Dec(dstCapacity, fhSize);
    Inc(op, fhSize);
    cctx^.stage := ZSTDcs_ongoing;
  end;

  if cctx^.stage <> ZSTDcs_ending then
  begin
    { write one last empty block, make it the "last" block }
    cBlockHeader24 := 1 + (U32(bt_raw) shl 1) + 0;
    if dstCapacity < 3 then
    begin
      Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
      Exit;
    end;
    MEM_writeLE24(op, cBlockHeader24);
    Inc(op, ZSTD_BLOCKHEADERSIZE);
    Dec(dstCapacity, ZSTD_BLOCKHEADERSIZE);
  end;

  if cctx^.appliedParams.fParams.checksumFlag <> 0 then
  begin
    checksum := U32(XXH64_digest(cctx^.xxhState));
    if dstCapacity < 4 then
    begin
      Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
      Exit;
    end;
    MEM_writeLE32(op, checksum);
    Inc(op, 4);
  end;

  cctx^.stage := ZSTDcs_created; { return to "created but no init" status }
  Result := size_t(op - ostart);
end;

function ZSTD_compressEnd(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t): size_t;
var
  cSize, endResult: size_t;
begin
  cSize := ZSTD_compressContinue_internal(cctx, dst, dstCapacity, src, srcSize, 1, 1);
  if FwdErr(Result, cSize) then Exit;
  endResult := ZSTD_writeEpilogue(cctx, PByte(dst) + cSize, dstCapacity - cSize);
  if FwdErr(Result, endResult) then Exit;
  if cctx^.pledgedSrcSizePlusOne <> 0 then
    if cctx^.pledgedSrcSizePlusOne <> cctx^.consumedSrcSize + 1 then
    begin
      Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
      Exit;
    end;
  Result := cSize + endResult;
end;

function ZSTD_compress_advanced_internal(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t; dict: Pointer; dictSize: size_t; const params: TZSTD_CCtx_params): size_t;
begin
  if FwdErr(Result, ZSTD_compressBegin_internal(cctx, dict, dictSize, ZSTD_dct_auto, ZSTD_dtlm_fast, nil,
    params, srcSize, ZSTDb_not_buffered)) then Exit;
  Result := ZSTD_compressEnd(cctx, dst, dstCapacity, src, srcSize);
end;

function ZSTD_compress_advanced(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t; dict: Pointer; dictSize: size_t; const params: TZSTD_parameters): size_t;
begin
  if FwdErr(Result, ZSTD_checkCParams(params.cParams)) then Exit;
  ZSTD_CCtxParams_init_internal(cctx^.simpleApiParams, params, ZSTD_NO_CLEVEL);
  Result := ZSTD_compress_advanced_internal(cctx, dst, dstCapacity, src, srcSize, dict, dictSize,
    cctx^.simpleApiParams);
end;

function ZSTD_compress_usingDict(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t; dict: Pointer; dictSize: size_t; compressionLevel: Integer): size_t;
var
  params: TZSTD_parameters;
  ds: size_t;
  lvl: Integer;
begin
  if dict <> nil then ds := dictSize else ds := 0;
  params := ZSTD_getParams_internal(compressionLevel, srcSize, ds, ZSTD_cpm_noAttachDict);
  if compressionLevel = 0 then lvl := ZSTD_CLEVEL_DEFAULT else lvl := compressionLevel;
  ZSTD_CCtxParams_init_internal(cctx^.simpleApiParams, params, lvl);
  Result := ZSTD_compress_advanced_internal(cctx, dst, dstCapacity, src, srcSize, dict, dictSize,
    cctx^.simpleApiParams);
end;

function ZSTD_compressCCtx(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t; compressionLevel: Integer): size_t;
begin
  Result := ZSTD_compress_usingDict(cctx, dst, dstCapacity, src, srcSize, nil, 0, compressionLevel);
end;

function ZSTD_compress(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t;
  compressionLevel: Integer): size_t;
var
  cctx: PZSTD_CCtx;
begin
  cctx := ZSTD_createCCtx;
  if cctx = nil then
  begin
    Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;
  Result := ZSTD_compressCCtx(cctx, dst, dstCapacity, src, srcSize, compressionLevel);
  ZSTD_freeCCtx(cctx);
end;

{ ======================================================================
  CDict
  ====================================================================== }

function ZSTD_sizeof_CDict(cdict: PZSTD_CDict): size_t;
begin
  if cdict = nil then
  begin
    Result := 0;
    Exit;
  end;
  Result := SizeOf(TZSTD_CDict) + cdict^.bufContent.cap + cdict^.bufHash.cap + cdict^.bufChain.cap +
    cdict^.bufTag.cap;
end;

function ZSTD_freeCDict(cdict: PZSTD_CDict): size_t;
begin
  Result := 0;
  if cdict = nil then
    Exit;
  ZBuf_free(cdict^.bufContent);
  ZBuf_free(cdict^.bufHash);
  ZBuf_free(cdict^.bufChain);
  ZBuf_free(cdict^.bufTag);
  FreeMem(cdict);
end;

function ZSTD_initCDict_internal(cdict: PZSTD_CDict; dictBuffer: Pointer; dictSize: size_t;
  dictLoadMethod, dictContentType: Integer; params: TZSTD_CCtx_params): size_t;
var
  ms: PZSTD_MatchState;
  chainSize, hSize: size_t;
  failed: Boolean;
  dictID: size_t;
begin
  ms := @cdict^.matchState;
  ms^.cParams := params.cParams;
  ms^.dedicatedDictSearch := params.enableDedicatedDictSearch;
  if (dictLoadMethod = ZSTD_dlm_byRef) or (dictBuffer = nil) or (dictSize = 0) then
    cdict^.dictContent := dictBuffer
  else
  begin
    if ZBuf_reserve(cdict^.bufContent, dictSize) < 0 then
    begin
      Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
      Exit;
    end;
    cdict^.dictContent := cdict^.bufContent.p;
    Move(dictBuffer^, cdict^.dictContent^, dictSize);
  end;
  cdict^.dictContentSize := dictSize;
  cdict^.dictContentType := dictContentType;

  ZSTD_reset_compressedBlockState(@cdict^.cBlockState);

  { ZSTD_reset_matchState(..., ZSTDcrp_makeClean, ZSTDirp_reset, ZSTD_resetTarget_CDict) }
  if ZSTD_allocateChainTable(params.cParams.strategy, params.useRowMatchFinder,
    (ms^.dedicatedDictSearch <> 0)) then
    chainSize := size_t(1) shl params.cParams.chainLog
  else
    chainSize := 0;
  if TableTooLarge(params.cParams.hashLog, 4) or TableTooLarge(params.cParams.chainLog, 4) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;
  hSize := size_t(1) shl params.cParams.hashLog;
  ZSTD_window_init(ms^.window);
  ms^.hashLog3 := 0;
  ms^.lazySkipping := 0;
  ZSTD_invalidateMatchState(ms);
  failed := False;
  ms^.hashTable := ReserveTable(cdict^.bufHash, hSize * 4, True, failed);
  ms^.chainTable := ReserveTable(cdict^.bufChain, chainSize * 4, True, failed);
  ms^.hashTable3 := nil;
  if ZSTD_rowMatchFinderUsed(params.cParams.strategy, params.useRowMatchFinder) then
  begin
    ms^.tagTable := ReserveTable(cdict^.bufTag, hSize, True, failed);
    ms^.hashSalt := 0;
    ms^.rowHashLog := params.cParams.hashLog - BoundedU32(4, params.cParams.searchLog, 6);
  end;
  if failed then
  begin
    Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;
  ms^.cParams := params.cParams;

  params.compressionLevel := ZSTD_CLEVEL_DEFAULT;
  params.fParams.contentSizeFlag := 1;
  dictID := ZSTD_compress_insertDictionary(@cdict^.cBlockState, ms, nil, params, cdict^.dictContent,
    cdict^.dictContentSize, dictContentType, ZSTD_dtlm_full, ZSTD_tfp_forCDict);
  if FwdErr(Result, dictID) then Exit;
  cdict^.dictID := U32(dictID);
  Result := 0;
end;

function ZSTD_createCDict_advanced2(dict: Pointer; dictSize: size_t; dictLoadMethod,
  dictContentType: Integer; const originalCctxParams: TZSTD_CCtx_params): PZSTD_CDict;
var
  cctxParams: TZSTD_CCtx_params;
  cParams: TZSTD_compressionParameters;
  cdict: PZSTD_CDict;
begin
  cctxParams := originalCctxParams;
  { dedicated dictionary search is not implemented: behave as if unsupported }
  cctxParams.enableDedicatedDictSearch := 0;
  cParams := ZSTD_getCParamsFromCCtxParams(cctxParams, ZSTD_CONTENTSIZE_UNKNOWN, dictSize, ZSTD_cpm_createCDict);
  cctxParams.cParams := cParams;
  cctxParams.useRowMatchFinder := ZSTD_resolveRowMatchFinderMode(cctxParams.useRowMatchFinder, cParams);

  cdict := ZAlloc(SizeOf(TZSTD_CDict));
  Result := nil;
  if cdict = nil then
    Exit;
  FillChar(cdict^, SizeOf(TZSTD_CDict), 0);
  cdict^.compressionLevel := ZSTD_NO_CLEVEL;
  cdict^.useRowMatchFinder := cctxParams.useRowMatchFinder;
  if ERR_isError(ZSTD_initCDict_internal(cdict, dict, dictSize, dictLoadMethod, dictContentType, cctxParams)) then
  begin
    ZSTD_freeCDict(cdict);
    Exit;
  end;
  Result := cdict;
end;

function ZSTD_createCDict_advanced(dictBuffer: Pointer; dictSize: size_t; dictLoadMethod,
  dictContentType: Integer; const cParams: TZSTD_compressionParameters): PZSTD_CDict;
var
  cctxParams: TZSTD_CCtx_params;
begin
  ZSTD_CCtxParams_init(cctxParams, 0);
  cctxParams.cParams := cParams;
  Result := ZSTD_createCDict_advanced2(dictBuffer, dictSize, dictLoadMethod, dictContentType, cctxParams);
end;

function ZSTD_createCDict(dict: Pointer; dictSize: size_t; compressionLevel: Integer): PZSTD_CDict;
var
  cParams: TZSTD_compressionParameters;
begin
  cParams := ZSTD_getCParams_internal(compressionLevel, ZSTD_CONTENTSIZE_UNKNOWN, dictSize, ZSTD_cpm_createCDict);
  Result := ZSTD_createCDict_advanced(dict, dictSize, ZSTD_dlm_byCopy, ZSTD_dct_auto, cParams);
  if Result <> nil then
    if compressionLevel = 0 then
      Result^.compressionLevel := ZSTD_CLEVEL_DEFAULT
    else
      Result^.compressionLevel := compressionLevel;
end;

function ZSTD_createCDict_byReference(dict: Pointer; dictSize: size_t; compressionLevel: Integer): PZSTD_CDict;
var
  cParams: TZSTD_compressionParameters;
begin
  cParams := ZSTD_getCParams_internal(compressionLevel, ZSTD_CONTENTSIZE_UNKNOWN, dictSize, ZSTD_cpm_createCDict);
  Result := ZSTD_createCDict_advanced(dict, dictSize, ZSTD_dlm_byRef, ZSTD_dct_auto, cParams);
  if Result <> nil then
    if compressionLevel = 0 then
      Result^.compressionLevel := ZSTD_CLEVEL_DEFAULT
    else
      Result^.compressionLevel := compressionLevel;
end;

function ZSTD_getCParamsFromCDict(cdict: PZSTD_CDict): TZSTD_compressionParameters;
begin
  Result := cdict^.matchState.cParams;
end;

function ZSTD_getDictID_fromCDict(cdict: PZSTD_CDict): U32;
begin
  if cdict = nil then
    Result := 0
  else
    Result := cdict^.dictID;
end;

function ZSTD_compressBegin_usingCDict_internal(cctx: PZSTD_CCtx; cdict: PZSTD_CDict;
  const fParams: TZSTD_frameParameters; pledgedSrcSize: UInt64): size_t;
var
  cctxParams: TZSTD_CCtx_params;
  params: TZSTD_parameters;
  limitedSrcSize, limitedSrcLog: U32;
begin
  if cdict = nil then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dictionary_wrong);
    Exit;
  end;
  params.fParams := fParams;
  if (pledgedSrcSize < ZSTD_USE_CDICT_PARAMS_SRCSIZE_CUTOFF) or
     (pledgedSrcSize < UInt64(cdict^.dictContentSize) * ZSTD_USE_CDICT_PARAMS_DICTSIZE_MULTIPLIER) or
     (pledgedSrcSize = ZSTD_CONTENTSIZE_UNKNOWN) or (cdict^.compressionLevel = 0) then
    params.cParams := ZSTD_getCParamsFromCDict(cdict)
  else
    params.cParams := ZSTD_getCParams(cdict^.compressionLevel, pledgedSrcSize, cdict^.dictContentSize);
  ZSTD_CCtxParams_init_internal(cctxParams, params, cdict^.compressionLevel);
  { Increase window log to fit the entire dictionary and source if the
    source size is known. Limit the increase to 19, which is the
    window log for compression level 1 with the largest source size. }
  if pledgedSrcSize <> ZSTD_CONTENTSIZE_UNKNOWN then
  begin
    if pledgedSrcSize < (1 shl 19) then
      limitedSrcSize := U32(pledgedSrcSize)
    else
      limitedSrcSize := 1 shl 19;
    if limitedSrcSize > 1 then
      limitedSrcLog := ZSTD_highbit32(limitedSrcSize - 1) + 1
    else
      limitedSrcLog := 1;
    cctxParams.cParams.windowLog := MaxU32(cctxParams.cParams.windowLog, limitedSrcLog);
  end;
  Result := ZSTD_compressBegin_internal(cctx, nil, 0, ZSTD_dct_auto, ZSTD_dtlm_fast, cdict, cctxParams,
    pledgedSrcSize, ZSTDb_not_buffered);
end;

function ZSTD_compressBegin_usingCDict(cctx: PZSTD_CCtx; cdict: PZSTD_CDict): size_t;
var
  fParams: TZSTD_frameParameters;
begin
  FillChar(fParams, SizeOf(fParams), 0);
  Result := ZSTD_compressBegin_usingCDict_internal(cctx, cdict, fParams, ZSTD_CONTENTSIZE_UNKNOWN);
end;

function ZSTD_compress_usingCDict_advanced(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t;
  src: Pointer; srcSize: size_t; cdict: PZSTD_CDict; const fParams: TZSTD_frameParameters): size_t;
begin
  if FwdErr(Result, ZSTD_compressBegin_usingCDict_internal(cctx, cdict, fParams, srcSize)) then Exit;
  Result := ZSTD_compressEnd(cctx, dst, dstCapacity, src, srcSize);
end;

function ZSTD_compress_usingCDict(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t; cdict: PZSTD_CDict): size_t;
var
  fParams: TZSTD_frameParameters;
begin
  fParams.contentSizeFlag := 1;
  fParams.checksumFlag := 0;
  fParams.noDictIDFlag := 0;
  Result := ZSTD_compress_usingCDict_advanced(cctx, dst, dstCapacity, src, srcSize, cdict, fParams);
end;

{ ======================================================================
  CCtx dictionary references
  ====================================================================== }

function ZSTD_initLocalDict(cctx: PZSTD_CCtx): size_t;
var
  dl: ^TZSTD_localDict;
begin
  Result := 0;
  dl := @cctx^.localDict;
  if dl^.dict = nil then
    Exit; { no local dictionary }
  if dl^.cdict <> nil then
    Exit; { local dictionary already initialized }
  dl^.cdict := ZSTD_createCDict_advanced2(dl^.dict, dl^.dictSize, ZSTD_dlm_byRef, dl^.dictContentType,
    cctx^.requestedParams);
  if dl^.cdict = nil then
  begin
    Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;
  cctx^.cdict := dl^.cdict;
end;

function ZSTD_CCtx_loadDictionary_advanced(cctx: PZSTD_CCtx; dict: Pointer; dictSize: size_t;
  dictLoadMethod, dictContentType: Integer): size_t;
var
  dictBuffer: Pointer;
begin
  if cctx^.streamStage <> zcss_init then
  begin
    Result := ZSTD_ERROR(ZSTD_error_stage_wrong);
    Exit;
  end;
  ZSTD_clearAllDicts(cctx); { erase any previously set dictionary }
  Result := 0;
  if (dict = nil) or (dictSize = 0) then { no dictionary }
    Exit;
  if dictLoadMethod = ZSTD_dlm_byRef then
    cctx^.localDict.dict := dict
  else
  begin
    dictBuffer := ZAlloc(dictSize);
    if dictBuffer = nil then
    begin
      Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
      Exit;
    end;
    Move(dict^, dictBuffer^, dictSize);
    cctx^.localDict.dictBuffer := dictBuffer;
    cctx^.localDict.dict := dictBuffer;
  end;
  cctx^.localDict.dictSize := dictSize;
  cctx^.localDict.dictContentType := dictContentType;
end;

function ZSTD_CCtx_loadDictionary_byReference(cctx: PZSTD_CCtx; dict: Pointer; dictSize: size_t): size_t;
begin
  Result := ZSTD_CCtx_loadDictionary_advanced(cctx, dict, dictSize, ZSTD_dlm_byRef, ZSTD_dct_auto);
end;

function ZSTD_CCtx_loadDictionary(cctx: PZSTD_CCtx; dict: Pointer; dictSize: size_t): size_t;
begin
  Result := ZSTD_CCtx_loadDictionary_advanced(cctx, dict, dictSize, ZSTD_dlm_byCopy, ZSTD_dct_auto);
end;

function ZSTD_CCtx_refCDict(cctx: PZSTD_CCtx; cdict: PZSTD_CDict): size_t;
begin
  if cctx^.streamStage <> zcss_init then
  begin
    Result := ZSTD_ERROR(ZSTD_error_stage_wrong);
    Exit;
  end;
  ZSTD_clearAllDicts(cctx);
  cctx^.cdict := cdict;
  Result := 0;
end;

function ZSTD_CCtx_refPrefix_advanced(cctx: PZSTD_CCtx; prefix: Pointer; prefixSize: size_t;
  dictContentType: Integer): size_t;
begin
  if cctx^.streamStage <> zcss_init then
  begin
    Result := ZSTD_ERROR(ZSTD_error_stage_wrong);
    Exit;
  end;
  ZSTD_clearAllDicts(cctx);
  if (prefix <> nil) and (prefixSize > 0) then
  begin
    cctx^.prefixDict.dict := prefix;
    cctx^.prefixDict.dictSize := prefixSize;
    cctx^.prefixDict.dictContentType := dictContentType;
  end;
  Result := 0;
end;

function ZSTD_CCtx_refPrefix(cctx: PZSTD_CCtx; prefix: Pointer; prefixSize: size_t): size_t;
begin
  Result := ZSTD_CCtx_refPrefix_advanced(cctx, prefix, prefixSize, ZSTD_dct_rawContent);
end;

{ ======================================================================
  streaming
  ====================================================================== }

function ZSTD_createCStream: PZSTD_CCtx;
begin
  Result := ZSTD_createCCtx;
end;

function ZSTD_freeCStream(zcs: PZSTD_CCtx): size_t;
begin
  Result := ZSTD_freeCCtx(zcs);
end;

function ZSTD_CStreamInSize: size_t;
begin
  Result := ZSTD_BLOCKSIZE_MAX;
end;

function ZSTD_CStreamOutSize: size_t;
begin
  Result := ZSTD_compressBound(ZSTD_BLOCKSIZE_MAX) + ZSTD_BLOCKHEADERSIZE + 4;
end;

function ZSTD_getCParamMode(cdict: PZSTD_CDict; const params: TZSTD_CCtx_params; pledgedSrcSize: UInt64): Integer;
begin
  if (cdict <> nil) and ZSTD_shouldAttachDict(cdict, params, pledgedSrcSize) then
    Result := ZSTD_cpm_attachDict
  else
    Result := ZSTD_cpm_noAttachDict;
end;

function ZSTD_resetCStream(zcs: PZSTD_CCtx; pss: UInt64): size_t;
var
  pledgedSrcSize: UInt64;
begin
  if pss = 0 then pledgedSrcSize := ZSTD_CONTENTSIZE_UNKNOWN else pledgedSrcSize := pss;
  if FwdErr(Result, ZSTD_CCtx_reset(zcs, ZSTD_reset_session_only)) then Exit;
  Result := ZSTD_CCtx_setPledgedSrcSize(zcs, pledgedSrcSize);
end;

function ZSTD_initCStream_usingCDict(zcs: PZSTD_CCtx; cdict: PZSTD_CDict): size_t;
begin
  if FwdErr(Result, ZSTD_CCtx_reset(zcs, ZSTD_reset_session_only)) then Exit;
  Result := ZSTD_CCtx_refCDict(zcs, cdict);
end;

function ZSTD_initCStream_advanced(zcs: PZSTD_CCtx; dict: Pointer; dictSize: size_t;
  const params: TZSTD_parameters; pss: UInt64): size_t;
var
  pledgedSrcSize: UInt64;
begin
  if (pss = 0) and (params.fParams.contentSizeFlag = 0) then
    pledgedSrcSize := ZSTD_CONTENTSIZE_UNKNOWN
  else
    pledgedSrcSize := pss;
  if FwdErr(Result, ZSTD_CCtx_reset(zcs, ZSTD_reset_session_only)) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setPledgedSrcSize(zcs, pledgedSrcSize)) then Exit;
  if FwdErr(Result, ZSTD_checkCParams(params.cParams)) then Exit;
  ZSTD_CCtxParams_setZstdParams(zcs^.requestedParams, params);
  Result := ZSTD_CCtx_loadDictionary(zcs, dict, dictSize);
end;

function ZSTD_initCStream_usingDict(zcs: PZSTD_CCtx; dict: Pointer; dictSize: size_t;
  compressionLevel: Integer): size_t;
begin
  if FwdErr(Result, ZSTD_CCtx_reset(zcs, ZSTD_reset_session_only)) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setParameter(zcs, ZSTD_c_compressionLevel, compressionLevel)) then Exit;
  Result := ZSTD_CCtx_loadDictionary(zcs, dict, dictSize);
end;

function ZSTD_initCStream_srcSize(zcs: PZSTD_CCtx; compressionLevel: Integer; pss: UInt64): size_t;
var
  pledgedSrcSize: UInt64;
begin
  if pss = 0 then pledgedSrcSize := ZSTD_CONTENTSIZE_UNKNOWN else pledgedSrcSize := pss;
  if FwdErr(Result, ZSTD_CCtx_reset(zcs, ZSTD_reset_session_only)) then Exit;
  if FwdErr(Result, ZSTD_CCtx_refCDict(zcs, nil)) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setParameter(zcs, ZSTD_c_compressionLevel, compressionLevel)) then Exit;
  Result := ZSTD_CCtx_setPledgedSrcSize(zcs, pledgedSrcSize);
end;

function ZSTD_initCStream(zcs: PZSTD_CCtx; compressionLevel: Integer): size_t;
begin
  if FwdErr(Result, ZSTD_CCtx_reset(zcs, ZSTD_reset_session_only)) then Exit;
  if FwdErr(Result, ZSTD_CCtx_refCDict(zcs, nil)) then Exit;
  if FwdErr(Result, ZSTD_CCtx_setParameter(zcs, ZSTD_c_compressionLevel, compressionLevel)) then Exit;
  Result := 0;
end;

function ZSTD_nextInputSizeHint(cctx: PZSTD_CCtx): size_t;
begin
  if cctx^.appliedParams.inBufferMode = ZSTD_bm_stable then
  begin
    Result := cctx^.blockSizeMax - cctx^.stableIn_notConsumed;
    Exit;
  end;
  Result := cctx^.inBuffTarget - cctx^.inBuffPos;
  if Result = 0 then
    Result := cctx^.blockSizeMax;
end;

function ZSTD_compressStream_generic(zcs: PZSTD_CCtx; var output: TZSTD_outBuffer; var input: TZSTD_inBuffer;
  flushMode: Integer): size_t;
var
  istart, iend, ip, ostart, oend, op: PByte;
  someMoreWork, inputBuffered: Boolean;
  cSize, toLoad, loaded, oSize, iSize, toFlush, flushed: size_t;
  cDst: PByte;
  lastBlock: Boolean;
begin
  istart := input.src;
  if istart <> nil then iend := istart + input.size else iend := istart;
  if istart <> nil then ip := istart + input.pos else ip := istart;
  ostart := output.dst;
  if ostart <> nil then oend := ostart + output.size else oend := ostart;
  if ostart <> nil then op := ostart + output.pos else op := ostart;
  someMoreWork := True;

  if zcs^.appliedParams.inBufferMode = ZSTD_bm_stable then
  begin
    Dec(input.pos, zcs^.stableIn_notConsumed);
    if ip <> nil then Dec(ip, zcs^.stableIn_notConsumed);
    zcs^.stableIn_notConsumed := 0;
  end;

  while someMoreWork do
  begin
    case zcs^.streamStage of
      zcss_init:
        begin
          Result := ZSTD_ERROR(ZSTD_error_init_missing);
          Exit;
        end;

      zcss_load:
        begin
          if (flushMode = ZSTD_e_end) and
             ((size_t(oend - op) >= ZSTD_compressBound(size_t(iend - ip))) or
              (zcs^.appliedParams.outBufferMode = ZSTD_bm_stable)) and
             (zcs^.inBuffPos = 0) then
          begin
            { shortcut to compression pass directly into output buffer }
            cSize := ZSTD_compressEnd(zcs, op, size_t(oend - op), ip, size_t(iend - ip));
            if FwdErr(Result, cSize) then Exit;
            ip := iend;
            Inc(op, cSize);
            zcs^.frameEnded := 1;
            ZSTD_CCtx_reset(zcs, ZSTD_reset_session_only);
            someMoreWork := False;
            Break;
          end;
          { complete loading into inBuffer in buffered mode }
          if zcs^.appliedParams.inBufferMode = ZSTD_bm_buffered then
          begin
            toLoad := zcs^.inBuffTarget - zcs^.inBuffPos;
            loaded := ZSTD_limitCopy(zcs^.inBuff + zcs^.inBuffPos, toLoad, ip, size_t(iend - ip));
            Inc(zcs^.inBuffPos, loaded);
            if ip <> nil then Inc(ip, loaded);
            if (flushMode = ZSTD_e_continue) and (zcs^.inBuffPos < zcs^.inBuffTarget) then
            begin
              { not enough input to fill full block : stop here }
              someMoreWork := False;
              Break;
            end;
            if (flushMode = ZSTD_e_flush) and (zcs^.inBuffPos = zcs^.inToCompress) then
            begin
              { empty }
              someMoreWork := False;
              Break;
            end;
          end
          else
          begin
            if (flushMode = ZSTD_e_continue) and (size_t(iend - ip) < zcs^.blockSizeMax) then
            begin
              { can't compress a full block : stop here }
              zcs^.stableIn_notConsumed := size_t(iend - ip);
              ip := iend; { pretend to have consumed input }
              someMoreWork := False;
              Break;
            end;
            if (flushMode = ZSTD_e_flush) and (ip = iend) then
            begin
              { empty }
              someMoreWork := False;
              Break;
            end;
          end;
          { compress current block (note : this stage cannot be stopped in the middle) }
          inputBuffered := zcs^.appliedParams.inBufferMode = ZSTD_bm_buffered;
          oSize := size_t(oend - op);
          if inputBuffered then
            iSize := zcs^.inBuffPos - zcs^.inToCompress
          else
            iSize := MinSz(size_t(iend - ip), zcs^.blockSizeMax);
          if (oSize >= ZSTD_compressBound(iSize)) or (zcs^.appliedParams.outBufferMode = ZSTD_bm_stable) then
            cDst := op { compress into output buffer, to skip flush stage }
          else
          begin
            cDst := zcs^.outBuff;
            oSize := zcs^.outBuffSize;
          end;
          if inputBuffered then
          begin
            lastBlock := (flushMode = ZSTD_e_end) and (ip = iend);
            if lastBlock then
              cSize := ZSTD_compressEnd(zcs, cDst, oSize, zcs^.inBuff + zcs^.inToCompress, iSize)
            else
              cSize := ZSTD_compressContinue(zcs, cDst, oSize, zcs^.inBuff + zcs^.inToCompress, iSize);
            if FwdErr(Result, cSize) then Exit;
            zcs^.frameEnded := Ord(lastBlock);
            { prepare next block }
            zcs^.inBuffTarget := zcs^.inBuffPos + zcs^.blockSizeMax;
            if zcs^.inBuffTarget > zcs^.inBuffSize then
            begin
              zcs^.inBuffPos := 0;
              zcs^.inBuffTarget := zcs^.blockSizeMax;
            end;
            if not lastBlock then
              zcs^.inToCompress := zcs^.inBuffPos;
          end
          else
          begin
            lastBlock := (flushMode = ZSTD_e_end) and (ip + iSize = iend);
            if lastBlock then
              cSize := ZSTD_compressEnd(zcs, cDst, oSize, ip, iSize)
            else
              cSize := ZSTD_compressContinue(zcs, cDst, oSize, ip, iSize);
            { Consume the input prior to error checking to mirror buffered mode. }
            if ip <> nil then Inc(ip, iSize);
            if FwdErr(Result, cSize) then Exit;
            zcs^.frameEnded := Ord(lastBlock);
          end;
          if cDst = op then
          begin
            { no need to flush }
            Inc(op, cSize);
            if zcs^.frameEnded <> 0 then
            begin
              someMoreWork := False;
              ZSTD_CCtx_reset(zcs, ZSTD_reset_session_only);
            end;
            Continue;
          end;
          zcs^.outBuffContentSize := cSize;
          zcs^.outBuffFlushedSize := 0;
          zcs^.streamStage := zcss_flush; { pass-through to flush stage }

          { fall through to flush }
          toFlush := zcs^.outBuffContentSize - zcs^.outBuffFlushedSize;
          flushed := ZSTD_limitCopy(op, size_t(oend - op), zcs^.outBuff + zcs^.outBuffFlushedSize, toFlush);
          if flushed <> 0 then
            Inc(op, flushed);
          Inc(zcs^.outBuffFlushedSize, flushed);
          if toFlush <> flushed then
          begin
            { flush not fully completed, presumably because dst is too small }
            someMoreWork := False;
            Break;
          end;
          zcs^.outBuffContentSize := 0;
          zcs^.outBuffFlushedSize := 0;
          if zcs^.frameEnded <> 0 then
          begin
            someMoreWork := False;
            ZSTD_CCtx_reset(zcs, ZSTD_reset_session_only);
            Break;
          end;
          zcs^.streamStage := zcss_load;
        end;

      zcss_flush:
        begin
          toFlush := zcs^.outBuffContentSize - zcs^.outBuffFlushedSize;
          flushed := ZSTD_limitCopy(op, size_t(oend - op), zcs^.outBuff + zcs^.outBuffFlushedSize, toFlush);
          if flushed <> 0 then
            Inc(op, flushed);
          Inc(zcs^.outBuffFlushedSize, flushed);
          if toFlush <> flushed then
          begin
            someMoreWork := False;
            Break;
          end;
          zcs^.outBuffContentSize := 0;
          zcs^.outBuffFlushedSize := 0;
          if zcs^.frameEnded <> 0 then
          begin
            someMoreWork := False;
            ZSTD_CCtx_reset(zcs, ZSTD_reset_session_only);
            Break;
          end;
          zcs^.streamStage := zcss_load;
        end;
    else
      begin
        Result := ZSTD_ERROR(ZSTD_error_GENERIC);
        Exit;
      end;
    end;
  end;

  input.pos := size_t(ip - istart);
  output.pos := size_t(op - ostart);
  if zcs^.frameEnded <> 0 then
    Result := 0
  else
    Result := ZSTD_nextInputSizeHint(zcs);
end;

function ZSTD_compressStream(zcs: PZSTD_CCtx; var output: TZSTD_outBuffer; var input: TZSTD_inBuffer): size_t;
begin
  if FwdErr(Result, ZSTD_compressStream2(zcs, output, input, ZSTD_e_continue)) then Exit;
{$IFNDEF ZSTD_NO_MULTITHREAD}
  if zcs^.appliedParams.nbWorkers >= 1 then
  begin
    Result := ZSTDMT_nextInputSizeHint(zcs^.mtctx);
    Exit;
  end;
{$ENDIF}
  Result := ZSTD_nextInputSizeHint(zcs);
end;

function ZSTD_getFrameProgression(cctx: PZSTD_CCtx): TZSTD_frameProgression;
var
  buffered: size_t;
begin
{$IFNDEF ZSTD_NO_MULTITHREAD}
  if cctx^.appliedParams.nbWorkers > 0 then
  begin
    Result := ZSTDMT_getFrameProgression(cctx^.mtctx);
    Exit;
  end;
{$ENDIF}
  if cctx^.inBuff = nil then buffered := 0 else buffered := cctx^.inBuffPos - cctx^.inToCompress;
  Result.ingested := cctx^.consumedSrcSize + buffered;
  Result.consumed := cctx^.consumedSrcSize;
  Result.produced := cctx^.producedCSize;
  Result.flushed := cctx^.producedCSize; { simplified; some data might still be left within streaming output buffer }
  Result.currentJobID := 0;
  Result.nbActiveWorkers := 0;
end;

{ ZSTD_toFlushNow()
  Only useful for multithreading scenarios currently (nbWorkers >= 1). }
function ZSTD_toFlushNow(cctx: PZSTD_CCtx): size_t;
begin
{$IFNDEF ZSTD_NO_MULTITHREAD}
  if cctx^.appliedParams.nbWorkers > 0 then
  begin
    Result := ZSTDMT_toFlushNow(cctx^.mtctx);
    Exit;
  end;
{$ENDIF}
  Result := 0; { over-simplification; could also check if context is currently running in streaming mode,
                 and in which case, report how many bytes are left to be flushed within output buffer }
end;

function ZSTD_CCtx_refThreadPool(cctx: PZSTD_CCtx; pool: Pointer): size_t;
begin
  if cctx^.streamStage <> zcss_init then
  begin
    Result := ZSTD_ERROR(ZSTD_error_stage_wrong); { Can't ref a pool when ctx not in init stage. }
    Exit;
  end;
  cctx^.pool := pool;
  Result := 0;
end;

procedure ZSTD_setBufferExpectations(cctx: PZSTD_CCtx; const output: TZSTD_outBuffer; const input: TZSTD_inBuffer);
begin
  if cctx^.appliedParams.inBufferMode = ZSTD_bm_stable then
    cctx^.expectedInBuffer := input;
  if cctx^.appliedParams.outBufferMode = ZSTD_bm_stable then
    cctx^.expectedOutBufferSize := output.size - output.pos;
end;

function ZSTD_checkBufferStability(cctx: PZSTD_CCtx; const output: TZSTD_outBuffer;
  const input: TZSTD_inBuffer): size_t;
begin
  Result := 0;
  if cctx^.appliedParams.inBufferMode = ZSTD_bm_stable then
    if (cctx^.expectedInBuffer.src <> input.src) or (cctx^.expectedInBuffer.pos <> input.pos) then
    begin
      Result := ZSTD_ERROR(ZSTD_error_stabilityCondition_notRespected);
      Exit;
    end;
  if cctx^.appliedParams.outBufferMode = ZSTD_bm_stable then
    if cctx^.expectedOutBufferSize <> output.size - output.pos then
      Result := ZSTD_ERROR(ZSTD_error_stabilityCondition_notRespected);
end;

function ZSTD_CCtx_init_compressStream2(cctx: PZSTD_CCtx; endOp: Integer; inSize: size_t): size_t;
var
  params: TZSTD_CCtx_params;
  prefixDict: TZSTD_prefixDict;
  dictSize: size_t;
  mode: Integer;
  pledgedSrcSize: UInt64;
begin
  params := cctx^.requestedParams;
  prefixDict := cctx^.prefixDict;
  if FwdErr(Result, ZSTD_initLocalDict(cctx)) then Exit; { Init the local dict if present. }
  FillChar(cctx^.prefixDict, SizeOf(cctx^.prefixDict), 0); { single usage }
  if (cctx^.cdict <> nil) and (cctx^.localDict.cdict = nil) then
    { Let the cdict's compression level take priority over the requested params. }
    params.compressionLevel := cctx^.cdict^.compressionLevel;
  if endOp = ZSTD_e_end then
    cctx^.pledgedSrcSizePlusOne := inSize + 1; { auto-determine pledgedSrcSize }

  if prefixDict.dict <> nil then
    dictSize := prefixDict.dictSize
  else if cctx^.cdict <> nil then
    dictSize := cctx^.cdict^.dictContentSize
  else
    dictSize := 0;
  mode := ZSTD_getCParamMode(cctx^.cdict, params, cctx^.pledgedSrcSizePlusOne - 1);
  params.cParams := ZSTD_getCParamsFromCCtxParams(params, cctx^.pledgedSrcSizePlusOne - 1, dictSize, mode);

  params.postBlockSplitter := ZSTD_resolveBlockSplitterMode(params.postBlockSplitter, params.cParams);
  params.ldmParams.enableLdm := ZSTD_resolveEnableLdm(params.ldmParams.enableLdm, params.cParams);
  params.useRowMatchFinder := ZSTD_resolveRowMatchFinderMode(params.useRowMatchFinder, params.cParams);
  params.maxBlockSize := ZSTD_resolveMaxBlockSize(params.maxBlockSize);
  params.searchForExternalRepcodes := ZSTD_resolveExternalRepcodeSearch(params.searchForExternalRepcodes,
    params.compressionLevel);

{$IFNDEF ZSTD_NO_MULTITHREAD}
  if cctx^.pledgedSrcSizePlusOne - 1 <= ZSTDMT_JOBSIZE_MIN then
    params.nbWorkers := 0; { do not invoke multi-threading when src size is too small }
  if params.nbWorkers > 0 then
  begin
    { mt context creation }
    if cctx^.mtctx = nil then
    begin
      cctx^.mtctx := ZSTDMT_createCCtx_advanced(U32(params.nbWorkers), cctx^.pool);
      if cctx^.mtctx = nil then
      begin
        Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
        Exit;
      end;
    end;
    { mt compression }
    if FwdErr(Result, ZSTDMT_initCStream_internal(cctx^.mtctx, prefixDict.dict, prefixDict.dictSize,
      prefixDict.dictContentType, cctx^.cdict, params, cctx^.pledgedSrcSizePlusOne - 1)) then Exit;
    if cctx^.cdict <> nil then cctx^.dictID := cctx^.cdict^.dictID else cctx^.dictID := 0;
    if cctx^.cdict <> nil then
      cctx^.dictContentSize := cctx^.cdict^.dictContentSize
    else
      cctx^.dictContentSize := prefixDict.dictSize;
    cctx^.consumedSrcSize := 0;
    cctx^.producedCSize := 0;
    cctx^.streamStage := zcss_load;
    cctx^.appliedParams := params;
    Result := 0;
    Exit;
  end;
{$ENDIF}

  pledgedSrcSize := cctx^.pledgedSrcSizePlusOne - 1;
  if FwdErr(Result, ZSTD_compressBegin_internal(cctx, prefixDict.dict, prefixDict.dictSize,
    prefixDict.dictContentType, ZSTD_dtlm_fast, cctx^.cdict, params, pledgedSrcSize, ZSTDb_buffered)) then Exit;
  cctx^.inToCompress := 0;
  cctx^.inBuffPos := 0;
  if cctx^.appliedParams.inBufferMode = ZSTD_bm_buffered then
    { for small input: avoid automatic flush on reaching end of block, since
      it would require to add a 3-bytes null block to end frame }
    cctx^.inBuffTarget := cctx^.blockSizeMax + Ord(UInt64(cctx^.blockSizeMax) = pledgedSrcSize)
  else
    cctx^.inBuffTarget := 0;
  cctx^.outBuffContentSize := 0;
  cctx^.outBuffFlushedSize := 0;
  cctx^.streamStage := zcss_load;
  cctx^.frameEnded := 0;
  Result := 0;
end;

function ZSTD_compressStream2(cctx: PZSTD_CCtx; var output: TZSTD_outBuffer; var input: TZSTD_inBuffer;
  endOp: Integer): size_t;
var
  inputSize, totalInputSize: size_t;
{$IFNDEF ZSTD_NO_MULTITHREAD}
  flushMin, ipos, opos: size_t;
{$ENDIF}
begin
  { check conditions }
  if output.pos > output.size then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  if input.pos > input.size then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  if U32(endOp) > U32(ZSTD_e_end) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_parameter_outOfBound);
    Exit;
  end;

  { transparent initialization stage }
  if cctx^.streamStage = zcss_init then
  begin
    inputSize := input.size - input.pos; { no obligation to start from pos==0 }
    totalInputSize := inputSize + cctx^.stableIn_notConsumed;
    if (cctx^.requestedParams.inBufferMode = ZSTD_bm_stable) and (endOp = ZSTD_e_continue) and
       (totalInputSize < ZSTD_BLOCKSIZE_MAX) then
    begin
      if cctx^.stableIn_notConsumed <> 0 then
      begin
        { not the first time }
        { check stable source guarantees }
        if input.src <> cctx^.expectedInBuffer.src then
        begin
          Result := ZSTD_ERROR(ZSTD_error_stabilityCondition_notRespected);
          Exit;
        end;
        if input.pos <> cctx^.expectedInBuffer.size then
        begin
          Result := ZSTD_ERROR(ZSTD_error_stabilityCondition_notRespected);
          Exit;
        end;
      end;
      { pretend input was consumed, to give a sense forward progress }
      input.pos := input.size;
      { save stable inBuffer, for later control, and flush/end }
      cctx^.expectedInBuffer := input;
      { but actually input wasn't consumed, so keep track of position from where compression shall resume }
      Inc(cctx^.stableIn_notConsumed, inputSize);
      { don't initialize yet, wait for the first block of flush() order, for better parameters adaptation }
      if cctx^.requestedParams.format = ZSTD_f_zstd1 then
        Result := ZSTD_FRAMEHEADERSIZE_MIN
      else
        Result := 2;
      Exit;
    end;
    if FwdErr(Result, ZSTD_CCtx_init_compressStream2(cctx, endOp, totalInputSize)) then Exit;
    ZSTD_setBufferExpectations(cctx, output, input); { Set initial buffer expectations now that we've initialized }
  end;
  { end of transparent initialization stage }

  if FwdErr(Result, ZSTD_checkBufferStability(cctx, output, input)) then Exit;
{$IFNDEF ZSTD_NO_MULTITHREAD}
  { compression stage }
  if cctx^.appliedParams.nbWorkers > 0 then
  begin
    if cctx^.cParamsChanged <> 0 then
    begin
      ZSTDMT_updateCParams_whileCompressing(cctx^.mtctx, cctx^.requestedParams);
      cctx^.cParamsChanged := 0;
    end;
    if cctx^.stableIn_notConsumed <> 0 then
    begin
      { some early data was skipped - make it available for consumption }
      Dec(input.pos, cctx^.stableIn_notConsumed);
      cctx^.stableIn_notConsumed := 0;
    end;
    while True do
    begin
      ipos := input.pos;
      opos := output.pos;
      flushMin := ZSTDMT_compressStream_generic(cctx^.mtctx, output, input, endOp);
      Inc(cctx^.consumedSrcSize, UInt64(input.pos - ipos));
      Inc(cctx^.producedCSize, UInt64(output.pos - opos));
      if ERR_isError(flushMin) or ((endOp = ZSTD_e_end) and (flushMin = 0)) then
        { compression completed (or error) }
        ZSTD_CCtx_reset(cctx, ZSTD_reset_session_only);
      if FwdErr(Result, flushMin) then Exit;

      if endOp = ZSTD_e_continue then
      begin
        { We only require some progress with ZSTD_e_continue, not maximal progress.
          We're done if we've consumed or produced any bytes, or either buffer is
          full. }
        if (input.pos <> ipos) or (output.pos <> opos) or (input.pos = input.size) or
           (output.pos = output.size) then
          Break;
      end
      else
      begin
        { We require maximal progress. We're done when the flush is complete or the
          output buffer is full. }
        if (flushMin = 0) or (output.pos = output.size) then
          Break;
      end;
    end;
    { Either we don't require maximum forward progress, we've finished the
      flush, or we are out of output space. }
    ZSTD_setBufferExpectations(cctx, output, input);
    Result := flushMin;
    Exit;
  end;
{$ENDIF}
  if FwdErr(Result, ZSTD_compressStream_generic(cctx, output, input, endOp)) then Exit;
  ZSTD_setBufferExpectations(cctx, output, input);
  Result := cctx^.outBuffContentSize - cctx^.outBuffFlushedSize; { remaining to flush }
end;

function ZSTD_compressStream2_simpleArgs(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t;
  var dstPos: size_t; src: Pointer; srcSize: size_t; var srcPos: size_t; endOp: Integer): size_t;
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
  Result := ZSTD_compressStream2(cctx, output, input, endOp);
  dstPos := output.pos;
  srcPos := input.pos;
end;

function ZSTD_compress2(cctx: PZSTD_CCtx; dst: Pointer; dstCapacity: size_t; src: Pointer;
  srcSize: size_t): size_t;
var
  originalInBufferMode, originalOutBufferMode: Integer;
  oPos, iPos, res: size_t;
begin
  originalInBufferMode := cctx^.requestedParams.inBufferMode;
  originalOutBufferMode := cctx^.requestedParams.outBufferMode;
  ZSTD_CCtx_reset(cctx, ZSTD_reset_session_only);
  cctx^.requestedParams.inBufferMode := ZSTD_bm_stable;
  cctx^.requestedParams.outBufferMode := ZSTD_bm_stable;
  oPos := 0;
  iPos := 0;
  res := ZSTD_compressStream2_simpleArgs(cctx, dst, dstCapacity, oPos, src, srcSize, iPos, ZSTD_e_end);
  { Reset to the original values. }
  cctx^.requestedParams.inBufferMode := originalInBufferMode;
  cctx^.requestedParams.outBufferMode := originalOutBufferMode;
  if FwdErr(Result, res) then Exit;
  if res <> 0 then
  begin
    { compression not completed, due to lack of output space }
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  Result := oPos;
end;

function inBuffer_forEndFlush(zcs: PZSTD_CCtx): TZSTD_inBuffer;
begin
  if zcs^.appliedParams.inBufferMode = ZSTD_bm_stable then
    Result := zcs^.expectedInBuffer
  else
  begin
    Result.src := nil;
    Result.size := 0;
    Result.pos := 0;
  end;
end;

function ZSTD_flushStream(zcs: PZSTD_CCtx; var output: TZSTD_outBuffer): size_t;
var
  input: TZSTD_inBuffer;
begin
  input := inBuffer_forEndFlush(zcs);
  input.size := input.pos; { do not ingest more input during flush }
  Result := ZSTD_compressStream2(zcs, output, input, ZSTD_e_flush);
end;

function ZSTD_endStream(zcs: PZSTD_CCtx; var output: TZSTD_outBuffer): size_t;
var
  input: TZSTD_inBuffer;
  remainingToFlush, lastBlockSize, checksumSize: size_t;
begin
  input := inBuffer_forEndFlush(zcs);
  remainingToFlush := ZSTD_compressStream2(zcs, output, input, ZSTD_e_end);
  if FwdErr(Result, remainingToFlush) then Exit;
  if zcs^.appliedParams.nbWorkers > 0 then
  begin
    Result := remainingToFlush; { minimal estimation }
    Exit;
  end;
  { single thread mode : attempt to calculate remaining to flush more precisely }
  if zcs^.frameEnded <> 0 then lastBlockSize := 0 else lastBlockSize := ZSTD_BLOCKHEADERSIZE;
  if zcs^.frameEnded <> 0 then
    checksumSize := 0
  else
    checksumSize := size_t(zcs^.appliedParams.fParams.checksumFlag * 4);
  Result := remainingToFlush + lastBlockSize + checksumSize;
end;

end.
