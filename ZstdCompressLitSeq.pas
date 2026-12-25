{ ZstdCompressLitSeq.pas - Pure Pascal port of zstd 1.5.7
  Port of: lib/compress/zstd_compress_literals.c
           lib/compress/zstd_compress_sequences.c
           lib/compress/zstd_preSplit.c

  Copyright (c) Meta Platforms, Inc. and affiliates (original C code, BSD).
  Pascal translation for Delphi (XE2+) and Free Pascal (Delphi mode). }
unit ZstdCompressLitSeq;

{$I ZstdDefines.inc}

interface

uses
  ZstdCommon, ZstdEntropyEnc, ZstdCompressInternal;

const
  { ZSTD_DefaultPolicy_e }
  ZSTD_defaultDisallowed = 0;
  ZSTD_defaultAllowed = 1;

{ ---- literals ---- }
function ZSTD_noCompressLiterals(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressRleLiteralsBlock(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressLiterals(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t;
  prevHuf, nextHuf: PZSTD_hufCTables; strategy: Integer; disableLiteralCompression: Boolean;
  suspectUncompressible: Boolean; bmi2: Integer): size_t;

{ ---- sequences ---- }
function ZSTD_fseBitCost(ctable: PU32; count: PU32; max: U32): size_t;
function ZSTD_crossEntropyCost(norm: PS16; accuracyLog: U32; count: PU32; max: U32): size_t;
function ZSTD_selectEncodingType(repeatMode: PInteger; count: PU32; max: U32; mostFrequent, nbSeq: size_t;
  FSELog: U32; prevCTable: PU32; defaultNorm: PS16; defaultNormLog: U32; isDefaultAllowed: Integer;
  strategy: Integer): Integer;
function ZSTD_buildCTable(dst: Pointer; dstCapacity: size_t; nextCTable: PU32; FSELog: U32; typ: Integer;
  count: PU32; max: U32; codeTable: PByte; nbSeq: size_t; defaultNorm: PS16; defaultNormLog, defaultMax: U32;
  prevCTable: PU32; prevCTableSize: size_t): size_t;
function ZSTD_encodeSequences(dst: Pointer; dstCapacity: size_t;
  CTable_MatchLength: PU32; mlCodeTable: PByte;
  CTable_OffsetBits: PU32; ofCodeTable: PByte;
  CTable_LitLength: PU32; llCodeTable: PByte;
  sequences: PSeqDef; nbSeq: size_t; longOffsets: Integer): size_t;

{ ---- pre-block splitter ---- }
function ZSTD_splitBlock(blockStart: Pointer; blockSize: size_t; level: Integer): size_t;

implementation

{ ======================================================================
  Literals
  ====================================================================== }

function ZSTD_noCompressLiterals(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;
var
  ostart: PByte;
  flSize: U32;
begin
  ostart := dst;
  flSize := 1 + Ord(srcSize > 31) + Ord(srcSize > 4095);
  if srcSize + flSize > dstCapacity then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  case flSize of
    1: ostart[0] := Byte(U32(set_basic) + U32(srcSize shl 3));
    2: MEM_writeLE16(ostart, U16(U32(set_basic) + (1 shl 2) + U32(srcSize shl 4)));
    3: MEM_writeLE32(ostart, U32(U32(set_basic) + (3 shl 2) + U32(srcSize shl 4)));
  end;
  if srcSize > 0 then
    Move(src^, (ostart + flSize)^, srcSize);
  Result := srcSize + flSize;
end;

function allBytesIdentical(src: PByte; srcSize: size_t): Boolean;
var
  b: Byte;
  p: size_t;
begin
  b := src[0];
  for p := 1 to srcSize - 1 do
    if src[p] <> b then
    begin
      Result := False;
      Exit;
    end;
  Result := True;
end;

function ZSTD_compressRleLiteralsBlock(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t): size_t;
var
  ostart: PByte;
  flSize: U32;
begin
  ostart := dst;
  flSize := 1 + Ord(srcSize > 31) + Ord(srcSize > 4095);
  case flSize of
    1: ostart[0] := Byte(U32(set_rle) + U32(srcSize shl 3));
    2: MEM_writeLE16(ostart, U16(U32(set_rle) + (1 shl 2) + U32(srcSize shl 4)));
    3: MEM_writeLE32(ostart, U32(U32(set_rle) + (3 shl 2) + U32(srcSize shl 4)));
  end;
  ostart[flSize] := PByte(src)^;
  Result := flSize + 1;
end;

function ZSTD_minLiteralsToCompress(strategy, huf_repeat: Integer): size_t;
var
  shift: Integer;
begin
  shift := 9 - strategy;
  if shift > 3 then
    shift := 3;
  if huf_repeat = HUF_repeat_valid then
    Result := 6
  else
    Result := size_t(8) shl shift;
end;

function ZSTD_compressLiterals(dst: Pointer; dstCapacity: size_t; src: Pointer; srcSize: size_t;
  prevHuf, nextHuf: PZSTD_hufCTables; strategy: Integer; disableLiteralCompression: Boolean;
  suspectUncompressible: Boolean; bmi2: Integer): size_t;
var
  lhSize, cLitSize, minGain: size_t;
  ostart: PByte;
  singleStream: Boolean;
  hType: Integer;
  repeat_: Integer;
  flags: Integer;
  lhc: U32;
begin
  lhSize := 3 + Ord(srcSize >= 1024) + Ord(srcSize >= 16 * 1024);
  ostart := dst;
  singleStream := srcSize < 256;
  hType := set_compressed;

  Move(prevHuf^, nextHuf^, SizeOf(TZSTD_hufCTables));

  if disableLiteralCompression then
  begin
    Result := ZSTD_noCompressLiterals(dst, dstCapacity, src, srcSize);
    Exit;
  end;

  if srcSize < ZSTD_minLiteralsToCompress(strategy, prevHuf^.repeatMode) then
  begin
    Result := ZSTD_noCompressLiterals(dst, dstCapacity, src, srcSize);
    Exit;
  end;

  if dstCapacity < lhSize + 1 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;

  repeat_ := prevHuf^.repeatMode;
  flags := 0;
  if bmi2 <> 0 then flags := flags or HUF_flags_bmi2;
  if (strategy < ZSTD_lazy) and (srcSize <= 1024) then flags := flags or HUF_flags_preferRepeat;
  if strategy >= ZSTD_btultra then flags := flags or HUF_flags_optimalDepth;
  if suspectUncompressible then flags := flags or HUF_flags_suspectUncompressible;

  if (repeat_ = HUF_repeat_valid) and (lhSize = 3) then
    singleStream := True;
  if singleStream then
    cLitSize := HUF_compress1X_repeat(ostart + lhSize, dstCapacity - lhSize, src, srcSize,
      HUF_SYMBOLVALUE_MAX, LitHufLog, @nextHuf^.CTable[0], @repeat_, flags)
  else
    cLitSize := HUF_compress4X_repeat(ostart + lhSize, dstCapacity - lhSize, src, srcSize,
      HUF_SYMBOLVALUE_MAX, LitHufLog, @nextHuf^.CTable[0], @repeat_, flags);
  if repeat_ <> HUF_repeat_none then
    hType := set_repeat; { reused the existing table }

  minGain := ZSTD_minGain(srcSize, strategy);
  if (cLitSize = 0) or ERR_isError(cLitSize) or (cLitSize >= srcSize - minGain) then
  begin
    Move(prevHuf^, nextHuf^, SizeOf(TZSTD_hufCTables));
    Result := ZSTD_noCompressLiterals(dst, dstCapacity, src, srcSize);
    Exit;
  end;
  if cLitSize = 1 then
  begin
    if (srcSize >= 8) or allBytesIdentical(src, srcSize) then
    begin
      Move(prevHuf^, nextHuf^, SizeOf(TZSTD_hufCTables));
      Result := ZSTD_compressRleLiteralsBlock(dst, dstCapacity, src, srcSize);
      Exit;
    end;
  end;

  if hType = set_compressed then
    nextHuf^.repeatMode := HUF_repeat_check; { using a newly constructed table }

  case lhSize of
    3:
      begin
        lhc := U32(hType) + (U32(Ord(not singleStream)) shl 2) + (U32(srcSize) shl 4) + (U32(cLitSize) shl 14);
        MEM_writeLE24(ostart, lhc);
      end;
    4:
      begin
        lhc := U32(hType) + (2 shl 2) + (U32(srcSize) shl 4) + (U32(cLitSize) shl 18);
        MEM_writeLE32(ostart, lhc);
      end;
    5:
      begin
        lhc := U32(hType) + (3 shl 2) + (U32(srcSize) shl 4) + (U32(cLitSize) shl 22);
        MEM_writeLE32(ostart, lhc);
        ostart[4] := Byte(cLitSize shr 10);
      end;
  end;
  Result := lhSize + cLitSize;
end;

{ ======================================================================
  Sequences
  ====================================================================== }

const
  kInverseProbabilityLog256: array[0..255] of U32 = (
    0, 2048, 1792, 1642, 1536, 1453, 1386, 1329, 1280, 1236, 1197, 1162,
    1130, 1100, 1073, 1047, 1024, 1001, 980, 960, 941, 923, 906, 889,
    874, 859, 844, 830, 817, 804, 791, 779, 768, 756, 745, 734,
    724, 714, 704, 694, 685, 676, 667, 658, 650, 642, 633, 626,
    618, 610, 603, 595, 588, 581, 574, 567, 561, 554, 548, 542,
    535, 529, 523, 517, 512, 506, 500, 495, 489, 484, 478, 473,
    468, 463, 458, 453, 448, 443, 438, 434, 429, 424, 420, 415,
    411, 407, 402, 398, 394, 390, 386, 382, 377, 373, 370, 366,
    362, 358, 354, 350, 347, 343, 339, 336, 332, 329, 325, 322,
    318, 315, 311, 308, 305, 302, 298, 295, 292, 289, 286, 282,
    279, 276, 273, 270, 267, 264, 261, 258, 256, 253, 250, 247,
    244, 241, 239, 236, 233, 230, 228, 225, 222, 220, 217, 215,
    212, 209, 207, 204, 202, 199, 197, 194, 192, 190, 187, 185,
    182, 180, 178, 175, 173, 171, 168, 166, 164, 162, 159, 157,
    155, 153, 151, 149, 146, 144, 142, 140, 138, 136, 134, 132,
    130, 128, 126, 123, 121, 119, 117, 115, 114, 112, 110, 108,
    106, 104, 102, 100, 98, 96, 94, 93, 91, 89, 87, 85,
    83, 82, 80, 78, 76, 74, 73, 71, 69, 67, 66, 64,
    62, 61, 59, 57, 55, 54, 52, 50, 49, 47, 46, 44,
    42, 41, 39, 37, 36, 34, 33, 31, 30, 28, 26, 25,
    23, 22, 20, 19, 17, 16, 14, 13, 11, 10, 8, 7,
    5, 4, 2, 1);

function ZSTD_getFSEMaxSymbolValue(ctable: PU32): U32;
begin
  Result := PU16(ctable)[1];
end;

function ZSTD_useLowProbCount(nbSeq: size_t): U32;
begin
  Result := Ord(nbSeq >= 2048);
end;

function ZSTD_NCountCost(count: PU32; max: U32; nbSeq: size_t; FSELog: U32): size_t;
var
  wksp: array[0..FSE_NCOUNTBOUND - 1] of Byte;
  norm: array[0..MaxSeq] of S16;
  tableLog: U32;
  err: size_t;
begin
  tableLog := FSE_optimalTableLog(FSELog, nbSeq, max);
  err := FSE_normalizeCount(@norm[0], tableLog, count, nbSeq, max, ZSTD_useLowProbCount(nbSeq));
  if ERR_isError(err) then
  begin
    Result := err;
    Exit;
  end;
  Result := FSE_writeNCount(@wksp[0], SizeOf(wksp), @norm[0], max, tableLog);
end;

function ZSTD_entropyCost(count: PU32; max: U32; total: size_t): size_t;
var
  cost, s, norm: U32;
begin
  cost := 0;
  for s := 0 to max do
  begin
    norm := U32((256 * UInt64(count[s])) div total);
    if (count[s] <> 0) and (norm = 0) then
      norm := 1;
    cost := cost + count[s] * kInverseProbabilityLog256[norm];
  end;
  Result := cost shr 8;
end;

function ZSTD_fseBitCost(ctable: PU32; count: PU32; max: U32): size_t;
const
  kAccuracyLog = 8;
var
  cost: size_t;
  s, tableLog, badCost, bitCost: U32;
  cstate: TFSE_CState;
begin
  cost := 0;
  FSE_initCState(cstate, ctable);
  if ZSTD_getFSEMaxSymbolValue(ctable) < max then
  begin
    Result := ZSTD_ERROR(ZSTD_error_GENERIC);
    Exit;
  end;
  for s := 0 to max do
  begin
    tableLog := cstate.stateLog;
    badCost := (tableLog + 1) shl kAccuracyLog;
    bitCost := FSE_bitCost(cstate.symbolTT, tableLog, s, kAccuracyLog);
    if count[s] = 0 then
      Continue;
    if bitCost >= badCost then
    begin
      Result := ZSTD_ERROR(ZSTD_error_GENERIC);
      Exit;
    end;
    cost := cost + size_t(count[s]) * bitCost;
  end;
  Result := cost shr kAccuracyLog;
end;

function ZSTD_crossEntropyCost(norm: PS16; accuracyLog: U32; count: PU32; max: U32): size_t;
var
  shift, s, normAcc, norm256: U32;
  cost: size_t;
begin
  shift := 8 - accuracyLog;
  cost := 0;
  for s := 0 to max do
  begin
    if norm[s] <> -1 then
      normAcc := U32(norm[s])
    else
      normAcc := 1;
    norm256 := normAcc shl shift;
    cost := cost + U32(count[s] * kInverseProbabilityLog256[norm256]);
  end;
  Result := cost shr 8;
end;

function ZSTD_selectEncodingType(repeatMode: PInteger; count: PU32; max: U32; mostFrequent, nbSeq: size_t;
  FSELog: U32; prevCTable: PU32; defaultNorm: PS16; defaultNormLog: U32; isDefaultAllowed: Integer;
  strategy: Integer): Integer;
const
  staticFse_nbSeq_max = 1000;
  baseLog = 3;
var
  mult, dynamicFse_nbSeq_min: size_t;
  basicCost, repeatCost, NCountCost, compressedCost: size_t;
begin
  if mostFrequent = nbSeq then
  begin
    repeatMode^ := FSE_repeat_none;
    if (isDefaultAllowed <> 0) and (nbSeq <= 2) then
    begin
      { Prefer set_basic over set_rle when there are 2 or fewer symbols }
      Result := set_basic;
      Exit;
    end;
    Result := set_rle;
    Exit;
  end;
  if strategy < ZSTD_lazy then
  begin
    if isDefaultAllowed <> 0 then
    begin
      mult := size_t(10 - strategy);
      dynamicFse_nbSeq_min := ((size_t(1) shl defaultNormLog) * mult) shr baseLog;
      if (repeatMode^ = FSE_repeat_valid) and (nbSeq < staticFse_nbSeq_max) then
      begin
        Result := set_repeat;
        Exit;
      end;
      if (nbSeq < dynamicFse_nbSeq_min) or (mostFrequent < (nbSeq shr (defaultNormLog - 1))) then
      begin
        repeatMode^ := FSE_repeat_none;
        Result := set_basic;
        Exit;
      end;
    end;
  end
  else
  begin
    if isDefaultAllowed <> 0 then
      basicCost := ZSTD_crossEntropyCost(defaultNorm, defaultNormLog, count, max)
    else
      basicCost := ZSTD_ERROR(ZSTD_error_GENERIC);
    if repeatMode^ <> FSE_repeat_none then
      repeatCost := ZSTD_fseBitCost(prevCTable, count, max)
    else
      repeatCost := ZSTD_ERROR(ZSTD_error_GENERIC);
    NCountCost := ZSTD_NCountCost(count, max, nbSeq, FSELog);
    compressedCost := (NCountCost shl 3) + ZSTD_entropyCost(count, max, nbSeq);
    if (basicCost <= repeatCost) and (basicCost <= compressedCost) then
    begin
      repeatMode^ := FSE_repeat_none;
      Result := set_basic;
      Exit;
    end;
    if repeatCost <= compressedCost then
    begin
      Result := set_repeat;
      Exit;
    end;
  end;
  repeatMode^ := FSE_repeat_check;
  Result := set_compressed;
end;

function ZSTD_buildCTable(dst: Pointer; dstCapacity: size_t; nextCTable: PU32; FSELog: U32; typ: Integer;
  count: PU32; max: U32; codeTable: PByte; nbSeq: size_t; defaultNorm: PS16; defaultNormLog, defaultMax: U32;
  prevCTable: PU32; prevCTableSize: size_t): size_t;
var
  op, oend: PByte;
  err, nbSeq_1, NCountSize: size_t;
  tableLog: U32;
  norm: array[0..MaxSeq] of S16;
begin
  op := dst;
  oend := op + dstCapacity;
  case typ of
    set_rle:
      begin
        err := FSE_buildCTable_rle(nextCTable, Byte(max));
        if ERR_isError(err) then begin Result := err; Exit; end;
        if dstCapacity = 0 then
        begin
          Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
          Exit;
        end;
        op^ := codeTable[0];
        Result := 1;
      end;
    set_repeat:
      begin
        Move(prevCTable^, nextCTable^, prevCTableSize);
        Result := 0;
      end;
    set_basic:
      begin
        err := FSE_buildCTable_wksp(nextCTable, defaultNorm, defaultMax, defaultNormLog);
        if ERR_isError(err) then begin Result := err; Exit; end;
        Result := 0;
      end;
    set_compressed:
      begin
        nbSeq_1 := nbSeq;
        tableLog := FSE_optimalTableLog(FSELog, nbSeq, max);
        if count[codeTable[nbSeq - 1]] > 1 then
        begin
          Dec(count[codeTable[nbSeq - 1]]);
          Dec(nbSeq_1);
        end;
        err := FSE_normalizeCount(@norm[0], tableLog, count, nbSeq_1, max, ZSTD_useLowProbCount(nbSeq_1));
        if ERR_isError(err) then begin Result := err; Exit; end;
        NCountSize := FSE_writeNCount(op, size_t(oend - op), @norm[0], max, tableLog);
        if ERR_isError(NCountSize) then begin Result := NCountSize; Exit; end;
        err := FSE_buildCTable_wksp(nextCTable, @norm[0], max, tableLog);
        if ERR_isError(err) then begin Result := err; Exit; end;
        Result := NCountSize;
      end;
  else
    Result := ZSTD_ERROR(ZSTD_error_GENERIC);
  end;
end;

function ZSTD_encodeSequences(dst: Pointer; dstCapacity: size_t;
  CTable_MatchLength: PU32; mlCodeTable: PByte;
  CTable_OffsetBits: PU32; ofCodeTable: PByte;
  CTable_LitLength: PU32; llCodeTable: PByte;
  sequences: PSeqDef; nbSeq: size_t; longOffsets: Integer): size_t;
var
  blockStream: TBitCStream;
  stateMatchLength, stateOffsetBits, stateLitLength: TFSE_CState;
  n: size_t;
  llCode, ofCode, mlCode: Byte;
  llBits, ofBits, mlBits: U32;
  streamSize: size_t;
  seq: PSeqDef;
begin
  if ERR_isError(BIT_initCStream(blockStream, dst, dstCapacity)) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;

  { first symbols }
  FSE_initCState2(stateMatchLength, CTable_MatchLength, mlCodeTable[nbSeq - 1]);
  FSE_initCState2(stateOffsetBits, CTable_OffsetBits, ofCodeTable[nbSeq - 1]);
  FSE_initCState2(stateLitLength, CTable_LitLength, llCodeTable[nbSeq - 1]);
  seq := @sequences[nbSeq - 1];
  BIT_addBits(blockStream, seq^.litLength, LL_bits[llCodeTable[nbSeq - 1]]);
  BIT_addBits(blockStream, seq^.mlBase, ML_bits[mlCodeTable[nbSeq - 1]]);
  { longOffsets is always 0 with the 64-bit bit container }
  BIT_addBits(blockStream, seq^.offBase, ofCodeTable[nbSeq - 1]);
  BIT_flushBits(blockStream);

  if nbSeq >= 2 then
  begin
    n := nbSeq - 2;
    while True do
    begin
      llCode := llCodeTable[n];
      ofCode := ofCodeTable[n];
      mlCode := mlCodeTable[n];
      llBits := LL_bits[llCode];
      ofBits := ofCode;
      mlBits := ML_bits[mlCode];
      seq := @sequences[n];
      FSE_encodeSymbol(blockStream, stateOffsetBits, ofCode);
      FSE_encodeSymbol(blockStream, stateMatchLength, mlCode);
      FSE_encodeSymbol(blockStream, stateLitLength, llCode);
      if ofBits + mlBits + llBits >= 64 - 7 - (LLFSELog + MLFSELog + OffFSELog) then
        BIT_flushBits(blockStream);
      BIT_addBits(blockStream, seq^.litLength, llBits);
      BIT_addBits(blockStream, seq^.mlBase, mlBits);
      if ofBits + mlBits + llBits > 56 then
        BIT_flushBits(blockStream);
      BIT_addBits(blockStream, seq^.offBase, ofBits);
      BIT_flushBits(blockStream);
      if n = 0 then
        Break;
      Dec(n);
    end;
  end;

  FSE_flushCState(blockStream, stateMatchLength);
  FSE_flushCState(blockStream, stateOffsetBits);
  FSE_flushCState(blockStream, stateLitLength);

  streamSize := BIT_closeCStream(blockStream);
  if streamSize = 0 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  Result := streamSize;
end;

{ ======================================================================
  Pre-block splitter (zstd_preSplit.c)
  ====================================================================== }

const
  THRESHOLD_PENALTY_RATE = 16;
  THRESHOLD_BASE = THRESHOLD_PENALTY_RATE - 2;
  THRESHOLD_PENALTY = 3;
  HASHLENGTH = 2;
  HASHLOG_MAX = 10;
  HASHTABLESIZE = 1 shl HASHLOG_MAX;
  KNUTH = U32($9E3779B9);
  CHUNKSIZE = 8 shl 10;
  SEGMENT_SIZE = 512;

type
  PFingerprint = ^TFingerprint;
  TFingerprint = record
    events: array[0..HASHTABLESIZE - 1] of U32;
    nbEvents: size_t;
  end;
  TFPStats = record
    pastEvents: TFingerprint;
    newEvents: TFingerprint;
  end;

function hash2(p: PByte; hashLog: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if hashLog = 8 then
    Result := p[0]
  else
    Result := U32(U32(PU16(p)^) * KNUTH) shr (32 - hashLog);
end;

procedure recordFingerprint(var fp: TFingerprint; src: PByte; srcSize, samplingRate: size_t; hashLog: U32);
var
  limit, n: size_t;
begin
  FillChar(fp.events[0], SizeOf(U32) * (size_t(1) shl hashLog), 0);
  fp.nbEvents := 0;
  limit := srcSize - HASHLENGTH + 1;
  n := 0;
  while n < limit do
  begin
    Inc(fp.events[hash2(src + n, hashLog)]);
    Inc(n, samplingRate);
  end;
  Inc(fp.nbEvents, limit div samplingRate);
end;

function abs64(s64: Int64): UInt64; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if s64 < 0 then
    Result := UInt64(-s64)
  else
    Result := UInt64(s64);
end;

function fpDistance(const fp1, fp2: TFingerprint; hashLog: U32): UInt64;
var
  n: size_t;
begin
  Result := 0;
  for n := 0 to (size_t(1) shl hashLog) - 1 do
    Result := Result + abs64(Int64(fp1.events[n]) * Int64(fp2.nbEvents) - Int64(fp2.events[n]) * Int64(fp1.nbEvents));
end;

function compareFingerprints(const ref, newfp: TFingerprint; penalty: Integer; hashLog: U32): Boolean;
var
  p50, deviation, threshold: UInt64;
begin
  p50 := UInt64(ref.nbEvents) * UInt64(newfp.nbEvents);
  deviation := fpDistance(ref, newfp, hashLog);
  threshold := p50 * UInt64(THRESHOLD_BASE + penalty) div THRESHOLD_PENALTY_RATE;
  Result := deviation >= threshold;
end;

procedure mergeEvents(var acc: TFingerprint; const newfp: TFingerprint);
var
  n: Integer;
begin
  for n := 0 to HASHTABLESIZE - 1 do
    Inc(acc.events[n], newfp.events[n]);
  Inc(acc.nbEvents, newfp.nbEvents);
end;

function ZSTD_splitBlock_byChunks(blockStart: PByte; blockSize: size_t; level: Integer;
  var fpstats: TFPStats): size_t;
const
  samplingRates: array[0..3] of size_t = (43, 11, 5, 1);
  hashParams: array[0..3] of U32 = (8, 9, 10, 10);
var
  penalty: Integer;
  pos: size_t;
begin
  penalty := THRESHOLD_PENALTY;
  FillChar(fpstats, SizeOf(fpstats), 0);
  recordFingerprint(fpstats.pastEvents, blockStart, CHUNKSIZE, samplingRates[level], hashParams[level]);
  pos := CHUNKSIZE;
  while pos <= blockSize - CHUNKSIZE do
  begin
    recordFingerprint(fpstats.newEvents, blockStart + pos, CHUNKSIZE, samplingRates[level], hashParams[level]);
    if compareFingerprints(fpstats.pastEvents, fpstats.newEvents, penalty, hashParams[level]) then
    begin
      Result := pos;
      Exit;
    end
    else
    begin
      mergeEvents(fpstats.pastEvents, fpstats.newEvents);
      if penalty > 0 then
        Dec(penalty);
    end;
    Inc(pos, CHUNKSIZE);
  end;
  Result := blockSize;
end;

function ZSTD_splitBlock_fromBorders(blockStart: PByte; blockSize: size_t; var fpstats: TFPStats): size_t;
var
  middleEvents: TFingerprint;
  distFromBegin, distFromEnd, minDistance: UInt64;
begin
  FillChar(fpstats, SizeOf(fpstats), 0);
  FillChar(middleEvents, SizeOf(middleEvents), 0);
  HIST_add(@fpstats.pastEvents.events[0], blockStart, SEGMENT_SIZE);
  HIST_add(@fpstats.newEvents.events[0], blockStart + blockSize - SEGMENT_SIZE, SEGMENT_SIZE);
  fpstats.pastEvents.nbEvents := SEGMENT_SIZE;
  fpstats.newEvents.nbEvents := SEGMENT_SIZE;
  if not compareFingerprints(fpstats.pastEvents, fpstats.newEvents, 0, 8) then
  begin
    Result := blockSize;
    Exit;
  end;
  HIST_add(@middleEvents.events[0], blockStart + blockSize div 2 - SEGMENT_SIZE div 2, SEGMENT_SIZE);
  middleEvents.nbEvents := SEGMENT_SIZE;
  distFromBegin := fpDistance(fpstats.pastEvents, middleEvents, 8);
  distFromEnd := fpDistance(fpstats.newEvents, middleEvents, 8);
  minDistance := SEGMENT_SIZE * SEGMENT_SIZE div 3;
  if abs64(Int64(distFromBegin) - Int64(distFromEnd)) < minDistance then
  begin
    Result := 64 * 1024;
    Exit;
  end;
  if distFromBegin > distFromEnd then
    Result := 32 * 1024
  else
    Result := 96 * 1024;
end;

function ZSTD_splitBlock(blockStart: Pointer; blockSize: size_t; level: Integer): size_t;
var
  fpstats: TFPStats;
begin
  if level = 0 then
    Result := ZSTD_splitBlock_fromBorders(blockStart, blockSize, fpstats)
  else
    Result := ZSTD_splitBlock_byChunks(blockStart, blockSize, level - 1, fpstats);
end;

end.
