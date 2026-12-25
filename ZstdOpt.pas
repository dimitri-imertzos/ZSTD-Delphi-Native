{ ZstdOpt.pas - Pure Pascal port of zstd 1.5.7 lib/compress/zstd_opt.c
  (optimal parser: strategies btopt, btultra, btultra2; levels 16..22)

  Copyright (c) Meta Platforms, Inc. and affiliates (original C code, BSD).
  Pascal translation for Delphi (XE2+) and Free Pascal (Delphi mode). }
unit ZstdOpt;

{$I ZstdDefines.inc}

interface

uses
  ZstdCommon, ZstdEntropyEnc, ZstdCompressInternal;

procedure ZSTD_updateTree(ms: PZSTD_MatchState; ip, iend: PByte);

function ZSTD_compressBlock_btopt(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_btopt_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_btopt_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_btultra(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_btultra_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_btultra_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_btultra2(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;

implementation

const
  ZSTD_LITFREQ_ADD = 2;
  ZSTD_MAX_PRICE = 1 shl 30;
  ZSTD_PREDEF_THRESHOLD = 8;
  BITCOST_ACCURACY = 8;
  BITCOST_MULTIPLIER = 1 shl BITCOST_ACCURACY;
  zop_dynamic = 0;
  zop_predef = 1;

type
  TZSTD_optLdm = record
    seqStore: TRawSeqStore;
    startPosInBlock: U32;
    endPosInBlock: U32;
    offset: U32;
  end;

function ZSTD_bitWeight(stat: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  Result := ZSTD_highbit32(stat + 1) * BITCOST_MULTIPLIER;
end;

function ZSTD_fracWeight(rawStat: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
var
  stat, hb: U32;
begin
  stat := rawStat + 1;
  hb := ZSTD_highbit32(stat);
  Result := hb * BITCOST_MULTIPLIER + U32((stat shl BITCOST_ACCURACY) shr hb);
end;

function WEIGHT(stat: U32; optLevel: Integer): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if optLevel <> 0 then
    Result := ZSTD_fracWeight(stat)
  else
    Result := ZSTD_bitWeight(stat);
end;

function ZSTD_compressedLiterals(const optPtr: TOptState): Boolean; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  Result := optPtr.literalCompressionMode <> ZSTD_ps_disable;
end;

procedure ZSTD_setBasePrices(var optPtr: TOptState; optLevel: Integer);
begin
  if ZSTD_compressedLiterals(optPtr) then
    optPtr.litSumBasePrice := WEIGHT(optPtr.litSum, optLevel);
  optPtr.litLengthSumBasePrice := WEIGHT(optPtr.litLengthSum, optLevel);
  optPtr.matchLengthSumBasePrice := WEIGHT(optPtr.matchLengthSum, optLevel);
  optPtr.offCodeSumBasePrice := WEIGHT(optPtr.offCodeSum, optLevel);
end;

function sum_u32(table: PU32; nbElts: size_t): U32;
var
  n: size_t;
begin
  Result := 0;
  for n := 0 to nbElts - 1 do
    Result := Result + table[n];
end;

function ZSTD_downscaleStats(table: PU32; lastEltIndex, shift: U32; base1: Boolean): U32;
var
  s, base, newStat: U32;
begin
  Result := 0;
  for s := 0 to lastEltIndex do
  begin
    if base1 then
      base := 1
    else
      base := Ord(table[s] > 0);
    newStat := base + (table[s] shr shift);
    Result := Result + newStat;
    table[s] := newStat;
  end;
end;

{ ZSTD_scaleStats() :
  reduce all elt frequencies in table if sum too large
  return the resulting sum of elements }
function ZSTD_scaleStats(table: PU32; lastEltIndex, logTarget: U32): U32;
var
  prevsum, factor: U32;
begin
  prevsum := sum_u32(table, lastEltIndex + 1);
  factor := prevsum shr logTarget;
  if factor <= 1 then
  begin
    Result := prevsum;
    Exit;
  end;
  Result := ZSTD_downscaleStats(table, lastEltIndex, ZSTD_highbit32(factor), True);
end;

const
  baseLLfreqs: array[0..MaxLL] of U32 = (
    4, 2, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1);
  baseOFCfreqs: array[0..MaxOff] of U32 = (
    6, 2, 1, 1, 2, 3, 4, 4,
    4, 3, 2, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1,
    1, 1, 1, 1, 1, 1, 1, 1);

{ ZSTD_rescaleFreqs() :
  if first block (detected by optPtr->litLengthSum == 0) : init statistics
     take hints from dictionary if there is one
     and init from zero if there is none,
     using src for literals stats, and baseline stats for sequence symbols
  otherwise downscale existing stats, to be used as seed for next block. }
procedure ZSTD_rescaleFreqs(var optPtr: TOptState; src: PByte; srcSize: size_t; optLevel: Integer);
var
  compressedLiterals: Boolean;
  lit, ll, ml, ofc, bitCost, litMax: U32;
  llstate, mlstate, ofstate: TFSE_CState;
begin
  compressedLiterals := ZSTD_compressedLiterals(optPtr);
  optPtr.priceType := zop_dynamic;

  if optPtr.litLengthSum = 0 then
  begin
    { no literals stats collected -> first block assumed -> init }

    { heuristic: use pre-defined stats for too small inputs }
    if srcSize <= ZSTD_PREDEF_THRESHOLD then
      optPtr.priceType := zop_predef;

    if optPtr.symbolCosts^.huf.repeatMode = HUF_repeat_valid then
    begin
      { huffman stats covering the full value set : table presumed generated by dictionary }
      optPtr.priceType := zop_dynamic;

      if compressedLiterals then
      begin
        optPtr.litSum := 0;
        for lit := 0 to MaxLit do
        begin
          bitCost := HUF_getNbBitsFromCTable(@optPtr.symbolCosts^.huf.CTable[0], lit);
          if bitCost <> 0 then
            optPtr.litFreq[lit] := U32(1) shl (11 - bitCost)
          else
            optPtr.litFreq[lit] := 1; { minimum to calculate cost }
          optPtr.litSum := optPtr.litSum + optPtr.litFreq[lit];
        end;
      end;

      FSE_initCState(llstate, @optPtr.symbolCosts^.fse.litlengthCTable[0]);
      optPtr.litLengthSum := 0;
      for ll := 0 to MaxLL do
      begin
        bitCost := FSE_getMaxNbBits(llstate.symbolTT, ll);
        if bitCost <> 0 then
          optPtr.litLengthFreq[ll] := U32(1) shl (10 - bitCost)
        else
          optPtr.litLengthFreq[ll] := 1; { minimum to calculate cost }
        optPtr.litLengthSum := optPtr.litLengthSum + optPtr.litLengthFreq[ll];
      end;

      FSE_initCState(mlstate, @optPtr.symbolCosts^.fse.matchlengthCTable[0]);
      optPtr.matchLengthSum := 0;
      for ml := 0 to MaxML do
      begin
        bitCost := FSE_getMaxNbBits(mlstate.symbolTT, ml);
        if bitCost <> 0 then
          optPtr.matchLengthFreq[ml] := U32(1) shl (10 - bitCost)
        else
          optPtr.matchLengthFreq[ml] := 1;
        optPtr.matchLengthSum := optPtr.matchLengthSum + optPtr.matchLengthFreq[ml];
      end;

      FSE_initCState(ofstate, @optPtr.symbolCosts^.fse.offcodeCTable[0]);
      optPtr.offCodeSum := 0;
      for ofc := 0 to MaxOff do
      begin
        bitCost := FSE_getMaxNbBits(ofstate.symbolTT, ofc);
        if bitCost <> 0 then
          optPtr.offCodeFreq[ofc] := U32(1) shl (10 - bitCost)
        else
          optPtr.offCodeFreq[ofc] := 1;
        optPtr.offCodeSum := optPtr.offCodeSum + optPtr.offCodeFreq[ofc];
      end;
    end
    else
    begin
      { first block, no dictionary }
      if compressedLiterals then
      begin
        litMax := MaxLit;
        HIST_count_simple(optPtr.litFreq, litMax, src, srcSize); { use raw first block to init statistics }
        optPtr.litSum := ZSTD_downscaleStats(optPtr.litFreq, MaxLit, 8, False);
      end;

      Move(baseLLfreqs[0], optPtr.litLengthFreq^, SizeOf(baseLLfreqs));
      optPtr.litLengthSum := sum_u32(@baseLLfreqs[0], MaxLL + 1);

      for ml := 0 to MaxML do
        optPtr.matchLengthFreq[ml] := 1;
      optPtr.matchLengthSum := MaxML + 1;

      Move(baseOFCfreqs[0], optPtr.offCodeFreq^, SizeOf(baseOFCfreqs));
      optPtr.offCodeSum := sum_u32(@baseOFCfreqs[0], MaxOff + 1);
    end;
  end
  else
  begin
    { new block : scale down accumulated statistics }
    if compressedLiterals then
      optPtr.litSum := ZSTD_scaleStats(optPtr.litFreq, MaxLit, 12);
    optPtr.litLengthSum := ZSTD_scaleStats(optPtr.litLengthFreq, MaxLL, 11);
    optPtr.matchLengthSum := ZSTD_scaleStats(optPtr.matchLengthFreq, MaxML, 11);
    optPtr.offCodeSum := ZSTD_scaleStats(optPtr.offCodeFreq, MaxOff, 11);
  end;

  ZSTD_setBasePrices(optPtr, optLevel);
end;

{ ZSTD_rawLiteralsCost() :
  price of literals (only) in specified segment (which length can be 0).
  does not include price of literalLength symbol }
function ZSTD_rawLiteralsCost(literals: PByte; litLength: U32; const optPtr: TOptState; optLevel: Integer): U32;
var
  price, litPriceMax, u, litPrice: U32;
begin
  if litLength = 0 then
  begin
    Result := 0;
    Exit;
  end;
  if not ZSTD_compressedLiterals(optPtr) then
  begin
    Result := (litLength shl 3) * BITCOST_MULTIPLIER; { Uncompressed - 8 bytes per literal. }
    Exit;
  end;
  if optPtr.priceType = zop_predef then
  begin
    Result := (litLength * 6) * BITCOST_MULTIPLIER; { 6 bit per literal - no statistic used }
    Exit;
  end;
  { dynamic statistics }
  price := optPtr.litSumBasePrice * litLength;
  litPriceMax := optPtr.litSumBasePrice - BITCOST_MULTIPLIER;
  for u := 0 to litLength - 1 do
  begin
    litPrice := WEIGHT(optPtr.litFreq[literals[u]], optLevel);
    if litPrice > litPriceMax then
      litPrice := litPriceMax;
    price := price - litPrice;
  end;
  Result := price;
end;

{ ZSTD_litLengthPrice() :
  cost of literalLength symbol }
function ZSTD_litLengthPrice(litLength: U32; const optPtr: TOptState; optLevel: Integer): U32;
var
  llCode: U32;
begin
  if optPtr.priceType = zop_predef then
  begin
    Result := WEIGHT(litLength, optLevel);
    Exit;
  end;
  { ZSTD_LLcode() can't compute litLength price for sizes >= ZSTD_BLOCKSIZE_MAX
    because it isn't representable in the zstd format.
    So instead just pretend it would cost 1 bit more than ZSTD_BLOCKSIZE_MAX - 1.
    In such a case, the block would be all literals. }
  if litLength = ZSTD_BLOCKSIZE_MAX then
  begin
    Result := BITCOST_MULTIPLIER + ZSTD_litLengthPrice(ZSTD_BLOCKSIZE_MAX - 1, optPtr, optLevel);
    Exit;
  end;
  { dynamic statistics }
  llCode := ZSTD_LLcode(litLength);
  Result := U32(LL_bits[llCode]) * BITCOST_MULTIPLIER + optPtr.litLengthSumBasePrice -
    WEIGHT(optPtr.litLengthFreq[llCode], optLevel);
end;

{ ZSTD_getMatchPrice() :
  Provides the cost of the match part (offset + matchLength) of a sequence.
  Must be combined with ZSTD_fullLiteralsCost() to get the full cost of a sequence. }
function ZSTD_getMatchPrice(offBase, matchLength: U32; const optPtr: TOptState; optLevel: Integer): U32;
  {$IFDEF HAS_INLINE}inline;{$ENDIF}
var
  price, offCode, mlBase, mlCode: U32;
begin
  offCode := ZSTD_highbit32(offBase);
  mlBase := matchLength - MINMATCH;

  if optPtr.priceType = zop_predef then { fixed scheme, does not use statistics }
  begin
    Result := WEIGHT(mlBase, optLevel) + ((16 + offCode) * BITCOST_MULTIPLIER); { emulated offset cost }
    Exit;
  end;

  { dynamic statistics }
  price := (offCode * BITCOST_MULTIPLIER) + U32(optPtr.offCodeSumBasePrice - WEIGHT(optPtr.offCodeFreq[offCode], optLevel));
  if (optLevel < 2) and (offCode >= 20) then
    price := price + (offCode - 19) * 2 * BITCOST_MULTIPLIER; { handicap for long distance offsets, favor decompression speed }

  { match Length }
  mlCode := ZSTD_MLcode(mlBase);
  price := price + (U32(ML_bits[mlCode]) * BITCOST_MULTIPLIER) +
    U32(optPtr.matchLengthSumBasePrice - WEIGHT(optPtr.matchLengthFreq[mlCode], optLevel));

  price := price + BITCOST_MULTIPLIER div 5; { heuristic : make matches a bit more costly to favor less sequences -> faster decompression speed }
  Result := price;
end;

{ ZSTD_updateStats() :
  assumption : literals + litLength <= iend }
procedure ZSTD_updateStats(var optPtr: TOptState; litLength: U32; literals: PByte; offBase, matchLength: U32);
var
  u, llCode, offCode, mlBase, mlCode: U32;
begin
  { literals }
  if ZSTD_compressedLiterals(optPtr) then
  begin
    if litLength > 0 then
      for u := 0 to litLength - 1 do
        Inc(optPtr.litFreq[literals[u]], ZSTD_LITFREQ_ADD);
    optPtr.litSum := optPtr.litSum + litLength * ZSTD_LITFREQ_ADD;
  end;

  { literal Length }
  llCode := ZSTD_LLcode(litLength);
  Inc(optPtr.litLengthFreq[llCode]);
  Inc(optPtr.litLengthSum);

  { offset code : follows storeSeq() numeric representation }
  offCode := ZSTD_highbit32(offBase);
  Inc(optPtr.offCodeFreq[offCode]);
  Inc(optPtr.offCodeSum);

  { match Length }
  mlBase := matchLength - MINMATCH;
  mlCode := ZSTD_MLcode(mlBase);
  Inc(optPtr.matchLengthFreq[mlCode]);
  Inc(optPtr.matchLengthSum);
end;

{ ZSTD_readMINMATCH() :
  function safe only for comparisons
  assumption : memPtr must be at least 4 bytes before end of buffer }
function ZSTD_readMINMATCH(memPtr: Pointer; length: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if length = 3 then
    Result := U32(PU32(memPtr)^ shl 8)
  else
    Result := PU32(memPtr)^;
end;

{ Update hashTable3 up to ip (excluded)
  Assumption : always within prefix (i.e. not within extDict) }
function ZSTD_insertAndFindFirstIndexHash3(ms: PZSTD_MatchState; nextToUpdate3: PU32; ip: PByte): U32;
var
  hashTable3: PU32;
  hashLog3, idx, target: U32;
  base: PByte;
  hash3: size_t;
begin
  hashTable3 := ms^.hashTable3;
  hashLog3 := ms^.hashLog3;
  base := ms^.window.base;
  idx := nextToUpdate3^;
  target := U32(size_t(ip - base));
  hash3 := ZSTD_hash3Ptr(ip, hashLog3);
  while idx < target do
  begin
    hashTable3[ZSTD_hash3Ptr(base + idx, hashLog3)] := idx;
    Inc(idx);
  end;
  nextToUpdate3^ := target;
  Result := hashTable3[hash3];
end;

{ ZSTD_insertBt1() : add one or multiple positions to tree.
  @param ip assumed <= iend-8 .
  @param target The target of ZSTD_updateTree_internal() - we are filling to this position
  @return : nb of positions added }
function ZSTD_insertBt1(ms: PZSTD_MatchState; ip, iend: PByte; target, mls: U32; extDict: Boolean): U32;
var
  hashTable, bt, smallerPtr, largerPtr, nextPtr: PU32;
  hashLog, btLog, btMask, matchIndex, dictLimit, curr, btLow, dummy32, windowLow, matchEndIdx: U32;
  nbCompares, positions, tmp: U32;
  h, commonLengthSmaller, commonLengthLarger, bestLength, matchLength: size_t;
  base, dictBase, dictEnd, prefixStart, match: PByte;
begin
  hashTable := ms^.hashTable;
  hashLog := ms^.cParams.hashLog;
  h := ZSTD_hashPtr(ip, hashLog, mls);
  bt := ms^.chainTable;
  btLog := ms^.cParams.chainLog - 1;
  btMask := (U32(1) shl btLog) - 1;
  matchIndex := hashTable[h];
  commonLengthSmaller := 0;
  commonLengthLarger := 0;
  base := ms^.window.base;
  dictBase := ms^.window.dictBase;
  dictLimit := ms^.window.dictLimit;
  dictEnd := dictBase + dictLimit;
  prefixStart := base + dictLimit;
  curr := U32(size_t(ip - base));
  if btMask >= curr then btLow := 0 else btLow := curr - btMask;
  smallerPtr := bt + 2 * (curr and btMask);
  largerPtr := smallerPtr + 1;
  windowLow := ZSTD_getLowestMatchIndex(ms, target, ms^.cParams.windowLog);
  matchEndIdx := curr + 8 + 1;
  bestLength := 8;
  nbCompares := U32(1) shl ms^.cParams.searchLog;

  hashTable[h] := curr; { Update Hash Table }

  while (nbCompares <> 0) and (matchIndex >= windowLow) do
  begin
    nextPtr := bt + 2 * (matchIndex and btMask);
    if commonLengthSmaller < commonLengthLarger then
      matchLength := commonLengthSmaller
    else
      matchLength := commonLengthLarger; { guaranteed minimum nb of common bytes }

    if (not extDict) or (size_t(matchIndex) + matchLength >= dictLimit) then
    begin
      match := base + matchIndex;
      Inc(matchLength, ZSTD_count(ip + matchLength, match + matchLength, iend));
    end
    else
    begin
      match := dictBase + matchIndex;
      Inc(matchLength, ZSTD_count_2segments(ip + matchLength, match + matchLength, iend, dictEnd, prefixStart));
      if size_t(matchIndex) + matchLength >= dictLimit then
        match := base + matchIndex; { to prepare for next usage of match[matchLength] }
    end;

    if matchLength > bestLength then
    begin
      bestLength := matchLength;
      if matchLength > size_t(matchEndIdx - matchIndex) then
        matchEndIdx := matchIndex + U32(matchLength);
    end;

    if ip + matchLength = iend then
      Break; { we are reaching end of input, can't compare further : equal : no way to know if inf or sup }

    if match[matchLength] < ip[matchLength] then
    begin
      { match is smaller than current }
      smallerPtr^ := matchIndex; { update smaller idx }
      commonLengthSmaller := matchLength; { all smaller will now have at least this guaranteed common length }
      if matchIndex <= btLow then
      begin
        smallerPtr := @dummy32; { beyond tree size, stop searching }
        Break;
      end;
      smallerPtr := nextPtr + 1; { new "candidate" => larger than match, which was smaller than target }
      matchIndex := nextPtr[1]; { new matchIndex, larger than previous and closer to current }
    end
    else
    begin
      { match is larger than current }
      largerPtr^ := matchIndex;
      commonLengthLarger := matchLength;
      if matchIndex <= btLow then
      begin
        largerPtr := @dummy32; { beyond tree size, stop searching }
        Break;
      end;
      largerPtr := nextPtr;
      matchIndex := nextPtr[0];
    end;
    Dec(nbCompares);
  end;

  smallerPtr^ := 0;
  largerPtr^ := 0;

  positions := 0;
  if bestLength > 384 then
  begin
    positions := U32(bestLength - 384);
    if positions > 192 then positions := 192; { speed optimization }
  end;
  tmp := matchEndIdx - (curr + 8);
  if positions > tmp then Result := positions else Result := tmp;
end;

procedure ZSTD_updateTree_internal(ms: PZSTD_MatchState; ip, iend: PByte; mls: U32; dictMode: Integer);
var
  base: PByte;
  target, idx, forward: U32;
begin
  base := ms^.window.base;
  target := U32(size_t(ip - base));
  idx := ms^.nextToUpdate;
  while idx < target do
  begin
    forward := ZSTD_insertBt1(ms, base + idx, iend, target, mls, dictMode = ZSTD_extDict);
    Inc(idx, forward);
  end;
  ms^.nextToUpdate := target;
end;

procedure ZSTD_updateTree(ms: PZSTD_MatchState; ip, iend: PByte);
begin
  ZSTD_updateTree_internal(ms, ip, iend, ms^.cParams.minMatch, ZSTD_noDict);
end;

function ZSTD_insertBtAndGetAllMatches(matches: PZSTD_match; ms: PZSTD_MatchState; nextToUpdate3: PU32;
  ip, iLimit: PByte; dictMode: Integer; rep: PU32; ll0, lengthToBeat, mls: U32): U32;
var
  sufficient_len, curr, hashLog, minMatch, matchIndex, btLog, btMask, dictLimit, btLow, windowLow, matchLow: U32;
  matchEndIdx, dummy32, mnum, nbCompares, dmsHighLimit, dmsLowLimit, dmsIndexDelta, dmsHashLog, dmsBtLog: U32;
  dmsBtMask, dmsBtLow, lastR, repCode, repOffset, repIndex, repLen, matchIndex3, dictMatchIndex: U32;
  hashTable, bt, smallerPtr, largerPtr, nextPtr, dmsBt: PU32;
  base, dictBase, dictEnd, prefixStart, dmsBase, dmsEnd, repMatch, match: PByte;
  h, commonLengthSmaller, commonLengthLarger, bestLength, mlen, matchLength, dmsH: size_t;
  dms: PZSTD_MatchState;
  isDMS: Boolean;
begin
  sufficient_len := ms^.cParams.targetLength;
  if sufficient_len > ZSTD_OPT_NUM - 1 then
    sufficient_len := ZSTD_OPT_NUM - 1;
  base := ms^.window.base;
  curr := U32(size_t(ip - base));
  hashLog := ms^.cParams.hashLog;
  if mls = 3 then minMatch := 3 else minMatch := 4;
  hashTable := ms^.hashTable;
  h := ZSTD_hashPtr(ip, hashLog, mls);
  matchIndex := hashTable[h];
  bt := ms^.chainTable;
  btLog := ms^.cParams.chainLog - 1;
  btMask := (U32(1) shl btLog) - 1;
  commonLengthSmaller := 0;
  commonLengthLarger := 0;
  dictBase := ms^.window.dictBase;
  dictLimit := ms^.window.dictLimit;
  dictEnd := dictBase + dictLimit;
  prefixStart := base + dictLimit;
  if btMask >= curr then btLow := 0 else btLow := curr - btMask;
  windowLow := ZSTD_getLowestMatchIndex(ms, curr, ms^.cParams.windowLog);
  if windowLow <> 0 then matchLow := windowLow else matchLow := 1;
  smallerPtr := bt + 2 * (curr and btMask);
  largerPtr := bt + 2 * (curr and btMask) + 1;
  matchEndIdx := curr + 8 + 1; { farthest referenced position of any match => detects repetitive patterns }
  mnum := 0;
  nbCompares := U32(1) shl ms^.cParams.searchLog;

  isDMS := dictMode = ZSTD_dictMatchState;
  if isDMS then
  begin
    dms := ms^.dictMatchState;
    dmsBase := dms^.window.base;
    dmsEnd := dms^.window.nextSrc;
    dmsHighLimit := U32(size_t(dmsEnd - dmsBase));
    dmsLowLimit := dms^.window.lowLimit;
    dmsIndexDelta := windowLow - dmsHighLimit;
    dmsHashLog := dms^.cParams.hashLog;
    dmsBtLog := dms^.cParams.chainLog - 1;
    dmsBtMask := (U32(1) shl dmsBtLog) - 1;
    if dmsBtMask < U32(dmsHighLimit - dmsLowLimit) then
      dmsBtLow := dmsHighLimit - dmsBtMask
    else
      dmsBtLow := dmsLowLimit;
  end
  else
  begin
    dms := nil;
    dmsBase := nil;
    dmsEnd := nil;
    dmsHighLimit := 0;
    dmsLowLimit := 0;
    dmsIndexDelta := 0;
    dmsHashLog := hashLog;
    dmsBtMask := 0;
    dmsBtLow := 0;
  end;

  bestLength := lengthToBeat - 1;

  { check repCode }
  lastR := ZSTD_REP_NUM + ll0;
  repCode := ll0;
  while repCode < lastR do
  begin
    if repCode = ZSTD_REP_NUM then
      repOffset := rep[0] - 1
    else
      repOffset := rep[repCode];
    repIndex := curr - repOffset;
    repLen := 0;
    if U32(repOffset - 1) < U32(curr - dictLimit) then { equivalent to `curr > repIndex >= dictLimit` }
    begin
      { We must validate the repcode offset because when we're using a dictionary the
        valid offset range shrinks when the dictionary goes out of bounds. }
      if (repIndex >= windowLow) and (ZSTD_readMINMATCH(ip, minMatch) = ZSTD_readMINMATCH(ip - repOffset, minMatch)) then
        repLen := U32(ZSTD_count(ip + minMatch, ip + minMatch - repOffset, iLimit)) + minMatch;
    end
    else
    begin
      { repIndex < dictLimit || repIndex >= curr }
      if isDMS then
        repMatch := dmsBase + repIndex - dmsIndexDelta
      else
        repMatch := dictBase + repIndex;
      if (dictMode = ZSTD_extDict) and (U32(repOffset - 1) < U32(curr - windowLow)) and { equivalent to `curr > repIndex >= windowLow` }
         ZSTD_index_overlap_check(dictLimit, repIndex) and
         (ZSTD_readMINMATCH(ip, minMatch) = ZSTD_readMINMATCH(repMatch, minMatch)) then
        repLen := U32(ZSTD_count_2segments(ip + minMatch, repMatch + minMatch, iLimit, dictEnd, prefixStart)) + minMatch;
      if isDMS and (U32(repOffset - 1) < U32(curr - (dmsLowLimit + dmsIndexDelta))) and { equivalent to `curr > repIndex >= dmsLowLimit` }
         ZSTD_index_overlap_check(dictLimit, repIndex) and
         (ZSTD_readMINMATCH(ip, minMatch) = ZSTD_readMINMATCH(repMatch, minMatch)) then
        repLen := U32(ZSTD_count_2segments(ip + minMatch, repMatch + minMatch, iLimit, dmsEnd, prefixStart)) + minMatch;
    end;
    { save longer solution }
    if repLen > bestLength then
    begin
      bestLength := repLen;
      matches[mnum].off := repCode - ll0 + 1; { expect value between 1 and 3 }
      matches[mnum].len := repLen;
      Inc(mnum);
      if (repLen > sufficient_len) or (ip + repLen = iLimit) then { best possible }
      begin
        Result := mnum;
        Exit;
      end;
    end;
    Inc(repCode);
  end;

  { HC3 match finder }
  if (mls = 3) and (bestLength < mls) then
  begin
    matchIndex3 := ZSTD_insertAndFindFirstIndexHash3(ms, nextToUpdate3, ip);
    if (matchIndex3 >= matchLow) and (U32(curr - matchIndex3) < (1 shl 18)) then
    begin
      if (dictMode = ZSTD_noDict) or isDMS or (matchIndex3 >= dictLimit) then
      begin
        match := base + matchIndex3;
        mlen := ZSTD_count(ip, match, iLimit);
      end
      else
      begin
        match := dictBase + matchIndex3;
        mlen := ZSTD_count_2segments(ip, match, iLimit, dictEnd, prefixStart);
      end;

      { save best solution }
      if mlen >= mls then
      begin
        bestLength := mlen;
        matches[0].off := (curr - matchIndex3) + ZSTD_REP_NUM;
        matches[0].len := U32(mlen);
        mnum := 1;
        if (mlen > sufficient_len) or (ip + mlen = iLimit) then { best possible length }
        begin
          ms^.nextToUpdate := curr + 1; { skip insertion }
          Result := 1;
          Exit;
        end;
      end;
    end;
    { no dictMatchState lookup: dicts don't have a populated HC3 table }
  end;

  hashTable[h] := curr; { Update Hash Table }

  while (nbCompares <> 0) and (matchIndex >= matchLow) do
  begin
    nextPtr := bt + 2 * (matchIndex and btMask);
    if commonLengthSmaller < commonLengthLarger then
      matchLength := commonLengthSmaller
    else
      matchLength := commonLengthLarger; { guaranteed minimum nb of common bytes }

    if (dictMode = ZSTD_noDict) or isDMS or (size_t(matchIndex) + matchLength >= dictLimit) then
    begin
      match := base + matchIndex;
      Inc(matchLength, ZSTD_count(ip + matchLength, match + matchLength, iLimit));
    end
    else
    begin
      match := dictBase + matchIndex;
      Inc(matchLength, ZSTD_count_2segments(ip + matchLength, match + matchLength, iLimit, dictEnd, prefixStart));
      if size_t(matchIndex) + matchLength >= dictLimit then
        match := base + matchIndex; { prepare for match[matchLength] read }
    end;

    if matchLength > bestLength then
    begin
      if matchLength > size_t(matchEndIdx - matchIndex) then
        matchEndIdx := matchIndex + U32(matchLength);
      bestLength := matchLength;
      matches[mnum].off := (curr - matchIndex) + ZSTD_REP_NUM;
      matches[mnum].len := U32(matchLength);
      Inc(mnum);
      if (matchLength > ZSTD_OPT_NUM) or (ip + matchLength = iLimit) then { equal : no way to know if inf or sup }
      begin
        if isDMS then
          nbCompares := 0; { break should also skip searching dms }
        Break; { drop, to preserve bt consistency (miss a little bit of compression) }
      end;
    end;

    if match[matchLength] < ip[matchLength] then
    begin
      { match smaller than current }
      smallerPtr^ := matchIndex; { update smaller idx }
      commonLengthSmaller := matchLength; { all smaller will now have at least this guaranteed common length }
      if matchIndex <= btLow then
      begin
        smallerPtr := @dummy32; { beyond tree size, stop the search }
        Break;
      end;
      smallerPtr := nextPtr + 1; { new candidate => larger than match, which was smaller than current }
      matchIndex := nextPtr[1]; { new matchIndex, larger than previous, closer to current }
    end
    else
    begin
      largerPtr^ := matchIndex;
      commonLengthLarger := matchLength;
      if matchIndex <= btLow then
      begin
        largerPtr := @dummy32; { beyond tree size, stop the search }
        Break;
      end;
      largerPtr := nextPtr;
      matchIndex := nextPtr[0];
    end;
    Dec(nbCompares);
  end;

  smallerPtr^ := 0;
  largerPtr^ := 0;

  if isDMS and (nbCompares <> 0) then
  begin
    dmsH := ZSTD_hashPtr(ip, dmsHashLog, mls);
    dictMatchIndex := dms^.hashTable[dmsH];
    dmsBt := dms^.chainTable;
    commonLengthSmaller := 0;
    commonLengthLarger := 0;
    while (nbCompares <> 0) and (dictMatchIndex > dmsLowLimit) do
    begin
      nextPtr := dmsBt + 2 * (dictMatchIndex and dmsBtMask);
      if commonLengthSmaller < commonLengthLarger then
        matchLength := commonLengthSmaller
      else
        matchLength := commonLengthLarger; { guaranteed minimum nb of common bytes }
      match := dmsBase + dictMatchIndex;
      Inc(matchLength, ZSTD_count_2segments(ip + matchLength, match + matchLength, iLimit, dmsEnd, prefixStart));
      if size_t(dictMatchIndex) + matchLength >= dmsHighLimit then
        match := base + dictMatchIndex + dmsIndexDelta; { to prepare for next usage of match[matchLength] }

      if matchLength > bestLength then
      begin
        matchIndex := dictMatchIndex + dmsIndexDelta;
        if matchLength > size_t(matchEndIdx - matchIndex) then
          matchEndIdx := matchIndex + U32(matchLength);
        bestLength := matchLength;
        matches[mnum].off := (curr - matchIndex) + ZSTD_REP_NUM;
        matches[mnum].len := U32(matchLength);
        Inc(mnum);
        if (matchLength > ZSTD_OPT_NUM) or (ip + matchLength = iLimit) then { equal : no way to know if inf or sup }
          Break; { drop, to guarantee consistency (miss a little bit of compression) }
      end;

      if dictMatchIndex <= dmsBtLow then
        Break; { beyond tree size, stop the search }
      if match[matchLength] < ip[matchLength] then
      begin
        commonLengthSmaller := matchLength; { all smaller will now have at least this guaranteed common length }
        dictMatchIndex := nextPtr[1]; { new matchIndex larger than previous (closer to current) }
      end
      else
      begin
        { match is larger than current }
        commonLengthLarger := matchLength;
        dictMatchIndex := nextPtr[0];
      end;
      Dec(nbCompares);
    end;
  end;

  ms^.nextToUpdate := matchEndIdx - 8; { skip repetitive patterns }
  Result := mnum;
end;

function ZSTD_btGetAllMatches(matches: PZSTD_match; ms: PZSTD_MatchState; nextToUpdate3: PU32; ip, iHighLimit: PByte;
  rep: PU32; ll0, lengthToBeat: U32; dictMode: Integer; mls: U32): U32;
begin
  if ip < ms^.window.base + ms^.nextToUpdate then
  begin
    Result := 0; { skipped area }
    Exit;
  end;
  ZSTD_updateTree_internal(ms, ip, iHighLimit, mls, dictMode);
  Result := ZSTD_insertBtAndGetAllMatches(matches, ms, nextToUpdate3, ip, iHighLimit, dictMode, rep, ll0,
    lengthToBeat, mls);
end;

{ ======================================================================
  LDM helper functions
  ====================================================================== }

{ ZSTD_optLdm_skipRawSeqStoreBytes():
  Moves forward in @rawSeqStore by @nbBytes,
  which will update the fields 'pos' and 'posInSequence'. }
procedure ZSTD_optLdm_skipRawSeqStoreBytes(var rawSeqStore: TRawSeqStore; nbBytes: size_t);
var
  currPos: U32;
  currSeq: TRawSeq;
begin
  currPos := U32(rawSeqStore.posInSequence + nbBytes);
  while (currPos <> 0) and (rawSeqStore.pos < rawSeqStore.size) do
  begin
    currSeq := rawSeqStore.seq[rawSeqStore.pos];
    if currPos >= currSeq.litLength + currSeq.matchLength then
    begin
      Dec(currPos, currSeq.litLength + currSeq.matchLength);
      Inc(rawSeqStore.pos);
    end
    else
    begin
      rawSeqStore.posInSequence := currPos;
      Break;
    end;
  end;
  if (currPos = 0) or (rawSeqStore.pos = rawSeqStore.size) then
    rawSeqStore.posInSequence := 0;
end;

{ ZSTD_opt_getNextMatchAndUpdateSeqStore():
  Calculates the beginning and end of the next match in the current block.
  Updates 'pos' and 'posInSequence' of the ldmSeqStore. }
procedure ZSTD_opt_getNextMatchAndUpdateSeqStore(var optLdm: TZSTD_optLdm; currPosInBlock, blockBytesRemaining: U32);
var
  currSeq: TRawSeq;
  currBlockEndPos, literalsBytesRemaining, matchBytesRemaining: U32;
begin
  { Setting match end position to MAX to ensure we never use an LDM during this block }
  if (optLdm.seqStore.size = 0) or (optLdm.seqStore.pos >= optLdm.seqStore.size) then
  begin
    optLdm.startPosInBlock := High(U32);
    optLdm.endPosInBlock := High(U32);
    Exit;
  end;
  { Calculate appropriate bytes left in matchLength and litLength
    after adjusting based on ldmSeqStore->posInSequence }
  currSeq := optLdm.seqStore.seq[optLdm.seqStore.pos];
  currBlockEndPos := currPosInBlock + blockBytesRemaining;
  if optLdm.seqStore.posInSequence < currSeq.litLength then
    literalsBytesRemaining := currSeq.litLength - U32(optLdm.seqStore.posInSequence)
  else
    literalsBytesRemaining := 0;
  if literalsBytesRemaining = 0 then
    matchBytesRemaining := currSeq.matchLength - (U32(optLdm.seqStore.posInSequence) - currSeq.litLength)
  else
    matchBytesRemaining := currSeq.matchLength;

  { If there are more literal bytes than bytes remaining in block, no ldm is possible }
  if literalsBytesRemaining >= blockBytesRemaining then
  begin
    optLdm.startPosInBlock := High(U32);
    optLdm.endPosInBlock := High(U32);
    ZSTD_optLdm_skipRawSeqStoreBytes(optLdm.seqStore, blockBytesRemaining);
    Exit;
  end;

  { Matches may be < minMatch by this process. In that case, we will reject them
    when we are deciding whether or not to add the ldm }
  optLdm.startPosInBlock := currPosInBlock + literalsBytesRemaining;
  optLdm.endPosInBlock := optLdm.startPosInBlock + matchBytesRemaining;
  optLdm.offset := currSeq.offset;

  if optLdm.endPosInBlock > currBlockEndPos then
  begin
    { Match ends after the block ends, we can't use the whole match }
    optLdm.endPosInBlock := currBlockEndPos;
    ZSTD_optLdm_skipRawSeqStoreBytes(optLdm.seqStore, currBlockEndPos - currPosInBlock);
  end
  else
    { Consume nb of bytes equal to size of sequence left }
    ZSTD_optLdm_skipRawSeqStoreBytes(optLdm.seqStore, literalsBytesRemaining + matchBytesRemaining);
end;

{ ZSTD_optLdm_maybeAddMatch():
  Adds a match if it's long enough,
  based on it's 'matchStartPosInBlock' and 'matchEndPosInBlock',
  into 'matches'. Maintains the correct ordering of 'matches'. }
procedure ZSTD_optLdm_maybeAddMatch(matches: PZSTD_match; var nbMatches: U32; const optLdm: TZSTD_optLdm;
  currPosInBlock, minMatch: U32);
var
  posDiff, candidateMatchLength, candidateOffBase: U32;
begin
  posDiff := currPosInBlock - optLdm.startPosInBlock;
  { Note: ZSTD_match_t actually contains offBase and matchLength (before subtracting MINMATCH) }
  candidateMatchLength := optLdm.endPosInBlock - optLdm.startPosInBlock - posDiff;

  { Ensure that current block position is not outside of the match }
  if (currPosInBlock < optLdm.startPosInBlock) or (currPosInBlock >= optLdm.endPosInBlock) or
     (candidateMatchLength < minMatch) then
    Exit;

  if (nbMatches = 0) or ((candidateMatchLength > matches[nbMatches - 1].len) and (nbMatches < ZSTD_OPT_NUM)) then
  begin
    candidateOffBase := optLdm.offset + ZSTD_REP_NUM;
    matches[nbMatches].len := candidateMatchLength;
    matches[nbMatches].off := candidateOffBase;
    Inc(nbMatches);
  end;
end;

{ ZSTD_optLdm_processMatchCandidate():
  Wrapper function to update ldm seq store and call ldm functions as necessary. }
procedure ZSTD_optLdm_processMatchCandidate(var optLdm: TZSTD_optLdm; matches: PZSTD_match; var nbMatches: U32;
  currPosInBlock, remainingBytes, minMatch: U32);
var
  posOvershoot: U32;
begin
  if (optLdm.seqStore.size = 0) or (optLdm.seqStore.pos >= optLdm.seqStore.size) then
    Exit;

  if currPosInBlock >= optLdm.endPosInBlock then
  begin
    if currPosInBlock > optLdm.endPosInBlock then
    begin
      { The position at which ZSTD_optLdm_processMatchCandidate() is called is not necessarily
        at the end of a match from the ldm seq store, and will often be some bytes
        over beyond matchEndPosInBlock. As such, we need to correct for these "overshoots" }
      posOvershoot := currPosInBlock - optLdm.endPosInBlock;
      ZSTD_optLdm_skipRawSeqStoreBytes(optLdm.seqStore, posOvershoot);
    end;
    ZSTD_opt_getNextMatchAndUpdateSeqStore(optLdm, currPosInBlock, remainingBytes);
  end;
  ZSTD_optLdm_maybeAddMatch(matches, nbMatches, optLdm, currPosInBlock, minMatch);
end;

{ ======================================================================
  Optimal parser
  ====================================================================== }

function BoundedMls(minMatch: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if minMatch < 3 then Result := 3
  else if minMatch > 6 then Result := 6
  else Result := minMatch;
end;

function ZSTD_compressBlock_opt_generic(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer;
  srcSize: size_t; optLevel: Integer; dictMode: Integer): size_t;
label
  _shortestPath;
var
  optStatePtr: ^TOptState;
  istart, ip, anchor, iend, ilimit, base, prefixStart, inr: PByte;
  sufficient_len, minMatch, nextToUpdate3, mls, cur, last_pos, litlen, ll0, nbMatches, maxML, maxOffBase: U32;
  pos, matchNb, offBase, mEnd, prev, longestML, offset, lastML, startML, mlen, storeEnd, storeStart: U32;
  stretchPos, storePos, llen, advance: U32;
  opt: PZSTD_optimal;
  matches: PZSTD_match;
  lastStretch, prevMatch, nextStretch: TZSTD_optimal;
  optLdm: TZSTD_optLdm;
  matchPrice, sequencePrice, price, with1literal, withMoreLiterals, previousPrice, basePrice: Integer;
  newReps: TRepcodes;

  function LIT_PRICE(p: PByte): Integer; {$IFDEF HAS_INLINE}inline;{$ENDIF}
  begin
    Result := Integer(ZSTD_rawLiteralsCost(p, 1, optStatePtr^, optLevel));
  end;

  function LL_PRICE(l: U32): Integer; {$IFDEF HAS_INLINE}inline;{$ENDIF}
  begin
    Result := Integer(ZSTD_litLengthPrice(l, optStatePtr^, optLevel));
  end;

  function LL_INCPRICE(l: U32): Integer; {$IFDEF HAS_INLINE}inline;{$ENDIF}
  begin
    Result := LL_PRICE(l) - LL_PRICE(l - 1);
  end;

begin
  optStatePtr := @ms^.opt;
  istart := src;
  ip := istart;
  anchor := istart;
  iend := istart + srcSize;
  ilimit := iend - 8;
  base := ms^.window.base;
  prefixStart := base + ms^.window.dictLimit;
  mls := BoundedMls(ms^.cParams.minMatch);
  sufficient_len := ms^.cParams.targetLength;
  if sufficient_len > ZSTD_OPT_NUM - 1 then
    sufficient_len := ZSTD_OPT_NUM - 1;
  if ms^.cParams.minMatch = 3 then minMatch := 3 else minMatch := 4;
  nextToUpdate3 := ms^.nextToUpdate;
  opt := optStatePtr^.priceTable;
  matches := optStatePtr^.matchTable;

  FillChar(lastStretch, SizeOf(lastStretch), 0);

  { init }
  if ms^.ldmSeqStore <> nil then
    optLdm.seqStore := ms^.ldmSeqStore^
  else
    FillChar(optLdm.seqStore, SizeOf(optLdm.seqStore), 0);
  optLdm.endPosInBlock := 0;
  optLdm.startPosInBlock := 0;
  optLdm.offset := 0;
  ZSTD_opt_getNextMatchAndUpdateSeqStore(optLdm, U32(size_t(ip - istart)), U32(size_t(iend - ip)));

  ZSTD_rescaleFreqs(optStatePtr^, src, srcSize, optLevel);
  if ip = prefixStart then
    Inc(ip);

  { Match Loop }
  while ip < ilimit do
  begin
    last_pos := 0;

    { find first match }
    litlen := U32(size_t(ip - anchor));
    ll0 := Ord(litlen = 0);
    nbMatches := ZSTD_btGetAllMatches(matches, ms, @nextToUpdate3, ip, iend, rep, ll0, minMatch, dictMode, mls);
    ZSTD_optLdm_processMatchCandidate(optLdm, matches, nbMatches, U32(size_t(ip - istart)),
      U32(size_t(iend - ip)), minMatch);
    if nbMatches = 0 then
    begin
      Inc(ip);
      Continue;
    end;

    { Match found: let's store this solution, and eventually find more candidates.
      During this forward pass, @opt is used to store stretches,
      defined as "a match followed by N literals".
      Note how this is different from a Sequence, which is "N literals followed by a match".
      Storing stretches allows us to store different match predecessors
      for each literal position part of a literals run. }

    { initialize opt[0] }
    opt[0].mlen := 0; { there are only literals so far }
    opt[0].litlen := litlen;
    { No need to include the actual price of the literals before the first match
      because it is static for the duration of the forward pass, and is included
      in every subsequent price. But, we include the literal length because
      the cost variation of litlen depends on the value of litlen. }
    opt[0].price := LL_PRICE(litlen);
    opt[0].rep[0] := rep[0];
    opt[0].rep[1] := rep[1];
    opt[0].rep[2] := rep[2];

    { large match -> immediate encoding }
    maxML := matches[nbMatches - 1].len;
    maxOffBase := matches[nbMatches - 1].off;
    if maxML > sufficient_len then
    begin
      lastStretch.litlen := 0;
      lastStretch.mlen := maxML;
      lastStretch.off := maxOffBase;
      cur := 0;
      last_pos := maxML;
      goto _shortestPath;
    end;

    { set prices for first matches starting position == 0 }
    pos := 1;
    while pos < minMatch do
    begin
      opt[pos].price := ZSTD_MAX_PRICE;
      opt[pos].mlen := 0;
      opt[pos].litlen := litlen + pos;
      Inc(pos);
    end;
    for matchNb := 0 to nbMatches - 1 do
    begin
      offBase := matches[matchNb].off;
      mEnd := matches[matchNb].len;
      while pos <= mEnd do
      begin
        matchPrice := Integer(ZSTD_getMatchPrice(offBase, pos, optStatePtr^, optLevel));
        sequencePrice := opt[0].price + matchPrice;
        opt[pos].mlen := pos;
        opt[pos].off := offBase;
        opt[pos].litlen := 0; { end of match }
        opt[pos].price := sequencePrice + LL_PRICE(0);
        Inc(pos);
      end;
    end;
    last_pos := pos - 1;
    opt[pos].price := ZSTD_MAX_PRICE;

    { check further positions }
    cur := 1;
    while cur <= last_pos do
    begin
      inr := ip + cur;

      { Fix current position with one literal if cheaper }
      litlen := opt[cur - 1].litlen + 1;
      price := opt[cur - 1].price + LIT_PRICE(ip + cur - 1) + LL_INCPRICE(litlen);
      if price <= opt[cur].price then
      begin
        prevMatch := opt[cur];
        opt[cur] := opt[cur - 1];
        opt[cur].litlen := litlen;
        opt[cur].price := price;
        if (optLevel >= 1) and { only in btultra modes }
           (prevMatch.litlen = 0) and { replace a match }
           (LL_INCPRICE(1) < 0) and { ll1 is cheaper than ll0 }
           (ip + cur < iend) then
        begin
          { check next position, in case it would be cheaper }
          with1literal := prevMatch.price + LIT_PRICE(ip + cur) + LL_INCPRICE(1);
          withMoreLiterals := price + LIT_PRICE(ip + cur) + LL_INCPRICE(litlen + 1);
          if (with1literal < withMoreLiterals) and (with1literal < opt[cur + 1].price) then
          begin
            { update offset history - before it disappears }
            prev := cur - prevMatch.mlen;
            newReps := ZSTD_newRep(@opt[prev].rep[0], prevMatch.off, Ord(opt[prev].litlen = 0));
            opt[cur + 1] := prevMatch; { mlen & offbase }
            opt[cur + 1].rep[0] := newReps.rep[0];
            opt[cur + 1].rep[1] := newReps.rep[1];
            opt[cur + 1].rep[2] := newReps.rep[2];
            opt[cur + 1].litlen := 1;
            opt[cur + 1].price := with1literal;
            if last_pos < cur + 1 then
              last_pos := cur + 1;
          end;
        end;
      end;

      { Offset history is not updated during match comparison.
        Do it here, now that the match is selected and confirmed. }
      if opt[cur].litlen = 0 then
      begin
        { just finished a match => alter offset history }
        prev := cur - opt[cur].mlen;
        newReps := ZSTD_newRep(@opt[prev].rep[0], opt[cur].off, Ord(opt[prev].litlen = 0));
        opt[cur].rep[0] := newReps.rep[0];
        opt[cur].rep[1] := newReps.rep[1];
        opt[cur].rep[2] := newReps.rep[2];
      end;

      { last match must start at a minimum distance of 8 from oend }
      if inr > ilimit then
      begin
        Inc(cur);
        Continue;
      end;

      if cur = last_pos then
        Break;

      if (optLevel = 0) and (opt[cur + 1].price <= opt[cur].price + (BITCOST_MULTIPLIER div 2)) then
      begin
        Inc(cur);
        Continue; { skip unpromising positions; about ~+6% speed, -0.01 ratio }
      end;

      ll0 := Ord(opt[cur].litlen = 0);
      previousPrice := opt[cur].price;
      basePrice := previousPrice + LL_PRICE(0);
      nbMatches := ZSTD_btGetAllMatches(matches, ms, @nextToUpdate3, inr, iend, @opt[cur].rep[0], ll0, minMatch,
        dictMode, mls);

      ZSTD_optLdm_processMatchCandidate(optLdm, matches, nbMatches, U32(size_t(inr - istart)),
        U32(size_t(iend - inr)), minMatch);

      if nbMatches = 0 then
      begin
        Inc(cur);
        Continue;
      end;

      longestML := matches[nbMatches - 1].len;
      if (longestML > sufficient_len) or (cur + longestML >= ZSTD_OPT_NUM) or (ip + cur + longestML >= iend) then
      begin
        lastStretch.mlen := longestML;
        lastStretch.off := matches[nbMatches - 1].off;
        lastStretch.litlen := 0;
        last_pos := cur + longestML;
        goto _shortestPath;
      end;

      { set prices using matches found at position == cur }
      for matchNb := 0 to nbMatches - 1 do
      begin
        offset := matches[matchNb].off;
        lastML := matches[matchNb].len;
        if matchNb > 0 then
          startML := matches[matchNb - 1].len + 1
        else
          startML := minMatch;
        mlen := lastML;
        while mlen >= startML do { scan downward }
        begin
          pos := cur + mlen;
          price := basePrice + Integer(ZSTD_getMatchPrice(offset, mlen, optStatePtr^, optLevel));
          if (pos > last_pos) or (price < opt[pos].price) then
          begin
            while last_pos < pos do
            begin
              { fill empty positions, for future comparisons }
              Inc(last_pos);
              opt[last_pos].price := ZSTD_MAX_PRICE;
              opt[last_pos].litlen := 1; { just needs to be != 0, to mean "not an end of match" }
            end;
            opt[pos].mlen := mlen;
            opt[pos].off := offset;
            opt[pos].litlen := 0;
            opt[pos].price := price;
          end
          else
          begin
            if optLevel = 0 then
              Break; { early update abort; gets ~+10% speed for about -0.01 ratio loss }
          end;
          Dec(mlen);
        end;
      end;
      opt[last_pos + 1].price := ZSTD_MAX_PRICE;
      Inc(cur);
    end; { for (cur = 1; cur <= last_pos; cur++) }

    lastStretch := opt[last_pos];
    cur := last_pos - lastStretch.mlen;

_shortestPath: { cur, last_pos, best_mlen, best_off have to be set }
    if lastStretch.mlen = 0 then
    begin
      { no solution : all matches have been converted into literals }
      Inc(ip, last_pos);
      Continue;
    end;

    { Update offset history }
    if lastStretch.litlen = 0 then
    begin
      { finishing on a match : update offset history }
      newReps := ZSTD_newRep(@opt[cur].rep[0], lastStretch.off, Ord(opt[cur].litlen = 0));
      rep[0] := newReps.rep[0];
      rep[1] := newReps.rep[1];
      rep[2] := newReps.rep[2];
    end
    else
    begin
      rep[0] := lastStretch.rep[0];
      rep[1] := lastStretch.rep[1];
      rep[2] := lastStretch.rep[2];
      Dec(cur, lastStretch.litlen);
    end;

    { Let's write the shortest path solution.
      It is stored in @opt in reverse order,
      starting from @storeEnd (==cur+2),
      effectively partially @opt overwriting.
      Content is changed too:
      - So far, @opt stored stretches, aka a match followed by literals
      - Now, it will store sequences, aka literals followed by a match }
    storeEnd := cur + 2;
    stretchPos := cur;
    if lastStretch.litlen > 0 then
    begin
      { last "sequence" is unfinished: just a bunch of literals }
      opt[storeEnd].litlen := lastStretch.litlen;
      opt[storeEnd].mlen := 0;
      storeStart := storeEnd - 1;
      opt[storeStart] := lastStretch;
    end;
    { (unconditional, as in the reference code) }
    opt[storeEnd] := lastStretch; { note: litlen will be fixed }
    storeStart := storeEnd;
    while True do
    begin
      nextStretch := opt[stretchPos];
      opt[storeStart].litlen := nextStretch.litlen;
      if nextStretch.mlen = 0 then
        Break; { reaching beginning of segment }
      Dec(storeStart);
      opt[storeStart] := nextStretch; { note: litlen will be fixed }
      Dec(stretchPos, nextStretch.litlen + nextStretch.mlen);
    end;

    { save sequences }
    storePos := storeStart;
    while storePos <= storeEnd do
    begin
      llen := opt[storePos].litlen;
      mlen := opt[storePos].mlen;
      offBase := opt[storePos].off;
      advance := llen + mlen;
      if mlen = 0 then
      begin
        { only literals => must be last "sequence", actually starting a new stream of sequences }
        ip := anchor + llen; { last "sequence" is a bunch of literals => don't progress anchor }
        Inc(storePos);
        Continue; { will finish }
      end;
      ZSTD_updateStats(optStatePtr^, llen, anchor, offBase, mlen);
      ZSTD_storeSeq(seqStore, llen, anchor, iend, offBase, mlen);
      Inc(anchor, advance);
      ip := anchor;
      Inc(storePos);
    end;
    ZSTD_setBasePrices(optStatePtr^, optLevel);
  end; { while (ip < ilimit) }

  { Return the last literals size }
  Result := size_t(iend - anchor);
end;

function ZSTD_compressBlock_btopt(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_compressBlock_opt_generic(ms, seqStore, rep, src, srcSize, 0, ZSTD_noDict);
end;

function ZSTD_compressBlock_btopt_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_compressBlock_opt_generic(ms, seqStore, rep, src, srcSize, 0, ZSTD_dictMatchState);
end;

function ZSTD_compressBlock_btopt_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_compressBlock_opt_generic(ms, seqStore, rep, src, srcSize, 0, ZSTD_extDict);
end;

{ ZSTD_initStats_ultra():
  make a first compression pass, just to seed stats with more accurate starting values.
  only works on first block, with no dictionary and no ldm.
  this function cannot error out, its narrow contract must be respected. }
procedure ZSTD_initStats_ultra(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t);
var
  tmpRep: array[0..ZSTD_REP_NUM - 1] of U32;
begin
  tmpRep[0] := rep[0];
  tmpRep[1] := rep[1];
  tmpRep[2] := rep[2];
  ZSTD_compressBlock_opt_generic(ms, seqStore, @tmpRep[0], src, srcSize, 2, ZSTD_noDict); { generate stats into ms->opt }

  { invalidate first scan from history, only keep entropy stats }
  ZSTD_resetSeqStore(seqStore);
  ms^.window.base := ms^.window.base - srcSize;
  ms^.window.dictLimit := ms^.window.dictLimit + U32(srcSize);
  ms^.window.lowLimit := ms^.window.dictLimit;
  ms^.nextToUpdate := ms^.window.dictLimit;
end;

function ZSTD_compressBlock_btultra(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_compressBlock_opt_generic(ms, seqStore, rep, src, srcSize, 2, ZSTD_noDict);
end;

{ note : no btultra2 variant for extDict nor dictMatchState,
  because btultra2 is not meant to work with dictionaries
  and is only specific for the first block (no prefix) }
function ZSTD_compressBlock_btultra2(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
var
  curr: U32;
begin
  curr := U32(size_t(PByte(src) - ms^.window.base));
  { 2-passes strategy:
    this strategy makes a first pass over first block to collect statistics
    in order to seed next round's statistics with it.
    After 1st pass, function forgets history, and starts a new block.
    Consequently, this can only work if no data has been previously loaded in tables,
    aka, no dictionary, no prefix, no ldm preprocessing.
    The compression ratio gain is generally small (~0.5% on first block),
    the cost is 2x cpu time on first block. }
  if (ms^.opt.litLengthSum = 0) and { first block }
     (seqStore^.sequences = seqStore^.sequencesStart) and { no ldm }
     (ms^.window.dictLimit = ms^.window.lowLimit) and { no dictionary }
     (curr = ms^.window.dictLimit) and { start of frame, nothing already loaded nor skipped }
     (srcSize > ZSTD_PREDEF_THRESHOLD) then { input large enough to not employ default stats }
    ZSTD_initStats_ultra(ms, seqStore, rep, src, srcSize);

  Result := ZSTD_compressBlock_opt_generic(ms, seqStore, rep, src, srcSize, 2, ZSTD_noDict);
end;

function ZSTD_compressBlock_btultra_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_compressBlock_opt_generic(ms, seqStore, rep, src, srcSize, 2, ZSTD_dictMatchState);
end;

function ZSTD_compressBlock_btultra_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_compressBlock_opt_generic(ms, seqStore, rep, src, srcSize, 2, ZSTD_extDict);
end;

end.
