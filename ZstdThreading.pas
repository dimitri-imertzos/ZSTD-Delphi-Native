{ ZstdThreading.pas - Pure Pascal port of zstd 1.5.7 lib/common/threading.c
  and lib/common/pool.c (mutex / condition variable wrappers + thread pool).

  Copyright (c) Meta Platforms, Inc. and affiliates (original C code, BSD).
  Pascal translation for Delphi (XE2+) and Free Pascal (Delphi mode).

  Platforms:
    Windows (Delphi or FPC): CRITICAL_SECTION + CONDITION_VARIABLE
                             (Windows Vista or newer).
    Unix (FPC only)        : pthreads. The program must list "cthreads" as its
                             first unit, as for every threaded FPC program.
  Anything else defines ZSTD_NO_MULTITHREAD (see ZstdDefines.inc), and the
  compressor then works single-threaded, like a C build without
  ZSTD_MULTITHREAD. }
unit ZstdThreading;

{$I ZstdDefines.inc}

interface

{$IFNDEF ZSTD_NO_MULTITHREAD}

uses
  ZstdCommon,
{$IFDEF MSWINDOWS}
  Windows,
{$ELSE}
  UnixType, pthreads,
{$ENDIF}
  Classes;

type
{$IFDEF MSWINDOWS}
  TZSTD_pthread_mutex = TRTLCriticalSection;
  TZSTD_pthread_cond = record
    Ptr: Pointer;
  end;
{$ELSE}
  TZSTD_pthread_mutex = pthread_mutex_t;
  TZSTD_pthread_cond = pthread_cond_t;
{$ENDIF}
  PZSTD_pthread_mutex = ^TZSTD_pthread_mutex;
  PZSTD_pthread_cond = ^TZSTD_pthread_cond;

{ All functions return 0 on success (pthread convention). }
function ZSTD_pthread_mutex_init(var m: TZSTD_pthread_mutex): Integer;
procedure ZSTD_pthread_mutex_destroy(var m: TZSTD_pthread_mutex);
procedure ZSTD_pthread_mutex_lock(var m: TZSTD_pthread_mutex); {$IFDEF HAS_INLINE}inline;{$ENDIF}
procedure ZSTD_pthread_mutex_unlock(var m: TZSTD_pthread_mutex); {$IFDEF HAS_INLINE}inline;{$ENDIF}
function ZSTD_pthread_cond_init(var c: TZSTD_pthread_cond): Integer;
procedure ZSTD_pthread_cond_destroy(var c: TZSTD_pthread_cond);
procedure ZSTD_pthread_cond_wait(var c: TZSTD_pthread_cond; var m: TZSTD_pthread_mutex);
procedure ZSTD_pthread_cond_signal(var c: TZSTD_pthread_cond);
procedure ZSTD_pthread_cond_broadcast(var c: TZSTD_pthread_cond);

{ ---- thread pool (pool.c) ---- }
type
  TPOOL_function = procedure(opaque: Pointer);

  TPOOL_job = record
    func: TPOOL_function;
    opaque: Pointer;
  end;
  PPOOL_job = ^TPOOL_job;

  PPOOL_ctx = ^TPOOL_ctx;

  TZSTD_poolThread = class(TThread)
  private
    FCtx: PPOOL_ctx;
  protected
    procedure Execute; override;
  public
    constructor Create(ctx: PPOOL_ctx);
  end;

  TPOOL_ctx = record
    threads: array of TZSTD_poolThread;
    threadCapacity: size_t;
    threadLimit: size_t;
    { The queue is a circular buffer }
    queue: PPOOL_job;
    queueHead: size_t;
    queueTail: size_t;
    queueSize: size_t;
    { The number of threads working on jobs }
    numThreadsBusy: size_t;
    { Indicates if the queue is empty }
    queueEmpty: Integer;
    { The mutex protects the queue }
    queueMutex: TZSTD_pthread_mutex;
    { Condition variable for pushers to wait on when the queue is full }
    queuePushCond: TZSTD_pthread_cond;
    { Condition variable for poppers to wait on when the queue is empty }
    queuePopCond: TZSTD_pthread_cond;
    { Indicates if the queue is shutting down }
    shutdown: Integer;
  end;

  PZSTD_threadPool = PPOOL_ctx;

function POOL_create(numThreads, queueSize: size_t): PPOOL_ctx;
procedure POOL_free(ctx: PPOOL_ctx);
procedure POOL_joinJobs(ctx: PPOOL_ctx);
{ returns 0 on success, 1 on error }
function POOL_resize(ctx: PPOOL_ctx; numThreads: size_t): Integer;
function POOL_sizeof(ctx: PPOOL_ctx): size_t;
procedure POOL_add(ctx: PPOOL_ctx; func: TPOOL_function; opaque: Pointer);
{ returns 1 if the job was queued, 0 if the queue is full }
function POOL_tryAdd(ctx: PPOOL_ctx; func: TPOOL_function; opaque: Pointer): Integer;

{ public: a pool that several CCtx can share (ZSTD_CCtx_refThreadPool) }
function ZSTD_createThreadPool(numThreads: size_t): PZSTD_threadPool;
procedure ZSTD_freeThreadPool(pool: PZSTD_threadPool);

{$ENDIF ZSTD_NO_MULTITHREAD}

implementation

{$IFNDEF ZSTD_NO_MULTITHREAD}

{$IFDEF MSWINDOWS}
procedure InitializeConditionVariable(var cv: TZSTD_pthread_cond); stdcall;
  external 'kernel32.dll' name 'InitializeConditionVariable';
function SleepConditionVariableCS(var cv: TZSTD_pthread_cond; var cs: TRTLCriticalSection;
  dwMilliseconds: DWORD): BOOL; stdcall; external 'kernel32.dll' name 'SleepConditionVariableCS';
procedure WakeConditionVariable(var cv: TZSTD_pthread_cond); stdcall;
  external 'kernel32.dll' name 'WakeConditionVariable';
procedure WakeAllConditionVariable(var cv: TZSTD_pthread_cond); stdcall;
  external 'kernel32.dll' name 'WakeAllConditionVariable';

function ZSTD_pthread_mutex_init(var m: TZSTD_pthread_mutex): Integer;
begin
  InitializeCriticalSection(m);
  Result := 0;
end;

procedure ZSTD_pthread_mutex_destroy(var m: TZSTD_pthread_mutex);
begin
  DeleteCriticalSection(m);
end;

procedure ZSTD_pthread_mutex_lock(var m: TZSTD_pthread_mutex);
begin
  EnterCriticalSection(m);
end;

procedure ZSTD_pthread_mutex_unlock(var m: TZSTD_pthread_mutex);
begin
  LeaveCriticalSection(m);
end;

function ZSTD_pthread_cond_init(var c: TZSTD_pthread_cond): Integer;
begin
  InitializeConditionVariable(c);
  Result := 0;
end;

procedure ZSTD_pthread_cond_destroy(var c: TZSTD_pthread_cond);
begin
  { nothing to do for Windows condition variables }
end;

procedure ZSTD_pthread_cond_wait(var c: TZSTD_pthread_cond; var m: TZSTD_pthread_mutex);
begin
  SleepConditionVariableCS(c, m, INFINITE);
end;

procedure ZSTD_pthread_cond_signal(var c: TZSTD_pthread_cond);
begin
  WakeConditionVariable(c);
end;

procedure ZSTD_pthread_cond_broadcast(var c: TZSTD_pthread_cond);
begin
  WakeAllConditionVariable(c);
end;

{$ELSE}

function ZSTD_pthread_mutex_init(var m: TZSTD_pthread_mutex): Integer;
begin
  Result := pthread_mutex_init(@m, nil);
end;

procedure ZSTD_pthread_mutex_destroy(var m: TZSTD_pthread_mutex);
begin
  pthread_mutex_destroy(@m);
end;

procedure ZSTD_pthread_mutex_lock(var m: TZSTD_pthread_mutex);
begin
  pthread_mutex_lock(@m);
end;

procedure ZSTD_pthread_mutex_unlock(var m: TZSTD_pthread_mutex);
begin
  pthread_mutex_unlock(@m);
end;

function ZSTD_pthread_cond_init(var c: TZSTD_pthread_cond): Integer;
begin
  Result := pthread_cond_init(@c, nil);
end;

procedure ZSTD_pthread_cond_destroy(var c: TZSTD_pthread_cond);
begin
  pthread_cond_destroy(@c);
end;

procedure ZSTD_pthread_cond_wait(var c: TZSTD_pthread_cond; var m: TZSTD_pthread_mutex);
begin
  pthread_cond_wait(@c, @m);
end;

procedure ZSTD_pthread_cond_signal(var c: TZSTD_pthread_cond);
begin
  pthread_cond_signal(@c);
end;

procedure ZSTD_pthread_cond_broadcast(var c: TZSTD_pthread_cond);
begin
  pthread_cond_broadcast(@c);
end;

{$ENDIF}

{ ---- pool ---- }

{ POOL_thread() :
  Work thread for the thread pool.
  Waits for jobs and executes them. }
procedure POOL_thread(ctx: PPOOL_ctx);
var
  job: TPOOL_job;
begin
  if ctx = nil then Exit;
  while True do
  begin
    { Lock the mutex and wait for a non-empty queue or until shutdown }
    ZSTD_pthread_mutex_lock(ctx^.queueMutex);
    while (ctx^.queueEmpty <> 0) or (ctx^.numThreadsBusy >= ctx^.threadLimit) do
    begin
      if ctx^.shutdown <> 0 then
      begin
        { even if !queueEmpty, (possible if numThreadsBusy >= threadLimit),
          a few threads will be shutdown while !queueEmpty,
          but enough threads will remain active to finish the queue }
        ZSTD_pthread_mutex_unlock(ctx^.queueMutex);
        Exit;
      end;
      ZSTD_pthread_cond_wait(ctx^.queuePopCond, ctx^.queueMutex);
    end;
    { Pop a job off the queue }
    job := PPOOL_job(PByte(ctx^.queue) + ctx^.queueHead * SizeOf(TPOOL_job))^;
    ctx^.queueHead := (ctx^.queueHead + 1) mod ctx^.queueSize;
    Inc(ctx^.numThreadsBusy);
    ctx^.queueEmpty := Ord(ctx^.queueHead = ctx^.queueTail);
    { Unlock the mutex, signal a pusher, and run the job }
    ZSTD_pthread_cond_signal(ctx^.queuePushCond);
    ZSTD_pthread_mutex_unlock(ctx^.queueMutex);

    job.func(job.opaque);

    { If the intended queue size was 0, signal after finishing job }
    ZSTD_pthread_mutex_lock(ctx^.queueMutex);
    Dec(ctx^.numThreadsBusy);
    ZSTD_pthread_cond_signal(ctx^.queuePushCond);
    ZSTD_pthread_mutex_unlock(ctx^.queueMutex);
  end;
end;

constructor TZSTD_poolThread.Create(ctx: PPOOL_ctx);
begin
  FCtx := ctx;
  inherited Create(True); { created suspended, started by POOL_startThread }
end;

procedure TZSTD_poolThread.Execute;
begin
  POOL_thread(FCtx);
end;

function POOL_startThread(ctx: PPOOL_ctx; idx: size_t): Boolean;
var
  t: TZSTD_poolThread;
begin
  Result := False;
  try
    t := TZSTD_poolThread.Create(ctx);
  except
    Exit;
  end;
  ctx^.threads[idx] := t;
  t.Start;
  Result := True;
end;

function ZSTD_createThreadPool(numThreads: size_t): PZSTD_threadPool;
begin
  Result := POOL_create(numThreads, 0);
end;

function POOL_create(numThreads, queueSize: size_t): PPOOL_ctx;
var
  ctx: PPOOL_ctx;
  err: Integer;
  i: size_t;
begin
  Result := nil;
  { Check parameters }
  if numThreads = 0 then Exit;
  { Allocate the context and zero initialize }
  New(ctx);
  FillChar(ctx^, SizeOf(TPOOL_ctx), 0);
  Pointer(ctx^.threads) := nil;
  { Initialize the job queue.
    It needs one extra space since one space is wasted to differentiate
    empty and full queues. }
  ctx^.queueSize := queueSize + 1;
  GetMem(ctx^.queue, ctx^.queueSize * SizeOf(TPOOL_job));
  FillChar(ctx^.queue^, ctx^.queueSize * SizeOf(TPOOL_job), 0);
  ctx^.queueHead := 0;
  ctx^.queueTail := 0;
  ctx^.numThreadsBusy := 0;
  ctx^.queueEmpty := 1;
  err := 0;
  err := err or ZSTD_pthread_mutex_init(ctx^.queueMutex);
  err := err or ZSTD_pthread_cond_init(ctx^.queuePushCond);
  err := err or ZSTD_pthread_cond_init(ctx^.queuePopCond);
  if err <> 0 then
  begin
    FreeMem(ctx^.queue);
    Dispose(ctx);
    Exit;
  end;
  ctx^.shutdown := 0;
  { Allocate space for the thread handles }
  SetLength(ctx^.threads, numThreads);
  ctx^.threadCapacity := 0;
  { Initialize the threads }
  i := 0;
  while i < numThreads do
  begin
    if not POOL_startThread(ctx, i) then
    begin
      ctx^.threadCapacity := i;
      POOL_free(ctx);
      Exit;
    end;
    Inc(i);
  end;
  ctx^.threadCapacity := numThreads;
  ctx^.threadLimit := numThreads;
  Result := ctx;
end;

{ POOL_join() :
  Shutdown the queue, wake any sleeping threads, and join all of the threads. }
procedure POOL_join(ctx: PPOOL_ctx);
var
  i: size_t;
begin
  { Shut down the queue }
  ZSTD_pthread_mutex_lock(ctx^.queueMutex);
  ctx^.shutdown := 1;
  ZSTD_pthread_mutex_unlock(ctx^.queueMutex);
  { Wake up sleeping threads }
  ZSTD_pthread_cond_broadcast(ctx^.queuePushCond);
  ZSTD_pthread_cond_broadcast(ctx^.queuePopCond);
  { Join all of the threads }
  i := 0;
  while i < ctx^.threadCapacity do
  begin
    if ctx^.threads[i] <> nil then
    begin
      ctx^.threads[i].WaitFor;
      ctx^.threads[i].Free;
      ctx^.threads[i] := nil;
    end;
    Inc(i);
  end;
end;

procedure POOL_free(ctx: PPOOL_ctx);
begin
  if ctx = nil then Exit;
  POOL_join(ctx);
  ZSTD_pthread_mutex_destroy(ctx^.queueMutex);
  ZSTD_pthread_cond_destroy(ctx^.queuePushCond);
  ZSTD_pthread_cond_destroy(ctx^.queuePopCond);
  FreeMem(ctx^.queue);
  SetLength(ctx^.threads, 0);
  Dispose(ctx);
end;

procedure ZSTD_freeThreadPool(pool: PZSTD_threadPool);
begin
  POOL_free(pool);
end;

{ POOL_joinJobs() :
  Waits for all queued jobs to finish executing. }
procedure POOL_joinJobs(ctx: PPOOL_ctx);
begin
  ZSTD_pthread_mutex_lock(ctx^.queueMutex);
  while (ctx^.queueEmpty = 0) or (ctx^.numThreadsBusy > 0) do
    ZSTD_pthread_cond_wait(ctx^.queuePushCond, ctx^.queueMutex);
  ZSTD_pthread_mutex_unlock(ctx^.queueMutex);
end;

function POOL_sizeof(ctx: PPOOL_ctx): size_t;
begin
  if ctx = nil then
  begin
    Result := 0; { supports sizeof NULL }
    Exit;
  end;
  Result := SizeOf(TPOOL_ctx) + ctx^.queueSize * SizeOf(TPOOL_job) +
    ctx^.threadCapacity * SizeOf(Pointer);
end;

{ @return : 0 on success, 1 on error }
function POOL_resize_internal(ctx: PPOOL_ctx; numThreads: size_t): Integer;
var
  threadId: size_t;
begin
  if numThreads <= ctx^.threadCapacity then
  begin
    if numThreads = 0 then
    begin
      Result := 1;
      Exit;
    end;
    ctx^.threadLimit := numThreads;
    Result := 0;
    Exit;
  end;
  { numThreads > threadCapacity }
  SetLength(ctx^.threads, numThreads);
  { Initialize additional threads }
  threadId := ctx^.threadCapacity;
  while threadId < numThreads do
  begin
    if not POOL_startThread(ctx, threadId) then
    begin
      ctx^.threadCapacity := threadId;
      Result := 1;
      Exit;
    end;
    Inc(threadId);
  end;
  { successfully expanded }
  ctx^.threadCapacity := numThreads;
  ctx^.threadLimit := numThreads;
  Result := 0;
end;

{ @return : 0 on success, 1 on error }
function POOL_resize(ctx: PPOOL_ctx; numThreads: size_t): Integer;
begin
  if ctx = nil then
  begin
    Result := 1;
    Exit;
  end;
  ZSTD_pthread_mutex_lock(ctx^.queueMutex);
  Result := POOL_resize_internal(ctx, numThreads);
  ZSTD_pthread_cond_broadcast(ctx^.queuePopCond);
  ZSTD_pthread_mutex_unlock(ctx^.queueMutex);
end;

{ Returns 1 if the queue is full and 0 otherwise.
  When queueSize is 1 (pool was created with an intended queueSize of 0),
  then a queue is empty if there is a thread free _and_ no job is waiting. }
function isQueueFull(ctx: PPOOL_ctx): Boolean;
begin
  if ctx^.queueSize > 1 then
    Result := ctx^.queueHead = ((ctx^.queueTail + 1) mod ctx^.queueSize)
  else
    Result := (ctx^.numThreadsBusy = ctx^.threadLimit) or (ctx^.queueEmpty = 0);
end;

procedure POOL_add_internal(ctx: PPOOL_ctx; func: TPOOL_function; opaque: Pointer);
var
  job: PPOOL_job;
begin
  if ctx^.shutdown <> 0 then Exit;
  ctx^.queueEmpty := 0;
  job := PPOOL_job(PByte(ctx^.queue) + ctx^.queueTail * SizeOf(TPOOL_job));
  job^.func := func;
  job^.opaque := opaque;
  ctx^.queueTail := (ctx^.queueTail + 1) mod ctx^.queueSize;
  ZSTD_pthread_cond_signal(ctx^.queuePopCond);
end;

procedure POOL_add(ctx: PPOOL_ctx; func: TPOOL_function; opaque: Pointer);
begin
  ZSTD_pthread_mutex_lock(ctx^.queueMutex);
  { Wait until there is space in the queue for the new job }
  while isQueueFull(ctx) and (ctx^.shutdown = 0) do
    ZSTD_pthread_cond_wait(ctx^.queuePushCond, ctx^.queueMutex);
  POOL_add_internal(ctx, func, opaque);
  ZSTD_pthread_mutex_unlock(ctx^.queueMutex);
end;

function POOL_tryAdd(ctx: PPOOL_ctx; func: TPOOL_function; opaque: Pointer): Integer;
begin
  ZSTD_pthread_mutex_lock(ctx^.queueMutex);
  if isQueueFull(ctx) then
  begin
    ZSTD_pthread_mutex_unlock(ctx^.queueMutex);
    Result := 0;
    Exit;
  end;
  POOL_add_internal(ctx, func, opaque);
  ZSTD_pthread_mutex_unlock(ctx^.queueMutex);
  Result := 1;
end;

{$ENDIF ZSTD_NO_MULTITHREAD}

end.
