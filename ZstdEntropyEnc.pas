{ ZstdEntropyEnc.pas - Pure Pascal port of zstd 1.5.7 entropy encoders
  Port of: lib/compress/hist.c, fse_compress.c, huf_compress.c,
           bitstream.h (encoder side), fse.h / huf.h encoder inlines.

  The bit container is 64-bit on every target, matching the reference
  64-bit build bit-for-bit (incl. its overflow-detection margins). }
unit ZstdEntropyEnc;

{$I ZstdDefines.inc}

interface

uses
  ZstdCommon;

const
  FSE_DEFAULT_TABLELOG = 11;
  FSE_NCOUNTBOUND = 512;

  HUF_TABLELOG_DEFAULT = 11;
  HUF_BLOCKSIZE_MAX = 128 * 1024;

  { HUF_repeat }
  HUF_repeat_none = 0;
  HUF_repeat_check = 1;
  HUF_repeat_valid = 2;

  { FSE_repeat }
  FSE_repeat_none = 0;
  FSE_repeat_check = 1;
  FSE_repeat_valid = 2;

  { HUF flags }
  HUF_flags_bmi2 = 1;
  HUF_flags_optimalDepth = 2;
  HUF_flags_preferRepeat = 4;
  HUF_flags_suspectUncompressible = 8;
  HUF_flags_disableAsm = 16;
  HUF_flags_disableFast = 32;

type
  { ---- backward bitstream writer (bitstream.h) ---- }
  TBitCStream = record
    bitContainer: UInt64;
    bitPos: U32;
    startPtr: PByte;
    ptr: PByte;
    endPtr: PByte;
  end;

  { ---- FSE ---- }
  PFSE_symbolCompressionTransform = ^TFSE_symbolCompressionTransform;
  TFSE_symbolCompressionTransform = record
    deltaFindState: Integer;
    deltaNbBits: U32;
  end;

  TFSE_CState = record
    value: ptrdiff_t;
    stateTable: PU16;
    symbolTT: PFSE_symbolCompressionTransform;
    stateLog: U32;
  end;

  { ---- HUF ---- }
  HUF_CElt = UInt64; { size_t in C; 64-bit everywhere here }
  PHUF_CElt = ^HUF_CElt;
  THUF_CTableHeader = packed record
    tableLog: Byte;
    maxSymbolValue: Byte;
    unused: array[0..5] of Byte;
  end;

function FSE_CTABLE_SIZE_U32(maxTableLog, maxSymbolValue: U32): U32;

{ bitstream }
function BIT_initCStream(var bitC: TBitCStream; startPtr: Pointer; dstCapacity: size_t): size_t;
procedure BIT_addBits(var bitC: TBitCStream; value: UInt64; nbBits: U32); {$IFDEF HAS_INLINE}inline;{$ENDIF}
procedure BIT_addBitsFast(var bitC: TBitCStream; value: UInt64; nbBits: U32); {$IFDEF HAS_INLINE}inline;{$ENDIF}
procedure BIT_flushBits(var bitC: TBitCStream); {$IFDEF HAS_INLINE}inline;{$ENDIF}
procedure BIT_flushBitsFast(var bitC: TBitCStream); {$IFDEF HAS_INLINE}inline;{$ENDIF}
function BIT_closeCStream(var bitC: TBitCStream): size_t;

{ hist }
function HIST_count_simple(count: PU32; var maxSymbolValuePtr: U32; src: Pointer; srcSize: size_t): U32;
function HIST_countFast_wksp(count: PU32; var maxSymbolValuePtr: U32; src: Pointer; srcSize: size_t): size_t;
function HIST_count_wksp(count: PU32; var maxSymbolValuePtr: U32; src: Pointer; srcSize: size_t): size_t;
procedure HIST_add(count: PU32; src: Pointer; srcSize: size_t);

{ FSE encoder }
function FSE_optimalTableLog(maxTableLog: U32; srcSize: size_t; maxSymbolValue: U32): U32;
function FSE_optimalTableLog_internal(maxTableLog: U32; srcSize: size_t; maxSymbolValue, minus: U32): U32;
function FSE_normalizeCount(normalizedCounter: PS16; tableLog: U32; count: PU32; total: size_t;
  maxSymbolValue: U32; useLowProbCount: U32): size_t;
function FSE_NCountWriteBound(maxSymbolValue, tableLog: U32): size_t;
function FSE_writeNCount(buffer: Pointer; bufferSize: size_t; normalizedCounter: PS16;
  maxSymbolValue, tableLog: U32): size_t;
function FSE_buildCTable_wksp(ct: PU32; normalizedCounter: PS16; maxSymbolValue, tableLog: U32): size_t;
function FSE_buildCTable_rle(ct: PU32; symbolValue: Byte): size_t;
function FSE_compress_usingCTable(dst: Pointer; dstSize: size_t; src: Pointer; srcSize: size_t; ct: PU32): size_t;

procedure FSE_initCState(var statePtr: TFSE_CState; ct: PU32); {$IFDEF HAS_INLINE}inline;{$ENDIF}
procedure FSE_initCState2(var statePtr: TFSE_CState; ct: PU32; symbol: U32); {$IFDEF HAS_INLINE}inline;{$ENDIF}
procedure FSE_encodeSymbol(var bitC: TBitCStream; var statePtr: TFSE_CState; symbol: U32); {$IFDEF HAS_INLINE}inline;{$ENDIF}
procedure FSE_flushCState(var bitC: TBitCStream; const statePtr: TFSE_CState); {$IFDEF HAS_INLINE}inline;{$ENDIF}
function FSE_getMaxNbBits(symbolTTPtr: Pointer; symbolValue: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function FSE_bitCost(symbolTTPtr: Pointer; tableLog, symbolValue, accuracyLog: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}

{ HUF encoder }
function HUF_readCTableHeader(ctable: PHUF_CElt): THUF_CTableHeader; {$IFDEF HAS_INLINE}inline;{$ENDIF}
function HUF_buildCTable_wksp(CTable: PHUF_CElt; count: PU32; maxSymbolValue, maxNbBits: U32): size_t;
function HUF_writeCTable_wksp(dst: Pointer; maxDstSize: size_t; CTable: PHUF_CElt; maxSymbolValue, huffLog: U32): size_t;
function HUF_readCTable(CTable: PHUF_CElt; var maxSymbolValuePtr: U32; src: Pointer; srcSize: size_t;
  var hasZeroWeights: U32): size_t;
function HUF_getNbBitsFromCTable(CTable: PHUF_CElt; symbolValue: U32): U32;
function HUF_estimateCompressedSize(CTable: PHUF_CElt; count: PU32; maxSymbolValue: U32): size_t;
function HUF_validateCTable(CTable: PHUF_CElt; count: PU32; maxSymbolValue: U32): Boolean;
function HUF_optimalTableLog(maxTableLog: U32; srcSize: size_t; maxSymbolValue: U32;
  table: PHUF_CElt; count: PU32; flags: Integer): U32;
function HUF_compress1X_usingCTable(dst: Pointer; dstSize: size_t; src: Pointer; srcSize: size_t;
  CTable: PHUF_CElt; flags: Integer): size_t;
function HUF_compress4X_usingCTable(dst: Pointer; dstSize: size_t; src: Pointer; srcSize: size_t;
  CTable: PHUF_CElt; flags: Integer): size_t;
function HUF_compress1X_repeat(dst: Pointer; dstSize: size_t; src: Pointer; srcSize: size_t;
  maxSymbolValue, huffLog: U32; hufTable: PHUF_CElt; repeat_: PInteger; flags: Integer): size_t;
function HUF_compress4X_repeat(dst: Pointer; dstSize: size_t; src: Pointer; srcSize: size_t;
  maxSymbolValue, huffLog: U32; hufTable: PHUF_CElt; repeat_: PInteger; flags: Integer): size_t;

implementation

function FSE_CTABLE_SIZE_U32(maxTableLog, maxSymbolValue: U32): U32;
begin
  Result := 1 + (U32(1) shl (maxTableLog - 1)) + ((maxSymbolValue + 1) * 2);
end;

{ ======================================================================
  Bitstream writer
  ====================================================================== }

const
  BIT_mask: array[0..31] of U32 = (
    0, 1, 3, 7, $F, $1F,
    $3F, $7F, $FF, $1FF, $3FF, $7FF,
    $FFF, $1FFF, $3FFF, $7FFF, $FFFF, $1FFFF,
    $3FFFF, $7FFFF, $FFFFF, $1FFFFF, $3FFFFF, $7FFFFF,
    $FFFFFF, $1FFFFFF, $3FFFFFF, $7FFFFFF, $FFFFFFF, $1FFFFFFF,
    $3FFFFFFF, $7FFFFFFF);

function BIT_initCStream(var bitC: TBitCStream; startPtr: Pointer; dstCapacity: size_t): size_t;
begin
  bitC.bitContainer := 0;
  bitC.bitPos := 0;
  bitC.startPtr := PByte(startPtr);
  bitC.ptr := bitC.startPtr;
  bitC.endPtr := bitC.startPtr + dstCapacity - SizeOf(UInt64);
  if dstCapacity <= SizeOf(UInt64) then
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall)
  else
    Result := 0;
end;

procedure BIT_addBits(var bitC: TBitCStream; value: UInt64; nbBits: U32);
begin
  bitC.bitContainer := bitC.bitContainer or ((value and BIT_mask[nbBits]) shl bitC.bitPos);
  Inc(bitC.bitPos, nbBits);
end;

procedure BIT_addBitsFast(var bitC: TBitCStream; value: UInt64; nbBits: U32);
begin
  bitC.bitContainer := bitC.bitContainer or (value shl bitC.bitPos);
  Inc(bitC.bitPos, nbBits);
end;

procedure BIT_flushBitsFast(var bitC: TBitCStream);
var
  nbBytes: U32;
begin
  nbBytes := bitC.bitPos shr 3;
  PUInt64(bitC.ptr)^ := bitC.bitContainer;
  Inc(bitC.ptr, nbBytes);
  bitC.bitPos := bitC.bitPos and 7;
  bitC.bitContainer := bitC.bitContainer shr (nbBytes * 8);
end;

procedure BIT_flushBits(var bitC: TBitCStream);
var
  nbBytes: U32;
begin
  nbBytes := bitC.bitPos shr 3;
  PUInt64(bitC.ptr)^ := bitC.bitContainer;
  Inc(bitC.ptr, nbBytes);
  if bitC.ptr > bitC.endPtr then bitC.ptr := bitC.endPtr;
  bitC.bitPos := bitC.bitPos and 7;
  bitC.bitContainer := bitC.bitContainer shr (nbBytes * 8);
end;

function BIT_closeCStream(var bitC: TBitCStream): size_t;
begin
  BIT_addBitsFast(bitC, 1, 1); { endMark }
  BIT_flushBits(bitC);
  if bitC.ptr >= bitC.endPtr then
  begin
    Result := 0; { overflow detected }
    Exit;
  end;
  Result := size_t(bitC.ptr - bitC.startPtr) + size_t(Ord(bitC.bitPos > 0));
end;

{ ======================================================================
  Histogram (hist.c)
  ====================================================================== }

procedure HIST_add(count: PU32; src: Pointer; srcSize: size_t);
var
  ip, iend: PByte;
begin
  ip := PByte(src);
  iend := ip + srcSize;
  while ip < iend do
  begin
    Inc(count[ip^]);
    Inc(ip);
  end;
end;

function HIST_count_simple(count: PU32; var maxSymbolValuePtr: U32; src: Pointer; srcSize: size_t): U32;
var
  ip, iend: PByte;
  maxSymbolValue, largestCount, s: U32;
begin
  ip := PByte(src);
  iend := ip + srcSize;
  maxSymbolValue := maxSymbolValuePtr;
  largestCount := 0;
  FillChar(count^, (maxSymbolValue + 1) * SizeOf(U32), 0);
  if srcSize = 0 then
  begin
    maxSymbolValuePtr := 0;
    Result := 0;
    Exit;
  end;
  while ip < iend do
  begin
    Inc(count[ip^]);
    Inc(ip);
  end;
  while count[maxSymbolValue] = 0 do Dec(maxSymbolValue);
  maxSymbolValuePtr := maxSymbolValue;
  for s := 0 to maxSymbolValue do
    if count[s] > largestCount then largestCount := count[s];
  Result := largestCount;
end;

{ HIST_count_parallel_wksp : identical results to the C version
  (4 interleaved counting tables) }
function HIST_count_parallel(count: PU32; var maxSymbolValuePtr: U32; source: Pointer; sourceSize: size_t;
  checkMax: Boolean): size_t;
var
  ip, iend: PByte;
  Counting1, Counting2, Counting3, Counting4: array[0..255] of U32;
  c: U32;
  s, max, maxSymbolValue: U32;
begin
  ip := PByte(source);
  iend := ip + sourceSize;
  max := 0;
  if sourceSize = 0 then
  begin
    FillChar(count^, (maxSymbolValuePtr + 1) * SizeOf(U32), 0);
    maxSymbolValuePtr := 0;
    Result := 0;
    Exit;
  end;
  FillChar(Counting1, SizeOf(Counting1), 0);
  FillChar(Counting2, SizeOf(Counting2), 0);
  FillChar(Counting3, SizeOf(Counting3), 0);
  FillChar(Counting4, SizeOf(Counting4), 0);
  while ip + 4 <= iend do
  begin
    c := PU32(ip)^;
    Inc(ip, 4);
    Inc(Counting1[Byte(c)]);
    Inc(Counting2[Byte(c shr 8)]);
    Inc(Counting3[Byte(c shr 16)]);
    Inc(Counting4[c shr 24]);
  end;
  while ip < iend do
  begin
    Inc(Counting1[ip^]);
    Inc(ip);
  end;
  for s := 0 to 255 do
  begin
    Counting1[s] := Counting1[s] + Counting2[s] + Counting3[s] + Counting4[s];
    if Counting1[s] > max then max := Counting1[s];
  end;
  maxSymbolValue := 255;
  while Counting1[maxSymbolValue] = 0 do Dec(maxSymbolValue);
  if checkMax and (maxSymbolValue > maxSymbolValuePtr) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_maxSymbolValue_tooSmall);
    Exit;
  end;
  Move(Counting1[0], count^, (maxSymbolValuePtr + 1) * SizeOf(U32));
  maxSymbolValuePtr := maxSymbolValue;
  Result := max;
end;

function HIST_countFast_wksp(count: PU32; var maxSymbolValuePtr: U32; src: Pointer; srcSize: size_t): size_t;
begin
  if srcSize < 1500 then
    Result := HIST_count_simple(count, maxSymbolValuePtr, src, srcSize)
  else
    Result := HIST_count_parallel(count, maxSymbolValuePtr, src, srcSize, False);
end;

function HIST_count_wksp(count: PU32; var maxSymbolValuePtr: U32; src: Pointer; srcSize: size_t): size_t;
begin
  if maxSymbolValuePtr < 255 then
  begin
    Result := HIST_count_parallel(count, maxSymbolValuePtr, src, srcSize, True);
    Exit;
  end;
  maxSymbolValuePtr := 255;
  Result := HIST_countFast_wksp(count, maxSymbolValuePtr, src, srcSize);
end;

{ ======================================================================
  FSE encoder (fse_compress.c)
  ====================================================================== }

function FSE_TABLESTEP_C(tableSize: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  Result := (tableSize shr 1) + (tableSize shr 3) + 3;
end;

function FSE_buildCTable_wksp(ct: PU32; normalizedCounter: PS16; maxSymbolValue, tableLog: U32): size_t;
var
  tableSize, tableMask, step, maxSV1, highThreshold, u, s, position, total, maxBitsOut, minStatePlus: U32;
  tableU16: PU16;
  symbolTT: PFSE_symbolCompressionTransform;
  cumul: array[0..FSE_MAX_SYMBOL_VALUE + 1] of U16;
  tableSymbol: array[0..(1 shl FSE_MAX_TABLELOG) * 2 + 8 - 1] of Byte;
  spread: PByte;
  add, sv: UInt64;
  pos: size_t;
  i, n, freq, nbOccurrences: Integer;
  sym: Byte;
begin
  tableSize := U32(1) shl tableLog;
  tableMask := tableSize - 1;
  tableU16 := PU16(ct) + 2;
  if tableLog <> 0 then
    symbolTT := PFSE_symbolCompressionTransform(ct + 1 + (tableSize shr 1))
  else
    symbolTT := PFSE_symbolCompressionTransform(ct + 2);
  step := FSE_TABLESTEP_C(tableSize);
  maxSV1 := maxSymbolValue + 1;
  highThreshold := tableSize - 1;

  if tableLog > FSE_MAX_TABLELOG then
  begin
    Result := ZSTD_ERROR(ZSTD_error_tableLog_tooLarge);
    Exit;
  end;

  { CTable header }
  tableU16[-2] := U16(tableLog);
  tableU16[-1] := U16(maxSymbolValue);

  { symbol start positions }
  cumul[0] := 0;
  for u := 1 to maxSV1 do
  begin
    if normalizedCounter[u - 1] = -1 then
    begin { Low proba symbol }
      cumul[u] := cumul[u - 1] + 1;
      tableSymbol[highThreshold] := Byte(u - 1);
      Dec(highThreshold);
    end
    else
      cumul[u] := cumul[u - 1] + U16(normalizedCounter[u - 1]);
  end;
  cumul[maxSV1] := U16(tableSize + 1);

  { Spread symbols }
  if highThreshold = tableSize - 1 then
  begin
    { Case for no low prob count symbols. Lay down 8 bytes at a time
      to reduce branch misses since we are operating on a small block }
    spread := @tableSymbol[tableSize];
    add := UInt64($0101010101010101);
    pos := 0;
    sv := 0;
    for s := 0 to maxSV1 - 1 do
    begin
      n := normalizedCounter[s];
      PUInt64(spread + pos)^ := sv;
      i := 8;
      while i < n do
      begin
        PUInt64(spread + pos + size_t(i))^ := sv;
        Inc(i, 8);
      end;
      Inc(pos, size_t(n));
      sv := sv + add;
    end;
    { Spread symbols across the table. Lack of lowprob symbols means that
      we don't need variable sized inner loop, so we can unroll the loop and
      reduce branch misses. }
    position := 0;
    s := 0;
    while s < tableSize do
    begin
      tableSymbol[position and tableMask] := spread[s];
      tableSymbol[(position + step) and tableMask] := spread[s + 1];
      position := (position + 2 * step) and tableMask;
      Inc(s, 2);
    end;
  end
  else
  begin
    position := 0;
    for s := 0 to maxSV1 - 1 do
    begin
      freq := normalizedCounter[s];
      for nbOccurrences := 0 to freq - 1 do
      begin
        tableSymbol[position] := Byte(s);
        position := (position + step) and tableMask;
        while position > highThreshold do
          position := (position + step) and tableMask; { Low proba area }
      end;
    end;
  end;

  { Build table }
  for u := 0 to tableSize - 1 do
  begin
    sym := tableSymbol[u]; { note : static analyzer may not understand tableSymbol is properly initialized }
    tableU16[cumul[sym]] := U16(tableSize + u); { TableU16 : sorted by symbol order; gives next state value }
    Inc(cumul[sym]);
  end;

  { Build Symbol Transformation Table }
  total := 0;
  for s := 0 to maxSymbolValue do
  begin
    case normalizedCounter[s] of
      0:
        { filling nonetheless, for compatibility with FSE_getMaxNbBits() }
        symbolTT[s].deltaNbBits := ((tableLog + 1) shl 16) - (U32(1) shl tableLog);
      -1, 1:
        begin
          symbolTT[s].deltaNbBits := (tableLog shl 16) - (U32(1) shl tableLog);
          symbolTT[s].deltaFindState := Integer(total) - 1;
          Inc(total);
        end;
    else
      maxBitsOut := tableLog - ZSTD_highbit32(U32(normalizedCounter[s]) - 1);
      minStatePlus := U32(normalizedCounter[s]) shl maxBitsOut;
      symbolTT[s].deltaNbBits := (maxBitsOut shl 16) - minStatePlus;
      symbolTT[s].deltaFindState := Integer(total) - Integer(normalizedCounter[s]);
      Inc(total, U32(normalizedCounter[s]));
    end;
  end;
  Result := 0;
end;

function FSE_NCountWriteBound(maxSymbolValue, tableLog: U32): size_t;
var
  maxHeaderSize: size_t;
begin
  maxHeaderSize := (((maxSymbolValue + 1) * tableLog + 4 + 2) div 8) + 1 + 2;
  if maxSymbolValue <> 0 then Result := maxHeaderSize else Result := FSE_NCOUNTBOUND;
end;

function FSE_writeNCount_generic(header: Pointer; headerBufferSize: size_t; normalizedCounter: PS16;
  maxSymbolValue, tableLog: U32; writeIsSafe: Boolean): size_t;
var
  ostart, out_, oend: PByte;
  nbBits, tableSize, remaining, threshold, bitCount, count, max: Integer;
  bitStream: U32;
  symbol, alphabetSize, start: U32;
  previousIs0: Boolean;
begin
  ostart := PByte(header);
  out_ := ostart;
  oend := ostart + headerBufferSize;
  tableSize := 1 shl tableLog;
  bitStream := 0;
  bitCount := 0;
  symbol := 0;
  alphabetSize := maxSymbolValue + 1;
  previousIs0 := False;

  { Table Size }
  bitStream := bitStream + ((tableLog - FSE_MIN_TABLELOG) shl bitCount);
  Inc(bitCount, 4);

  { Init }
  remaining := tableSize + 1; { +1 for extra accuracy }
  threshold := tableSize;
  nbBits := Integer(tableLog) + 1;

  while (symbol < alphabetSize) and (remaining > 1) do
  begin { stops at 1 }
    if previousIs0 then
    begin
      start := symbol;
      while (symbol < alphabetSize) and (normalizedCounter[symbol] = 0) do Inc(symbol);
      if symbol = alphabetSize then Break; { incorrect distribution }
      while symbol >= start + 24 do
      begin
        Inc(start, 24);
        bitStream := bitStream + (U32($FFFF) shl bitCount);
        if (not writeIsSafe) and (out_ > oend - 2) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall); { Buffer overflow }
          Exit;
        end;
        out_[0] := Byte(bitStream);
        out_[1] := Byte(bitStream shr 8);
        Inc(out_, 2);
        bitStream := bitStream shr 16;
      end;
      while symbol >= start + 3 do
      begin
        Inc(start, 3);
        bitStream := bitStream + (U32(3) shl bitCount);
        Inc(bitCount, 2);
      end;
      bitStream := bitStream + ((symbol - start) shl bitCount);
      Inc(bitCount, 2);
      if bitCount > 16 then
      begin
        if (not writeIsSafe) and (out_ > oend - 2) then
        begin
          Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
          Exit;
        end;
        out_[0] := Byte(bitStream);
        out_[1] := Byte(bitStream shr 8);
        Inc(out_, 2);
        bitStream := bitStream shr 16;
        Dec(bitCount, 16);
      end;
    end;

    count := normalizedCounter[symbol];
    Inc(symbol);
    max := (2 * threshold - 1) - remaining;
    if count < 0 then Dec(remaining, -count) else Dec(remaining, count);
    Inc(count); { +1 for extra accuracy }
    if count >= threshold then
      Inc(count, max); { [0..max[ [max..threshold[ (...) [threshold+max 2*threshold[ }
    bitStream := bitStream + (U32(count) shl bitCount);
    Inc(bitCount, nbBits);
    if count < max then Dec(bitCount);
    previousIs0 := (count = 1);
    if remaining < 1 then
    begin
      Result := ZSTD_ERROR(ZSTD_error_GENERIC);
      Exit;
    end;
    while remaining < threshold do
    begin
      Dec(nbBits);
      threshold := threshold shr 1;
    end;

    if bitCount > 16 then
    begin
      if (not writeIsSafe) and (out_ > oend - 2) then
      begin
        Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
        Exit;
      end;
      out_[0] := Byte(bitStream);
      out_[1] := Byte(bitStream shr 8);
      Inc(out_, 2);
      bitStream := bitStream shr 16;
      Dec(bitCount, 16);
    end;
  end;

  if remaining <> 1 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_GENERIC); { incorrect normalized distribution }
    Exit;
  end;

  { flush remaining bitStream }
  if (not writeIsSafe) and (out_ > oend - 2) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  out_[0] := Byte(bitStream);
  out_[1] := Byte(bitStream shr 8);
  Inc(out_, (bitCount + 7) div 8);
  Result := size_t(out_ - ostart);
end;

function FSE_writeNCount(buffer: Pointer; bufferSize: size_t; normalizedCounter: PS16;
  maxSymbolValue, tableLog: U32): size_t;
begin
  if tableLog > FSE_MAX_TABLELOG then
  begin
    Result := ZSTD_ERROR(ZSTD_error_tableLog_tooLarge);
    Exit;
  end;
  if tableLog < FSE_MIN_TABLELOG then
  begin
    Result := ZSTD_ERROR(ZSTD_error_GENERIC);
    Exit;
  end;
  if bufferSize < FSE_NCountWriteBound(maxSymbolValue, tableLog) then
    Result := FSE_writeNCount_generic(buffer, bufferSize, normalizedCounter, maxSymbolValue, tableLog, False)
  else
    Result := FSE_writeNCount_generic(buffer, bufferSize, normalizedCounter, maxSymbolValue, tableLog, True);
end;

function FSE_minTableLog(srcSize: size_t; maxSymbolValue: U32): U32;
var
  minBitsSrc, minBitsSymbols: U32;
begin
  minBitsSrc := ZSTD_highbit32(U32(srcSize)) + 1;
  minBitsSymbols := ZSTD_highbit32(maxSymbolValue) + 2;
  if minBitsSrc < minBitsSymbols then Result := minBitsSrc else Result := minBitsSymbols;
end;

function FSE_optimalTableLog_internal(maxTableLog: U32; srcSize: size_t; maxSymbolValue, minus: U32): U32;
var
  maxBitsSrc, tableLog, minBits: U32;
begin
  maxBitsSrc := ZSTD_highbit32(U32(srcSize - 1)) - minus;
  tableLog := maxTableLog;
  minBits := FSE_minTableLog(srcSize, maxSymbolValue);
  if tableLog = 0 then tableLog := FSE_DEFAULT_TABLELOG;
  if maxBitsSrc < tableLog then tableLog := maxBitsSrc; { Accuracy can be reduced }
  if minBits > tableLog then tableLog := minBits; { Need a minimum to safely represent all symbol values }
  if tableLog < FSE_MIN_TABLELOG then tableLog := FSE_MIN_TABLELOG;
  if tableLog > FSE_MAX_TABLELOG then tableLog := FSE_MAX_TABLELOG;
  Result := tableLog;
end;

function FSE_optimalTableLog(maxTableLog: U32; srcSize: size_t; maxSymbolValue: U32): U32;
begin
  Result := FSE_optimalTableLog_internal(maxTableLog, srcSize, maxSymbolValue, 2);
end;

{ Secondary normalization method.
  To be used when primary method fails. }
function FSE_normalizeM2(norm: PS16; tableLog: U32; count: PU32; total: size_t; maxSymbolValue: U32;
  lowProbCount: S16): size_t;
const
  NOT_YET_ASSIGNED = -2;
var
  s, distributed, ToDistribute, lowThreshold, lowOne, maxV, maxC, sStart, sEnd, weight: U32;
  vStepLog, mid, rStep, tmpTotal, end_: UInt64;
begin
  distributed := 0;
  lowThreshold := U32(total shr tableLog);
  lowOne := U32((total * 3) shr (tableLog + 1));

  for s := 0 to maxSymbolValue do
  begin
    if count[s] = 0 then
    begin
      norm[s] := 0;
      Continue;
    end;
    if count[s] <= lowThreshold then
    begin
      norm[s] := lowProbCount;
      Inc(distributed);
      Dec(total, count[s]);
      Continue;
    end;
    if count[s] <= lowOne then
    begin
      norm[s] := 1;
      Inc(distributed);
      Dec(total, count[s]);
      Continue;
    end;
    norm[s] := NOT_YET_ASSIGNED;
  end;
  ToDistribute := (U32(1) shl tableLog) - distributed;

  if ToDistribute = 0 then
  begin
    Result := 0;
    Exit;
  end;

  if (total div ToDistribute) > lowOne then
  begin
    { risk of rounding to zero }
    lowOne := U32((total * 3) div (ToDistribute * 2));
    for s := 0 to maxSymbolValue do
    begin
      if (norm[s] = NOT_YET_ASSIGNED) and (count[s] <= lowOne) then
      begin
        norm[s] := 1;
        Inc(distributed);
        Dec(total, count[s]);
        Continue;
      end;
    end;
    ToDistribute := (U32(1) shl tableLog) - distributed;
  end;

  if distributed = maxSymbolValue + 1 then
  begin
    { all values are pretty poor;
      probably incompressible data (should have already been detected);
      find max, then give all remaining points to max }
    maxV := 0;
    maxC := 0;
    for s := 0 to maxSymbolValue do
      if count[s] > maxC then
      begin
        maxV := s;
        maxC := count[s];
      end;
    norm[maxV] := norm[maxV] + S16(ToDistribute);
    Result := 0;
    Exit;
  end;

  if total = 0 then
  begin
    { all of the symbols were low enough for the lowOne or lowThreshold }
    s := 0;
    while ToDistribute > 0 do
    begin
      if norm[s] > 0 then
      begin
        Dec(ToDistribute);
        norm[s] := norm[s] + 1;
      end;
      s := (s + 1) mod (maxSymbolValue + 1);
    end;
    Result := 0;
    Exit;
  end;

  vStepLog := 62 - tableLog;
  mid := (UInt64(1) shl (vStepLog - 1)) - 1;
  rStep := ((UInt64(1) shl vStepLog) * ToDistribute + mid) div U32(total); { scale on remaining }
  tmpTotal := mid;
  for s := 0 to maxSymbolValue do
  begin
    if norm[s] = NOT_YET_ASSIGNED then
    begin
      end_ := tmpTotal + (count[s] * rStep);
      sStart := U32(tmpTotal shr vStepLog);
      sEnd := U32(end_ shr vStepLog);
      weight := sEnd - sStart;
      if weight < 1 then
      begin
        Result := ZSTD_ERROR(ZSTD_error_GENERIC);
        Exit;
      end;
      norm[s] := S16(weight);
      tmpTotal := end_;
    end;
  end;
  Result := 0;
end;

const
  rtbTable: array[0..7] of U32 = (0, 473195, 504333, 520860, 550000, 700000, 750000, 830000);

function FSE_normalizeCount(normalizedCounter: PS16; tableLog: U32; count: PU32; total: size_t;
  maxSymbolValue: U32; useLowProbCount: U32): size_t;
var
  lowProbCount, proba, largestP: S16;
  scale, step, vStep, restToBeat, cs: UInt64;
  stillToDistribute: Integer;
  s, largest, lowThreshold: U32;
  errorCode: size_t;
begin
  { Sanity checks }
  if tableLog = 0 then tableLog := FSE_DEFAULT_TABLELOG;
  if tableLog < FSE_MIN_TABLELOG then
  begin
    Result := ZSTD_ERROR(ZSTD_error_GENERIC); { Unsupported size }
    Exit;
  end;
  if tableLog > FSE_MAX_TABLELOG then
  begin
    Result := ZSTD_ERROR(ZSTD_error_tableLog_tooLarge); { Unsupported size }
    Exit;
  end;
  if tableLog < FSE_minTableLog(total, maxSymbolValue) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_GENERIC); { Too small tableLog, compression potentially impossible }
    Exit;
  end;

  if useLowProbCount <> 0 then lowProbCount := -1 else lowProbCount := 1;
  scale := 62 - tableLog;
  step := (UInt64(1) shl 62) div U32(total); { <== here, one division ! }
  vStep := UInt64(1) shl (scale - 20);
  stillToDistribute := 1 shl tableLog;
  largest := 0;
  largestP := 0;
  lowThreshold := U32(total shr tableLog);

  for s := 0 to maxSymbolValue do
  begin
    if count[s] = total then
    begin
      Result := 0; { rle special case }
      Exit;
    end;
    if count[s] = 0 then
    begin
      normalizedCounter[s] := 0;
      Continue;
    end;
    if count[s] <= lowThreshold then
    begin
      normalizedCounter[s] := lowProbCount;
      Dec(stillToDistribute);
    end
    else
    begin
      cs := UInt64(count[s]) * step;
      proba := S16(cs shr scale);
      if proba < 8 then
      begin
        restToBeat := vStep * rtbTable[proba];
        if cs - (UInt64(proba) shl scale) > restToBeat then Inc(proba);
      end;
      if proba > largestP then
      begin
        largestP := proba;
        largest := s;
      end;
      normalizedCounter[s] := proba;
      Dec(stillToDistribute, proba);
    end;
  end;
  { C: normalizedCounter[largest] >> 1  (arithmetic shift on a signed short) }
  if normalizedCounter[largest] >= 0 then
    proba := normalizedCounter[largest] shr 1
  else
    proba := S16(not ((not Integer(normalizedCounter[largest])) shr 1));
  if -stillToDistribute >= proba then
  begin
    { corner case, need another normalization method }
    errorCode := FSE_normalizeM2(normalizedCounter, tableLog, count, total, maxSymbolValue, lowProbCount);
    if ERR_isError(errorCode) then
    begin
      Result := errorCode;
      Exit;
    end;
  end
  else
    normalizedCounter[largest] := normalizedCounter[largest] + S16(stillToDistribute);

  Result := tableLog;
end;

function FSE_buildCTable_rle(ct: PU32; symbolValue: Byte): size_t;
var
  tableU16: PU16;
  symbolTT: PFSE_symbolCompressionTransform;
begin
  tableU16 := PU16(ct) + 2;
  symbolTT := PFSE_symbolCompressionTransform(ct + 2);
  { header }
  tableU16[-2] := 0;
  tableU16[-1] := symbolValue;
  { Build table }
  tableU16[0] := 0;
  tableU16[1] := 0; { just in case }
  { Build Symbol Transformation Table }
  symbolTT[symbolValue].deltaNbBits := 0;
  symbolTT[symbolValue].deltaFindState := 0;
  Result := 0;
end;

procedure FSE_initCState(var statePtr: TFSE_CState; ct: PU32);
var
  tableLog: U32;
begin
  tableLog := PU16(ct)^;
  statePtr.value := ptrdiff_t(1) shl tableLog;
  statePtr.stateTable := PU16(ct) + 2;
  if tableLog <> 0 then
    statePtr.symbolTT := PFSE_symbolCompressionTransform(ct + 1 + (U32(1) shl (tableLog - 1)))
  else
    statePtr.symbolTT := PFSE_symbolCompressionTransform(ct + 2);
  statePtr.stateLog := tableLog;
end;

procedure FSE_initCState2(var statePtr: TFSE_CState; ct: PU32; symbol: U32);
var
  symbolTT: TFSE_symbolCompressionTransform;
  nbBitsOut: U32;
begin
  FSE_initCState(statePtr, ct);
  symbolTT := statePtr.symbolTT[symbol];
  nbBitsOut := U32((symbolTT.deltaNbBits + (1 shl 15)) shr 16);
  statePtr.value := ptrdiff_t((nbBitsOut shl 16) - symbolTT.deltaNbBits);
  statePtr.value := statePtr.stateTable[(statePtr.value shr nbBitsOut) + symbolTT.deltaFindState];
end;

procedure FSE_encodeSymbol(var bitC: TBitCStream; var statePtr: TFSE_CState; symbol: U32);
var
  symbolTT: TFSE_symbolCompressionTransform;
  nbBitsOut: U32;
begin
  symbolTT := statePtr.symbolTT[symbol];
  nbBitsOut := U32((statePtr.value + ptrdiff_t(symbolTT.deltaNbBits)) shr 16);
  BIT_addBits(bitC, UInt64(statePtr.value), nbBitsOut);
  statePtr.value := statePtr.stateTable[(statePtr.value shr nbBitsOut) + symbolTT.deltaFindState];
end;

procedure FSE_flushCState(var bitC: TBitCStream; const statePtr: TFSE_CState);
begin
  BIT_addBits(bitC, UInt64(statePtr.value), statePtr.stateLog);
  BIT_flushBits(bitC);
end;

function FSE_getMaxNbBits(symbolTTPtr: Pointer; symbolValue: U32): U32;
begin
  Result := (PFSE_symbolCompressionTransform(symbolTTPtr)[symbolValue].deltaNbBits + ((1 shl 16) - 1)) shr 16;
end;

function FSE_bitCost(symbolTTPtr: Pointer; tableLog, symbolValue, accuracyLog: U32): U32;
var
  symbolTT: PFSE_symbolCompressionTransform;
  minNbBits, threshold, tableSize, deltaFromThreshold, normalizedDeltaFromThreshold, bitMultiplier: U32;
begin
  symbolTT := PFSE_symbolCompressionTransform(symbolTTPtr);
  minNbBits := symbolTT[symbolValue].deltaNbBits shr 16;
  threshold := (minNbBits + 1) shl 16;
  tableSize := U32(1) shl tableLog;
  deltaFromThreshold := threshold - (symbolTT[symbolValue].deltaNbBits + tableSize);
  normalizedDeltaFromThreshold := (deltaFromThreshold shl accuracyLog) shr tableLog; { linear interpolation (very approximate) }
  bitMultiplier := U32(1) shl accuracyLog;
  Result := (minNbBits + 1) * bitMultiplier - normalizedDeltaFromThreshold;
end;

function FSE_compress_usingCTable(dst: Pointer; dstSize: size_t; src: Pointer; srcSize: size_t; ct: PU32): size_t;
var
  istart, iend, ip: PByte;
  bitC: TBitCStream;
  CState1, CState2: TFSE_CState;
begin
  istart := PByte(src);
  iend := istart + srcSize;
  ip := iend;
  Result := 0;
  if srcSize <= 2 then Exit;
  if ERR_isError(BIT_initCStream(bitC, dst, dstSize)) then Exit; { not enough space available to write a bitstream }

  if (srcSize and 1) <> 0 then
  begin
    Dec(ip); FSE_initCState2(CState1, ct, ip^);
    Dec(ip); FSE_initCState2(CState2, ct, ip^);
    Dec(ip); FSE_encodeSymbol(bitC, CState1, ip^);
    BIT_flushBits(bitC);
  end
  else
  begin
    Dec(ip); FSE_initCState2(CState2, ct, ip^);
    Dec(ip); FSE_initCState2(CState1, ct, ip^);
  end;

  { join to mod 4 }
  Dec(srcSize, 2);
  if (srcSize and 2) <> 0 then
  begin { test bit 2 }
    Dec(ip); FSE_encodeSymbol(bitC, CState2, ip^);
    Dec(ip); FSE_encodeSymbol(bitC, CState1, ip^);
    BIT_flushBits(bitC);
  end;

  { 2 or 4 encoding per loop }
  while ip > istart do
  begin
    Dec(ip); FSE_encodeSymbol(bitC, CState2, ip^);
    Dec(ip); FSE_encodeSymbol(bitC, CState1, ip^);
    Dec(ip); FSE_encodeSymbol(bitC, CState2, ip^);
    Dec(ip); FSE_encodeSymbol(bitC, CState1, ip^);
    BIT_flushBits(bitC);
  end;

  FSE_flushCState(bitC, CState2);
  FSE_flushCState(bitC, CState1);
  Result := BIT_closeCStream(bitC);
end;

{ ======================================================================
  Huffman encoder (huf_compress.c)
  ====================================================================== }

type
  PNodeElt = ^TNodeElt;
  TNodeElt = record
    count: U32;
    parent: U16;
    byte_: Byte;
    nbBits: Byte;
  end;

  TRankPos = record
    base: U16;
    curr: U16;
  end;

const
  MAX_FSE_TABLELOG_FOR_HUFF_HEADER = 6;
  RANK_POSITION_TABLE_SIZE = 192;
  RANK_POSITION_MAX_COUNT_LOG = 32;
  RANK_POSITION_LOG_BUCKETS_BEGIN = (RANK_POSITION_TABLE_SIZE - 1) - RANK_POSITION_MAX_COUNT_LOG - 1; { = 158 }
  RANK_POSITION_DISTINCT_COUNT_CUTOFF = RANK_POSITION_LOG_BUCKETS_BEGIN + 7; { + ZSTD_highbit32(158) = 165 }
  STARTNODE = HUF_SYMBOLVALUE_MAX + 1;
  SUSPECT_INCOMPRESSIBLE_SAMPLE_SIZE = 4096;
  SUSPECT_INCOMPRESSIBLE_SAMPLE_RATIO = 10;

function HUF_getNbBits(elt: HUF_CElt): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  Result := size_t(elt and $FF);
end;

function HUF_getValue(elt: HUF_CElt): HUF_CElt; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  Result := elt and not HUF_CElt($FF);
end;

procedure HUF_setNbBits(elt: PHUF_CElt; nbBits: size_t); {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  elt^ := nbBits;
end;

procedure HUF_setValue(elt: PHUF_CElt; value: size_t); {$IFDEF HAS_INLINE}inline;{$ENDIF}
var
  nbBits: size_t;
begin
  nbBits := HUF_getNbBits(elt^);
  if nbBits > 0 then
    elt^ := elt^ or (HUF_CElt(value) shl (64 - nbBits));
end;

function HUF_readCTableHeader(ctable: PHUF_CElt): THUF_CTableHeader;
begin
  Move(ctable^, Result, SizeOf(Result));
end;

procedure HUF_writeCTableHeader(ctable: PHUF_CElt; tableLog, maxSymbolValue: U32);
var
  header: THUF_CTableHeader;
begin
  FillChar(header, SizeOf(header), 0);
  header.tableLog := Byte(tableLog);
  header.maxSymbolValue := Byte(maxSymbolValue);
  Move(header, ctable^, SizeOf(header));
end;

function HUF_compressWeights(dst: Pointer; dstSize: size_t; weightTable: Pointer; wtSize: size_t): size_t;
var
  ostart, op, oend: PByte;
  maxSymbolValue, tableLog, maxCount: U32;
  CTable: array[0..58] of U32; { FSE_CTABLE_SIZE_U32(6, 12) }
  count: array[0..HUF_TABLELOG_MAX] of U32;
  norm: array[0..HUF_TABLELOG_MAX] of S16;
  r, hSize, cSize: size_t;
begin
  ostart := PByte(dst);
  op := ostart;
  oend := ostart + dstSize;
  maxSymbolValue := HUF_TABLELOG_MAX;
  tableLog := MAX_FSE_TABLELOG_FOR_HUFF_HEADER;

  { init conditions }
  if wtSize <= 1 then
  begin
    Result := 0; { Not compressible }
    Exit;
  end;

  { Scan input and build symbol stats }
  maxCount := HIST_count_simple(@count[0], maxSymbolValue, weightTable, wtSize); { never fails }
  if maxCount = wtSize then
  begin
    Result := 1; { only a single symbol in src : rle }
    Exit;
  end;
  if maxCount = 1 then
  begin
    Result := 0; { each symbol present maximum once => not compressible }
    Exit;
  end;

  tableLog := FSE_optimalTableLog(tableLog, wtSize, maxSymbolValue);
  r := FSE_normalizeCount(@norm[0], tableLog, @count[0], wtSize, maxSymbolValue, 0);
  if ERR_isError(r) then
  begin
    Result := r;
    Exit;
  end;

  { Write table description header }
  hSize := FSE_writeNCount(op, size_t(oend - op), @norm[0], maxSymbolValue, tableLog);
  if ERR_isError(hSize) then
  begin
    Result := hSize;
    Exit;
  end;
  Inc(op, hSize);

  { Compress }
  r := FSE_buildCTable_wksp(@CTable[0], @norm[0], maxSymbolValue, tableLog);
  if ERR_isError(r) then
  begin
    Result := r;
    Exit;
  end;
  cSize := FSE_compress_usingCTable(op, size_t(oend - op), weightTable, wtSize, @CTable[0]);
  if ERR_isError(cSize) then
  begin
    Result := cSize;
    Exit;
  end;
  if cSize = 0 then
  begin
    Result := 0; { not enough space for compressed data }
    Exit;
  end;
  Inc(op, cSize);
  Result := size_t(op - ostart);
end;

function HUF_writeCTable_wksp(dst: Pointer; maxDstSize: size_t; CTable: PHUF_CElt; maxSymbolValue, huffLog: U32): size_t;
var
  ct: PHUF_CElt;
  op: PByte;
  n: U32;
  bitsToWeight: array[0..HUF_TABLELOG_MAX] of Byte;
  huffWeight: array[0..HUF_SYMBOLVALUE_MAX] of Byte;
  hSize: size_t;
begin
  ct := CTable + 1;
  op := PByte(dst);

  { check conditions }
  if maxSymbolValue > HUF_SYMBOLVALUE_MAX then
  begin
    Result := ZSTD_ERROR(ZSTD_error_maxSymbolValue_tooLarge);
    Exit;
  end;

  { convert to weight }
  bitsToWeight[0] := 0;
  for n := 1 to huffLog do
    bitsToWeight[n] := Byte(huffLog + 1 - n);
  if maxSymbolValue > 0 then
    for n := 0 to maxSymbolValue - 1 do
      huffWeight[n] := bitsToWeight[HUF_getNbBits(ct[n])];

  { attempt weights compression by FSE }
  if maxDstSize < 1 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
    Exit;
  end;
  hSize := HUF_compressWeights(op + 1, maxDstSize - 1, @huffWeight[0], maxSymbolValue);
  if ERR_isError(hSize) then
  begin
    Result := hSize;
    Exit;
  end;
  if (hSize > 1) and (hSize < maxSymbolValue div 2) then
  begin { FSE compressed }
    op[0] := Byte(hSize);
    Result := hSize + 1;
    Exit;
  end;

  { write raw values as 4-bits (max : 15) }
  if maxSymbolValue > (256 - 128) then
  begin
    Result := ZSTD_ERROR(ZSTD_error_GENERIC); { should not happen : likely means source cannot be compressed }
    Exit;
  end;
  if ((maxSymbolValue + 1) div 2) + 1 > maxDstSize then
  begin
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall); { not enough space within dst buffer }
    Exit;
  end;
  op[0] := Byte(128 { special case } + (maxSymbolValue - 1));
  huffWeight[maxSymbolValue] := 0; { to be sure it doesn't cause msan issue in final combination }
  n := 0;
  while n < maxSymbolValue do
  begin
    op[(n div 2) + 1] := Byte((huffWeight[n] shl 4) + huffWeight[n + 1]);
    Inc(n, 2);
  end;
  Result := ((maxSymbolValue + 1) div 2) + 1;
end;

function HUF_readCTable(CTable: PHUF_CElt; var maxSymbolValuePtr: U32; src: Pointer; srcSize: size_t;
  var hasZeroWeights: U32): size_t;
var
  huffWeight: array[0..HUF_SYMBOLVALUE_MAX] of Byte;
  rankVal: array[0..HUF_TABLELOG_ABSOLUTEMAX] of U32;
  tableLog, nbSymbols, n, nextRankStart, curr, w: U32;
  ct: PHUF_CElt;
  readSize: size_t;
  nbPerRank, valPerRank: array[0..HUF_TABLELOG_MAX + 1] of U16;
  min: U16;
begin
  tableLog := 0;
  nbSymbols := 0;
  ct := CTable + 1;

  { get symbol weights }
  readSize := HUF_readStats(@huffWeight[0], HUF_SYMBOLVALUE_MAX + 1, @rankVal[0], nbSymbols, tableLog, src, srcSize);
  if ERR_isError(readSize) then
  begin
    Result := readSize;
    Exit;
  end;
  if rankVal[0] > 0 then hasZeroWeights := 1 else hasZeroWeights := 0;

  { check result }
  if tableLog > HUF_TABLELOG_MAX then
  begin
    Result := ZSTD_ERROR(ZSTD_error_tableLog_tooLarge);
    Exit;
  end;
  if nbSymbols > maxSymbolValuePtr + 1 then
  begin
    Result := ZSTD_ERROR(ZSTD_error_maxSymbolValue_tooSmall);
    Exit;
  end;

  maxSymbolValuePtr := nbSymbols - 1;
  HUF_writeCTableHeader(CTable, tableLog, maxSymbolValuePtr);

  { Prepare base value per rank }
  nextRankStart := 0;
  for n := 1 to tableLog do
  begin
    curr := nextRankStart;
    Inc(nextRankStart, rankVal[n] shl (n - 1));
    rankVal[n] := curr;
  end;

  { fill nbBits }
  for n := 0 to nbSymbols - 1 do
  begin
    w := huffWeight[n];
    if w <> 0 then
      HUF_setNbBits(ct + n, Byte(tableLog + 1 - w))
    else
      HUF_setNbBits(ct + n, 0);
  end;

  { fill val }
  FillChar(nbPerRank, SizeOf(nbPerRank), 0);
  FillChar(valPerRank, SizeOf(valPerRank), 0);
  for n := 0 to nbSymbols - 1 do
    Inc(nbPerRank[HUF_getNbBits(ct[n])]);
  { determine stating value per rank }
  valPerRank[tableLog + 1] := 0; { for w==0 }
  min := 0;
  n := tableLog;
  while n > 0 do
  begin { start at n=tablelog <-> w=1 }
    valPerRank[n] := min; { get starting value within each rank }
    min := min + nbPerRank[n];
    min := min shr 1;
    Dec(n);
  end;
  { assign value within rank, symbol order }
  for n := 0 to nbSymbols - 1 do
  begin
    HUF_setValue(ct + n, valPerRank[HUF_getNbBits(ct[n])]);
    Inc(valPerRank[HUF_getNbBits(ct[n])]);
  end;
  Result := readSize;
end;

function HUF_getNbBitsFromCTable(CTable: PHUF_CElt; symbolValue: U32): U32;
var
  ct: PHUF_CElt;
begin
  ct := CTable + 1;
  if symbolValue > HUF_readCTableHeader(CTable).maxSymbolValue then
    Result := 0
  else
    Result := U32(HUF_getNbBits(ct[symbolValue]));
end;

{ HUF_setMaxHeight() :
  Try to enforce @targetNbBits on the Huffman tree described in @huffNode. }
function HUF_setMaxHeight(huffNode: PNodeElt; lastNonNull, targetNbBits: U32): U32;
const
  noSymbol = U32($F0F0F0F0);
var
  largestBits, baseCost, nBitsToDecrease, highPos, lowPos, highTotal, lowTotal, currentNbBits: U32;
  totalCost, n, pos: Integer;
  rankLast: array[0..HUF_TABLELOG_MAX + 1] of U32;
begin
  largestBits := huffNode[lastNonNull].nbBits;
  { early exit : no elt > targetNbBits, so the tree is already valid. }
  if largestBits <= targetNbBits then
  begin
    Result := largestBits;
    Exit;
  end;

  { There are several too large elements (at least >= 2) }
  totalCost := 0;
  baseCost := U32(1) shl (largestBits - targetNbBits);
  n := Integer(lastNonNull);

  { Adjust any ranks > targetNbBits to targetNbBits.
    Compute totalCost, which is how far the sum of the ranks is
    we are over 2^largestBits after adjust the offending ranks. }
  while huffNode[n].nbBits > targetNbBits do
  begin
    Inc(totalCost, Integer(baseCost - (U32(1) shl (largestBits - huffNode[n].nbBits))));
    huffNode[n].nbBits := Byte(targetNbBits);
    Dec(n);
  end;
  { n stops at huffNode[n].nbBits <= targetNbBits }
  { n end at index of smallest symbol using < targetNbBits }
  while huffNode[n].nbBits = targetNbBits do Dec(n);

  { renorm totalCost from 2^largestBits to 2^targetNbBits
    note : totalCost is necessarily a multiple of baseCost }
  totalCost := totalCost shr (largestBits - targetNbBits);

  { repay normalized cost }
  { Get pos of last (smallest = lowest cum. count) symbol per rank }
  FillChar(rankLast, SizeOf(rankLast), $F0);
  currentNbBits := targetNbBits;
  for pos := n downto 0 do
  begin
    if huffNode[pos].nbBits >= currentNbBits then Continue;
    currentNbBits := huffNode[pos].nbBits; { < targetNbBits }
    rankLast[targetNbBits - currentNbBits] := U32(pos);
  end;

  while totalCost > 0 do
  begin
    { Try to reduce the next power of 2 above totalCost because we
      gain back half the rank. }
    nBitsToDecrease := ZSTD_highbit32(U32(totalCost)) + 1;
    while nBitsToDecrease > 1 do
    begin
      highPos := rankLast[nBitsToDecrease];
      lowPos := rankLast[nBitsToDecrease - 1];
      if highPos = noSymbol then
      begin
        Dec(nBitsToDecrease);
        Continue;
      end;
      if lowPos = noSymbol then Break;
      highTotal := huffNode[highPos].count;
      lowTotal := 2 * huffNode[lowPos].count;
      if highTotal <= lowTotal then Break;
      Dec(nBitsToDecrease);
    end;
    { only triggered when no more rank 1 symbol left => find closest one (note : there is necessarily at least one !) }
    { HUF_TABLELOG_MAX test just to please gcc 5+; but it should not be necessary }
    while (nBitsToDecrease <= HUF_TABLELOG_MAX) and (rankLast[nBitsToDecrease] = noSymbol) do
      Inc(nBitsToDecrease);
    { Increase the number of bits to gain back half the rank cost. }
    Dec(totalCost, 1 shl (nBitsToDecrease - 1));
    Inc(huffNode[rankLast[nBitsToDecrease]].nbBits);

    { Fix up the new rank.
      If the new rank was empty, this symbol is now its smallest.
      Otherwise, this symbol will be the largest in the new rank so no adjustment. }
    if rankLast[nBitsToDecrease - 1] = noSymbol then
      rankLast[nBitsToDecrease - 1] := rankLast[nBitsToDecrease];
    { Fix up the old rank.
      If the symbol was at position 0, meaning it was the highest weight symbol in the tree,
      it must be the only symbol in its rank, so the old rank now has no symbols.
      Otherwise, since the Huffman nodes are sorted by count, the previous position is now
      the smallest node in the rank. If the previous position belongs to a different rank,
      then the rank is now empty. }
    if rankLast[nBitsToDecrease] = 0 then { special case, reached largest symbol }
      rankLast[nBitsToDecrease] := noSymbol
    else
    begin
      Dec(rankLast[nBitsToDecrease]);
      if huffNode[rankLast[nBitsToDecrease]].nbBits <> targetNbBits - nBitsToDecrease then
        rankLast[nBitsToDecrease] := noSymbol; { this rank is now empty }
    end;
  end; { while (totalCost > 0) }

  { If we've removed too much weight, then we have to add it back.
    To avoid overshooting again, we only adjust the smallest rank.
    We take the largest nodes from the lowest rank 0 and move them
    to rank 1. There's guaranteed to be enough rank 0 symbols because
    TODO. }
  while totalCost < 0 do
  begin { Sometimes, cost correction overshoot }
    { special case : no rank 1 symbol (using targetNbBits-1);
      let's create one from largest rank 0 (using targetNbBits). }
    if rankLast[1] = noSymbol then
    begin
      while huffNode[n].nbBits = targetNbBits do Dec(n);
      Dec(huffNode[n + 1].nbBits);
      rankLast[1] := U32(n + 1);
      Inc(totalCost);
      Continue;
    end;
    Dec(huffNode[rankLast[1] + 1].nbBits);
    Inc(rankLast[1]);
    Inc(totalCost);
  end;

  Result := targetNbBits;
end;

function HUF_getIndex(count: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if count < RANK_POSITION_DISTINCT_COUNT_CUTOFF then
    Result := count
  else
    Result := ZSTD_highbit32(count) + RANK_POSITION_LOG_BUCKETS_BEGIN;
end;

procedure HUF_swapNodes(a, b: PNodeElt); {$IFDEF HAS_INLINE}inline;{$ENDIF}
var
  tmp: TNodeElt;
begin
  tmp := a^;
  a^ := b^;
  b^ := tmp;
end;

procedure HUF_insertionSort(huffNode: PNodeElt; low, high: Integer);
var
  i, j, size: Integer;
  key: TNodeElt;
begin
  size := high - low + 1;
  huffNode := huffNode + low;
  for i := 1 to size - 1 do
  begin
    key := huffNode[i];
    j := i - 1;
    while (j >= 0) and (huffNode[j].count < key.count) do
    begin
      huffNode[j + 1] := huffNode[j];
      Dec(j);
    end;
    huffNode[j + 1] := key;
  end;
end;

{ Pivot helper function for quicksort. }
function HUF_quickSortPartition(arr: PNodeElt; low, high: Integer): Integer;
var
  pivot: U32;
  i, j: Integer;
begin
  { Simply select rightmost element as pivot. "Better" selectors like
    median-of-three don't experimentally appear to have any benefit. }
  pivot := arr[high].count;
  i := low - 1;
  for j := low to high - 1 do
  begin
    if arr[j].count > pivot then
    begin
      Inc(i);
      HUF_swapNodes(@arr[i], @arr[j]);
    end;
  end;
  HUF_swapNodes(@arr[i + 1], @arr[high]);
  Result := i + 1;
end;

{ Classic quicksort by descending with partially iterative calls
  to reduce worst case callstack size. }
procedure HUF_simpleQuickSort(arr: PNodeElt; low, high: Integer);
const
  kInsertionSortThreshold = 8;
var
  idx: Integer;
begin
  if high - low < kInsertionSortThreshold then
  begin
    HUF_insertionSort(arr, low, high);
    Exit;
  end;
  while low < high do
  begin
    idx := HUF_quickSortPartition(arr, low, high);
    if idx - low < high - idx then
    begin
      HUF_simpleQuickSort(arr, low, idx - 1);
      low := idx + 1;
    end
    else
    begin
      HUF_simpleQuickSort(arr, idx + 1, high);
      high := idx - 1;
    end;
  end;
end;

{ HUF_sort():
  Sorts the symbols [0, maxSymbolValue] by count[symbol] in decreasing order.
  This is a typical bucket sorting strategy that uses either quicksort or insertion sort to sort each bucket. }
procedure HUF_sort(huffNode: PNodeElt; count: PU32; maxSymbolValue: U32);
var
  rankPosition: array[0..RANK_POSITION_TABLE_SIZE - 1] of TRankPos;
  n, maxSymbolValue1, lowerRank, c, r, pos, bucketStartIdx: U32;
  bucketSize: Integer;
begin
  maxSymbolValue1 := maxSymbolValue + 1;

  { Compute base and set curr to base.
    For symbol s let lowerRank = HUF_getIndex(count[n]) and rank = lowerRank + 1.
    See HUF_getIndex to see bucketing strategy.
    We attribute each symbol to lowerRank's base value, because we want to know where
    each rank begins in the output, so for rank R we want to count ranks R+1 and above. }
  FillChar(rankPosition, SizeOf(rankPosition), 0);
  for n := 0 to maxSymbolValue1 - 1 do
  begin
    lowerRank := HUF_getIndex(count[n]);
    Inc(rankPosition[lowerRank].base);
  end;

  { Set up the rankPosition table }
  for n := RANK_POSITION_TABLE_SIZE - 1 downto 1 do
  begin
    rankPosition[n - 1].base := rankPosition[n - 1].base + rankPosition[n].base;
    rankPosition[n - 1].curr := rankPosition[n - 1].base;
  end;

  { Insert each symbol into their appropriate bucket, setting up rankPosition table. }
  for n := 0 to maxSymbolValue1 - 1 do
  begin
    c := count[n];
    r := HUF_getIndex(c) + 1;
    pos := rankPosition[r].curr;
    Inc(rankPosition[r].curr);
    huffNode[pos].count := c;
    huffNode[pos].byte_ := Byte(n);
  end;

  { Sort each bucket. }
  for n := RANK_POSITION_DISTINCT_COUNT_CUTOFF to RANK_POSITION_TABLE_SIZE - 2 do
  begin
    bucketSize := Integer(rankPosition[n].curr) - Integer(rankPosition[n].base);
    bucketStartIdx := rankPosition[n].base;
    if bucketSize > 1 then
      HUF_simpleQuickSort(huffNode + bucketStartIdx, 0, bucketSize - 1);
  end;
end;

{ HUF_buildTree():
  Takes the huffNode array sorted by HUF_sort() and builds an unlimited-depth Huffman tree.
  @return : the index of the last non-null symbol. }
function HUF_buildTree(huffNode: PNodeElt; maxSymbolValue: U32): Integer;
var
  huffNode0: PNodeElt;
  nonNullRank, lowS, lowN, nodeNb, n, nodeRoot, n1, n2: Integer;
begin
  huffNode0 := huffNode - 1;
  nodeNb := STARTNODE;

  { init for parents }
  nonNullRank := Integer(maxSymbolValue);
  while huffNode[nonNullRank].count = 0 do Dec(nonNullRank);
  lowS := nonNullRank;
  nodeRoot := nodeNb + lowS - 1;
  lowN := nodeNb;
  huffNode[nodeNb].count := huffNode[lowS].count + huffNode[lowS - 1].count;
  huffNode[lowS].parent := U16(nodeNb);
  huffNode[lowS - 1].parent := U16(nodeNb);
  Inc(nodeNb);
  Dec(lowS, 2);
  for n := nodeNb to nodeRoot do
    huffNode[n].count := U32(1) shl 30;
  huffNode0[0].count := U32(1) shl 31; { fake entry, strong barrier }

  { create parents }
  while nodeNb <= nodeRoot do
  begin
    if huffNode[lowS].count < huffNode[lowN].count then
    begin
      n1 := lowS;
      Dec(lowS);
    end
    else
    begin
      n1 := lowN;
      Inc(lowN);
    end;
    if huffNode[lowS].count < huffNode[lowN].count then
    begin
      n2 := lowS;
      Dec(lowS);
    end
    else
    begin
      n2 := lowN;
      Inc(lowN);
    end;
    huffNode[nodeNb].count := huffNode[n1].count + huffNode[n2].count;
    huffNode[n1].parent := U16(nodeNb);
    huffNode[n2].parent := U16(nodeNb);
    Inc(nodeNb);
  end;

  { distribute weights (unlimited tree height) }
  huffNode[nodeRoot].nbBits := 0;
  for n := nodeRoot - 1 downto STARTNODE do
    huffNode[n].nbBits := huffNode[huffNode[n].parent].nbBits + 1;
  for n := 0 to nonNullRank do
    huffNode[n].nbBits := huffNode[huffNode[n].parent].nbBits + 1;

  Result := nonNullRank;
end;

procedure HUF_buildCTableFromTree(CTable: PHUF_CElt; huffNode: PNodeElt; nonNullRank: Integer;
  maxSymbolValue, maxNbBits: U32);
var
  ct: PHUF_CElt;
  n, alphabetSize: Integer;
  nbPerRank, valPerRank: array[0..HUF_TABLELOG_MAX] of U16;
  min: U16;
begin
  ct := CTable + 1;
  FillChar(nbPerRank, SizeOf(nbPerRank), 0);
  FillChar(valPerRank, SizeOf(valPerRank), 0);
  alphabetSize := Integer(maxSymbolValue + 1);
  for n := 0 to nonNullRank do
    Inc(nbPerRank[huffNode[n].nbBits]);
  { determine starting value per rank }
  min := 0;
  for n := Integer(maxNbBits) downto 1 do
  begin
    valPerRank[n] := min; { get starting value within each rank }
    min := min + nbPerRank[n];
    min := min shr 1;
  end;
  for n := 0 to alphabetSize - 1 do
    HUF_setNbBits(ct + huffNode[n].byte_, huffNode[n].nbBits); { push nbBits per symbol, symbol order }
  for n := 0 to alphabetSize - 1 do
  begin
    HUF_setValue(ct + n, valPerRank[HUF_getNbBits(ct[n])]); { assign value within rank, symbol order }
    Inc(valPerRank[HUF_getNbBits(ct[n])]);
  end;
  HUF_writeCTableHeader(CTable, maxNbBits, maxSymbolValue);
end;

function HUF_buildCTable_wksp(CTable: PHUF_CElt; count: PU32; maxSymbolValue, maxNbBits: U32): size_t;
var
  huffNodeTbl: array[0..2 * (HUF_SYMBOLVALUE_MAX + 1) - 1] of TNodeElt;
  huffNode: PNodeElt;
  nonNullRank: Integer;
begin
  huffNode := @huffNodeTbl[1];

  { safety checks }
  if maxNbBits = 0 then maxNbBits := HUF_TABLELOG_DEFAULT;
  if maxSymbolValue > HUF_SYMBOLVALUE_MAX then
  begin
    Result := ZSTD_ERROR(ZSTD_error_maxSymbolValue_tooLarge);
    Exit;
  end;
  FillChar(huffNodeTbl, SizeOf(huffNodeTbl), 0);

  { sort, decreasing order }
  HUF_sort(huffNode, count, maxSymbolValue);

  { build tree }
  nonNullRank := HUF_buildTree(huffNode, maxSymbolValue);

  { determine and enforce maxTableLog }
  maxNbBits := HUF_setMaxHeight(huffNode, U32(nonNullRank), maxNbBits);
  if maxNbBits > HUF_TABLELOG_MAX then
  begin
    Result := ZSTD_ERROR(ZSTD_error_GENERIC); { check fit into table }
    Exit;
  end;

  HUF_buildCTableFromTree(CTable, huffNode, nonNullRank, maxSymbolValue, maxNbBits);
  Result := maxNbBits;
end;

function HUF_estimateCompressedSize(CTable: PHUF_CElt; count: PU32; maxSymbolValue: U32): size_t;
var
  ct: PHUF_CElt;
  nbBits: size_t;
  s: Integer;
begin
  ct := CTable + 1;
  nbBits := 0;
  for s := 0 to Integer(maxSymbolValue) do
    Inc(nbBits, HUF_getNbBits(ct[s]) * count[s]);
  Result := nbBits shr 3;
end;

function HUF_validateCTable(CTable: PHUF_CElt; count: PU32; maxSymbolValue: U32): Boolean;
var
  header: THUF_CTableHeader;
  ct: PHUF_CElt;
  bad: Boolean;
  s: Integer;
begin
  header := HUF_readCTableHeader(CTable);
  ct := CTable + 1;
  bad := False;
  if header.maxSymbolValue < maxSymbolValue then
  begin
    Result := False;
    Exit;
  end;
  for s := 0 to Integer(maxSymbolValue) do
    if (count[s] <> 0) and (HUF_getNbBits(ct[s]) = 0) then bad := True;
  Result := not bad;
end;

{ ---- HUF bitstream (single 64-bit container, symbols are pushed at the top) ---- }

type
  THUF_CStream = record
    bitContainer: UInt64;
    bitPos: size_t; { only the low 8 bits are meaningful, as in C }
    startPtr: PByte;
    ptr: PByte;
    endPtr: PByte;
  end;

function HUF_initCStream(var bitC: THUF_CStream; startPtr: Pointer; dstCapacity: size_t): size_t;
begin
  FillChar(bitC, SizeOf(bitC), 0);
  bitC.startPtr := PByte(startPtr);
  bitC.ptr := bitC.startPtr;
  bitC.endPtr := bitC.startPtr + dstCapacity - SizeOf(UInt64);
  if dstCapacity <= SizeOf(UInt64) then
    Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall)
  else
    Result := 0;
end;

procedure HUF_addBits(var bitC: THUF_CStream; elt: HUF_CElt); {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  bitC.bitContainer := (bitC.bitContainer shr (elt and $FF)) or (elt and not HUF_CElt($FF));
  Inc(bitC.bitPos, size_t(elt and $FF));
end;

procedure HUF_flushBits(var bitC: THUF_CStream); {$IFDEF HAS_INLINE}inline;{$ENDIF}
var
  nbBits, nbBytes: size_t;
  container: UInt64;
begin
  { The upper bits of bitPos are noisy, so we must mask by 0xFF. }
  nbBits := bitC.bitPos and $FF;
  nbBytes := nbBits shr 3;
  { The top nbBits bits of bitContainer are the ones we need. }
  container := bitC.bitContainer shr (64 - nbBits);
  { Mask bitPos to account for the bytes we consumed. }
  bitC.bitPos := bitC.bitPos and 7;
  PUInt64(bitC.ptr)^ := container;
  Inc(bitC.ptr, nbBytes);
  if bitC.ptr > bitC.endPtr then bitC.ptr := bitC.endPtr;
end;

function HUF_closeCStream(var bitC: THUF_CStream): size_t;
var
  nbBits: size_t;
begin
  { endMark : nbBits = 1, value = 1 at the top }
  HUF_addBits(bitC, HUF_CElt(1) or (HUF_CElt(1) shl 63));
  HUF_flushBits(bitC);
  nbBits := bitC.bitPos and $FF;
  if bitC.ptr >= bitC.endPtr then
  begin
    Result := 0; { overflow detected }
    Exit;
  end;
  Result := size_t(bitC.ptr - bitC.startPtr) + size_t(Ord(nbBits > 0));
end;

function HUF_compress1X_usingCTable_internal(dst: Pointer; dstSize: size_t; src: Pointer; srcSize: size_t;
  CTable: PHUF_CElt): size_t;
var
  ct: PHUF_CElt;
  ip: PByte;
  bitC: THUF_CStream;
  n, rem: Integer;
begin
  ct := CTable + 1;
  ip := PByte(src);
  Result := 0;
  if dstSize < 8 then Exit; { not enough space to compress }
  if ERR_isError(HUF_initCStream(bitC, dst, dstSize)) then Exit;

  { Symbols are encoded from the last to the first, in groups of 4 per flush.
    At most 7 + 4 * 12 = 55 bits accumulate between flushes. The emitted
    bitstream is identical to the reference's unrolled variants, which only
    differ in flush scheduling. }
  n := Integer(srcSize);
  rem := n mod 4;
  if rem > 0 then
  begin
    while rem > 0 do
    begin
      Dec(n);
      HUF_addBits(bitC, ct[ip[n]]);
      Dec(rem);
    end;
    HUF_flushBits(bitC);
  end;
  while n > 0 do
  begin
    HUF_addBits(bitC, ct[ip[n - 1]]);
    HUF_addBits(bitC, ct[ip[n - 2]]);
    HUF_addBits(bitC, ct[ip[n - 3]]);
    HUF_addBits(bitC, ct[ip[n - 4]]);
    HUF_flushBits(bitC);
    Dec(n, 4);
  end;
  Result := HUF_closeCStream(bitC);
end;

function HUF_compress1X_usingCTable(dst: Pointer; dstSize: size_t; src: Pointer; srcSize: size_t;
  CTable: PHUF_CElt; flags: Integer): size_t;
begin
  Result := HUF_compress1X_usingCTable_internal(dst, dstSize, src, srcSize, CTable);
end;

function HUF_compress4X_usingCTable_internal(dst: Pointer; dstSize: size_t; src: Pointer; srcSize: size_t;
  CTable: PHUF_CElt): size_t;
var
  segmentSize, cSize: size_t;
  ip, iend, ostart, oend, op: PByte;
begin
  segmentSize := (srcSize + 3) div 4; { first 3 segments }
  ip := PByte(src);
  iend := ip + srcSize;
  ostart := PByte(dst);
  oend := ostart + dstSize;
  op := ostart;
  Result := 0;

  if dstSize < 6 + 1 + 1 + 1 + 8 then Exit; { minimum space to compress successfully }
  if srcSize < 12 then Exit; { no saving possible : too small input }
  Inc(op, 6); { jumpTable }

  cSize := HUF_compress1X_usingCTable_internal(op, size_t(oend - op), ip, segmentSize, CTable);
  if (cSize = 0) or (cSize > 65535) then Exit;
  MEM_writeLE16(ostart, U16(cSize));
  Inc(op, cSize);
  Inc(ip, segmentSize);

  cSize := HUF_compress1X_usingCTable_internal(op, size_t(oend - op), ip, segmentSize, CTable);
  if (cSize = 0) or (cSize > 65535) then Exit;
  MEM_writeLE16(ostart + 2, U16(cSize));
  Inc(op, cSize);
  Inc(ip, segmentSize);

  cSize := HUF_compress1X_usingCTable_internal(op, size_t(oend - op), ip, segmentSize, CTable);
  if (cSize = 0) or (cSize > 65535) then Exit;
  MEM_writeLE16(ostart + 4, U16(cSize));
  Inc(op, cSize);
  Inc(ip, segmentSize);

  cSize := HUF_compress1X_usingCTable_internal(op, size_t(oend - op), ip, size_t(iend - ip), CTable);
  if (cSize = 0) or (cSize > 65535) then Exit;
  Inc(op, cSize);

  Result := size_t(op - ostart);
end;

function HUF_compress4X_usingCTable(dst: Pointer; dstSize: size_t; src: Pointer; srcSize: size_t;
  CTable: PHUF_CElt; flags: Integer): size_t;
begin
  Result := HUF_compress4X_usingCTable_internal(dst, dstSize, src, srcSize, CTable);
end;

function HUF_compressCTable_internal(ostart, op, oend: PByte; src: Pointer; srcSize: size_t;
  fourStreams: Boolean; CTable: PHUF_CElt): size_t;
var
  cSize: size_t;
begin
  if fourStreams then
    cSize := HUF_compress4X_usingCTable_internal(op, size_t(oend - op), src, srcSize, CTable)
  else
    cSize := HUF_compress1X_usingCTable_internal(op, size_t(oend - op), src, srcSize, CTable);
  if ERR_isError(cSize) then
  begin
    Result := cSize;
    Exit;
  end;
  if cSize = 0 then
  begin
    Result := 0; { uncompressible }
    Exit;
  end;
  Inc(op, cSize);
  { check compressibility }
  if size_t(op - ostart) >= srcSize - 1 then
  begin
    Result := 0;
    Exit;
  end;
  Result := size_t(op - ostart);
end;

function HUF_cardinality(count: PU32; maxSymbolValue: U32): U32;
var
  i: U32;
begin
  Result := 0;
  for i := 0 to maxSymbolValue do
    if count[i] <> 0 then Inc(Result);
end;

function HUF_minTableLog(symbolCardinality: U32): U32;
begin
  Result := ZSTD_highbit32(symbolCardinality) + 1;
end;

function HUF_optimalTableLog(maxTableLog: U32; srcSize: size_t; maxSymbolValue: U32;
  table: PHUF_CElt; count: PU32; flags: Integer): U32;
var
  dst: array[0..1023] of Byte;
  hSize, newSize, optSize, maxBits: size_t;
  symbolCardinality, minTableLog, optLog, optLogGuess: U32;
begin
  if (flags and HUF_flags_optimalDepth) = 0 then
  begin
    { cheap evaluation, based on FSE }
    Result := FSE_optimalTableLog_internal(maxTableLog, srcSize, maxSymbolValue, 1);
    Exit;
  end;

  symbolCardinality := HUF_cardinality(count, maxSymbolValue);
  minTableLog := HUF_minTableLog(symbolCardinality);
  optSize := size_t(not size_t(0)) - 1;
  optLog := maxTableLog;
  hSize := 0;

  { Search until size increases }
  optLogGuess := minTableLog;
  while optLogGuess <= maxTableLog do
  begin
    maxBits := HUF_buildCTable_wksp(table, count, maxSymbolValue, optLogGuess);
    if ERR_isError(maxBits) then
    begin
      Inc(optLogGuess);
      Continue;
    end;
    if (maxBits < optLogGuess) and (optLogGuess > minTableLog) then Break;
    hSize := HUF_writeCTable_wksp(@dst[0], SizeOf(dst), table, maxSymbolValue, U32(maxBits));
    if ERR_isError(hSize) then
    begin
      Inc(optLogGuess);
      Continue;
    end;
    newSize := HUF_estimateCompressedSize(table, count, maxSymbolValue) + hSize;
    if newSize > optSize + 1 then Break;
    if newSize < optSize then
    begin
      optSize := newSize;
      optLog := optLogGuess;
    end;
    Inc(optLogGuess);
  end;
  Result := optLog;
end;

function HUF_compress_internal(dst: Pointer; dstSize: size_t; src: Pointer; srcSize: size_t;
  maxSymbolValue, huffLog: U32; fourStreams: Boolean; oldHufTable: PHUF_CElt; repeat_: PInteger;
  flags: Integer): size_t;
var
  ostart, oend, op: PByte;
  count: array[0..HUF_SYMBOLVALUE_MAX] of U32;
  CTable: array[0..HUF_SYMBOLVALUE_MAX + 1] of HUF_CElt;
  largestTotal, largest, maxBits, hSize, oldSize, newSize, r: size_t;
  maxSymbolValueBegin, maxSymbolValueEnd: U32;
begin
  ostart := PByte(dst);
  oend := ostart + dstSize;
  op := ostart;

  { checks & inits }
  if srcSize = 0 then begin Result := 0; Exit; end; { Uncompressed }
  if dstSize = 0 then begin Result := 0; Exit; end; { cannot fit anything within dst budget }
  if srcSize > HUF_BLOCKSIZE_MAX then
  begin
    Result := ZSTD_ERROR(ZSTD_error_srcSize_wrong); { current block size limit }
    Exit;
  end;
  if huffLog > HUF_TABLELOG_MAX then
  begin
    Result := ZSTD_ERROR(ZSTD_error_tableLog_tooLarge);
    Exit;
  end;
  if maxSymbolValue > HUF_SYMBOLVALUE_MAX then
  begin
    Result := ZSTD_ERROR(ZSTD_error_maxSymbolValue_tooLarge);
    Exit;
  end;
  if maxSymbolValue = 0 then maxSymbolValue := HUF_SYMBOLVALUE_MAX;
  if huffLog = 0 then huffLog := HUF_TABLELOG_DEFAULT;

  { Heuristic : If old table is valid, use it for small inputs }
  if ((flags and HUF_flags_preferRepeat) <> 0) and (repeat_ <> nil) and (repeat_^ = HUF_repeat_valid) then
  begin
    Result := HUF_compressCTable_internal(ostart, op, oend, src, srcSize, fourStreams, oldHufTable);
    Exit;
  end;

  { If uncompressible data is suspected, do a smaller sampling first }
  if ((flags and HUF_flags_suspectUncompressible) <> 0)
    and (srcSize >= SUSPECT_INCOMPRESSIBLE_SAMPLE_SIZE * SUSPECT_INCOMPRESSIBLE_SAMPLE_RATIO) then
  begin
    largestTotal := 0;
    maxSymbolValueBegin := maxSymbolValue;
    largestTotal := largestTotal + HIST_count_simple(@count[0], maxSymbolValueBegin, src, SUSPECT_INCOMPRESSIBLE_SAMPLE_SIZE);
    maxSymbolValueEnd := maxSymbolValue;
    largestTotal := largestTotal + HIST_count_simple(@count[0], maxSymbolValueEnd,
      PByte(src) + srcSize - SUSPECT_INCOMPRESSIBLE_SAMPLE_SIZE, SUSPECT_INCOMPRESSIBLE_SAMPLE_SIZE);
    if largestTotal <= ((2 * SUSPECT_INCOMPRESSIBLE_SAMPLE_SIZE) shr 7) + 4 then
    begin
      Result := 0; { heuristic : probably not compressible enough }
      Exit;
    end;
  end;

  { Scan input and build symbol stats }
  largest := HIST_count_wksp(@count[0], maxSymbolValue, src, srcSize);
  if ERR_isError(largest) then
  begin
    Result := largest;
    Exit;
  end;
  if largest = srcSize then
  begin
    ostart^ := PByte(src)[0];
    Result := 1; { single symbol, rle }
    Exit;
  end;
  if largest <= (srcSize shr 7) + 4 then
  begin
    Result := 0; { heuristic : probably not compressible enough }
    Exit;
  end;

  { Check validity of previous table }
  if (repeat_ <> nil) and (repeat_^ = HUF_repeat_check)
    and not HUF_validateCTable(oldHufTable, @count[0], maxSymbolValue) then
    repeat_^ := HUF_repeat_none;
  { Heuristic : use existing table for small inputs }
  if ((flags and HUF_flags_preferRepeat) <> 0) and (repeat_ <> nil) and (repeat_^ <> HUF_repeat_none) then
  begin
    Result := HUF_compressCTable_internal(ostart, op, oend, src, srcSize, fourStreams, oldHufTable);
    Exit;
  end;

  { Build Huffman Tree }
  huffLog := HUF_optimalTableLog(huffLog, srcSize, maxSymbolValue, @CTable[0], @count[0], flags);
  maxBits := HUF_buildCTable_wksp(@CTable[0], @count[0], maxSymbolValue, huffLog);
  if ERR_isError(maxBits) then
  begin
    Result := maxBits;
    Exit;
  end;
  huffLog := U32(maxBits);

  { Write table description header }
  hSize := HUF_writeCTable_wksp(op, dstSize, @CTable[0], maxSymbolValue, huffLog);
  if ERR_isError(hSize) then
  begin
    Result := hSize;
    Exit;
  end;
  { Check if using previous huffman table is beneficial }
  if (repeat_ <> nil) and (repeat_^ <> HUF_repeat_none) then
  begin
    oldSize := HUF_estimateCompressedSize(oldHufTable, @count[0], maxSymbolValue);
    newSize := HUF_estimateCompressedSize(@CTable[0], @count[0], maxSymbolValue);
    if (oldSize <= hSize + newSize) or (hSize + 12 >= srcSize) then
    begin
      Result := HUF_compressCTable_internal(ostart, op, oend, src, srcSize, fourStreams, oldHufTable);
      Exit;
    end;
  end;

  { Use the new huffman table }
  if hSize + 12 >= srcSize then
  begin
    Result := 0;
    Exit;
  end;
  Inc(op, hSize);
  if repeat_ <> nil then repeat_^ := HUF_repeat_none;
  if oldHufTable <> nil then
    Move(CTable[0], oldHufTable^, SizeOf(CTable)); { Save new table }
  r := HUF_compressCTable_internal(ostart, op, oend, src, srcSize, fourStreams, @CTable[0]);
  Result := r;
end;

function HUF_compress1X_repeat(dst: Pointer; dstSize: size_t; src: Pointer; srcSize: size_t;
  maxSymbolValue, huffLog: U32; hufTable: PHUF_CElt; repeat_: PInteger; flags: Integer): size_t;
begin
  Result := HUF_compress_internal(dst, dstSize, src, srcSize, maxSymbolValue, huffLog, False,
    hufTable, repeat_, flags);
end;

function HUF_compress4X_repeat(dst: Pointer; dstSize: size_t; src: Pointer; srcSize: size_t;
  maxSymbolValue, huffLog: U32; hufTable: PHUF_CElt; repeat_: PInteger; flags: Integer): size_t;
begin
  Result := HUF_compress_internal(dst, dstSize, src, srcSize, maxSymbolValue, huffLog, True,
    hufTable, repeat_, flags);
end;

end.
