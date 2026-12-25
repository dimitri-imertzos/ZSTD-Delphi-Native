# Native zstd 1.5.7 for Delphi — porting status

All three phases are done. `ZSTDLib.pas` is now pure Pascal: same unit name, same types and
same function names as the C-object version, so `ZSTDStream.pas` compiles **unchanged**.
No `.obj` / `.o` files, no `libc`, no asm, no DLL.

## Installing

1. Remove the old `ZSTDLib.pas` and the `Win32\*.obj` / `Win64_singlethreaded\*.o` folders
   from the project (and `libc` / `xxhashlib` if nothing else uses them).
2. Add the units below to the project (or to the search path).
3. Build. `ZSTDStream.pas` needs no edits. `ZstdNativeDec` from phase 1 is no longer needed —
   remove it from the `uses` clause if you added it.

Compiles with Delphi XE2+ (Win32 and Win64) and Free Pascal 3.2 (Delphi mode).

## Units

| Unit | Ported from |
|---|---|
| `ZstdDefines.inc` | shared compiler switches; `ZSTD_NO_MULTITHREAD` switch |
| `ZstdCommon.pas` | `error_private`, `mem.h`, `bits.h`, `bitstream.h`, `entropy_common.c`, `fse_decompress.c`, XXH64 |
| `ZstdHufDec.pas` | `huf_decompress.c` |
| `ZstdDecompress.pas` | `zstd_decompress_block.c`, `zstd_decompress.c`, `zstd_ddict.c` |
| `ZstdEntropyEnc.pas` | `hist.c`, `fse_compress.c`, `huf_compress.c`, bit writer |
| `ZstdCompressInternal.pas` | `zstd_compress_internal.h` (types, hashes, window, seqStore) |
| `ZstdCompressLitSeq.pas` | `zstd_compress_literals.c`, `zstd_compress_sequences.c`, `zstd_preSplit.c` |
| `ZstdFast.pas`, `ZstdDoubleFast.pas` | `zstd_fast.c`, `zstd_double_fast.c` |
| `ZstdLazy.pas` | `zstd_lazy.c` (greedy / lazy / lazy2 / btlazy2, hash chain, row hash) |
| `ZstdOpt.pas` | `zstd_opt.c` (btopt / btultra / btultra2) |
| `ZstdLdm.pas` | `zstd_ldm.c` |
| `ZstdCompress.pas` | `zstd_compress.c`, `zstd_compress_superblock.c` (CCtx, params, dictionaries, CDict, prefix, block splitter, streaming) |
| `ZstdThreading.pas` | `threading.c`, `pool.c` (mutex / condition variable, worker pool on `TThread`) |
| `ZstdMT.pas` | `zstdmt_compress.c` (nbWorkers ≥ 1) |
| `ZSTDLib.pas` | facade with the original `ZSTDLib.pas` interface |

## Verification (against the C library 1.5.7)

Compression output is compared **byte for byte** with libzstd for the same API call sequence:

| Suite | Content | Result |
|---|---|---|
| levels −5…4 | all corpus files, one-shot / CCtx | 78 / 78 identical |
| streaming, dictionaries, prefix, CDict, parameters | chunked input/output, flush, dict / refPrefix / CDict, about 30 parameter keys | 376 / 376 |
| levels 4…15 / 16…22 | lazy, row hash, btlazy2, btopt, btultra, btultra2 | 156 / 156, 91 / 91 |
| long distance matching | `ldm=1`, windowLog up to 27, the original config | 70 / 70 |
| targetCBlockSize, block splitter | superblocks, pre/post splitter | 70 / 70 |
| multithreading | nbWorkers 1…16, job sizes, overlapLog, rsyncable, LDM, checksum, dict/prefix, flush, 777-byte output buffer, CCtx reuse; each run 3–4× | 38 / 38 |
| `ZSTDStream.pas` classes | `TZSTDCompressStream` (both constructors), `ZstdCompress`, `ZSTDStreamComp`, 9 parameter sets incl. `t` = 2 / 4 | 46 / 46 identical, all round-trips OK |

The decoder suite of phase 1 (123 reference frames, dictionaries, fuzzing) still passes, and
every `ZSTDStream.pas` decoder class reads what the native compressor writes.
The compressor suites also pass as a 32-bit build, except the configurations that need
more address space than 32-bit allows (see below).

## Memory notes (same as the C library)

- The default `TZSTDCompressStream.Create(AOutput)` settings (`hashLog 30`, `chainLog 29`,
  lazy2 + LDM) allocate about 2.5 GB of tables. This works on Win64 but cannot work on Win32.
- On 32-bit, multithreaded streaming at levels ≥ 20 (windowLog 27 + automatic LDM) needs a
  2–2.5 GB input ring buffer and fails with `memory_allocation` once nbWorkers ≥ 2.
- On allocation failure the functions return a zstd `memory_allocation` error instead of raising.

## Speed (FPC 3.2.2, x64)

Compression runs at roughly 35–70 % of the speed of C (C uses compiler intrinsics and
hand-tuned inlining): level 1 ≈ 150 MB/s, level 3 ≈ 85 MB/s, level 9 ≈ 30 MB/s,
level 19 ≈ 3 MB/s on the test machine. Decompression: 380–700 MB/s.
nbWorkers scales across cores just as the C library does (same job sizes).
Delphi's code generator differs from FPC's, so measure on your own build.

## Behavioural differences vs C

- Custom allocators (`ZSTD_customMem`) are ignored; the Pascal memory manager is always used.
- Not ported: external sequence producer, `ZSTD_compressSequences`, dedicated dictionary search,
  legacy (pre-v0.8) frames, `ZSTD_d_refMultipleDDicts`.
- Internal C entry points that take pointers to C structures (`ZSTD_selectBlockCompressor`,
  `ZSTD_resetSeqStore`, `ZSTD_seqToCodes`, `ZSTD_loadDEntropy`, `ZSTD_buildBlockEntropyStats`)
  are not in the facade.
- Multithreading needs Windows Vista or newer (`CONDITION_VARIABLE`). With FPC on Unix the program
  must list `cthreads` first. Define `ZSTD_NO_MULTITHREAD` to build without threads
  (`nbWorkers <> 0` then returns `parameter_unsupported`, as in a C build without MT).

## Additions to the facade

`ZSTD_defaultCLevel`, `ZSTD_CCtx_getParameter`, `ZSTD_CCtx_loadDictionary_byReference`,
`ZSTD_CCtx_refPrefix_advanced`, `ZSTD_DCtx_refPrefix_advanced`, `ZSTD_compressStream2_simpleArgs`,
`ZSTD_initCStream_srcSize`, `ZSTD_getFrameProgression`, `ZSTD_toFlushNow`,
`ZSTD_createCCtxParams` / `ZSTD_freeCCtxParams` / `ZSTD_CCtxParams_init` / `ZSTD_CCtxParams_setParameter`,
`ZSTD_decompressBound`, `ZSTD_isFrame`, `ZSTD_createThreadPool` / `ZSTD_freeThreadPool` /
`ZSTD_CCtx_refThreadPool`, named experimental parameters (`ZSTD_c_rsyncable`, `ZSTD_c_format`,
`ZSTD_c_targetCBlockSize`, `ZSTD_c_useRowMatchFinder`, `ZSTD_c_maxBlockSize`, … up to
`ZSTD_c_experimentalParam20`).
