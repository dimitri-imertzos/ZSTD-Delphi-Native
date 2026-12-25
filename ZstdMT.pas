{ ZstdMT.pas - Pure Pascal port of zstd 1.5.7 lib/compress/zstdmt_compress.c
  (multithreaded compression, used when ZSTD_c_nbWorkers >= 1).

  Copyright (c) Meta Platforms, Inc. and affiliates (original C code, BSD).
  Pascal translation for Delphi (XE2+) and Free Pascal (Delphi mode).

  The input is cut into jobs. Each job is compressed by a worker thread with
  its own ZSTD_CCtx; the end of the previous job is loaded as a raw-content
  prefix ("overlap"). Long distance matching and the checksum are computed
  serially, in job order. The result is byte-identical to the C library for
  the same parameters and the same sequence of API calls. }
unit ZstdMT;

{$I ZstdDefines.inc}

interface

{$IFNDEF ZSTD_NO_MULTITHREAD}

uses
  ZstdCommon, ZstdCompressInternal, ZstdThreading, ZstdCompress;

const
{$IFDEF CPU64BITS}
  ZSTDMT_JOBLOG_MAX = 30;
{$ELSE}
  ZSTDMT_JOBLOG_MAX = 29;
{$ENDIF}

type
  PZSTDMT_CCtx = Pointer;

function ZSTDMT_createCCtx_advanced(nbWorkers: U32; pool: PZSTD_threadPool): PZSTDMT_CCtx;
function ZSTDMT_freeCCtx(mtctx: PZSTDMT_CCtx): size_t;
function ZSTDMT_sizeof_CCtx(mtctx: PZSTDMT_CCtx): size_t;
function ZSTDMT_initCStream_internal(mtctx: PZSTDMT_CCtx; dict: Pointer; dictSize: size_t;
  dictContentType: Integer; cdict: PZSTD_CDict; params: TZSTD_CCtx_params;
  pledgedSrcSize: UInt64): size_t;
function ZSTDMT_compressStream_generic(mtctx: PZSTDMT_CCtx; var output: TZSTD_outBuffer;
  var input: TZSTD_inBuffer; endOp: Integer): size_t;
procedure ZSTDMT_updateCParams_whileCompressing(mtctx: PZSTDMT_CCtx; const cctxParams: TZSTD_CCtx_params);
function ZSTDMT_getFrameProgression(mtctx: PZSTDMT_CCtx): TZSTD_frameProgression;
function ZSTDMT_toFlushNow(mtctx: PZSTDMT_CCtx): size_t;
function ZSTDMT_nextInputSizeHint(mtctx: PZSTDMT_CCtx): size_t;

{$ENDIF ZSTD_NO_MULTITHREAD}

implementation

{$IFNDEF ZSTD_NO_MULTITHREAD}

uses
  ZstdLdm;

{ ===== buffer pool ===== }

type
  TZMT_Buffer = record
    start: Pointer;
    capacity: size_t;
  end;
  PZMT_Buffer = ^TZMT_Buffer;

  PZSTDMT_bufferPool = ^TZSTDMT_bufferPool;
  TZSTDMT_bufferPool = record
    poolMutex: TZSTD_pthread_mutex;
    bufferSize: size_t;
    totalBuffers: Cardinal;
    nbBuffers: Cardinal;
    buffers: PZMT_Buffer;
  end;
  PZSTDMT_seqPool = PZSTDMT_bufferPool;

const
  g_nullBuffer: TZMT_Buffer = (start: nil; capacity: 0);

procedure ZSTDMT_freeBufferPool(bufPool: PZSTDMT_bufferPool);
var
  u: Cardinal;
begin
  if bufPool = nil then Exit; { compatibility with free on NULL }
  if bufPool^.buffers <> nil then
  begin
    { note : buffers can't be freed while in use }
    for u := 0 to bufPool^.totalBuffers - 1 do
      if bufPool^.buffers[u].start <> nil then
        FreeMem(bufPool^.buffers[u].start);
    FreeMem(bufPool^.buffers);
  end;
  ZSTD_pthread_mutex_destroy(bufPool^.poolMutex);
  Dispose(bufPool);
end;

function ZSTDMT_createBufferPool(maxNbBuffers: Cardinal): PZSTDMT_bufferPool;
var
  bufPool: PZSTDMT_bufferPool;
begin
  New(bufPool);
  FillChar(bufPool^, SizeOf(TZSTDMT_bufferPool), 0);
  if ZSTD_pthread_mutex_init(bufPool^.poolMutex) <> 0 then
  begin
    Dispose(bufPool);
    Result := nil;
    Exit;
  end;
  bufPool^.buffers := AllocMem(maxNbBuffers * SizeOf(TZMT_Buffer));
  bufPool^.bufferSize := 64 * 1024;
  bufPool^.totalBuffers := maxNbBuffers;
  bufPool^.nbBuffers := 0;
  Result := bufPool;
end;

{ only works at initialization, not during compression }
function ZSTDMT_sizeof_bufferPool(bufPool: PZSTDMT_bufferPool): size_t;
var
  u: Cardinal;
  totalBufferSize: size_t;
begin
  totalBufferSize := 0;
  ZSTD_pthread_mutex_lock(bufPool^.poolMutex);
  for u := 0 to bufPool^.totalBuffers - 1 do
    Inc(totalBufferSize, bufPool^.buffers[u].capacity);
  ZSTD_pthread_mutex_unlock(bufPool^.poolMutex);
  Result := SizeOf(TZSTDMT_bufferPool) + bufPool^.totalBuffers * SizeOf(TZMT_Buffer) + totalBufferSize;
end;

{ ZSTDMT_setBufferSize() :
  all future buffers provided by this buffer pool will have _at least_ this size
  note : it's better for all buffers to have same size,
  as they become freely interchangeable, reducing malloc/free usages and memory fragmentation }
procedure ZSTDMT_setBufferSize(bufPool: PZSTDMT_bufferPool; bSize: size_t);
begin
  ZSTD_pthread_mutex_lock(bufPool^.poolMutex);
  bufPool^.bufferSize := bSize;
  ZSTD_pthread_mutex_unlock(bufPool^.poolMutex);
end;

function ZSTDMT_expandBufferPool(srcBufPool: PZSTDMT_bufferPool; maxNbBuffers: Cardinal): PZSTDMT_bufferPool;
var
  bSize: size_t;
begin
  if srcBufPool = nil then
  begin
    Result := nil;
    Exit;
  end;
  if srcBufPool^.totalBuffers >= maxNbBuffers then { good enough }
  begin
    Result := srcBufPool;
    Exit;
  end;
  { need a larger buffer pool }
  bSize := srcBufPool^.bufferSize; { forward parameters }
  ZSTDMT_freeBufferPool(srcBufPool);
  Result := ZSTDMT_createBufferPool(maxNbBuffers);
  if Result = nil then Exit;
  ZSTDMT_setBufferSize(Result, bSize);
end;

{ ZSTDMT_getBuffer() :
  assumption : bufPool must be valid
  @return : a buffer, with start pointer and size
  note: allocation may fail, in this case, start==NULL and size==0 }
function ZSTDMT_getBuffer(bufPool: PZSTDMT_bufferPool): TZMT_Buffer;
var
  bSize, availBufferSize: size_t;
  buf: TZMT_Buffer;
  start: Pointer;
begin
  bSize := bufPool^.bufferSize;
  ZSTD_pthread_mutex_lock(bufPool^.poolMutex);
  if bufPool^.nbBuffers <> 0 then
  begin
    { try to use an existing buffer }
    Dec(bufPool^.nbBuffers);
    buf := bufPool^.buffers[bufPool^.nbBuffers];
    availBufferSize := buf.capacity;
    bufPool^.buffers[bufPool^.nbBuffers] := g_nullBuffer;
    if (availBufferSize >= bSize) and ((availBufferSize shr 3) <= bSize) then
    begin
      { large enough, but not too much }
      ZSTD_pthread_mutex_unlock(bufPool^.poolMutex);
      Result := buf;
      Exit;
    end;
    { size conditions not respected : scratch this buffer, create new one }
    FreeMem(buf.start);
  end;
  ZSTD_pthread_mutex_unlock(bufPool^.poolMutex);
  { create new buffer }
  try
    GetMem(start, bSize);
  except
    start := nil;
  end;
  Result.start := start;
  if start = nil then Result.capacity := 0 else Result.capacity := bSize;
end;

{ store buffer for later re-use, up to pool capacity }
procedure ZSTDMT_releaseBuffer(bufPool: PZSTDMT_bufferPool; const buf: TZMT_Buffer);
begin
  if buf.start = nil then Exit; { compatible with release on NULL }
  ZSTD_pthread_mutex_lock(bufPool^.poolMutex);
  if bufPool^.nbBuffers < bufPool^.totalBuffers then
  begin
    bufPool^.buffers[bufPool^.nbBuffers] := buf; { stored for later use }
    Inc(bufPool^.nbBuffers);
    ZSTD_pthread_mutex_unlock(bufPool^.poolMutex);
    Exit;
  end;
  ZSTD_pthread_mutex_unlock(bufPool^.poolMutex);
  { Reached bufferPool capacity (note: should not happen) }
  FreeMem(buf.start);
end;

function BUF_POOL_MAX_NB_BUFFERS(nbWorkers: Cardinal): Cardinal;
begin
  { We need 2 output buffers per worker since each dstBuff must be flushed after it is released.
    The 3 additional buffers are as follows:
      1 buffer for input loading
      1 buffer for "next input" when submitting current one
      1 buffer stuck in queue }
  Result := 2 * nbWorkers + 3;
end;

{ After a worker releases its rawSeqStore, it is immediately ready for reuse.
  So we only need one seq buffer per worker. }
function SEQ_POOL_MAX_NB_BUFFERS(nbWorkers: Cardinal): Cardinal;
begin
  Result := nbWorkers;
end;

{ =====   Seq Pool Wrapper   ====== }

function ZSTDMT_sizeof_seqPool(seqPool: PZSTDMT_seqPool): size_t;
begin
  Result := ZSTDMT_sizeof_bufferPool(seqPool);
end;

function bufferToSeq(const buffer: TZMT_Buffer): TRawSeqStore;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.seq := PRawSeq(buffer.start);
  Result.capacity := buffer.capacity div SizeOf(TRawSeq);
end;

function seqToBuffer(const seq: TRawSeqStore): TZMT_Buffer;
begin
  Result.start := seq.seq;
  Result.capacity := seq.capacity * SizeOf(TRawSeq);
end;

function ZSTDMT_getSeq(seqPool: PZSTDMT_seqPool): TRawSeqStore;
begin
  if seqPool^.bufferSize = 0 then
  begin
    FillChar(Result, SizeOf(Result), 0);
    Exit;
  end;
  Result := bufferToSeq(ZSTDMT_getBuffer(seqPool));
end;

procedure ZSTDMT_releaseSeq(seqPool: PZSTDMT_seqPool; const seq: TRawSeqStore);
begin
  ZSTDMT_releaseBuffer(seqPool, seqToBuffer(seq));
end;

procedure ZSTDMT_setNbSeq(seqPool: PZSTDMT_seqPool; nbSeq: size_t);
begin
  ZSTDMT_setBufferSize(seqPool, nbSeq * SizeOf(TRawSeq));
end;

function ZSTDMT_createSeqPool(nbWorkers: Cardinal): PZSTDMT_seqPool;
begin
  Result := ZSTDMT_createBufferPool(SEQ_POOL_MAX_NB_BUFFERS(nbWorkers));
  if Result = nil then Exit;
  ZSTDMT_setNbSeq(Result, 0);
end;

procedure ZSTDMT_freeSeqPool(seqPool: PZSTDMT_seqPool);
begin
  ZSTDMT_freeBufferPool(seqPool);
end;

function ZSTDMT_expandSeqPool(pool: PZSTDMT_seqPool; nbWorkers: U32): PZSTDMT_seqPool;
begin
  Result := ZSTDMT_expandBufferPool(pool, SEQ_POOL_MAX_NB_BUFFERS(nbWorkers));
end;

{ =====   CCtx Pool   ===== }
{ a single CCtx Pool can be invoked from multiple threads in parallel }

type
  PPZSTD_CCtx = ^PZSTD_CCtx;
  PZSTDMT_CCtxPool = ^TZSTDMT_CCtxPool;
  TZSTDMT_CCtxPool = record
    poolMutex: TZSTD_pthread_mutex;
    totalCCtx: Integer;
    availCCtx: Integer;
    cctxs: PPZSTD_CCtx;
  end;

{ note : all CCtx borrowed from the pool must be reverted back to the pool _before_ freeing the pool }
procedure ZSTDMT_freeCCtxPool(pool: PZSTDMT_CCtxPool);
var
  cid: Integer;
begin
  if pool = nil then Exit;
  ZSTD_pthread_mutex_destroy(pool^.poolMutex);
  if pool^.cctxs <> nil then
  begin
    for cid := 0 to pool^.totalCCtx - 1 do
      ZSTD_freeCCtx(pool^.cctxs[cid]); { free compatible with NULL }
    FreeMem(pool^.cctxs);
  end;
  Dispose(pool);
end;

{ ZSTDMT_createCCtxPool() :
  implies nbWorkers >= 1 , checked by caller ZSTDMT_createCCtx() }
function ZSTDMT_createCCtxPool(nbWorkers: Integer): PZSTDMT_CCtxPool;
var
  cctxPool: PZSTDMT_CCtxPool;
begin
  Result := nil;
  New(cctxPool);
  FillChar(cctxPool^, SizeOf(TZSTDMT_CCtxPool), 0);
  if ZSTD_pthread_mutex_init(cctxPool^.poolMutex) <> 0 then
  begin
    Dispose(cctxPool);
    Exit;
  end;
  cctxPool^.totalCCtx := nbWorkers;
  cctxPool^.cctxs := AllocMem(nbWorkers * SizeOf(PZSTD_CCtx));
  cctxPool^.cctxs[0] := ZSTD_createCCtx;
  if cctxPool^.cctxs[0] = nil then
  begin
    ZSTDMT_freeCCtxPool(cctxPool);
    Exit;
  end;
  cctxPool^.availCCtx := 1; { at least one cctx for single-thread mode }
  Result := cctxPool;
end;

function ZSTDMT_expandCCtxPool(srcPool: PZSTDMT_CCtxPool; nbWorkers: Integer): PZSTDMT_CCtxPool;
begin
  if srcPool = nil then
  begin
    Result := nil;
    Exit;
  end;
  if nbWorkers <= srcPool^.totalCCtx then { good enough }
  begin
    Result := srcPool;
    Exit;
  end;
  { need a larger cctx pool }
  ZSTDMT_freeCCtxPool(srcPool);
  Result := ZSTDMT_createCCtxPool(nbWorkers);
end;

{ only works during initialization phase, not during compression }
function ZSTDMT_sizeof_CCtxPool(cctxPool: PZSTDMT_CCtxPool): size_t;
var
  u: Integer;
  totalCCtxSize: size_t;
begin
  ZSTD_pthread_mutex_lock(cctxPool^.poolMutex);
  totalCCtxSize := 0;
  for u := 0 to cctxPool^.totalCCtx - 1 do
    Inc(totalCCtxSize, ZSTD_sizeof_CCtx(cctxPool^.cctxs[u])); { note : ZSTD_sizeof_CCtx() supports NULL }
  ZSTD_pthread_mutex_unlock(cctxPool^.poolMutex);
  Result := SizeOf(TZSTDMT_CCtxPool) + size_t(cctxPool^.totalCCtx) * SizeOf(PZSTD_CCtx) + totalCCtxSize;
end;

function ZSTDMT_getCCtx(cctxPool: PZSTDMT_CCtxPool): PZSTD_CCtx;
begin
  ZSTD_pthread_mutex_lock(cctxPool^.poolMutex);
  if cctxPool^.availCCtx <> 0 then
  begin
    Dec(cctxPool^.availCCtx);
    Result := cctxPool^.cctxs[cctxPool^.availCCtx];
    ZSTD_pthread_mutex_unlock(cctxPool^.poolMutex);
    Exit;
  end;
  ZSTD_pthread_mutex_unlock(cctxPool^.poolMutex);
  Result := ZSTD_createCCtx; { note : can be NULL, when creation fails ! }
end;

procedure ZSTDMT_releaseCCtx(pool: PZSTDMT_CCtxPool; cctx: PZSTD_CCtx);
begin
  if cctx = nil then Exit; { compatibility with release on NULL }
  ZSTD_pthread_mutex_lock(pool^.poolMutex);
  if pool^.availCCtx < pool^.totalCCtx then
  begin
    pool^.cctxs[pool^.availCCtx] := cctx;
    Inc(pool^.availCCtx);
  end
  else
    { pool overflow : should not happen, since totalCCtx==nbWorkers }
    ZSTD_freeCCtx(cctx);
  ZSTD_pthread_mutex_unlock(pool^.poolMutex);
end;

{ ====   Serial State   ==== }

type
  TZMT_Range = record
    start: Pointer;
    size: size_t;
  end;

  PZSTDMT_serialState = ^TZSTDMT_serialState;
  TZSTDMT_serialState = record
    mutex: TZSTD_pthread_mutex;
    cond: TZSTD_pthread_cond;
    params: TZSTD_CCtx_params;
    ldmState: TLdmState;
    xxhState: TXXH64_state;
    nextJobID: Cardinal;
    { Protects ldmWindow.
      Must be acquired after the main mutex when acquiring both. }
    ldmWindowMutex: TZSTD_pthread_mutex;
    ldmWindowCond: TZSTD_pthread_cond; { Signaled when ldmWindow is updated }
    ldmWindow: TZSTD_window;           { A thread-safe copy of ldmState.window }
  end;

const
  kNullRange: TZMT_Range = (start: nil; size: 0);

function ZSTDMT_serialState_reset(serialState: PZSTDMT_serialState; seqPool: PZSTDMT_seqPool;
  params: TZSTD_CCtx_params; jobSize: size_t; dict: Pointer; dictSize: size_t;
  dictContentType: Integer): Integer;
var
  hashLog, bucketLog, prevBucketLog: U32;
  hashSize, numBuckets: size_t;
  dictEnd: PByte;
begin
  { Adjust parameters }
  if params.ldmParams.enableLdm = ZSTD_ps_enable then
    ZSTD_ldm_adjustParameters(params.ldmParams, params.cParams)
  else
    FillChar(params.ldmParams, SizeOf(params.ldmParams), 0);
  serialState^.nextJobID := 0;
  if params.fParams.checksumFlag <> 0 then
    XXH64_reset(serialState^.xxhState, 0);
  if params.ldmParams.enableLdm = ZSTD_ps_enable then
  begin
    hashLog := params.ldmParams.hashLog;
    hashSize := (size_t(1) shl hashLog) * SizeOf(TLdmEntry);
    bucketLog := params.ldmParams.hashLog - params.ldmParams.bucketSizeLog;
    prevBucketLog := serialState^.params.ldmParams.hashLog - serialState^.params.ldmParams.bucketSizeLog;
    numBuckets := size_t(1) shl bucketLog;
    { Size the seq pool tables }
    ZSTDMT_setNbSeq(seqPool, ZSTD_ldm_getMaxNbSeq(params.ldmParams, jobSize));
    { Reset the window }
    ZSTD_window_init(serialState^.ldmState.window);
    { Resize tables and output space if necessary. }
    if (serialState^.ldmState.hashTable = nil) or (serialState^.params.ldmParams.hashLog < hashLog) then
    begin
      if serialState^.ldmState.hashTable <> nil then FreeMem(serialState^.ldmState.hashTable);
      try
        GetMem(serialState^.ldmState.hashTable, hashSize);
      except
        serialState^.ldmState.hashTable := nil;
      end;
    end;
    if (serialState^.ldmState.bucketOffsets = nil) or (prevBucketLog < bucketLog) then
    begin
      if serialState^.ldmState.bucketOffsets <> nil then FreeMem(serialState^.ldmState.bucketOffsets);
      try
        GetMem(serialState^.ldmState.bucketOffsets, numBuckets);
      except
        serialState^.ldmState.bucketOffsets := nil;
      end;
    end;
    if (serialState^.ldmState.hashTable = nil) or (serialState^.ldmState.bucketOffsets = nil) then
    begin
      Result := 1;
      Exit;
    end;
    { Zero the tables }
    FillChar(serialState^.ldmState.hashTable^, hashSize, 0);
    FillChar(serialState^.ldmState.bucketOffsets^, numBuckets, 0);

    { Update window state and fill hash table with dict }
    serialState^.ldmState.loadedDictEnd := 0;
    if dictSize > 0 then
      if dictContentType = ZSTD_dct_rawContent then
      begin
        dictEnd := PByte(dict) + dictSize;
        ZSTD_window_update(serialState^.ldmState.window, dict, dictSize, 0);
        ZSTD_ldm_fillHashTable(@serialState^.ldmState, PByte(dict), dictEnd, params.ldmParams);
        if params.forceWindow <> 0 then
          serialState^.ldmState.loadedDictEnd := 0
        else
          serialState^.ldmState.loadedDictEnd := U32(size_t(dictEnd - serialState^.ldmState.window.base));
      end;
      { else : don't even load anything }

    { Initialize serialState's copy of ldmWindow. }
    serialState^.ldmWindow := serialState^.ldmState.window;
  end;

  serialState^.params := params;
  serialState^.params.jobSize := U32(jobSize);
  Result := 0;
end;

function ZSTDMT_serialState_init(serialState: PZSTDMT_serialState): Integer;
begin
  FillChar(serialState^, SizeOf(TZSTDMT_serialState), 0);
  Result := 0;
  Result := Result or ZSTD_pthread_mutex_init(serialState^.mutex);
  Result := Result or ZSTD_pthread_cond_init(serialState^.cond);
  Result := Result or ZSTD_pthread_mutex_init(serialState^.ldmWindowMutex);
  Result := Result or ZSTD_pthread_cond_init(serialState^.ldmWindowCond);
end;

procedure ZSTDMT_serialState_free(serialState: PZSTDMT_serialState);
begin
  ZSTD_pthread_mutex_destroy(serialState^.mutex);
  ZSTD_pthread_cond_destroy(serialState^.cond);
  ZSTD_pthread_mutex_destroy(serialState^.ldmWindowMutex);
  ZSTD_pthread_cond_destroy(serialState^.ldmWindowCond);
  if serialState^.ldmState.hashTable <> nil then FreeMem(serialState^.ldmState.hashTable);
  if serialState^.ldmState.bucketOffsets <> nil then FreeMem(serialState^.ldmState.bucketOffsets);
end;

procedure ZSTDMT_serialState_genSequences(serialState: PZSTDMT_serialState; seqStore: PRawSeqStore;
  const src: TZMT_Range; jobID: Cardinal);
begin
  { Wait for our turn }
  ZSTD_pthread_mutex_lock(serialState^.mutex);
  while serialState^.nextJobID < jobID do
    ZSTD_pthread_cond_wait(serialState^.cond, serialState^.mutex);
  { A future job may error and skip our job }
  if serialState^.nextJobID = jobID then
  begin
    { It is now our turn, do any processing necessary }
    if serialState^.params.ldmParams.enableLdm = ZSTD_ps_enable then
    begin
      ZSTD_window_update(serialState^.ldmState.window, src.start, src.size, 0);
      ZSTD_ldm_generateSequences(@serialState^.ldmState, seqStore, serialState^.params.ldmParams,
        src.start, src.size);
      { We provide a large enough buffer to never fail. }
      { Update ldmWindow to match the ldmState.window and signal the main
        thread if it is waiting for a buffer. }
      ZSTD_pthread_mutex_lock(serialState^.ldmWindowMutex);
      serialState^.ldmWindow := serialState^.ldmState.window;
      ZSTD_pthread_cond_signal(serialState^.ldmWindowCond);
      ZSTD_pthread_mutex_unlock(serialState^.ldmWindowMutex);
    end;
    if (serialState^.params.fParams.checksumFlag <> 0) and (src.size > 0) then
      XXH64_update(serialState^.xxhState, src.start, src.size);
  end;
  { Now it is the next jobs turn }
  Inc(serialState^.nextJobID);
  ZSTD_pthread_cond_broadcast(serialState^.cond);
  ZSTD_pthread_mutex_unlock(serialState^.mutex);
end;

procedure ZSTDMT_serialState_applySequences(serialState: PZSTDMT_serialState; jobCCtx: PZSTD_CCtx;
  const seqStore: TRawSeqStore);
begin
  if seqStore.size > 0 then
    ZSTD_referenceExternalSequences(jobCCtx, seqStore.seq, seqStore.size);
end;

procedure ZSTDMT_serialState_ensureFinished(serialState: PZSTDMT_serialState; jobID: Cardinal;
  cSize: size_t);
begin
  ZSTD_pthread_mutex_lock(serialState^.mutex);
  if serialState^.nextJobID <= jobID then
  begin
    { Skip past ourselves }
    serialState^.nextJobID := jobID + 1;
    ZSTD_pthread_cond_broadcast(serialState^.cond);

    ZSTD_pthread_mutex_lock(serialState^.ldmWindowMutex);
    ZSTD_window_clear(serialState^.ldmWindow);
    ZSTD_pthread_cond_signal(serialState^.ldmWindowCond);
    ZSTD_pthread_mutex_unlock(serialState^.ldmWindowMutex);
  end;
  ZSTD_pthread_mutex_unlock(serialState^.mutex);
end;

{ ------------------------------------------ }
{ =====          Worker thread         ===== }
{ ------------------------------------------ }

type
  PZSTDMT_jobDescription = ^TZSTDMT_jobDescription;
  TZSTDMT_jobDescription = record
    consumed: size_t;                  { SHARED - set0 by mtctx, then modified by worker AND read by mtctx }
    cSize: size_t;                     { SHARED - set0 by mtctx, then modified by worker AND read by mtctx, then set0 by mtctx }
    job_mutex: TZSTD_pthread_mutex;    { Thread-safe - used by mtctx and worker }
    job_cond: TZSTD_pthread_cond;      { Thread-safe - used by mtctx and worker }
    cctxPool: PZSTDMT_CCtxPool;        { Thread-safe - used by mtctx and (all) workers }
    bufPool: PZSTDMT_bufferPool;       { Thread-safe - used by mtctx and (all) workers }
    seqPool: PZSTDMT_seqPool;          { Thread-safe - used by mtctx and (all) workers }
    serial: PZSTDMT_serialState;       { Thread-safe - used by mtctx and (all) workers }
    dstBuff: TZMT_Buffer;              { set by worker (or mtctx), then read by worker & mtctx, then modified by mtctx => no barrier }
    prefix: TZMT_Range;                { set by mtctx, then read by worker & mtctx => no barrier }
    src: TZMT_Range;                   { set by mtctx, then read by worker & mtctx => no barrier }
    jobID: Cardinal;                   { set by mtctx, then read by worker => no barrier }
    firstJob: Cardinal;                { set by mtctx, then read by worker => no barrier }
    lastJob: Cardinal;                 { set by mtctx, then read by worker => no barrier }
    params: TZSTD_CCtx_params;         { set by mtctx, then read by worker => no barrier }
    cdict: PZSTD_CDict;                { set by mtctx, then read by worker => no barrier }
    fullFrameSize: UInt64;             { set by mtctx, then read by worker => no barrier }
    dstFlushed: size_t;                { used only by mtctx }
    frameChecksumNeeded: Cardinal;     { used only by mtctx }
  end;

procedure JOB_SET_ERROR(job: PZSTDMT_jobDescription; e: size_t);
begin
  ZSTD_pthread_mutex_lock(job^.job_mutex);
  job^.cSize := e;
  ZSTD_pthread_mutex_unlock(job^.job_mutex);
end;

{ ZSTDMT_compressionJob() is a POOL_function type }
procedure ZSTDMT_compressionJob(jobDescription: Pointer);
var
  job: PZSTDMT_jobDescription;
  jobParams: TZSTD_CCtx_params;
  cctx: PZSTD_CCtx;
  rawSeqStore: TRawSeqStore;
  dstBuff: TZMT_Buffer;
  lastCBlockSize: size_t;
  initError, forceWindowError, err, hSize, cSize: size_t;
  pledgedSrcSize: UInt64;
  chunkSize, lastBlockSize1, lastBlockSize: size_t;
  nbChunks, chunkNb: Integer;
  ip, ostart, op, oend: PByte;
label
  _endJob;
begin
  job := PZSTDMT_jobDescription(jobDescription);
  jobParams := job^.params; { do not modify job->params ! copy it, modify the copy }
  cctx := ZSTDMT_getCCtx(job^.cctxPool);
  rawSeqStore := ZSTDMT_getSeq(job^.seqPool);
  dstBuff := job^.dstBuff;
  lastCBlockSize := 0;

  { resources }
  if cctx = nil then
  begin
    JOB_SET_ERROR(job, ZSTD_ERROR(ZSTD_error_memory_allocation));
    goto _endJob;
  end;
  if dstBuff.start = nil then
  begin
    { streaming job : doesn't provide a dstBuffer }
    dstBuff := ZSTDMT_getBuffer(job^.bufPool);
    if dstBuff.start = nil then
    begin
      JOB_SET_ERROR(job, ZSTD_ERROR(ZSTD_error_memory_allocation));
      goto _endJob;
    end;
    job^.dstBuff := dstBuff; { this value can be read in ZSTDMT_flush, when it copies the whole job }
  end;
  if (jobParams.ldmParams.enableLdm = ZSTD_ps_enable) and (rawSeqStore.seq = nil) then
  begin
    JOB_SET_ERROR(job, ZSTD_ERROR(ZSTD_error_memory_allocation));
    goto _endJob;
  end;

  { Don't compute the checksum for chunks, since we compute it externally,
    but write it in the header. }
  if job^.jobID <> 0 then jobParams.fParams.checksumFlag := 0;
  { Don't run LDM for the chunks, since we handle it externally }
  jobParams.ldmParams.enableLdm := ZSTD_ps_disable;
  { Correct nbWorkers to 0. }
  jobParams.nbWorkers := 0;

  { init }

  { Perform serial step as early as possible }
  ZSTDMT_serialState_genSequences(job^.serial, @rawSeqStore, job^.src, job^.jobID);

  if job^.cdict <> nil then
  begin
    initError := ZSTD_compressBegin_advanced_internal(cctx, nil, 0, ZSTD_dct_auto, ZSTD_dtlm_fast,
      job^.cdict, jobParams, job^.fullFrameSize);
    if ERR_isError(initError) then
    begin
      JOB_SET_ERROR(job, initError);
      goto _endJob;
    end;
  end
  else
  begin
    if job^.firstJob <> 0 then pledgedSrcSize := job^.fullFrameSize else pledgedSrcSize := job^.src.size;
    forceWindowError := ZSTD_CCtxParams_setParameter(jobParams, ZSTD_c_forceMaxWindow, Ord(job^.firstJob = 0));
    if ERR_isError(forceWindowError) then
    begin
      JOB_SET_ERROR(job, forceWindowError);
      goto _endJob;
    end;
    if job^.firstJob = 0 then
    begin
      err := ZSTD_CCtxParams_setParameter(jobParams, ZSTD_c_deterministicRefPrefix, 0);
      if ERR_isError(err) then
      begin
        JOB_SET_ERROR(job, err);
        goto _endJob;
      end;
    end;
    initError := ZSTD_compressBegin_advanced_internal(cctx, job^.prefix.start, job^.prefix.size,
      ZSTD_dct_rawContent, { load dictionary in "content-only" mode (no header analysis) }
      ZSTD_dtlm_fast, nil, { cdict }
      jobParams, pledgedSrcSize);
    if ERR_isError(initError) then
    begin
      JOB_SET_ERROR(job, initError);
      goto _endJob;
    end;
  end;

  { External Sequences can only be applied after CCtx initialization }
  ZSTDMT_serialState_applySequences(job^.serial, cctx, rawSeqStore);

  if job^.firstJob = 0 then
  begin
    { flush and overwrite frame header when it's not first job }
    hSize := ZSTD_compressContinue(cctx, dstBuff.start, dstBuff.capacity, job^.src.start, 0);
    if ERR_isError(hSize) then
    begin
      JOB_SET_ERROR(job, hSize);
      goto _endJob;
    end;
    ZSTD_invalidateRepCodes(cctx);
  end;

  { compress the entire job by smaller chunks, for better granularity }
  chunkSize := 4 * ZSTD_BLOCKSIZE_MAX;
  nbChunks := Integer((job^.src.size + (chunkSize - 1)) div chunkSize);
  ip := PByte(job^.src.start);
  ostart := PByte(dstBuff.start);
  op := ostart;
  oend := op + dstBuff.capacity;
  for chunkNb := 1 to nbChunks - 1 do
  begin
    cSize := ZSTD_compressContinue(cctx, op, size_t(oend - op), ip, chunkSize);
    if ERR_isError(cSize) then
    begin
      JOB_SET_ERROR(job, cSize);
      goto _endJob;
    end;
    Inc(ip, chunkSize);
    Inc(op, cSize);
    ZSTD_pthread_mutex_lock(job^.job_mutex);
    Inc(job^.cSize, cSize);
    job^.consumed := chunkSize * size_t(chunkNb);
    ZSTD_pthread_cond_signal(job^.job_cond); { warns some more data is ready to be flushed }
    ZSTD_pthread_mutex_unlock(job^.job_mutex);
  end;
  { last block }
  if (nbChunks > 0) or (job^.lastJob <> 0) then
  begin
    { must output a "last block" flag }
    lastBlockSize1 := job^.src.size and (chunkSize - 1);
    if (lastBlockSize1 = 0) and (job^.src.size >= chunkSize) then
      lastBlockSize := chunkSize
    else
      lastBlockSize := lastBlockSize1;
    if job^.lastJob <> 0 then
      cSize := ZSTD_compressEnd(cctx, op, size_t(oend - op), ip, lastBlockSize)
    else
      cSize := ZSTD_compressContinue(cctx, op, size_t(oend - op), ip, lastBlockSize);
    if ERR_isError(cSize) then
    begin
      JOB_SET_ERROR(job, cSize);
      goto _endJob;
    end;
    lastCBlockSize := cSize;
  end;

_endJob:
  ZSTDMT_serialState_ensureFinished(job^.serial, job^.jobID, job^.cSize);
  { release resources }
  ZSTDMT_releaseSeq(job^.seqPool, rawSeqStore);
  ZSTDMT_releaseCCtx(job^.cctxPool, cctx);
  { report }
  ZSTD_pthread_mutex_lock(job^.job_mutex);
  Inc(job^.cSize, lastCBlockSize);
  job^.consumed := job^.src.size; { when job->consumed == job->src.size , compression job is presumed completed }
  ZSTD_pthread_cond_signal(job^.job_cond);
  ZSTD_pthread_mutex_unlock(job^.job_mutex);
end;

{ ------------------------------------------ }
{ =====   Multi-threaded compression   ===== }
{ ------------------------------------------ }

const
  RSYNC_LENGTH = 32;
  { Don't create chunks smaller than the zstd block size.
    This stops us from regressing compression ratio too much,
    and ensures our output fits in ZSTD_compressBound().

    If this is shrunk < ZSTD_BLOCKSIZELOG_MIN then
    ZSTD_COMPRESSBOUND() will need to be updated. }
  RSYNC_MIN_BLOCK_LOG = ZSTD_BLOCKSIZELOG_MAX;
  RSYNC_MIN_BLOCK_SIZE = 1 shl RSYNC_MIN_BLOCK_LOG;

type
  TZMT_InBuff = record
    prefix: TZMT_Range; { read-only non-owned prefix buffer }
    buffer: TZMT_Buffer;
    filled: size_t;
  end;

  TZMT_RoundBuff = record
    buffer: PByte;
    capacity: size_t; { The capacity of buffer. }
    pos: size_t;      { The position of the current inBuff in the round buffer. Updated past the end
                        if the inBuff once the inBuff is sent to the worker thread.
                        pos <= capacity. }
  end;

  TZMT_RSyncState = record
    hash: UInt64;
    hitMask: UInt64;
    primePower: UInt64;
  end;

  PZSTDMT_CCtx_s = ^TZSTDMT_CCtx_s;
  TZSTDMT_CCtx_s = record
    factory: PPOOL_ctx;
    jobs: PZSTDMT_jobDescription;
    bufPool: PZSTDMT_bufferPool;
    cctxPool: PZSTDMT_CCtxPool;
    seqPool: PZSTDMT_seqPool;
    params: TZSTD_CCtx_params;
    targetSectionSize: size_t;
    targetPrefixSize: size_t;
    jobReady: Integer; { 1 => one job is already prepared, but pool has shortage of workers. Don't create a new job. }
    inBuff: TZMT_InBuff;
    roundBuff: TZMT_RoundBuff;
    serial: TZSTDMT_serialState;
    rsync: TZMT_RSyncState;
    jobIDMask: Cardinal;
    doneJobID: Cardinal;
    nextJobID: Cardinal;
    frameEnded: Cardinal;
    allJobsCompleted: Cardinal;
    frameContentSize: UInt64;
    consumed: UInt64;
    produced: UInt64;
    cdictLocal: PZSTD_CDict;
    cdict: PZSTD_CDict;
    providedFactory: Boolean;
  end;

procedure ZSTDMT_freeJobsTable(jobTable: PZSTDMT_jobDescription; nbJobs: U32);
var
  jobNb: U32;
begin
  if jobTable = nil then Exit;
  for jobNb := 0 to nbJobs - 1 do
  begin
    ZSTD_pthread_mutex_destroy(jobTable[jobNb].job_mutex);
    ZSTD_pthread_cond_destroy(jobTable[jobNb].job_cond);
  end;
  FreeMem(jobTable);
end;

{ ZSTDMT_allocJobsTable()
  allocate and init a job table.
  update *nbJobsPtr to next power of 2 value, as size of table }
function ZSTDMT_createJobsTable(var nbJobsPtr: U32): PZSTDMT_jobDescription;
var
  nbJobsLog2, nbJobs, jobNb: U32;
  jobTable: PZSTDMT_jobDescription;
  initError: Integer;
begin
  nbJobsLog2 := ZSTD_highbit32(nbJobsPtr) + 1;
  nbJobs := U32(1) shl nbJobsLog2;
  jobTable := AllocMem(nbJobs * SizeOf(TZSTDMT_jobDescription));
  initError := 0;
  nbJobsPtr := nbJobs;
  for jobNb := 0 to nbJobs - 1 do
  begin
    initError := initError or ZSTD_pthread_mutex_init(jobTable[jobNb].job_mutex);
    initError := initError or ZSTD_pthread_cond_init(jobTable[jobNb].job_cond);
  end;
  if initError <> 0 then
  begin
    ZSTDMT_freeJobsTable(jobTable, nbJobs);
    Result := nil;
    Exit;
  end;
  Result := jobTable;
end;

function ZSTDMT_expandJobsTable(mtctx: PZSTDMT_CCtx_s; nbWorkers: U32): size_t;
var
  nbJobs: U32;
begin
  nbJobs := nbWorkers + 2;
  if nbJobs > mtctx^.jobIDMask + 1 then
  begin
    { need more job capacity }
    ZSTDMT_freeJobsTable(mtctx^.jobs, mtctx^.jobIDMask + 1);
    mtctx^.jobIDMask := 0;
    mtctx^.jobs := ZSTDMT_createJobsTable(nbJobs);
    if mtctx^.jobs = nil then
    begin
      Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
      Exit;
    end;
    mtctx^.jobIDMask := nbJobs - 1;
  end;
  Result := 0;
end;

function ZSTDMT_createCCtx_advanced(nbWorkers: U32; pool: PZSTD_threadPool): PZSTDMT_CCtx;
var
  mtctx: PZSTDMT_CCtx_s;
  nbJobs: U32;
  initError: Integer;
begin
  Result := nil;
  nbJobs := nbWorkers + 2;
  if nbWorkers < 1 then Exit;
  if nbWorkers > ZSTDMT_NBWORKERS_MAX then nbWorkers := ZSTDMT_NBWORKERS_MAX;

  New(mtctx);
  FillChar(mtctx^, SizeOf(TZSTDMT_CCtx_s), 0);
  mtctx^.params.nbWorkers := Integer(nbWorkers);
  mtctx^.allJobsCompleted := 1;
  if pool <> nil then
  begin
    mtctx^.factory := pool;
    mtctx^.providedFactory := True;
  end
  else
  begin
    mtctx^.factory := POOL_create(nbWorkers, 0);
    mtctx^.providedFactory := False;
  end;
  mtctx^.jobs := ZSTDMT_createJobsTable(nbJobs);
  mtctx^.jobIDMask := nbJobs - 1;
  mtctx^.bufPool := ZSTDMT_createBufferPool(BUF_POOL_MAX_NB_BUFFERS(nbWorkers));
  mtctx^.cctxPool := ZSTDMT_createCCtxPool(Integer(nbWorkers));
  mtctx^.seqPool := ZSTDMT_createSeqPool(nbWorkers);
  initError := ZSTDMT_serialState_init(@mtctx^.serial);
  mtctx^.roundBuff.buffer := nil;
  mtctx^.roundBuff.capacity := 0;
  mtctx^.roundBuff.pos := 0;
  if (mtctx^.factory = nil) or (mtctx^.jobs = nil) or (mtctx^.bufPool = nil) or (mtctx^.cctxPool = nil) or
     (mtctx^.seqPool = nil) or (initError <> 0) then
  begin
    ZSTDMT_freeCCtx(mtctx);
    Exit;
  end;
  Result := mtctx;
end;

{ ZSTDMT_releaseAllJobResources() :
  note : ensure all workers are killed first ! }
procedure ZSTDMT_releaseAllJobResources(mtctx: PZSTDMT_CCtx_s);
var
  jobID: Cardinal;
  job: PZSTDMT_jobDescription;
  mutex: TZSTD_pthread_mutex;
  cond: TZSTD_pthread_cond;
begin
  for jobID := 0 to mtctx^.jobIDMask do
  begin
    job := @mtctx^.jobs[jobID];
    { Copy the mutex/cond out }
    mutex := job^.job_mutex;
    cond := job^.job_cond;
    ZSTDMT_releaseBuffer(mtctx^.bufPool, job^.dstBuff);
    FillChar(job^, SizeOf(TZSTDMT_jobDescription), 0);
    { Restore the mutex/cond }
    job^.job_mutex := mutex;
    job^.job_cond := cond;
  end;
  mtctx^.inBuff.buffer := g_nullBuffer;
  mtctx^.inBuff.filled := 0;
  mtctx^.allJobsCompleted := 1;
end;

procedure ZSTDMT_waitForAllJobsCompleted(mtctx: PZSTDMT_CCtx_s);
var
  jobID: Cardinal;
begin
  while mtctx^.doneJobID < mtctx^.nextJobID do
  begin
    jobID := mtctx^.doneJobID and mtctx^.jobIDMask;
    ZSTD_pthread_mutex_lock(mtctx^.jobs[jobID].job_mutex);
    while mtctx^.jobs[jobID].consumed < mtctx^.jobs[jobID].src.size do
      ZSTD_pthread_cond_wait(mtctx^.jobs[jobID].job_cond, mtctx^.jobs[jobID].job_mutex);
    ZSTD_pthread_mutex_unlock(mtctx^.jobs[jobID].job_mutex);
    Inc(mtctx^.doneJobID);
  end;
end;

function ZSTDMT_freeCCtx(mtctx: PZSTDMT_CCtx): size_t;
var
  m: PZSTDMT_CCtx_s;
begin
  Result := 0;
  m := PZSTDMT_CCtx_s(mtctx);
  if m = nil then Exit; { compatible with free on NULL }
  if not m^.providedFactory then
    POOL_free(m^.factory); { stop and free worker threads }
  if m^.jobs <> nil then
  begin
    ZSTDMT_releaseAllJobResources(m); { release job resources into pools first }
    ZSTDMT_freeJobsTable(m^.jobs, m^.jobIDMask + 1);
  end;
  ZSTDMT_freeBufferPool(m^.bufPool);
  ZSTDMT_freeCCtxPool(m^.cctxPool);
  ZSTDMT_freeSeqPool(m^.seqPool);
  ZSTDMT_serialState_free(@m^.serial);
  ZSTD_freeCDict(m^.cdictLocal);
  if m^.roundBuff.buffer <> nil then
    FreeMem(m^.roundBuff.buffer);
  Dispose(m);
end;

function ZSTDMT_sizeof_CCtx(mtctx: PZSTDMT_CCtx): size_t;
var
  m: PZSTDMT_CCtx_s;
begin
  m := PZSTDMT_CCtx_s(mtctx);
  if m = nil then
  begin
    Result := 0; { supports sizeof NULL }
    Exit;
  end;
  Result := SizeOf(TZSTDMT_CCtx_s) + POOL_sizeof(m^.factory) + ZSTDMT_sizeof_bufferPool(m^.bufPool) +
    (m^.jobIDMask + 1) * SizeOf(TZSTDMT_jobDescription) + ZSTDMT_sizeof_CCtxPool(m^.cctxPool) +
    ZSTDMT_sizeof_seqPool(m^.seqPool) + ZSTD_sizeof_CDict(m^.cdictLocal) + m^.roundBuff.capacity;
end;

{ ZSTDMT_resize() :
  @return : error code if fails, 0 on success }
function ZSTDMT_resize(mtctx: PZSTDMT_CCtx_s; nbWorkers: Cardinal): size_t;
begin
  if POOL_resize(mtctx^.factory, nbWorkers) <> 0 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;
  Result := ZSTDMT_expandJobsTable(mtctx, nbWorkers);
  if ERR_isError(Result) then Exit;
  mtctx^.bufPool := ZSTDMT_expandBufferPool(mtctx^.bufPool, BUF_POOL_MAX_NB_BUFFERS(nbWorkers));
  if mtctx^.bufPool = nil then
  begin
    Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;
  mtctx^.cctxPool := ZSTDMT_expandCCtxPool(mtctx^.cctxPool, Integer(nbWorkers));
  if mtctx^.cctxPool = nil then
  begin
    Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;
  mtctx^.seqPool := ZSTDMT_expandSeqPool(mtctx^.seqPool, nbWorkers);
  if mtctx^.seqPool = nil then
  begin
    Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;
  ZSTD_CCtxParams_setParameter(mtctx^.params, ZSTD_c_nbWorkers, Integer(nbWorkers));
  Result := 0;
end;

{ ZSTDMT_updateCParams_whileCompressing() :
  Updates a selected set of compression parameters, remaining compatible with currently active frame.
  New parameters will be applied to next compression job. }
procedure ZSTDMT_updateCParams_whileCompressing(mtctx: PZSTDMT_CCtx; const cctxParams: TZSTD_CCtx_params);
var
  m: PZSTDMT_CCtx_s;
  saved_wlog: U32;
  cParams: TZSTD_compressionParameters;
begin
  m := PZSTDMT_CCtx_s(mtctx);
  saved_wlog := m^.params.cParams.windowLog; { Do not modify windowLog while compressing }
  m^.params.compressionLevel := cctxParams.compressionLevel;
  cParams := ZSTD_getCParamsFromCCtxParams(cctxParams, ZSTD_CONTENTSIZE_UNKNOWN, 0, 0 { ZSTD_cpm_noAttachDict });
  cParams.windowLog := saved_wlog;
  m^.params.cParams := cParams;
end;

{ ZSTDMT_getFrameProgression():
  tells how much data has been consumed (input) and produced (output) for current frame.
  able to count progression inside worker threads.
  Note : mutex will be acquired during statistics collection inside workers. }
function ZSTDMT_getFrameProgression(mtctx: PZSTDMT_CCtx): TZSTD_frameProgression;
var
  m: PZSTDMT_CCtx_s;
  fps: TZSTD_frameProgression;
  jobNb, lastJobNb, wJobID: Cardinal;
  jobPtr: PZSTDMT_jobDescription;
  cResult, produced, flushed: size_t;
begin
  m := PZSTDMT_CCtx_s(mtctx);
  fps.ingested := m^.consumed + m^.inBuff.filled;
  fps.consumed := m^.consumed;
  fps.produced := m^.produced;
  fps.flushed := m^.produced;
  fps.currentJobID := m^.nextJobID;
  fps.nbActiveWorkers := 0;
  lastJobNb := m^.nextJobID + Cardinal(m^.jobReady);
  jobNb := m^.doneJobID;
  while jobNb < lastJobNb do
  begin
    wJobID := jobNb and m^.jobIDMask;
    jobPtr := @m^.jobs[wJobID];
    ZSTD_pthread_mutex_lock(jobPtr^.job_mutex);
    cResult := jobPtr^.cSize;
    if ERR_isError(cResult) then produced := 0 else produced := cResult;
    if ERR_isError(cResult) then flushed := 0 else flushed := jobPtr^.dstFlushed;
    Inc(fps.ingested, jobPtr^.src.size);
    Inc(fps.consumed, jobPtr^.consumed);
    Inc(fps.produced, produced);
    Inc(fps.flushed, flushed);
    Inc(fps.nbActiveWorkers, Ord(jobPtr^.consumed < jobPtr^.src.size));
    ZSTD_pthread_mutex_unlock(jobPtr^.job_mutex);
    Inc(jobNb);
  end;
  Result := fps;
end;

function ZSTDMT_toFlushNow(mtctx: PZSTDMT_CCtx): size_t;
var
  m: PZSTDMT_CCtx_s;
  jobID, wJobID: Cardinal;
  jobPtr: PZSTDMT_jobDescription;
  cResult, produced, flushed: size_t;
begin
  m := PZSTDMT_CCtx_s(mtctx);
  jobID := m^.doneJobID;
  if jobID = m^.nextJobID then
  begin
    Result := 0; { no active job => nothing to flush }
    Exit;
  end;
  { look into oldest non-fully-flushed job }
  wJobID := jobID and m^.jobIDMask;
  jobPtr := @m^.jobs[wJobID];
  ZSTD_pthread_mutex_lock(jobPtr^.job_mutex);
  cResult := jobPtr^.cSize;
  if ERR_isError(cResult) then produced := 0 else produced := cResult;
  if ERR_isError(cResult) then flushed := 0 else flushed := jobPtr^.dstFlushed;
  Result := produced - flushed;
  ZSTD_pthread_mutex_unlock(jobPtr^.job_mutex);
end;

{ ------------------------------------------ }
{ =====   Multi-threaded compression   ===== }
{ ------------------------------------------ }

function ZSTDMT_computeTargetJobLog(const params: TZSTD_CCtx_params): Cardinal;
var
  jobLog: Cardinal;
begin
  if params.ldmParams.enableLdm = ZSTD_ps_enable then
  begin
    { In Long Range Mode, the windowLog is typically oversized.
      In which case, it's preferable to determine the jobSize
      based on cycleLog instead. }
    jobLog := ZSTD_cycleLog(params.cParams.chainLog, params.cParams.strategy) + 3;
    if jobLog < 21 then jobLog := 21;
  end
  else
  begin
    jobLog := params.cParams.windowLog + 2;
    if jobLog < 20 then jobLog := 20;
  end;
  if jobLog > ZSTDMT_JOBLOG_MAX then jobLog := ZSTDMT_JOBLOG_MAX;
  Result := jobLog;
end;

function ZSTDMT_overlapLog_default(strat: Integer): Integer;
begin
  case strat of
    ZSTD_btultra2: Result := 9;
    ZSTD_btultra, ZSTD_btopt: Result := 8;
    ZSTD_btlazy2, ZSTD_lazy2: Result := 7;
  else
    { ZSTD_lazy, ZSTD_greedy, ZSTD_dfast, ZSTD_fast }
    Result := 6;
  end;
end;

function ZSTDMT_overlapLog(ovlog, strat: Integer): Integer;
begin
  if ovlog = 0 then
    Result := ZSTDMT_overlapLog_default(strat)
  else
    Result := ovlog;
end;

function ZSTDMT_computeOverlapSize(const params: TZSTD_CCtx_params): size_t;
var
  overlapRLog, ovLog, jl: Integer;
begin
  overlapRLog := 9 - ZSTDMT_overlapLog(params.overlapLog, params.cParams.strategy);
  if overlapRLog >= 8 then
    ovLog := 0
  else
    ovLog := Integer(params.cParams.windowLog) - overlapRLog;
  if params.ldmParams.enableLdm = ZSTD_ps_enable then
  begin
    { In Long Range Mode, the windowLog is typically oversized.
      In which case, it's preferable to determine the jobSize
      based on chainLog instead.
      Then, ovLog becomes a fraction of the jobSize, rather than windowSize }
    jl := Integer(ZSTDMT_computeTargetJobLog(params)) - 2;
    if Integer(params.cParams.windowLog) < jl then jl := Integer(params.cParams.windowLog);
    ovLog := jl - overlapRLog;
  end;
  if ovLog = 0 then
    Result := 0
  else
    Result := size_t(1) shl ovLog;
end;

{ ====================================== }
{ =======      Streaming API     ======= }
{ ====================================== }

function ZSTDMT_initCStream_internal(mtctx: PZSTDMT_CCtx; dict: Pointer; dictSize: size_t;
  dictContentType: Integer; cdict: PZSTD_CDict; params: TZSTD_CCtx_params;
  pledgedSrcSize: UInt64): size_t;
var
  m: PZSTDMT_CCtx_s;
  jobSizeKB, rsyncBits: U32;
  windowSize, nbSlackBuffers, slackSize, nbWorkers, sectionsSize, capacity: size_t;
begin
  m := PZSTDMT_CCtx_s(mtctx);

  { init }
  if params.nbWorkers <> m^.params.nbWorkers then
  begin
    Result := ZSTDMT_resize(m, Cardinal(params.nbWorkers));
    if ERR_isError(Result) then Exit;
  end;

  if (params.jobSize <> 0) and (params.jobSize < ZSTDMT_JOBSIZE_MIN) then params.jobSize := ZSTDMT_JOBSIZE_MIN;
  if params.jobSize > size_t(ZSTDMT_JOBSIZE_MAX) then params.jobSize := size_t(ZSTDMT_JOBSIZE_MAX);

  if m^.allJobsCompleted = 0 then
  begin
    { previous compression not correctly finished }
    ZSTDMT_waitForAllJobsCompleted(m);
    ZSTDMT_releaseAllJobResources(m);
    m^.allJobsCompleted := 1;
  end;

  m^.params := params;
  m^.frameContentSize := pledgedSrcSize;
  ZSTD_freeCDict(m^.cdictLocal);
  if dict <> nil then
  begin
    m^.cdictLocal := ZSTD_createCDict_advanced(dict, dictSize, ZSTD_dlm_byCopy, dictContentType,
      params.cParams);
    m^.cdict := m^.cdictLocal;
    if m^.cdictLocal = nil then
    begin
      Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
      Exit;
    end;
  end
  else
  begin
    m^.cdictLocal := nil;
    m^.cdict := cdict;
  end;

  m^.targetPrefixSize := ZSTDMT_computeOverlapSize(params);
  m^.targetSectionSize := params.jobSize;
  if m^.targetSectionSize = 0 then
    m^.targetSectionSize := size_t(1) shl ZSTDMT_computeTargetJobLog(params);

  if params.rsyncable <> 0 then
  begin
    { Aim for the targetsectionSize as the average job size. }
    jobSizeKB := U32(m^.targetSectionSize shr 10);
    rsyncBits := ZSTD_highbit32(jobSizeKB) + 10;
    { We refuse to create jobs < RSYNC_MIN_BLOCK_SIZE bytes, so make sure our
      expected job size is at least 4x larger. }
    m^.rsync.hash := 0;
    m^.rsync.hitMask := (UInt64(1) shl rsyncBits) - 1;
    m^.rsync.primePower := ZSTD_rollingHash_primePower(RSYNC_LENGTH);
  end;
  if m^.targetSectionSize < m^.targetPrefixSize then
    m^.targetSectionSize := m^.targetPrefixSize; { job size must be >= overlap size }
  ZSTDMT_setBufferSize(m^.bufPool, ZSTD_compressBound(m^.targetSectionSize));

  { If ldm is enabled we need windowSize space. }
  if m^.params.ldmParams.enableLdm = ZSTD_ps_enable then
    windowSize := size_t(1) shl m^.params.cParams.windowLog
  else
    windowSize := 0;
  { Two buffers of slack, plus extra space for the overlap
    This is the minimum slack that LDM works with. One extra because
    flush might waste up to targetSectionSize-1 bytes. Another extra
    for the overlap (if > 0), then one to fill which doesn't overlap
    with the LDM window. }
  nbSlackBuffers := 2 + Ord(m^.targetPrefixSize > 0);
  slackSize := m^.targetSectionSize * nbSlackBuffers;
  { Compute the total size, and always have enough slack }
  nbWorkers := size_t(m^.params.nbWorkers);
  if nbWorkers < 1 then nbWorkers := 1;
  sectionsSize := m^.targetSectionSize * nbWorkers;
  if windowSize > sectionsSize then capacity := windowSize else capacity := sectionsSize;
  Inc(capacity, slackSize);
  if m^.roundBuff.capacity < capacity then
  begin
    if m^.roundBuff.buffer <> nil then
      FreeMem(m^.roundBuff.buffer);
    try
      GetMem(m^.roundBuff.buffer, capacity);
    except
      m^.roundBuff.buffer := nil;
    end;
    if m^.roundBuff.buffer = nil then
    begin
      m^.roundBuff.capacity := 0;
      Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
      Exit;
    end;
    m^.roundBuff.capacity := capacity;
  end;

  m^.roundBuff.pos := 0;
  m^.inBuff.buffer := g_nullBuffer;
  m^.inBuff.filled := 0;
  m^.inBuff.prefix := kNullRange;
  m^.doneJobID := 0;
  m^.nextJobID := 0;
  m^.frameEnded := 0;
  m^.allJobsCompleted := 0;
  m^.consumed := 0;
  m^.produced := 0;

  { update dictionary }
  ZSTD_freeCDict(m^.cdictLocal);
  m^.cdictLocal := nil;
  m^.cdict := nil;
  if dict <> nil then
  begin
    if dictContentType = ZSTD_dct_rawContent then
    begin
      m^.inBuff.prefix.start := dict;
      m^.inBuff.prefix.size := dictSize;
    end
    else
    begin
      { note : a loadPrefix becomes an internal CDict }
      m^.cdictLocal := ZSTD_createCDict_advanced(dict, dictSize, ZSTD_dlm_byRef, dictContentType,
        params.cParams);
      m^.cdict := m^.cdictLocal;
      if m^.cdictLocal = nil then
      begin
        Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
        Exit;
      end;
    end;
  end
  else
    m^.cdict := cdict;

  if ZSTDMT_serialState_reset(@m^.serial, m^.seqPool, params, m^.targetSectionSize, dict, dictSize,
    dictContentType) <> 0 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;

  Result := 0;
end;

{ ZSTDMT_writeLastEmptyBlock()
  Write a single empty block with an end-of-frame to finish a frame.
  Job must be created from streaming variant.
  This function is always successful if expected conditions are fulfilled. }
procedure ZSTDMT_writeLastEmptyBlock(job: PZSTDMT_jobDescription);
begin
  job^.dstBuff := ZSTDMT_getBuffer(job^.bufPool);
  if job^.dstBuff.start = nil then
  begin
    job^.cSize := ZSTD_ERROR(ZSTD_error_memory_allocation);
    Exit;
  end;
  job^.src := kNullRange;
  job^.cSize := ZSTD_writeLastEmptyBlock(job^.dstBuff.start, job^.dstBuff.capacity);
end;

function ZSTDMT_createCompressionJob(mtctx: PZSTDMT_CCtx_s; srcSize: size_t; endOp: Integer): size_t;
var
  jobID: Cardinal;
  endFrame: Boolean;
  src: PByte;
  job: PZSTDMT_jobDescription;
  newPrefixSize: size_t;
begin
  Result := 0;
  jobID := mtctx^.nextJobID and mtctx^.jobIDMask;
  endFrame := endOp = ZSTD_e_end;

  if mtctx^.nextJobID > mtctx^.doneJobID + mtctx^.jobIDMask then
    Exit; { job table full }

  job := @mtctx^.jobs[jobID];
  if mtctx^.jobReady = 0 then
  begin
    src := PByte(mtctx^.inBuff.buffer.start);
    job^.src.start := src;
    job^.src.size := srcSize;
    job^.prefix := mtctx^.inBuff.prefix;
    job^.consumed := 0;
    job^.cSize := 0;
    job^.params := mtctx^.params;
    if mtctx^.nextJobID = 0 then job^.cdict := mtctx^.cdict else job^.cdict := nil;
    job^.fullFrameSize := mtctx^.frameContentSize;
    job^.dstBuff := g_nullBuffer;
    job^.cctxPool := mtctx^.cctxPool;
    job^.bufPool := mtctx^.bufPool;
    job^.seqPool := mtctx^.seqPool;
    job^.serial := @mtctx^.serial;
    job^.jobID := mtctx^.nextJobID;
    job^.firstJob := Ord(mtctx^.nextJobID = 0);
    job^.lastJob := Ord(endFrame);
    job^.frameChecksumNeeded := Ord((mtctx^.params.fParams.checksumFlag <> 0) and endFrame and
      (mtctx^.nextJobID > 0));
    job^.dstFlushed := 0;

    { Update the round buffer pos and clear the input buffer to be reset }
    Inc(mtctx^.roundBuff.pos, srcSize);
    mtctx^.inBuff.buffer := g_nullBuffer;
    mtctx^.inBuff.filled := 0;
    { Set the prefix for next job }
    if not endFrame then
    begin
      newPrefixSize := srcSize;
      if newPrefixSize > mtctx^.targetPrefixSize then newPrefixSize := mtctx^.targetPrefixSize;
      mtctx^.inBuff.prefix.start := src + srcSize - newPrefixSize;
      mtctx^.inBuff.prefix.size := newPrefixSize;
    end
    else
    begin
      { endFrame==1 => no need for another input buffer }
      mtctx^.inBuff.prefix := kNullRange;
      mtctx^.frameEnded := Ord(endFrame);
      if mtctx^.nextJobID = 0 then
        { single job exception : checksum is already calculated directly within worker thread }
        mtctx^.params.fParams.checksumFlag := 0;
    end;

    if (srcSize = 0) and (mtctx^.nextJobID > 0) then
    begin
      { only add last block, no need to create a new job }
      ZSTDMT_writeLastEmptyBlock(job);
      Inc(mtctx^.nextJobID);
      Exit;
    end;
  end;

  if POOL_tryAdd(mtctx^.factory, ZSTDMT_compressionJob, job) <> 0 then
  begin
    Inc(mtctx^.nextJobID);
    mtctx^.jobReady := 0;
  end
  else
    mtctx^.jobReady := 1;
end;

{ ZSTDMT_flushProduced() :
  flush whatever data has been produced but not yet flushed in current job.
  move to next job if current one is fully flushed.
  `output` : `pos` will be updated with amount of data flushed .
  `blockToFlush` : if >0, the function will block and wait if there is no data available to flush .
  @return : amount of data remaining within internal buffer, 0 if no more, 1 if unknown but > 0, or an error code }
function ZSTDMT_flushProduced(mtctx: PZSTDMT_CCtx_s; var output: TZSTD_outBuffer; blockToFlush: Boolean;
  endOp: Integer): size_t;
var
  wJobID: Cardinal;
  job: PZSTDMT_jobDescription;
  cSize, srcConsumed, srcSize, toFlush: size_t;
  checksum: U32;
begin
  wJobID := mtctx^.doneJobID and mtctx^.jobIDMask;
  job := @mtctx^.jobs[wJobID];
  ZSTD_pthread_mutex_lock(job^.job_mutex);
  if blockToFlush and (mtctx^.doneJobID < mtctx^.nextJobID) then
  begin
    while job^.dstFlushed = job^.cSize do
    begin
      { nothing to flush }
      if job^.consumed = job^.src.size then
        Break;
      ZSTD_pthread_cond_wait(job^.job_cond, job^.job_mutex); { block when nothing to flush but some to come }
    end;
  end;

  { try to flush something }
  cSize := job^.cSize; { shared }
  srcConsumed := job^.consumed; { shared }
  srcSize := job^.src.size; { read-only, could be done after mutex lock, but no-declaration-after-statement }
  ZSTD_pthread_mutex_unlock(job^.job_mutex);
  if ERR_isError(cSize) then
  begin
    ZSTDMT_waitForAllJobsCompleted(mtctx);
    ZSTDMT_releaseAllJobResources(mtctx);
    Result := cSize;
    Exit;
  end;
  { add frame checksum if necessary (can only happen once) }
  if (srcConsumed = srcSize) and (job^.frameChecksumNeeded <> 0) then
  begin
    checksum := U32(XXH64_digest(mtctx^.serial.xxhState));
    MEM_writeLE32(PByte(job^.dstBuff.start) + job^.cSize, checksum);
    Inc(cSize, 4);
    Inc(job^.cSize, 4); { can write this shared value, as worker is no longer active }
    job^.frameChecksumNeeded := 0;
  end;

  if cSize > 0 then
  begin
    { compression is ongoing or completed }
    toFlush := cSize - job^.dstFlushed;
    if toFlush > output.size - output.pos then toFlush := output.size - output.pos;
    if toFlush > 0 then
      Move((PByte(job^.dstBuff.start) + job^.dstFlushed)^, (PByte(output.dst) + output.pos)^, toFlush);
    Inc(output.pos, toFlush);
    Inc(job^.dstFlushed, toFlush); { can write : this value is only used by mtctx }

    if (srcConsumed = srcSize) and (job^.dstFlushed = cSize) then
    begin
      { job is completed and fully flushed }
      ZSTDMT_releaseBuffer(mtctx^.bufPool, job^.dstBuff);
      job^.dstBuff := g_nullBuffer;
      job^.cSize := 0; { ensure this job slot is considered "not started" in future check }
      Inc(mtctx^.consumed, srcSize);
      Inc(mtctx^.produced, cSize);
      Inc(mtctx^.doneJobID);
    end;
  end;

  { return value : how many bytes left in buffer ; fake it to 1 when unknown but >0 }
  if cSize > job^.dstFlushed then
  begin
    Result := cSize - job^.dstFlushed;
    Exit;
  end;
  if srcSize > srcConsumed then
  begin
    Result := 1; { current job not completely compressed }
    Exit;
  end;
  if mtctx^.doneJobID < mtctx^.nextJobID then
  begin
    Result := 1; { some more jobs ongoing }
    Exit;
  end;
  if mtctx^.jobReady <> 0 then
  begin
    Result := 1; { one job is ready to push, just not yet in the list }
    Exit;
  end;
  if mtctx^.inBuff.filled > 0 then
  begin
    Result := 1; { input is not empty, and still needs to be converted into a job }
    Exit;
  end;
  mtctx^.allJobsCompleted := mtctx^.frameEnded; { all jobs are entirely flushed => if this one is last one, frame is completed }
  if endOp = ZSTD_e_end then
  begin
    Result := Ord(mtctx^.frameEnded = 0); { frame completed and entirely flushed }
    Exit;
  end;
  Result := 0; { internal buffers fully flushed }
end;

{ Returns the range of data used by the earliest job that is not yet complete.
  If the data of the first job is broken up into two segments, we cover both
  sections. }
function ZSTDMT_getInputDataInUse(mtctx: PZSTDMT_CCtx_s): TZMT_Range;
var
  firstJobID, lastJobID, jobID, wJobID: Cardinal;
  roundBuffCapacity, nbJobs1stRoundMin, consumed: size_t;
  range: TZMT_Range;
begin
  firstJobID := mtctx^.doneJobID;
  lastJobID := mtctx^.nextJobID;
  { no need to check during first round }
  roundBuffCapacity := mtctx^.roundBuff.capacity;
  nbJobs1stRoundMin := roundBuffCapacity div mtctx^.targetSectionSize;
  if lastJobID < nbJobs1stRoundMin then
  begin
    Result := kNullRange;
    Exit;
  end;

  jobID := firstJobID;
  while jobID < lastJobID do
  begin
    wJobID := jobID and mtctx^.jobIDMask;
    ZSTD_pthread_mutex_lock(mtctx^.jobs[wJobID].job_mutex);
    consumed := mtctx^.jobs[wJobID].consumed;
    ZSTD_pthread_mutex_unlock(mtctx^.jobs[wJobID].job_mutex);

    if consumed < mtctx^.jobs[wJobID].src.size then
    begin
      range := mtctx^.jobs[wJobID].prefix;
      if range.size = 0 then
        { Empty prefix }
        range := mtctx^.jobs[wJobID].src;
      { Job source in multiple segments not supported yet }
      Result := range;
      Exit;
    end;
    Inc(jobID);
  end;
  Result := kNullRange;
end;

{ Returns non-zero iff buffer and range overlap. }
function ZSTDMT_isOverlapped(const buffer: TZMT_Buffer; const range: TZMT_Range): Boolean;
var
  bufferStart, rangeStart, bufferEnd, rangeEnd: PByte;
begin
  bufferStart := PByte(buffer.start);
  rangeStart := PByte(range.start);
  if (rangeStart = nil) or (bufferStart = nil) then
  begin
    Result := False;
    Exit;
  end;
  bufferEnd := bufferStart + buffer.capacity;
  rangeEnd := rangeStart + range.size;
  { Empty ranges cannot overlap }
  if (bufferStart = bufferEnd) or (rangeStart = rangeEnd) then
  begin
    Result := False;
    Exit;
  end;
  Result := (bufferStart < rangeEnd) and (rangeStart < bufferEnd);
end;

function ZSTDMT_doesOverlapWindow(const buffer: TZMT_Buffer; const window: TZSTD_window): Boolean;
var
  extDict, prefix: TZMT_Range;
begin
  extDict.start := window.dictBase + window.lowLimit;
  extDict.size := window.dictLimit - window.lowLimit;
  prefix.start := window.base + window.dictLimit;
  prefix.size := size_t(window.nextSrc - (window.base + window.dictLimit));
  Result := ZSTDMT_isOverlapped(buffer, extDict) or ZSTDMT_isOverlapped(buffer, prefix);
end;

procedure ZSTDMT_waitForLdmComplete(mtctx: PZSTDMT_CCtx_s; const buffer: TZMT_Buffer);
begin
  if mtctx^.params.ldmParams.enableLdm = ZSTD_ps_enable then
  begin
    ZSTD_pthread_mutex_lock(mtctx^.serial.ldmWindowMutex);
    while ZSTDMT_doesOverlapWindow(buffer, mtctx^.serial.ldmWindow) do
      ZSTD_pthread_cond_wait(mtctx^.serial.ldmWindowCond, mtctx^.serial.ldmWindowMutex);
    ZSTD_pthread_mutex_unlock(mtctx^.serial.ldmWindowMutex);
  end;
end;

{ Attempts to set the inBuff to the next section to fill.
  If any part of the new section is still in use we give up.
  Returns non-zero if the buffer is filled. }
function ZSTDMT_tryGetInputRange(mtctx: PZSTDMT_CCtx_s): Boolean;
var
  inUse: TZMT_Range;
  spaceLeft, spaceNeeded, prefixSize: size_t;
  buffer: TZMT_Buffer;
  start: PByte;
begin
  inUse := ZSTDMT_getInputDataInUse(mtctx);
  spaceLeft := mtctx^.roundBuff.capacity - mtctx^.roundBuff.pos;
  spaceNeeded := mtctx^.targetSectionSize;
  Result := False;

  if spaceLeft < spaceNeeded then
  begin
    { ZSTD_invalidateRepCodes() doesn't work for extDict variants.
      Simply copy the prefix to the beginning in that case. }
    start := mtctx^.roundBuff.buffer;
    prefixSize := mtctx^.inBuff.prefix.size;

    buffer.start := start;
    buffer.capacity := prefixSize;
    if ZSTDMT_isOverlapped(buffer, inUse) then
      Exit;
    ZSTDMT_waitForLdmComplete(mtctx, buffer);
    Move(mtctx^.inBuff.prefix.start^, start^, prefixSize);
    mtctx^.inBuff.prefix.start := start;
    mtctx^.roundBuff.pos := prefixSize;
  end;
  buffer.start := mtctx^.roundBuff.buffer + mtctx^.roundBuff.pos;
  buffer.capacity := spaceNeeded;

  if ZSTDMT_isOverlapped(buffer, inUse) then
    Exit;

  ZSTDMT_waitForLdmComplete(mtctx, buffer);

  mtctx^.inBuff.buffer := buffer;
  mtctx^.inBuff.filled := 0;
  Result := True;
end;

type
  TZMT_SyncPoint = record
    toLoad: size_t; { The number of bytes to load from the input. }
    flush: Integer; { Boolean declaring if we must flush because we found a synchronization point. }
  end;

{ Searches through the input for a synchronization point. If one is found, we
  will instruct the caller to flush, and return the number of bytes to load.
  Otherwise, we will load as many bytes as possible and instruct the caller
  to continue as normal. }
function findSynchronizationPoint(mtctx: PZSTDMT_CCtx_s; const input: TZSTD_inBuffer): TZMT_SyncPoint;
var
  istart, prev: PByte;
  primePower, hitMask, hash: UInt64;
  syncPoint: TZMT_SyncPoint;
  pos: size_t;
  toRemove: Byte;
begin
  istart := PByte(input.src) + input.pos;
  primePower := mtctx^.rsync.primePower;
  hitMask := mtctx^.rsync.hitMask;

  syncPoint.toLoad := input.size - input.pos;
  if syncPoint.toLoad > mtctx^.targetSectionSize - mtctx^.inBuff.filled then
    syncPoint.toLoad := mtctx^.targetSectionSize - mtctx^.inBuff.filled;
  syncPoint.flush := 0;
  Result := syncPoint;
  if mtctx^.params.rsyncable = 0 then
    { Rsync is disabled. }
    Exit;
  if mtctx^.inBuff.filled + input.size - input.pos < RSYNC_MIN_BLOCK_SIZE then
    { We don't emit synchronization points if it would produce too small blocks.
      We don't have enough input to find a synchronization point, so don't look. }
    Exit;
  if mtctx^.inBuff.filled + syncPoint.toLoad < RSYNC_LENGTH then
    { Not enough to compute the hash.
      We will miss any synchronization points in this RSYNC_LENGTH byte
      window. However, since it depends only in the internal buffers, if the
      state is already synchronized, we will remain synchronized.
      Additionally, the probability that we miss a synchronization point is
      low: RSYNC_LENGTH / targetSectionSize. }
    Exit;
  { Initialize the loop variables. }
  if mtctx^.inBuff.filled < RSYNC_MIN_BLOCK_SIZE then
  begin
    { We don't need to scan the first RSYNC_MIN_BLOCK_SIZE positions
      because they can't possibly be a sync point. So we can start
      part way through the input buffer. }
    pos := RSYNC_MIN_BLOCK_SIZE - mtctx^.inBuff.filled;
    if pos >= RSYNC_LENGTH then
    begin
      prev := istart + pos - RSYNC_LENGTH;
      hash := ZSTD_rollingHash_compute(prev, RSYNC_LENGTH);
    end
    else
    begin
      prev := PByte(mtctx^.inBuff.buffer.start) + mtctx^.inBuff.filled - RSYNC_LENGTH;
      hash := ZSTD_rollingHash_compute(prev + pos, (RSYNC_LENGTH - pos));
      hash := ZSTD_rollingHash_append(hash, istart, pos);
    end;
  end
  else
  begin
    { We have enough bytes buffered to initialize the hash,
      and have processed enough bytes to find a sync point.
      Start scanning at the beginning of the input. }
    pos := 0;
    prev := PByte(mtctx^.inBuff.buffer.start) + mtctx^.inBuff.filled - RSYNC_LENGTH;
    hash := ZSTD_rollingHash_compute(prev, RSYNC_LENGTH);
    if (hash and hitMask) = hitMask then
    begin
      { We're already at a sync point so don't load any more until
        we're able to flush this sync point.
        This likely happened because the job table was full so we
        couldn't add our job. }
      syncPoint.toLoad := 0;
      syncPoint.flush := 1;
      Result := syncPoint;
      Exit;
    end;
  end;
  { Starting with the hash of the previous RSYNC_LENGTH bytes, roll
    through the input. If we hit a synchronization point, then cut the
    job off, and tell the compressor to flush the job. Otherwise, load
    all the bytes and continue as normal.
    If we go too long without a synchronization point (targetSectionSize)
    then a block will be emitted anyways, but this is okay, since if we
    are already synchronized we will remain synchronized. }
  while pos < syncPoint.toLoad do
  begin
    if pos < RSYNC_LENGTH then toRemove := prev[pos] else toRemove := istart[pos - RSYNC_LENGTH];
    hash := ZSTD_rollingHash_rotate(hash, toRemove, istart[pos], primePower);
    if (hash and hitMask) = hitMask then
    begin
      syncPoint.toLoad := pos + 1;
      syncPoint.flush := 1;
      Break;
    end;
    Inc(pos);
  end;
  Result := syncPoint;
end;

function ZSTDMT_nextInputSizeHint(mtctx: PZSTDMT_CCtx): size_t;
var
  m: PZSTDMT_CCtx_s;
begin
  m := PZSTDMT_CCtx_s(mtctx);
  Result := m^.targetSectionSize - m^.inBuff.filled;
  if Result = 0 then Result := m^.targetSectionSize;
end;

{ ZSTDMT_compressStream_generic() :
  internal use only - exposed to be invoked from zstd_compress.c
  assumption : output and input are valid (pos <= size)
  @return : minimum amount of data remaining to flush, 0 if none }
function ZSTDMT_compressStream_generic(mtctx: PZSTDMT_CCtx; var output: TZSTD_outBuffer;
  var input: TZSTD_inBuffer; endOp: Integer): size_t;
var
  m: PZSTDMT_CCtx_s;
  forwardInputProgress: Boolean;
  syncPoint: TZMT_SyncPoint;
  jobSize, remainingToFlush: size_t;
begin
  m := PZSTDMT_CCtx_s(mtctx);
  forwardInputProgress := False;

  if (m^.frameEnded <> 0) and (endOp = ZSTD_e_continue) then
  begin
    { current frame being ended. Only flush/end are allowed }
    Result := ZSTD_ERROR(ZSTD_error_stage_wrong);
    Exit;
  end;

  { fill input buffer }
  if (m^.jobReady = 0) and (input.size > input.pos) then
  begin
    { support NULL input }
    if m^.inBuff.buffer.start = nil then
      ZSTDMT_tryGetInputRange(m); { failure : no free input space yet, all jobs are in use }
    if m^.inBuff.buffer.start <> nil then
    begin
      syncPoint := findSynchronizationPoint(m, input);
      if (syncPoint.flush <> 0) and (endOp = ZSTD_e_continue) then
        endOp := ZSTD_e_flush;
      Move((PByte(input.src) + input.pos)^, (PByte(m^.inBuff.buffer.start) + m^.inBuff.filled)^,
        syncPoint.toLoad);
      Inc(input.pos, syncPoint.toLoad);
      Inc(m^.inBuff.filled, syncPoint.toLoad);
      forwardInputProgress := syncPoint.toLoad > 0;
    end;
  end;
  if (input.pos < input.size) and (endOp = ZSTD_e_end) then
  begin
    { Can't end yet because the input is not fully consumed.
      We are in one of these cases:
      - mtctx->inBuff is NULL & empty: we couldn't get an input buffer so don't create a new job.
      - We filled the input buffer: flush this job but don't end the frame.
      - We hit a synchronization point: flush this job but don't end the frame. }
    endOp := ZSTD_e_flush;
  end;

  if (m^.jobReady <> 0) or (m^.inBuff.filled >= m^.targetSectionSize) or
     ((endOp <> ZSTD_e_continue) and (m^.inBuff.filled > 0)) or
     ((endOp = ZSTD_e_end) and (m^.frameEnded = 0)) then
  begin
    { must finish the frame with a zero-size block }
    jobSize := m^.inBuff.filled;
    Result := ZSTDMT_createCompressionJob(m, jobSize, endOp);
    if ERR_isError(Result) then Exit;
  end;

  { check for potential compressed data ready to be flushed }
  remainingToFlush := ZSTDMT_flushProduced(m, output, not forwardInputProgress, endOp); { block if there was no forward input progress }
  if input.pos < input.size then
  begin
    if remainingToFlush > 1 then Result := remainingToFlush else Result := 1; { input not fully consumed : do not flush yet }
    Exit;
  end;
  Result := remainingToFlush;
end;

{$ENDIF ZSTD_NO_MULTITHREAD}

end.
