{ ZstdHufDec.pas - Pure Pascal port of zstd 1.5.7 lib/decompress/huf_decompress.c
  Huffman decoders: X1 (single symbol) and X2 (double symbol), 1 and 4 streams.
  The x86-64 asm / BMI2 "fast loops" are not ported: they are pure speed
  optimisations, the generic loops below produce identical output. }
unit ZstdHufDec;

{$I ZstdDefines.inc}

interface

uses
  ZstdCommon;

const
  HUF_DECODER_FAST_TABLELOG = 11;
  ZSTD_HUFFDTABLE_CAPACITY_LOG = 12;
  HUF_DTABLE_SIZE_MAX = 1 + (1 shl ZSTD_HUFFDTABLE_CAPACITY_LOG);

type
  { HUF_DTable : first cell is a DTableDesc, followed by decoding cells }
  PHUF_DTable = PU32;
  THUF_DTableStorage = array[0..HUF_DTABLE_SIZE_MAX - 1] of U32;

  TDTableDesc = packed record
    maxTableLog: Byte;
    tableType: Byte;
    tableLog: Byte;
    reserved: Byte;
  end;

{ Initial value of DTable[0] for a table of capacity maxTableLog (=12 in zstd) }
function HUF_DTableInitValue(maxTableLog: U32): U32;

function HUF_readDTableX1(DTable: PHUF_DTable; src: Pointer; srcSize: size_t): size_t;
function HUF_readDTableX2(DTable: PHUF_DTable; src: Pointer; srcSize: size_t): size_t;

function HUF_decompress1X_usingDTable(dst: Pointer; maxDstSize: size_t; cSrc: Pointer; cSrcSize: size_t;
  DTable: PHUF_DTable): size_t;
function HUF_decompress4X_usingDTable(dst: Pointer; maxDstSize: size_t; cSrc: Pointer; cSrcSize: size_t;
  DTable: PHUF_DTable): size_t;

{ read table (X1) + decode 1 stream }
function HUF_decompress1X1_DCtx(dctx: PHUF_DTable; dst: Pointer; dstSize: size_t; cSrc: Pointer;
  cSrcSize: size_t): size_t;
{ choose X1/X2, read table + decode 4 streams }
function HUF_decompress4X_hufOnly(dctx: PHUF_DTable; dst: Pointer; dstSize: size_t; cSrc: Pointer;
  cSrcSize: size_t): size_t;

function HUF_selectDecoder(dstSize, cSrcSize: size_t): U32;

implementation

type
  PHUF_DEltX1 = ^THUF_DEltX1;
  THUF_DEltX1 = packed record
    nbBits: Byte;
    sym: Byte;
  end;

  PHUF_DEltX2 = ^THUF_DEltX2;
  THUF_DEltX2 = packed record
    sequence: U16;
    nbBits: Byte;
    length: Byte;
  end;

function HUF_DTableInitValue(maxTableLog: U32): U32;
begin
  Result := maxTableLog * $1000001;
end;

function HUF_getDTableDesc(table: PHUF_DTable): TDTableDesc; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  Result := TDTableDesc(table^);
end;

{ ======================================================================
  X1 : single-symbol decoding
  ====================================================================== }

function HUF_DEltX1_set4(symbol, nbBits: Byte): UInt64; {$IFDEF HAS_INLINE}inline;{$ENDIF}
var
  D4: UInt64;
begin
  D4 := UInt64((U32(symbol) shl 8) + nbBits);
  Result := D4 * UInt64($0001000100010001);
end;

function HUF_rescaleStats(huffWeight: PByte; rankVal: PU32; nbSymbols, tableLog, targetTableLog: U32): U32;
var
  scale, s: U32;
begin
  if tableLog > targetTableLog then
  begin
    Result := tableLog;
    Exit;
  end;
  if tableLog < targetTableLog then
  begin
    scale := targetTableLog - tableLog;
    for s := 0 to nbSymbols - 1 do
      if huffWeight[s] <> 0 then
        huffWeight[s] := huffWeight[s] + Byte(scale);
    s := targetTableLog;
    while s > scale do
    begin
      rankVal[s] := rankVal[s - scale];
      Dec(s);
    end;
    s := scale;
    while s > 0 do
    begin
      rankVal[s] := 0;
      Dec(s);
    end;
  end;
  Result := targetTableLog;
end;

function HUF_readDTableX1(DTable: PHUF_DTable; src: Pointer; srcSize: size_t): size_t;
var
  tableLog, nbSymbols, maxTableLog, targetTableLog, w, nextRankStart, curr: U32;
  iSize: size_t;
  dt: PHUF_DEltX1;
  dtd: TDTableDesc;
  rankVal: array[0..HUF_TABLELOG_ABSOLUTEMAX] of U32;
  rankStart: array[0..HUF_TABLELOG_ABSOLUTEMAX] of U32;
  symbols: array[0..HUF_SYMBOLVALUE_MAX] of Byte;
  huffWeight: array[0..HUF_SYMBOLVALUE_MAX] of Byte;
  n, symbol, rStart, symbolCount, length, uStart, s, u: Integer;
  nbBits: Byte;
  D: THUF_DEltX1;
  D4: UInt64;
begin
  tableLog := 0;
  nbSymbols := 0;
  dt := PHUF_DEltX1(PByte(DTable) + SizeOf(U32));

  iSize := HUF_readStats(@huffWeight[0], HUF_SYMBOLVALUE_MAX + 1, @rankVal[0], nbSymbols, tableLog, src, srcSize);
  if ERR_isError(iSize) then
  begin
    Result := iSize;
    Exit;
  end;

  { Table header }
  dtd := HUF_getDTableDesc(DTable);
  maxTableLog := U32(dtd.maxTableLog) + 1;
  if maxTableLog < HUF_DECODER_FAST_TABLELOG then
    targetTableLog := maxTableLog
  else
    targetTableLog := HUF_DECODER_FAST_TABLELOG;
  tableLog := HUF_rescaleStats(@huffWeight[0], @rankVal[0], nbSymbols, tableLog, targetTableLog);
  if tableLog > U32(dtd.maxTableLog) + 1 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_tableLog_tooLarge);
    Exit;
  end;
  dtd.tableType := 0;
  dtd.tableLog := Byte(tableLog);
  TDTableDesc(DTable^) := dtd;

  { Compute symbols and rankStart given rankVal }
  nextRankStart := 0;
  for n := 0 to Integer(tableLog) do
  begin
    curr := nextRankStart;
    Inc(nextRankStart, rankVal[n]);
    rankStart[n] := curr;
  end;
  for n := 0 to Integer(nbSymbols) - 1 do
  begin
    w := huffWeight[n];
    symbols[rankStart[w]] := Byte(n);
    Inc(rankStart[w]);
  end;

  { fill DTable }
  symbol := Integer(rankVal[0]);
  rStart := 0;
  for w := 1 to tableLog do
  begin
    symbolCount := Integer(rankVal[w]);
    length := (1 shl w) shr 1;
    uStart := rStart;
    nbBits := Byte(tableLog + 1 - w);
    case length of
      1:
        for s := 0 to symbolCount - 1 do
        begin
          D.sym := symbols[symbol + s];
          D.nbBits := nbBits;
          dt[uStart] := D;
          Inc(uStart, 1);
        end;
      2:
        for s := 0 to symbolCount - 1 do
        begin
          D.sym := symbols[symbol + s];
          D.nbBits := nbBits;
          dt[uStart] := D;
          dt[uStart + 1] := D;
          Inc(uStart, 2);
        end;
      4:
        for s := 0 to symbolCount - 1 do
        begin
          D4 := HUF_DEltX1_set4(symbols[symbol + s], nbBits);
          PUInt64(@dt[uStart])^ := D4;
          Inc(uStart, 4);
        end;
      8:
        for s := 0 to symbolCount - 1 do
        begin
          D4 := HUF_DEltX1_set4(symbols[symbol + s], nbBits);
          PUInt64(@dt[uStart])^ := D4;
          PUInt64(@dt[uStart + 4])^ := D4;
          Inc(uStart, 8);
        end;
    else
      for s := 0 to symbolCount - 1 do
      begin
        D4 := HUF_DEltX1_set4(symbols[symbol + s], nbBits);
        u := 0;
        while u < length do
        begin
          PUInt64(@dt[uStart + u + 0])^ := D4;
          PUInt64(@dt[uStart + u + 4])^ := D4;
          PUInt64(@dt[uStart + u + 8])^ := D4;
          PUInt64(@dt[uStart + u + 12])^ := D4;
          Inc(u, 16);
        end;
        Inc(uStart, length);
      end;
    end;
    Inc(symbol, symbolCount);
    Inc(rStart, symbolCount * length);
  end;
  Result := iSize;
end;

function HUF_decodeStreamX1(p: PByte; var bitD: TBitDStream; pEnd: PByte; dt: PHUF_DEltX1; dtLog: U32): size_t;
var
  pStart: PByte;
  v: size_t;
begin
  pStart := p;
  { up to 4 symbols at a time }
  if (pEnd - p) > 3 then
  begin
    while (BIT_reloadDStream(bitD) = BIT_DStream_unfinished) and (p < pEnd - 3) do
    begin
      v := size_t(BIT_lookBitsFast(bitD, dtLog)); p^ := dt[v].sym; BIT_skipBits(bitD, dt[v].nbBits); Inc(p);
      v := size_t(BIT_lookBitsFast(bitD, dtLog)); p^ := dt[v].sym; BIT_skipBits(bitD, dt[v].nbBits); Inc(p);
      v := size_t(BIT_lookBitsFast(bitD, dtLog)); p^ := dt[v].sym; BIT_skipBits(bitD, dt[v].nbBits); Inc(p);
      v := size_t(BIT_lookBitsFast(bitD, dtLog)); p^ := dt[v].sym; BIT_skipBits(bitD, dt[v].nbBits); Inc(p);
    end;
  end
  else
    BIT_reloadDStream(bitD);

  { no more data to retrieve from bitstream, no need to reload }
  while p < pEnd do
  begin
    v := size_t(BIT_lookBitsFast(bitD, dtLog)); p^ := dt[v].sym; BIT_skipBits(bitD, dt[v].nbBits); Inc(p);
  end;
  Result := size_t(pEnd - pStart);
end;

function HUF_decompress1X1_usingDTable_internal(dst: Pointer; dstSize: size_t; cSrc: Pointer; cSrcSize: size_t;
  DTable: PHUF_DTable): size_t;
var
  op, oend: PByte;
  dt: PHUF_DEltX1;
  bitD: TBitDStream;
  dtLog: U32;
  r: size_t;
begin
  op := PByte(dst);
  oend := op + dstSize;
  dt := PHUF_DEltX1(PByte(DTable) + SizeOf(U32));
  dtLog := HUF_getDTableDesc(DTable).tableLog;
  r := BIT_initDStream(bitD, cSrc, cSrcSize);
  if ERR_isError(r) then
  begin
    Result := r;
    Exit;
  end;
  HUF_decodeStreamX1(op, bitD, oend, dt, dtLog);
  if not BIT_endOfDStream(bitD) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  Result := dstSize;
end;

function HUF_decompress4X1_usingDTable_internal(dst: Pointer; dstSize: size_t; cSrc: Pointer; cSrcSize: size_t;
  DTable: PHUF_DTable): size_t;
var
  istart, istart1, istart2, istart3, istart4: PByte;
  ostart, oend, olimit, opStart2, opStart3, opStart4, op1, op2, op3, op4: PByte;
  dt: PHUF_DEltX1;
  bitD1, bitD2, bitD3, bitD4: TBitDStream;
  length1, length2, length3, length4, segmentSize, r, v: size_t;
  dtLog: U32;
  endSignal: Boolean;
begin
  if cSrcSize < 10 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  if dstSize < 6 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;

  istart := PByte(cSrc);
  ostart := PByte(dst);
  oend := ostart + dstSize;
  olimit := oend - 3;
  dt := PHUF_DEltX1(PByte(DTable) + SizeOf(U32));

  length1 := MEM_readLE16(istart);
  length2 := MEM_readLE16(istart + 2);
  length3 := MEM_readLE16(istart + 4);
  length4 := cSrcSize - (length1 + length2 + length3 + 6);
  istart1 := istart + 6;
  istart2 := istart1 + length1;
  istart3 := istart2 + length2;
  istart4 := istart3 + length3;
  segmentSize := (dstSize + 3) div 4;
  opStart2 := ostart + segmentSize;
  opStart3 := opStart2 + segmentSize;
  opStart4 := opStart3 + segmentSize;
  op1 := ostart;
  op2 := opStart2;
  op3 := opStart3;
  op4 := opStart4;
  dtLog := HUF_getDTableDesc(DTable).tableLog;
  endSignal := True;

  if length4 > cSrcSize then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  if opStart4 > oend then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;

  r := BIT_initDStream(bitD1, istart1, length1); if ERR_isError(r) then begin Result := r; Exit; end;
  r := BIT_initDStream(bitD2, istart2, length2); if ERR_isError(r) then begin Result := r; Exit; end;
  r := BIT_initDStream(bitD3, istart3, length3); if ERR_isError(r) then begin Result := r; Exit; end;
  r := BIT_initDStream(bitD4, istart4, length4); if ERR_isError(r) then begin Result := r; Exit; end;

  { up to 16 symbols per loop (4 symbols per stream) in 64-bit mode }
  if size_t(oend - op4) >= SizeOf(size_t) then
  begin
    while endSignal and (op4 < olimit) do
    begin
      v := size_t(BIT_lookBitsFast(bitD1, dtLog)); op1^ := dt[v].sym; BIT_skipBits(bitD1, dt[v].nbBits); Inc(op1);
      v := size_t(BIT_lookBitsFast(bitD2, dtLog)); op2^ := dt[v].sym; BIT_skipBits(bitD2, dt[v].nbBits); Inc(op2);
      v := size_t(BIT_lookBitsFast(bitD3, dtLog)); op3^ := dt[v].sym; BIT_skipBits(bitD3, dt[v].nbBits); Inc(op3);
      v := size_t(BIT_lookBitsFast(bitD4, dtLog)); op4^ := dt[v].sym; BIT_skipBits(bitD4, dt[v].nbBits); Inc(op4);

      v := size_t(BIT_lookBitsFast(bitD1, dtLog)); op1^ := dt[v].sym; BIT_skipBits(bitD1, dt[v].nbBits); Inc(op1);
      v := size_t(BIT_lookBitsFast(bitD2, dtLog)); op2^ := dt[v].sym; BIT_skipBits(bitD2, dt[v].nbBits); Inc(op2);
      v := size_t(BIT_lookBitsFast(bitD3, dtLog)); op3^ := dt[v].sym; BIT_skipBits(bitD3, dt[v].nbBits); Inc(op3);
      v := size_t(BIT_lookBitsFast(bitD4, dtLog)); op4^ := dt[v].sym; BIT_skipBits(bitD4, dt[v].nbBits); Inc(op4);

      v := size_t(BIT_lookBitsFast(bitD1, dtLog)); op1^ := dt[v].sym; BIT_skipBits(bitD1, dt[v].nbBits); Inc(op1);
      v := size_t(BIT_lookBitsFast(bitD2, dtLog)); op2^ := dt[v].sym; BIT_skipBits(bitD2, dt[v].nbBits); Inc(op2);
      v := size_t(BIT_lookBitsFast(bitD3, dtLog)); op3^ := dt[v].sym; BIT_skipBits(bitD3, dt[v].nbBits); Inc(op3);
      v := size_t(BIT_lookBitsFast(bitD4, dtLog)); op4^ := dt[v].sym; BIT_skipBits(bitD4, dt[v].nbBits); Inc(op4);

      v := size_t(BIT_lookBitsFast(bitD1, dtLog)); op1^ := dt[v].sym; BIT_skipBits(bitD1, dt[v].nbBits); Inc(op1);
      v := size_t(BIT_lookBitsFast(bitD2, dtLog)); op2^ := dt[v].sym; BIT_skipBits(bitD2, dt[v].nbBits); Inc(op2);
      v := size_t(BIT_lookBitsFast(bitD3, dtLog)); op3^ := dt[v].sym; BIT_skipBits(bitD3, dt[v].nbBits); Inc(op3);
      v := size_t(BIT_lookBitsFast(bitD4, dtLog)); op4^ := dt[v].sym; BIT_skipBits(bitD4, dt[v].nbBits); Inc(op4);

      endSignal := (BIT_reloadDStreamFast(bitD1) = BIT_DStream_unfinished)
        and (BIT_reloadDStreamFast(bitD2) = BIT_DStream_unfinished)
        and (BIT_reloadDStreamFast(bitD3) = BIT_DStream_unfinished)
        and (BIT_reloadDStreamFast(bitD4) = BIT_DStream_unfinished);
    end;
  end;

  { check corruption }
  if op1 > opStart2 then begin Result := ZSTD_ERROR(ZSTD_error_corruption_detected); Exit; end;
  if op2 > opStart3 then begin Result := ZSTD_ERROR(ZSTD_error_corruption_detected); Exit; end;
  if op3 > opStart4 then begin Result := ZSTD_ERROR(ZSTD_error_corruption_detected); Exit; end;

  { finish bitStreams one by one }
  HUF_decodeStreamX1(op1, bitD1, opStart2, dt, dtLog);
  HUF_decodeStreamX1(op2, bitD2, opStart3, dt, dtLog);
  HUF_decodeStreamX1(op3, bitD3, opStart4, dt, dtLog);
  HUF_decodeStreamX1(op4, bitD4, oend, dt, dtLog);

  if not (BIT_endOfDStream(bitD1) and BIT_endOfDStream(bitD2) and
    BIT_endOfDStream(bitD3) and BIT_endOfDStream(bitD4)) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  Result := dstSize;
end;

{ ======================================================================
  X2 : double-symbols decoding
  ====================================================================== }

type
  TRankValCol = array[0..HUF_TABLELOG_MAX] of U32;
  PRankValCol = ^TRankValCol;
  TRankVal = array[0..HUF_TABLELOG_MAX - 1] of TRankValCol;

function HUF_buildDEltX2U32(symbol, nbBits, baseSeq: U32; level: Integer): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
var
  seq: U32;
begin
  if level = 1 then
    seq := symbol
  else
    seq := baseSeq + (symbol shl 8);
  Result := seq + (nbBits shl 16) + (U32(level) shl 24);
end;

function HUF_buildDEltX2U64(symbol, nbBits, baseSeq: U32; level: Integer): UInt64; {$IFDEF HAS_INLINE}inline;{$ENDIF}
var
  DElt: U32;
begin
  DElt := HUF_buildDEltX2U32(symbol, nbBits, U16(baseSeq), level);
  Result := UInt64(DElt) + (UInt64(DElt) shl 32);
end;

procedure HUF_fillDTableX2ForWeight(DTableRank: PU32; sortedSymbols: PByte; beginIdx, endIdx: Integer;
  nbBits, tableLog, baseSeq: U32; level: Integer);
var
  length: U32;
  idx: Integer;
  DElt: U32;
  DEltX2: UInt64;
  DTableRankEnd: PU32;
begin
  length := U32(1) shl ((tableLog - nbBits) and $1F);
  case length of
    1:
      for idx := beginIdx to endIdx - 1 do
      begin
        DElt := HUF_buildDEltX2U32(sortedSymbols[idx], nbBits, baseSeq, level);
        DTableRank^ := DElt;
        Inc(DTableRank);
      end;
    2:
      for idx := beginIdx to endIdx - 1 do
      begin
        DElt := HUF_buildDEltX2U32(sortedSymbols[idx], nbBits, baseSeq, level);
        DTableRank[0] := DElt;
        DTableRank[1] := DElt;
        Inc(DTableRank, 2);
      end;
    4:
      for idx := beginIdx to endIdx - 1 do
      begin
        DEltX2 := HUF_buildDEltX2U64(sortedSymbols[idx], nbBits, baseSeq, level);
        PUInt64(DTableRank + 0)^ := DEltX2;
        PUInt64(DTableRank + 2)^ := DEltX2;
        Inc(DTableRank, 4);
      end;
    8:
      for idx := beginIdx to endIdx - 1 do
      begin
        DEltX2 := HUF_buildDEltX2U64(sortedSymbols[idx], nbBits, baseSeq, level);
        PUInt64(DTableRank + 0)^ := DEltX2;
        PUInt64(DTableRank + 2)^ := DEltX2;
        PUInt64(DTableRank + 4)^ := DEltX2;
        PUInt64(DTableRank + 6)^ := DEltX2;
        Inc(DTableRank, 8);
      end;
  else
    for idx := beginIdx to endIdx - 1 do
    begin
      DEltX2 := HUF_buildDEltX2U64(sortedSymbols[idx], nbBits, baseSeq, level);
      DTableRankEnd := DTableRank + length;
      while DTableRank <> DTableRankEnd do
      begin
        PUInt64(DTableRank + 0)^ := DEltX2;
        PUInt64(DTableRank + 2)^ := DEltX2;
        PUInt64(DTableRank + 4)^ := DEltX2;
        PUInt64(DTableRank + 6)^ := DEltX2;
        Inc(DTableRank, 8);
      end;
    end;
  end;
end;

procedure HUF_fillDTableX2Level2(DTable: PU32; targetLog, consumedBits: U32; rankVal: PU32;
  minWeight, maxWeight1: Integer; sortedSymbols: PByte; rankStart: PU32; nbBitsBaseline, baseSeq: U32);
var
  length, nbBits, totalBits: U32;
  DEltX2: UInt64;
  skipSize, i, w, b, e: Integer;
begin
  { Fill skipped values (all positions up to rankVal[minWeight]) }
  if minWeight > 1 then
  begin
    length := U32(1) shl ((targetLog - consumedBits) and $1F);
    DEltX2 := HUF_buildDEltX2U64(baseSeq, consumedBits, 0, 1);
    skipSize := Integer(rankVal[minWeight]);
    case length of
      2:
        PUInt64(DTable)^ := DEltX2;
      4:
        begin
          PUInt64(DTable + 0)^ := DEltX2;
          PUInt64(DTable + 2)^ := DEltX2;
        end;
    else
      i := 0;
      while i < skipSize do
      begin
        PUInt64(DTable + i + 0)^ := DEltX2;
        PUInt64(DTable + i + 2)^ := DEltX2;
        PUInt64(DTable + i + 4)^ := DEltX2;
        PUInt64(DTable + i + 6)^ := DEltX2;
        Inc(i, 8);
      end;
    end;
  end;

  { Fill each of the second level symbols by weight }
  for w := minWeight to maxWeight1 - 1 do
  begin
    b := Integer(rankStart[w]);
    e := Integer(rankStart[w + 1]);
    nbBits := nbBitsBaseline - U32(w);
    totalBits := nbBits + consumedBits;
    HUF_fillDTableX2ForWeight(DTable + rankVal[w], sortedSymbols, b, e, totalBits, targetLog, baseSeq, 2);
  end;
end;

procedure HUF_fillDTableX2(DTable: PU32; targetLog: U32; sortedList: PByte; rankStart: PU32;
  var rankValOrigin: TRankVal; maxWeight, nbBitsBaseline: U32);
var
  rankVal: PU32;
  scaleLog, w, wEnd, b, e, start, minWeight, s: Integer;
  minBits, nbBits, length: U32;
begin
  rankVal := @rankValOrigin[0][0];
  scaleLog := Integer(nbBitsBaseline) - Integer(targetLog);
  minBits := nbBitsBaseline - maxWeight;
  wEnd := Integer(maxWeight) + 1;

  for w := 1 to wEnd - 1 do
  begin
    b := Integer(rankStart[w]);
    e := Integer(rankStart[w + 1]);
    nbBits := nbBitsBaseline - U32(w);
    if targetLog - nbBits >= minBits then
    begin
      { Enough room for a second symbol }
      start := Integer(rankVal[w]);
      length := U32(1) shl ((targetLog - nbBits) and $1F);
      minWeight := Integer(nbBits) + scaleLog;
      if minWeight < 1 then minWeight := 1;
      for s := b to e - 1 do
      begin
        HUF_fillDTableX2Level2(DTable + start, targetLog, nbBits, @rankValOrigin[nbBits][0],
          minWeight, wEnd, sortedList, rankStart, nbBitsBaseline, sortedList[s]);
        Inc(start, Integer(length));
      end;
    end
    else
      { Only a single symbol }
      HUF_fillDTableX2ForWeight(DTable + rankVal[w], sortedList, b, e, nbBits, targetLog, 0, 1);
  end;
end;

function HUF_readDTableX2(DTable: PHUF_DTable; src: Pointer; srcSize: size_t): size_t;
var
  tableLog, maxW, nbSymbols, maxTableLog, w, nextRankStart, curr, s, r, nextRankVal, minBits, consumed: U32;
  dtd: TDTableDesc;
  iSize: size_t;
  dt: PU32;
  rankVal: TRankVal;
  rankStats: array[0..HUF_TABLELOG_MAX] of U32;
  rankStart0: array[0..HUF_TABLELOG_MAX + 2] of U32;
  rankStart: PU32;
  sortedSymbol: array[0..HUF_SYMBOLVALUE_MAX] of Byte;
  weightList: array[0..HUF_SYMBOLVALUE_MAX] of Byte;
  rescale: Integer;
  rankVal0, rankValPtr: PU32;
begin
  dtd := HUF_getDTableDesc(DTable);
  maxTableLog := dtd.maxTableLog;
  dt := DTable + 1;

  rankStart := @rankStart0[1];
  FillChar(rankStats, SizeOf(rankStats), 0);
  FillChar(rankStart0, SizeOf(rankStart0), 0);

  if maxTableLog > HUF_TABLELOG_MAX then
  begin
    Result := ZSTD_ERROR(ZSTD_error_tableLog_tooLarge);
    Exit;
  end;

  iSize := HUF_readStats(@weightList[0], HUF_SYMBOLVALUE_MAX + 1, @rankStats[0], nbSymbols, tableLog, src, srcSize);
  if ERR_isError(iSize) then
  begin
    Result := iSize;
    Exit;
  end;

  { check result }
  if tableLog > maxTableLog then
  begin
    Result := ZSTD_ERROR(ZSTD_error_tableLog_tooLarge);
    Exit;
  end;
  if (tableLog <= HUF_DECODER_FAST_TABLELOG) and (maxTableLog > HUF_DECODER_FAST_TABLELOG) then
    maxTableLog := HUF_DECODER_FAST_TABLELOG;

  { find maxWeight }
  maxW := tableLog;
  while rankStats[maxW] = 0 do Dec(maxW);

  { Get start index of each weight }
  nextRankStart := 0;
  for w := 1 to maxW do
  begin
    curr := nextRankStart;
    Inc(nextRankStart, rankStats[w]);
    rankStart[w] := curr;
  end;
  rankStart[0] := nextRankStart; { put all 0w symbols at the end of sorted list }
  rankStart[maxW + 1] := nextRankStart;

  { sort symbols by weight }
  for s := 0 to nbSymbols - 1 do
  begin
    w := weightList[s];
    r := rankStart[w];
    Inc(rankStart[w]);
    sortedSymbol[r] := Byte(s);
  end;
  rankStart[0] := 0; { forget 0w symbols; this is beginning of weight(1) }

  { Build rankVal }
  rankVal0 := @rankVal[0][0];
  rescale := Integer(maxTableLog - tableLog) - 1;
  nextRankVal := 0;
  for w := 1 to maxW do
  begin
    curr := nextRankVal;
    Inc(nextRankVal, rankStats[w] shl U32(Integer(w) + rescale));
    rankVal0[w] := curr;
  end;
  minBits := tableLog + 1 - maxW;
  consumed := minBits;
  while consumed < maxTableLog - minBits + 1 do
  begin
    rankValPtr := @rankVal[consumed][0];
    for w := 1 to maxW do
      rankValPtr[w] := rankVal0[w] shr consumed;
    Inc(consumed);
  end;

  HUF_fillDTableX2(dt, maxTableLog, @sortedSymbol[0], @rankStart0[0], rankVal, maxW, tableLog + 1);

  dtd.tableLog := Byte(maxTableLog);
  dtd.tableType := 1;
  TDTableDesc(DTable^) := dtd;
  Result := iSize;
end;

function HUF_decodeSymbolX2(op: PByte; var bitD: TBitDStream; dt: PHUF_DEltX2; dtLog: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
var
  val: size_t;
begin
  val := size_t(BIT_lookBitsFast(bitD, dtLog));
  PU16(op)^ := dt[val].sequence;
  BIT_skipBits(bitD, dt[val].nbBits);
  Result := dt[val].length;
end;

function HUF_decodeLastSymbolX2(op: PByte; var bitD: TBitDStream; dt: PHUF_DEltX2; dtLog: U32): U32;
var
  val: size_t;
begin
  val := size_t(BIT_lookBitsFast(bitD, dtLog));
  op^ := Byte(dt[val].sequence);
  if dt[val].length = 1 then
    BIT_skipBits(bitD, dt[val].nbBits)
  else
  begin
    if bitD.bitsConsumed < BIT_CONTAINER_BITS then
    begin
      BIT_skipBits(bitD, dt[val].nbBits);
      if bitD.bitsConsumed > BIT_CONTAINER_BITS then
        { ugly hack; works only because it's the last symbol. Note : can't easily extract nbBits from just this symbol }
        bitD.bitsConsumed := BIT_CONTAINER_BITS;
    end;
  end;
  Result := 1;
end;

function HUF_decodeStreamX2(p: PByte; var bitD: TBitDStream; pEnd: PByte; dt: PHUF_DEltX2; dtLog: U32): size_t;
var
  pStart: PByte;
begin
  pStart := p;
  { up to 8 symbols at a time }
  if size_t(pEnd - p) >= BIT_CONTAINER_BYTES then
  begin
    if dtLog <= 11 then
    begin
      while (BIT_reloadDStream(bitD) = BIT_DStream_unfinished) and (p < pEnd - 9) do
      begin
        Inc(p, HUF_decodeSymbolX2(p, bitD, dt, dtLog));
        Inc(p, HUF_decodeSymbolX2(p, bitD, dt, dtLog));
        Inc(p, HUF_decodeSymbolX2(p, bitD, dt, dtLog));
        Inc(p, HUF_decodeSymbolX2(p, bitD, dt, dtLog));
        Inc(p, HUF_decodeSymbolX2(p, bitD, dt, dtLog));
      end;
    end
    else
    begin
      while (BIT_reloadDStream(bitD) = BIT_DStream_unfinished) and (p < pEnd - (BIT_CONTAINER_BYTES - 1)) do
      begin
        Inc(p, HUF_decodeSymbolX2(p, bitD, dt, dtLog));
        Inc(p, HUF_decodeSymbolX2(p, bitD, dt, dtLog));
        Inc(p, HUF_decodeSymbolX2(p, bitD, dt, dtLog));
        Inc(p, HUF_decodeSymbolX2(p, bitD, dt, dtLog));
      end;
    end;
  end
  else
    BIT_reloadDStream(bitD);

  { closer to end : up to 2 symbols at a time }
  if size_t(pEnd - p) >= 2 then
  begin
    while (BIT_reloadDStream(bitD) = BIT_DStream_unfinished) and (p <= pEnd - 2) do
      Inc(p, HUF_decodeSymbolX2(p, bitD, dt, dtLog));
    while p <= pEnd - 2 do
      Inc(p, HUF_decodeSymbolX2(p, bitD, dt, dtLog)); { no need to reload : reached the end of DStream }
  end;

  if p < pEnd then
    Inc(p, HUF_decodeLastSymbolX2(p, bitD, dt, dtLog));

  Result := size_t(p - pStart);
end;

function HUF_decompress1X2_usingDTable_internal(dst: Pointer; dstSize: size_t; cSrc: Pointer; cSrcSize: size_t;
  DTable: PHUF_DTable): size_t;
var
  bitD: TBitDStream;
  ostart, oend: PByte;
  dt: PHUF_DEltX2;
  r: size_t;
begin
  r := BIT_initDStream(bitD, cSrc, cSrcSize);
  if ERR_isError(r) then
  begin
    Result := r;
    Exit;
  end;
  ostart := PByte(dst);
  oend := ostart + dstSize;
  dt := PHUF_DEltX2(PByte(DTable) + SizeOf(U32));
  HUF_decodeStreamX2(ostart, bitD, oend, dt, HUF_getDTableDesc(DTable).tableLog);
  if not BIT_endOfDStream(bitD) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  Result := dstSize;
end;

function HUF_decompress4X2_usingDTable_internal(dst: Pointer; dstSize: size_t; cSrc: Pointer; cSrcSize: size_t;
  DTable: PHUF_DTable): size_t;
var
  istart, istart1, istart2, istart3, istart4: PByte;
  ostart, oend, olimit, opStart2, opStart3, opStart4, op1, op2, op3, op4: PByte;
  dt: PHUF_DEltX2;
  bitD1, bitD2, bitD3, bitD4: TBitDStream;
  length1, length2, length3, length4, segmentSize, r: size_t;
  dtLog: U32;
  endSignal: Boolean;
begin
  if cSrcSize < 10 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  if dstSize < 6 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;

  istart := PByte(cSrc);
  ostart := PByte(dst);
  oend := ostart + dstSize;
  olimit := oend - (SizeOf(size_t) - 1);
  dt := PHUF_DEltX2(PByte(DTable) + SizeOf(U32));

  length1 := MEM_readLE16(istart);
  length2 := MEM_readLE16(istart + 2);
  length3 := MEM_readLE16(istart + 4);
  length4 := cSrcSize - (length1 + length2 + length3 + 6);
  istart1 := istart + 6;
  istart2 := istart1 + length1;
  istart3 := istart2 + length2;
  istart4 := istart3 + length3;
  segmentSize := (dstSize + 3) div 4;
  opStart2 := ostart + segmentSize;
  opStart3 := opStart2 + segmentSize;
  opStart4 := opStart3 + segmentSize;
  op1 := ostart;
  op2 := opStart2;
  op3 := opStart3;
  op4 := opStart4;
  endSignal := True;
  dtLog := HUF_getDTableDesc(DTable).tableLog;

  if length4 > cSrcSize then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  if opStart4 > oend then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;

  r := BIT_initDStream(bitD1, istart1, length1); if ERR_isError(r) then begin Result := r; Exit; end;
  r := BIT_initDStream(bitD2, istart2, length2); if ERR_isError(r) then begin Result := r; Exit; end;
  r := BIT_initDStream(bitD3, istart3, length3); if ERR_isError(r) then begin Result := r; Exit; end;
  r := BIT_initDStream(bitD4, istart4, length4); if ERR_isError(r) then begin Result := r; Exit; end;

  { 16-32 symbols per loop (4-8 symbols per stream) }
  if size_t(oend - op4) >= SizeOf(size_t) then
  begin
    while endSignal and (op4 < olimit) do
    begin
      { HUF_DECODE_SYMBOLX2_2 is active on 64-bit builds; with a 64-bit container
        we always behave as the 64-bit reference build }
      Inc(op1, HUF_decodeSymbolX2(op1, bitD1, dt, dtLog));
      Inc(op2, HUF_decodeSymbolX2(op2, bitD2, dt, dtLog));
      Inc(op3, HUF_decodeSymbolX2(op3, bitD3, dt, dtLog));
      Inc(op4, HUF_decodeSymbolX2(op4, bitD4, dt, dtLog));
      Inc(op1, HUF_decodeSymbolX2(op1, bitD1, dt, dtLog));
      Inc(op2, HUF_decodeSymbolX2(op2, bitD2, dt, dtLog));
      Inc(op3, HUF_decodeSymbolX2(op3, bitD3, dt, dtLog));
      Inc(op4, HUF_decodeSymbolX2(op4, bitD4, dt, dtLog));
      Inc(op1, HUF_decodeSymbolX2(op1, bitD1, dt, dtLog));
      Inc(op2, HUF_decodeSymbolX2(op2, bitD2, dt, dtLog));
      Inc(op3, HUF_decodeSymbolX2(op3, bitD3, dt, dtLog));
      Inc(op4, HUF_decodeSymbolX2(op4, bitD4, dt, dtLog));
      Inc(op1, HUF_decodeSymbolX2(op1, bitD1, dt, dtLog));
      Inc(op2, HUF_decodeSymbolX2(op2, bitD2, dt, dtLog));
      Inc(op3, HUF_decodeSymbolX2(op3, bitD3, dt, dtLog));
      Inc(op4, HUF_decodeSymbolX2(op4, bitD4, dt, dtLog));

      endSignal := (BIT_reloadDStreamFast(bitD1) = BIT_DStream_unfinished)
        and (BIT_reloadDStreamFast(bitD2) = BIT_DStream_unfinished)
        and (BIT_reloadDStreamFast(bitD3) = BIT_DStream_unfinished)
        and (BIT_reloadDStreamFast(bitD4) = BIT_DStream_unfinished);
    end;
  end;

  { check corruption }
  if op1 > opStart2 then begin Result := ZSTD_ERROR(ZSTD_error_corruption_detected); Exit; end;
  if op2 > opStart3 then begin Result := ZSTD_ERROR(ZSTD_error_corruption_detected); Exit; end;
  if op3 > opStart4 then begin Result := ZSTD_ERROR(ZSTD_error_corruption_detected); Exit; end;

  { finish bitStreams one by one }
  HUF_decodeStreamX2(op1, bitD1, opStart2, dt, dtLog);
  HUF_decodeStreamX2(op2, bitD2, opStart3, dt, dtLog);
  HUF_decodeStreamX2(op3, bitD3, opStart4, dt, dtLog);
  HUF_decodeStreamX2(op4, bitD4, oend, dt, dtLog);

  if not (BIT_endOfDStream(bitD1) and BIT_endOfDStream(bitD2) and
    BIT_endOfDStream(bitD3) and BIT_endOfDStream(bitD4)) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  Result := dstSize;
end;

{ ======================================================================
  Universal selectors
  ====================================================================== }

type
  TAlgoTime = record
    tableTime: U32;
    decode256Time: U32;
  end;

const
  algoTime: array[0..15, 0..1] of TAlgoTime = (
    ((tableTime: 0; decode256Time: 0), (tableTime: 1; decode256Time: 1)),
    ((tableTime: 0; decode256Time: 0), (tableTime: 1; decode256Time: 1)),
    ((tableTime: 150; decode256Time: 216), (tableTime: 381; decode256Time: 119)),
    ((tableTime: 170; decode256Time: 205), (tableTime: 514; decode256Time: 112)),
    ((tableTime: 177; decode256Time: 199), (tableTime: 539; decode256Time: 110)),
    ((tableTime: 197; decode256Time: 194), (tableTime: 644; decode256Time: 107)),
    ((tableTime: 221; decode256Time: 192), (tableTime: 735; decode256Time: 107)),
    ((tableTime: 256; decode256Time: 189), (tableTime: 881; decode256Time: 106)),
    ((tableTime: 359; decode256Time: 188), (tableTime: 1167; decode256Time: 109)),
    ((tableTime: 582; decode256Time: 187), (tableTime: 1570; decode256Time: 114)),
    ((tableTime: 688; decode256Time: 187), (tableTime: 1712; decode256Time: 122)),
    ((tableTime: 825; decode256Time: 186), (tableTime: 1965; decode256Time: 136)),
    ((tableTime: 976; decode256Time: 185), (tableTime: 2131; decode256Time: 150)),
    ((tableTime: 1180; decode256Time: 186), (tableTime: 2070; decode256Time: 175)),
    ((tableTime: 1377; decode256Time: 185), (tableTime: 1731; decode256Time: 202)),
    ((tableTime: 1412; decode256Time: 185), (tableTime: 1695; decode256Time: 202)));

function HUF_selectDecoder(dstSize, cSrcSize: size_t): U32;
var
  Q, D256, DTime0, DTime1: U32;
begin
  if cSrcSize >= dstSize then
    Q := 15
  else
    Q := U32(cSrcSize * 16 div dstSize);
  D256 := U32(dstSize shr 8);
  DTime0 := algoTime[Q][0].tableTime + (algoTime[Q][0].decode256Time * D256);
  DTime1 := algoTime[Q][1].tableTime + (algoTime[Q][1].decode256Time * D256);
  Inc(DTime1, DTime1 shr 5); { small advantage to algorithm using less memory }
  if DTime1 < DTime0 then Result := 1 else Result := 0;
end;

function HUF_decompress1X_usingDTable(dst: Pointer; maxDstSize: size_t; cSrc: Pointer; cSrcSize: size_t;
  DTable: PHUF_DTable): size_t;
begin
  if HUF_getDTableDesc(DTable).tableType <> 0 then
    Result := HUF_decompress1X2_usingDTable_internal(dst, maxDstSize, cSrc, cSrcSize, DTable)
  else
    Result := HUF_decompress1X1_usingDTable_internal(dst, maxDstSize, cSrc, cSrcSize, DTable);
end;

function HUF_decompress4X_usingDTable(dst: Pointer; maxDstSize: size_t; cSrc: Pointer; cSrcSize: size_t;
  DTable: PHUF_DTable): size_t;
begin
  if HUF_getDTableDesc(DTable).tableType <> 0 then
    Result := HUF_decompress4X2_usingDTable_internal(dst, maxDstSize, cSrc, cSrcSize, DTable)
  else
    Result := HUF_decompress4X1_usingDTable_internal(dst, maxDstSize, cSrc, cSrcSize, DTable);
end;

function HUF_decompress1X1_DCtx(dctx: PHUF_DTable; dst: Pointer; dstSize: size_t; cSrc: Pointer;
  cSrcSize: size_t): size_t;
var
  hSize: size_t;
  ip: PByte;
begin
  ip := PByte(cSrc);
  hSize := HUF_readDTableX1(dctx, cSrc, cSrcSize);
  if ERR_isError(hSize) then
  begin
    Result := hSize;
    Exit;
  end;
  if hSize >= cSrcSize then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  Inc(ip, hSize);
  Dec(cSrcSize, hSize);
  Result := HUF_decompress1X1_usingDTable_internal(dst, dstSize, ip, cSrcSize, dctx);
end;

function HUF_decompress4X1_DCtx(dctx: PHUF_DTable; dst: Pointer; dstSize: size_t; cSrc: Pointer;
  cSrcSize: size_t): size_t;
var
  hSize: size_t;
  ip: PByte;
begin
  ip := PByte(cSrc);
  hSize := HUF_readDTableX1(dctx, cSrc, cSrcSize);
  if ERR_isError(hSize) then
  begin
    Result := hSize;
    Exit;
  end;
  if hSize >= cSrcSize then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  Inc(ip, hSize);
  Dec(cSrcSize, hSize);
  Result := HUF_decompress4X1_usingDTable_internal(dst, dstSize, ip, cSrcSize, dctx);
end;

function HUF_decompress4X2_DCtx(dctx: PHUF_DTable; dst: Pointer; dstSize: size_t; cSrc: Pointer;
  cSrcSize: size_t): size_t;
var
  hSize: size_t;
  ip: PByte;
begin
  ip := PByte(cSrc);
  hSize := HUF_readDTableX2(dctx, cSrc, cSrcSize);
  if ERR_isError(hSize) then
  begin
    Result := hSize;
    Exit;
  end;
  if hSize >= cSrcSize then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong);
    Exit;
  end;
  Inc(ip, hSize);
  Dec(cSrcSize, hSize);
  Result := HUF_decompress4X2_usingDTable_internal(dst, dstSize, ip, cSrcSize, dctx);
end;

function HUF_decompress4X_hufOnly(dctx: PHUF_DTable; dst: Pointer; dstSize: size_t; cSrc: Pointer;
  cSrcSize: size_t): size_t;
begin
  if dstSize = 0 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  if cSrcSize = 0 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_corruption_detected);
    Exit;
  end;
  if HUF_selectDecoder(dstSize, cSrcSize) <> 0 then
    Result := HUF_decompress4X2_DCtx(dctx, dst, dstSize, cSrc, cSrcSize)
  else
    Result := HUF_decompress4X1_DCtx(dctx, dst, dstSize, cSrc, cSrcSize);
end;

end.
