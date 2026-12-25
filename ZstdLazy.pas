{ ZstdLazy.pas - Pure Pascal port of zstd 1.5.7 lib/compress/zstd_lazy.c
  (strategies greedy, lazy, lazy2, btlazy2 with hash-chain, row-hash and
   binary-tree searches; levels 4..15)

  Not ported: the "dedicated dictionary search" variant (ZSTD_c_enableDedicatedDictSearch),
  which is off by default.

  Copyright (c) Meta Platforms, Inc. and affiliates (original C code, BSD).
  Pascal translation for Delphi (XE2+) and Free Pascal (Delphi mode). }
unit ZstdLazy;

{$I ZstdDefines.inc}

interface

uses
  ZstdCommon, ZstdCompressInternal;

function ZSTD_insertAndFindFirstIndex(ms: PZSTD_MatchState; ip: PByte): U32;
procedure ZSTD_row_update(ms: PZSTD_MatchState; ip: PByte);

function ZSTD_compressBlock_greedy(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_greedy_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_greedy_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_greedy_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_greedy_dictMatchState_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_greedy_extDict_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;

function ZSTD_compressBlock_lazy(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_lazy_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_lazy_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_lazy_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_lazy_dictMatchState_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_lazy_extDict_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;

function ZSTD_compressBlock_lazy2(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_lazy2_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_lazy2_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_lazy2_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_lazy2_dictMatchState_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_lazy2_extDict_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;

function ZSTD_compressBlock_btlazy2(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_btlazy2_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_btlazy2_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;

implementation

const
  kLazySkippingStep = 8;
  ZSTD_ROW_HASH_TAG_MASK = (1 shl ZSTD_ROW_HASH_TAG_BITS) - 1;
  ZSTD_ROW_HASH_MAX_ENTRIES = 64;
  ZSTD_ROW_HASH_CACHE_MASK = ZSTD_ROW_HASH_CACHE_SIZE - 1;

  search_hashChain = 0;
  search_binaryTree = 1;
  search_rowHash = 2;

function BoundedU32(lo, v, hi: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if v < lo then Result := lo
  else if v > hi then Result := hi
  else Result := v;
end;

function MinSz(a, b: size_t): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if a < b then Result := a else Result := b;
end;

{ ======================================================================
  Binary tree (btlazy2)
  ====================================================================== }

procedure ZSTD_updateDUBT(ms: PZSTD_MatchState; ip, iend: PByte; mls: U32);
var
  hashTable, bt, nextCandidatePtr: PU32;
  hashLog, btLog, btMask, target, idx, matchIndex: U32;
  base: PByte;
  h: size_t;
begin
  hashTable := ms^.hashTable;
  hashLog := ms^.cParams.hashLog;
  bt := ms^.chainTable;
  btLog := ms^.cParams.chainLog - 1;
  btMask := (U32(1) shl btLog) - 1;
  base := ms^.window.base;
  target := U32(size_t(ip - base));
  idx := ms^.nextToUpdate;
  while idx < target do
  begin
    h := ZSTD_hashPtr(base + idx, hashLog, mls);
    matchIndex := hashTable[h];
    nextCandidatePtr := bt + 2 * (idx and btMask);
    hashTable[h] := idx;
    nextCandidatePtr[0] := matchIndex;
    nextCandidatePtr[1] := ZSTD_DUBT_UNSORTED_MARK;
    Inc(idx);
  end;
  ms^.nextToUpdate := target;
end;

procedure ZSTD_insertDUBT1(ms: PZSTD_MatchState; curr: U32; inputEnd: PByte; nbCompares, btLow: U32;
  dictMode: Integer);
var
  bt, smallerPtr, largerPtr, nextPtr: PU32;
  btLog, btMask, dictLimit, matchIndex, dummy32, windowValid, maxDistance, windowLow: U32;
  commonLengthSmaller, commonLengthLarger, matchLength: size_t;
  base, dictBase, ip, iend, dictEnd, prefixStart, match, mBase: PByte;
begin
  bt := ms^.chainTable;
  btLog := ms^.cParams.chainLog - 1;
  btMask := (U32(1) shl btLog) - 1;
  commonLengthSmaller := 0;
  commonLengthLarger := 0;
  base := ms^.window.base;
  dictBase := ms^.window.dictBase;
  dictLimit := ms^.window.dictLimit;
  if curr >= dictLimit then
  begin
    ip := base + curr;
    iend := inputEnd;
  end
  else
  begin
    ip := dictBase + curr;
    iend := dictBase + dictLimit;
  end;
  dictEnd := dictBase + dictLimit;
  prefixStart := base + dictLimit;
  smallerPtr := bt + 2 * (curr and btMask);
  largerPtr := smallerPtr + 1;
  matchIndex := smallerPtr^;
  windowValid := ms^.window.lowLimit;
  maxDistance := U32(1) shl ms^.cParams.windowLog;
  if U32(curr - windowValid) > maxDistance then
    windowLow := curr - maxDistance
  else
    windowLow := windowValid;

  while (nbCompares <> 0) and (matchIndex > windowLow) do
  begin
    nextPtr := bt + 2 * (matchIndex and btMask);
    matchLength := MinSz(commonLengthSmaller, commonLengthLarger);
    if (dictMode <> ZSTD_extDict) or (size_t(matchIndex) + matchLength >= dictLimit) or (curr < dictLimit) then
    begin
      if (dictMode <> ZSTD_extDict) or (size_t(matchIndex) + matchLength >= dictLimit) then
        mBase := base
      else
        mBase := dictBase;
      match := mBase + matchIndex;
      Inc(matchLength, ZSTD_count(ip + matchLength, match + matchLength, iend));
    end
    else
    begin
      match := dictBase + matchIndex;
      Inc(matchLength, ZSTD_count_2segments(ip + matchLength, match + matchLength, iend, dictEnd, prefixStart));
      if size_t(matchIndex) + matchLength >= dictLimit then
        match := base + matchIndex; { preparation for next read of match[matchLength] }
    end;

    if ip + matchLength = iend then
      Break; { drop, to guarantee consistency (miss a little bit of compression) }

    if match[matchLength] < ip[matchLength] then
    begin
      { match is smaller than current }
      smallerPtr^ := matchIndex;
      commonLengthSmaller := matchLength;
      if matchIndex <= btLow then
      begin
        smallerPtr := @dummy32;
        Break;
      end;
      smallerPtr := nextPtr + 1;
      matchIndex := nextPtr[1];
    end
    else
    begin
      largerPtr^ := matchIndex;
      commonLengthLarger := matchLength;
      if matchIndex <= btLow then
      begin
        largerPtr := @dummy32;
        Break;
      end;
      largerPtr := nextPtr;
      matchIndex := nextPtr[0];
    end;
    Dec(nbCompares);
  end;
  smallerPtr^ := 0;
  largerPtr^ := 0;
end;

function ZSTD_DUBT_findBetterDictMatch(ms: PZSTD_MatchState; ip, iend: PByte; offsetPtr: PNativeUInt;
  bestLength: size_t; nbCompares, mls: U32): size_t;
var
  dms: PZSTD_MatchState;
  dictHashTable, dictBt, nextPtr: PU32;
  hashLog, dictMatchIndex, curr, dictHighLimit, dictLowLimit, dictIndexDelta, btLog, btMask, btLow, matchIndex: U32;
  h, commonLengthSmaller, commonLengthLarger, matchLength: size_t;
  base, prefixStart, dictBase, dictEnd, match: PByte;
begin
  dms := ms^.dictMatchState;
  dictHashTable := dms^.hashTable;
  hashLog := dms^.cParams.hashLog;
  h := ZSTD_hashPtr(ip, hashLog, mls);
  dictMatchIndex := dictHashTable[h];
  base := ms^.window.base;
  prefixStart := base + ms^.window.dictLimit;
  curr := U32(size_t(ip - base));
  dictBase := dms^.window.base;
  dictEnd := dms^.window.nextSrc;
  dictHighLimit := U32(size_t(dms^.window.nextSrc - dms^.window.base));
  dictLowLimit := dms^.window.lowLimit;
  dictIndexDelta := ms^.window.lowLimit - dictHighLimit;
  dictBt := dms^.chainTable;
  btLog := dms^.cParams.chainLog - 1;
  btMask := (U32(1) shl btLog) - 1;
  if btMask >= U32(dictHighLimit - dictLowLimit) then
    btLow := dictLowLimit
  else
    btLow := dictHighLimit - btMask;
  commonLengthSmaller := 0;
  commonLengthLarger := 0;

  while (nbCompares <> 0) and (dictMatchIndex > dictLowLimit) do
  begin
    nextPtr := dictBt + 2 * (dictMatchIndex and btMask);
    matchLength := MinSz(commonLengthSmaller, commonLengthLarger);
    match := dictBase + dictMatchIndex;
    Inc(matchLength, ZSTD_count_2segments(ip + matchLength, match + matchLength, iend, dictEnd, prefixStart));
    if size_t(dictMatchIndex) + matchLength >= dictHighLimit then
      match := base + dictMatchIndex + dictIndexDelta; { to prepare for next usage of match[matchLength] }

    if matchLength > bestLength then
    begin
      matchIndex := dictMatchIndex + dictIndexDelta;
      if (4 * Integer(matchLength - bestLength)) >
         Integer(ZSTD_highbit32(U32(curr - matchIndex + 1)) - ZSTD_highbit32(U32(U32(offsetPtr^) + 1))) then
      begin
        bestLength := matchLength;
        offsetPtr^ := (curr - matchIndex) + ZSTD_REP_NUM;
      end;
      if ip + matchLength = iend then
        Break; { reached end of input : ip[matchLength] is not valid, no way to know if it's larger or smaller than match }
    end;

    if match[matchLength] < ip[matchLength] then
    begin
      if dictMatchIndex <= btLow then Break;
      commonLengthSmaller := matchLength;
      dictMatchIndex := nextPtr[1];
    end
    else
    begin
      if dictMatchIndex <= btLow then Break;
      commonLengthLarger := matchLength;
      dictMatchIndex := nextPtr[0];
    end;
    Dec(nbCompares);
  end;
  Result := bestLength;
end;

function ZSTD_DUBT_findBestMatch(ms: PZSTD_MatchState; ip, iend: PByte; offBasePtr: PNativeUInt; mls: U32;
  dictMode: Integer): size_t;
var
  hashTable, bt, nextCandidate, unsortedMark, nextCandidateIdxPtr, smallerPtr, largerPtr, nextPtr: PU32;
  hashLog, matchIndex, curr, windowLow, btLog, btMask, btLow, unsortLimit, nbCompares, nbCandidates: U32;
  previousCandidate, nextCandidateIdx, dictLimit, matchEndIdx, dummy32: U32;
  h, commonLengthSmaller, commonLengthLarger, bestLength, matchLength: size_t;
  base, dictBase, dictEnd, prefixStart, match: PByte;
begin
  hashTable := ms^.hashTable;
  hashLog := ms^.cParams.hashLog;
  h := ZSTD_hashPtr(ip, hashLog, mls);
  matchIndex := hashTable[h];
  base := ms^.window.base;
  curr := U32(size_t(ip - base));
  windowLow := ZSTD_getLowestMatchIndex(ms, curr, ms^.cParams.windowLog);
  bt := ms^.chainTable;
  btLog := ms^.cParams.chainLog - 1;
  btMask := (U32(1) shl btLog) - 1;
  if btMask >= curr then btLow := 0 else btLow := curr - btMask;
  if btLow > windowLow then unsortLimit := btLow else unsortLimit := windowLow;
  nextCandidate := bt + 2 * (matchIndex and btMask);
  unsortedMark := bt + 2 * (matchIndex and btMask) + 1;
  nbCompares := U32(1) shl ms^.cParams.searchLog;
  nbCandidates := nbCompares;
  previousCandidate := 0;

  { reach end of unsorted candidates list }
  while (matchIndex > unsortLimit) and (unsortedMark^ = ZSTD_DUBT_UNSORTED_MARK) and (nbCandidates > 1) do
  begin
    unsortedMark^ := previousCandidate; { the unsortedMark becomes a reversed chain, to move up back to original position }
    previousCandidate := matchIndex;
    matchIndex := nextCandidate^;
    nextCandidate := bt + 2 * (matchIndex and btMask);
    unsortedMark := bt + 2 * (matchIndex and btMask) + 1;
    Dec(nbCandidates);
  end;

  { nullify last candidate if it's still unsorted - simplification, detrimental to compression ratio, beneficial for speed }
  if (matchIndex > unsortLimit) and (unsortedMark^ = ZSTD_DUBT_UNSORTED_MARK) then
  begin
    nextCandidate^ := 0;
    unsortedMark^ := 0;
  end;

  { batch sort stacked candidates }
  matchIndex := previousCandidate;
  while matchIndex <> 0 do
  begin
    nextCandidateIdxPtr := bt + 2 * (matchIndex and btMask) + 1;
    nextCandidateIdx := nextCandidateIdxPtr^;
    ZSTD_insertDUBT1(ms, matchIndex, iend, nbCandidates, unsortLimit, dictMode);
    matchIndex := nextCandidateIdx;
    Inc(nbCandidates);
  end;

  { find longest match }
  commonLengthSmaller := 0;
  commonLengthLarger := 0;
  dictBase := ms^.window.dictBase;
  dictLimit := ms^.window.dictLimit;
  dictEnd := dictBase + dictLimit;
  prefixStart := base + dictLimit;
  smallerPtr := bt + 2 * (curr and btMask);
  largerPtr := bt + 2 * (curr and btMask) + 1;
  matchEndIdx := curr + 8 + 1;
  bestLength := 0;

  matchIndex := hashTable[h];
  hashTable[h] := curr; { Update Hash Table }

  while (nbCompares <> 0) and (matchIndex > windowLow) do
  begin
    nextPtr := bt + 2 * (matchIndex and btMask);
    matchLength := MinSz(commonLengthSmaller, commonLengthLarger);
    if (dictMode <> ZSTD_extDict) or (size_t(matchIndex) + matchLength >= dictLimit) then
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
      if matchLength > size_t(matchEndIdx - matchIndex) then
        matchEndIdx := matchIndex + U32(matchLength);
      if (4 * Integer(matchLength - bestLength)) >
         Integer(ZSTD_highbit32(U32(curr - matchIndex + 1)) - ZSTD_highbit32(U32(offBasePtr^))) then
      begin
        bestLength := matchLength;
        offBasePtr^ := (curr - matchIndex) + ZSTD_REP_NUM;
      end;
      if ip + matchLength = iend then
      begin
        { equal : no way to know if inf or sup }
        if dictMode = ZSTD_dictMatchState then
          nbCompares := 0; { in addition to avoiding checking any further in this loop, make sure we skip checking in the dictionary. }
        Break; { drop, to guarantee consistency (miss a little bit of compression) }
      end;
    end;

    if match[matchLength] < ip[matchLength] then
    begin
      { match is smaller than current }
      smallerPtr^ := matchIndex;
      commonLengthSmaller := matchLength;
      if matchIndex <= btLow then
      begin
        smallerPtr := @dummy32;
        Break;
      end;
      smallerPtr := nextPtr + 1;
      matchIndex := nextPtr[1];
    end
    else
    begin
      largerPtr^ := matchIndex;
      commonLengthLarger := matchLength;
      if matchIndex <= btLow then
      begin
        largerPtr := @dummy32;
        Break;
      end;
      largerPtr := nextPtr;
      matchIndex := nextPtr[0];
    end;
    Dec(nbCompares);
  end;

  smallerPtr^ := 0;
  largerPtr^ := 0;

  if (dictMode = ZSTD_dictMatchState) and (nbCompares <> 0) then
    bestLength := ZSTD_DUBT_findBetterDictMatch(ms, ip, iend, offBasePtr, bestLength, nbCompares, mls);

  ms^.nextToUpdate := matchEndIdx - 8; { skip repetitive patterns }
  Result := bestLength;
end;

function ZSTD_BtFindBestMatch(ms: PZSTD_MatchState; ip, iLimit: PByte; offBasePtr: PNativeUInt; mls: U32;
  dictMode: Integer): size_t;
begin
  if ip < ms^.window.base + ms^.nextToUpdate then
  begin
    Result := 0; { skipped area }
    Exit;
  end;
  ZSTD_updateDUBT(ms, ip, iLimit, mls);
  Result := ZSTD_DUBT_findBestMatch(ms, ip, iLimit, offBasePtr, mls, dictMode);
end;

{ ======================================================================
  Hash chain
  ====================================================================== }

function ZSTD_insertAndFindFirstIndex_internal(ms: PZSTD_MatchState; ip: PByte; mls: U32; lazySkipping: Integer): U32;
var
  hashTable, chainTable: PU32;
  hashLog, chainMask, target, idx: U32;
  base: PByte;
  h: size_t;
begin
  hashTable := ms^.hashTable;
  hashLog := ms^.cParams.hashLog;
  chainTable := ms^.chainTable;
  chainMask := (U32(1) shl ms^.cParams.chainLog) - 1;
  base := ms^.window.base;
  target := U32(size_t(ip - base));
  idx := ms^.nextToUpdate;
  while idx < target do
  begin
    h := ZSTD_hashPtr(base + idx, hashLog, mls);
    chainTable[idx and chainMask] := hashTable[h];
    hashTable[h] := idx;
    Inc(idx);
    if lazySkipping <> 0 then
      Break;
  end;
  ms^.nextToUpdate := target;
  Result := hashTable[ZSTD_hashPtr(ip, hashLog, mls)];
end;

function ZSTD_insertAndFindFirstIndex(ms: PZSTD_MatchState; ip: PByte): U32;
begin
  Result := ZSTD_insertAndFindFirstIndex_internal(ms, ip, ms^.cParams.minMatch, 0);
end;

function ZSTD_HcFindBestMatch(ms: PZSTD_MatchState; ip, iLimit: PByte; offsetPtr: PNativeUInt; mls: U32;
  dictMode: Integer): size_t;
var
  chainTable, dmsChainTable: PU32;
  chainSize, chainMask, dictLimit, curr, maxDistance, lowestValid, withinMaxDistance, lowLimit, minChain: U32;
  nbAttempts, matchIndex, dmsChainSize, dmsChainMask, dmsLowestIndex, dmsSize, dmsIndexDelta, dmsMinChain: U32;
  base, dictBase, prefixStart, dictEnd, match, dmsBase, dmsEnd: PByte;
  ml, currentMl: size_t;
  dms: PZSTD_MatchState;
begin
  chainTable := ms^.chainTable;
  chainSize := U32(1) shl ms^.cParams.chainLog;
  chainMask := chainSize - 1;
  base := ms^.window.base;
  dictBase := ms^.window.dictBase;
  dictLimit := ms^.window.dictLimit;
  prefixStart := base + dictLimit;
  dictEnd := dictBase + dictLimit;
  curr := U32(size_t(ip - base));
  maxDistance := U32(1) shl ms^.cParams.windowLog;
  lowestValid := ms^.window.lowLimit;
  if U32(curr - lowestValid) > maxDistance then
    withinMaxDistance := curr - maxDistance
  else
    withinMaxDistance := lowestValid;
  if ms^.loadedDictEnd <> 0 then lowLimit := lowestValid else lowLimit := withinMaxDistance;
  if curr > chainSize then minChain := curr - chainSize else minChain := 0;
  nbAttempts := U32(1) shl ms^.cParams.searchLog;
  ml := 4 - 1;
  dms := ms^.dictMatchState;

  { HC4 match finder }
  matchIndex := ZSTD_insertAndFindFirstIndex_internal(ms, ip, mls, ms^.lazySkipping);

  while (matchIndex >= lowLimit) and (nbAttempts > 0) do
  begin
    currentMl := 0;
    if (dictMode <> ZSTD_extDict) or (matchIndex >= dictLimit) then
    begin
      match := base + matchIndex;
      if MEM_read32(match + ml - 3) = MEM_read32(ip + ml - 3) then { potentially better }
        currentMl := ZSTD_count(ip, match, iLimit);
    end
    else
    begin
      match := dictBase + matchIndex;
      if MEM_read32(match) = MEM_read32(ip) then { assumption : matchIndex <= dictLimit-4 (by table construction) }
        currentMl := ZSTD_count_2segments(ip + 4, match + 4, iLimit, dictEnd, prefixStart) + 4;
    end;

    { save best solution }
    if currentMl > ml then
    begin
      ml := currentMl;
      offsetPtr^ := (curr - matchIndex) + ZSTD_REP_NUM;
      if ip + currentMl = iLimit then Break; { best possible, avoids read overflow on next attempt }
    end;

    if matchIndex <= minChain then Break;
    matchIndex := chainTable[matchIndex and chainMask];
    Dec(nbAttempts);
  end;

  if dictMode = ZSTD_dictMatchState then
  begin
    dmsChainTable := dms^.chainTable;
    dmsChainSize := U32(1) shl dms^.cParams.chainLog;
    dmsChainMask := dmsChainSize - 1;
    dmsLowestIndex := dms^.window.dictLimit;
    dmsBase := dms^.window.base;
    dmsEnd := dms^.window.nextSrc;
    dmsSize := U32(size_t(dmsEnd - dmsBase));
    dmsIndexDelta := dictLimit - dmsSize;
    if dmsSize > dmsChainSize then dmsMinChain := dmsSize - dmsChainSize else dmsMinChain := 0;

    matchIndex := dms^.hashTable[ZSTD_hashPtr(ip, dms^.cParams.hashLog, mls)];

    while (matchIndex >= dmsLowestIndex) and (nbAttempts > 0) do
    begin
      currentMl := 0;
      match := dmsBase + matchIndex;
      if MEM_read32(match) = MEM_read32(ip) then { assumption : matchIndex <= dictLimit-4 (by table construction) }
        currentMl := ZSTD_count_2segments(ip + 4, match + 4, iLimit, dmsEnd, prefixStart) + 4;

      { save best solution }
      if currentMl > ml then
      begin
        ml := currentMl;
        offsetPtr^ := (curr - (matchIndex + dmsIndexDelta)) + ZSTD_REP_NUM;
        if ip + currentMl = iLimit then Break; { best possible, avoids read overflow on next attempt }
      end;

      if matchIndex <= dmsMinChain then Break;
      matchIndex := dmsChainTable[matchIndex and dmsChainMask];
      Dec(nbAttempts);
    end;
  end;

  Result := ml;
end;

{ ======================================================================
  Row hash
  ====================================================================== }

function ZSTD_row_nextIndex(tagRow: PByte; rowMask: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
var
  next: U32;
begin
  next := U32(tagRow^ - 1) and rowMask;
  if next = 0 then
    Inc(next, rowMask); { skip first position }
  tagRow^ := Byte(next);
  Result := next;
end;

procedure ZSTD_row_prefetch(hashTable: PU32; tagTable: PByte; relRow, rowLog: U32); {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  ZSTD_prefetchL1(hashTable + relRow);
  if rowLog >= 5 then
    ZSTD_prefetchL1(hashTable + relRow + 16);
  ZSTD_prefetchL1(tagTable + relRow);
  if rowLog = 6 then
    ZSTD_prefetchL1(tagTable + relRow + 32);
end;

procedure ZSTD_row_fillHashCache(ms: PZSTD_MatchState; base: PByte; rowLog, mls, idx: U32; iLimit: PByte);
var
  hashLog, maxElemsToPrefetch, lim, hash: U32;
begin
  hashLog := ms^.rowHashLog;
  if base + idx > iLimit then
    maxElemsToPrefetch := 0
  else
    maxElemsToPrefetch := U32(size_t(iLimit - (base + idx)) + 1);
  if maxElemsToPrefetch > ZSTD_ROW_HASH_CACHE_SIZE then
    lim := idx + ZSTD_ROW_HASH_CACHE_SIZE
  else
    lim := idx + maxElemsToPrefetch;
  while idx < lim do
  begin
    hash := U32(ZSTD_hashPtrSalted(base + idx, hashLog + ZSTD_ROW_HASH_TAG_BITS, mls, ms^.hashSalt));
    ZSTD_row_prefetch(ms^.hashTable, ms^.tagTable, (hash shr ZSTD_ROW_HASH_TAG_BITS) shl rowLog, rowLog);
    ms^.hashCache[idx and ZSTD_ROW_HASH_CACHE_MASK] := hash;
    Inc(idx);
  end;
end;

function ZSTD_row_nextCachedHash(cache: PU32; hashTable: PU32; tagTable: PByte; base: PByte; idx, hashLog, rowLog,
  mls: U32; hashSalt: UInt64): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
var
  newHash: U32;
begin
  newHash := U32(ZSTD_hashPtrSalted(base + idx + ZSTD_ROW_HASH_CACHE_SIZE, hashLog + ZSTD_ROW_HASH_TAG_BITS,
    mls, hashSalt));
  ZSTD_row_prefetch(hashTable, tagTable, (newHash shr ZSTD_ROW_HASH_TAG_BITS) shl rowLog, rowLog);
  Result := cache[idx and ZSTD_ROW_HASH_CACHE_MASK];
  cache[idx and ZSTD_ROW_HASH_CACHE_MASK] := newHash;
end;

procedure ZSTD_row_update_internalImpl(ms: PZSTD_MatchState; updateStartIdx, updateEndIdx, mls, rowLog,
  rowMask: U32; useCache: Boolean);
var
  hashTable, row: PU32;
  tagTable, base, tagRow: PByte;
  hashLog, hash, relRow, pos: U32;
begin
  hashTable := ms^.hashTable;
  tagTable := ms^.tagTable;
  hashLog := ms^.rowHashLog;
  base := ms^.window.base;
  while updateStartIdx < updateEndIdx do
  begin
    if useCache then
      hash := ZSTD_row_nextCachedHash(@ms^.hashCache[0], hashTable, tagTable, base, updateStartIdx, hashLog, rowLog,
        mls, ms^.hashSalt)
    else
      hash := U32(ZSTD_hashPtrSalted(base + updateStartIdx, hashLog + ZSTD_ROW_HASH_TAG_BITS, mls, ms^.hashSalt));
    relRow := (hash shr ZSTD_ROW_HASH_TAG_BITS) shl rowLog;
    row := hashTable + relRow;
    tagRow := tagTable + relRow;
    pos := ZSTD_row_nextIndex(tagRow, rowMask);
    tagRow[pos] := Byte(hash and ZSTD_ROW_HASH_TAG_MASK);
    row[pos] := updateStartIdx;
    Inc(updateStartIdx);
  end;
end;

procedure ZSTD_row_update_internal(ms: PZSTD_MatchState; ip: PByte; mls, rowLog, rowMask: U32; useCache: Boolean);
const
  kSkipThreshold = 384;
  kMaxMatchStartPositionsToUpdate = 96;
  kMaxMatchEndPositionsToUpdate = 32;
var
  idx, target, bound: U32;
  base: PByte;
begin
  idx := ms^.nextToUpdate;
  base := ms^.window.base;
  target := U32(size_t(ip - base));
  if useCache then
  begin
    { Only skip positions when using hash cache, i.e.
      if we are loading a dict, don't skip anything.
      If we decide to skip, then we only update a set number
      of positions at the beginning and end of the match. }
    if U32(target - idx) > kSkipThreshold then
    begin
      bound := idx + kMaxMatchStartPositionsToUpdate;
      ZSTD_row_update_internalImpl(ms, idx, bound, mls, rowLog, rowMask, useCache);
      idx := target - kMaxMatchEndPositionsToUpdate;
      ZSTD_row_fillHashCache(ms, base, rowLog, mls, idx, ip + 1);
    end;
  end;
  ZSTD_row_update_internalImpl(ms, idx, target, mls, rowLog, rowMask, useCache);
  ms^.nextToUpdate := target;
end;

procedure ZSTD_row_update(ms: PZSTD_MatchState; ip: PByte);
var
  rowLog, rowMask, mls: U32;
begin
  rowLog := BoundedU32(4, ms^.cParams.searchLog, 6);
  rowMask := (U32(1) shl rowLog) - 1;
  mls := ms^.cParams.minMatch;
  if mls > 6 then
    mls := 6;
  ZSTD_row_update_internal(ms, ip, mls, rowLog, rowMask, False);
end;

{ Returns a mask with bit i set when tagRow[(head + i) mod rowEntries] = tag. }
function ZSTD_row_getMatchMask(tagRow: PByte; tag: Byte; head, rowEntries: U32): UInt64;
const
  x01 = UInt64($0101010101010101);
  x80 = UInt64($8080808080808080);
  extractMagic = UInt64($0002040810204081); { (xFF / 0x7F) >> 8 }
var
  splatChar, chunk, matches: UInt64;
  i: Integer;
begin
  splatChar := UInt64(tag) * x01;
  matches := 0;
  i := Integer(rowEntries) - 8;
  repeat
    chunk := PUInt64(tagRow + i)^ xor splatChar;
    chunk := (((chunk or x80) - x01) or chunk) and x80;
    matches := matches shl 8;
    matches := matches or ((chunk * extractMagic) shr 56);
    Dec(i, 8);
  until i < 0;
  matches := not matches;
  if rowEntries = 16 then
  begin
    matches := matches and $FFFF;
    if head <> 0 then
      matches := ((matches shr head) or (matches shl (16 - head))) and $FFFF;
  end
  else if rowEntries = 32 then
  begin
    matches := matches and $FFFFFFFF;
    if head <> 0 then
      matches := ((matches shr head) or (matches shl (32 - head))) and $FFFFFFFF;
  end
  else
  begin
    if head <> 0 then
      matches := (matches shr head) or (matches shl (64 - head));
  end;
  Result := matches;
end;

function ZSTD_RowFindBestMatch(ms: PZSTD_MatchState; ip, iLimit: PByte; offsetPtr: PNativeUInt; mls: U32;
  dictMode: Integer; rowLog: U32): size_t;
var
  hashTable, row, dmsRow, dmsHashTable: PU32;
  tagTable, tagRow, dmsTagRow, dmsTagTable, base, dictBase, prefixStart, dictEnd, match, dmsBase, dmsEnd: PByte;
  hashLog, dictLimit, curr, maxDistance, lowestValid, withinMaxDistance, lowLimit, rowEntries, rowMask: U32;
  cappedSearchLog, nbAttempts, hash, dmsTag, dmsHash, dmsRelRow, relRow, tag, headGrouped, matchPos, matchIndex: U32;
  pos, dmsLowestIndex, dmsSize, dmsIndexDelta: U32;
  hashSalt, matches: UInt64;
  ml, currentMl, numMatches, currMatch: size_t;
  dms: PZSTD_MatchState;
  matchBuffer: array[0..ZSTD_ROW_HASH_MAX_ENTRIES - 1] of U32;
begin
  hashTable := ms^.hashTable;
  tagTable := ms^.tagTable;
  hashLog := ms^.rowHashLog;
  base := ms^.window.base;
  dictBase := ms^.window.dictBase;
  dictLimit := ms^.window.dictLimit;
  prefixStart := base + dictLimit;
  dictEnd := dictBase + dictLimit;
  curr := U32(size_t(ip - base));
  maxDistance := U32(1) shl ms^.cParams.windowLog;
  lowestValid := ms^.window.lowLimit;
  if U32(curr - lowestValid) > maxDistance then
    withinMaxDistance := curr - maxDistance
  else
    withinMaxDistance := lowestValid;
  if ms^.loadedDictEnd <> 0 then lowLimit := lowestValid else lowLimit := withinMaxDistance;
  rowEntries := U32(1) shl rowLog;
  rowMask := rowEntries - 1;
  cappedSearchLog := ms^.cParams.searchLog;
  if cappedSearchLog > rowLog then cappedSearchLog := rowLog; { nb of searches is capped at nb entries per row }
  hashSalt := ms^.hashSalt;
  nbAttempts := U32(1) shl cappedSearchLog;
  ml := 4 - 1;
  dms := ms^.dictMatchState;
  dmsTag := 0;
  dmsRow := nil;
  dmsTagRow := nil;

  if dictMode = ZSTD_dictMatchState then
  begin
    { Prefetch DMS rows }
    dmsHashTable := dms^.hashTable;
    dmsTagTable := dms^.tagTable;
    dmsHash := U32(ZSTD_hashPtr(ip, dms^.rowHashLog + ZSTD_ROW_HASH_TAG_BITS, mls));
    dmsRelRow := (dmsHash shr ZSTD_ROW_HASH_TAG_BITS) shl rowLog;
    dmsTag := dmsHash and ZSTD_ROW_HASH_TAG_MASK;
    dmsTagRow := dmsTagTable + dmsRelRow;
    dmsRow := dmsHashTable + dmsRelRow;
  end;

  { Update the hashTable and tagTable up to (but not including) ip }
  if ms^.lazySkipping = 0 then
  begin
    ZSTD_row_update_internal(ms, ip, mls, rowLog, rowMask, True);
    hash := ZSTD_row_nextCachedHash(@ms^.hashCache[0], hashTable, tagTable, base, curr, hashLog, rowLog, mls,
      hashSalt);
  end
  else
  begin
    { Stop inserting every position when in the lazy skipping mode.
      The hash cache is also not kept up to date in this mode. }
    hash := U32(ZSTD_hashPtrSalted(ip, hashLog + ZSTD_ROW_HASH_TAG_BITS, mls, hashSalt));
    ms^.nextToUpdate := curr;
  end;
  ms^.hashSaltEntropy := ms^.hashSaltEntropy + hash;

  { Get the hash for ip, compute the appropriate row }
  relRow := (hash shr ZSTD_ROW_HASH_TAG_BITS) shl rowLog;
  tag := hash and ZSTD_ROW_HASH_TAG_MASK;
  row := hashTable + relRow;
  tagRow := tagTable + relRow;
  headGrouped := tagRow^ and rowMask;
  numMatches := 0;
  currMatch := 0;
  matches := ZSTD_row_getMatchMask(tagRow, Byte(tag), headGrouped, rowEntries);

  { Cycle through the matches and prefetch }
  while (matches > 0) and (nbAttempts > 0) do
  begin
    matchPos := (headGrouped + ZSTD_countTrailingZeros64(matches)) and rowMask;
    matchIndex := row[matchPos];
    matches := matches and (matches - 1);
    if matchPos = 0 then
      Continue;
    if matchIndex < lowLimit then
      Break;
    matchBuffer[numMatches] := matchIndex;
    Inc(numMatches);
    Dec(nbAttempts);
  end;

  { Speed opt: insert current byte into hashtable too. This allows us to avoid one iteration of the loop
    in ZSTD_row_update_internal() at the next search. }
  pos := ZSTD_row_nextIndex(tagRow, rowMask);
  tagRow[pos] := Byte(tag);
  row[pos] := ms^.nextToUpdate;
  Inc(ms^.nextToUpdate);

  { Return the longest match }
  while currMatch < numMatches do
  begin
    matchIndex := matchBuffer[currMatch];
    currentMl := 0;
    if (dictMode <> ZSTD_extDict) or (matchIndex >= dictLimit) then
    begin
      match := base + matchIndex;
      if MEM_read32(match + ml - 3) = MEM_read32(ip + ml - 3) then { potentially better }
        currentMl := ZSTD_count(ip, match, iLimit);
    end
    else
    begin
      match := dictBase + matchIndex;
      if MEM_read32(match) = MEM_read32(ip) then { assumption : matchIndex <= dictLimit-4 (by table construction) }
        currentMl := ZSTD_count_2segments(ip + 4, match + 4, iLimit, dictEnd, prefixStart) + 4;
    end;

    { Save best solution }
    if currentMl > ml then
    begin
      ml := currentMl;
      offsetPtr^ := (curr - matchIndex) + ZSTD_REP_NUM;
      if ip + currentMl = iLimit then Break; { best possible, avoids read overflow on next attempt }
    end;
    Inc(currMatch);
  end;

  if dictMode = ZSTD_dictMatchState then
  begin
    dmsLowestIndex := dms^.window.dictLimit;
    dmsBase := dms^.window.base;
    dmsEnd := dms^.window.nextSrc;
    dmsSize := U32(size_t(dmsEnd - dmsBase));
    dmsIndexDelta := dictLimit - dmsSize;

    headGrouped := dmsTagRow^ and rowMask;
    numMatches := 0;
    currMatch := 0;
    matches := ZSTD_row_getMatchMask(dmsTagRow, Byte(dmsTag), headGrouped, rowEntries);

    while (matches > 0) and (nbAttempts > 0) do
    begin
      matchPos := (headGrouped + ZSTD_countTrailingZeros64(matches)) and rowMask;
      matchIndex := dmsRow[matchPos];
      matches := matches and (matches - 1);
      if matchPos = 0 then
        Continue;
      if matchIndex < dmsLowestIndex then
        Break;
      matchBuffer[numMatches] := matchIndex;
      Inc(numMatches);
      Dec(nbAttempts);
    end;

    { Return the longest match }
    while currMatch < numMatches do
    begin
      matchIndex := matchBuffer[currMatch];
      currentMl := 0;
      match := dmsBase + matchIndex;
      if MEM_read32(match) = MEM_read32(ip) then
        currentMl := ZSTD_count_2segments(ip + 4, match + 4, iLimit, dmsEnd, prefixStart) + 4;

      if currentMl > ml then
      begin
        ml := currentMl;
        offsetPtr^ := (curr - (matchIndex + dmsIndexDelta)) + ZSTD_REP_NUM;
        if ip + currentMl = iLimit then Break;
      end;
      Inc(currMatch);
    end;
  end;
  Result := ml;
end;

{ ======================================================================
  Lazy parser
  ====================================================================== }

function ZSTD_searchMax(ms: PZSTD_MatchState; ip, iend: PByte; offsetPtr: PNativeUInt; mls, rowLog: U32;
  searchMethod, dictMode: Integer): size_t; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  case searchMethod of
    search_hashChain: Result := ZSTD_HcFindBestMatch(ms, ip, iend, offsetPtr, mls, dictMode);
    search_binaryTree: Result := ZSTD_BtFindBestMatch(ms, ip, iend, offsetPtr, mls, dictMode);
  else
    Result := ZSTD_RowFindBestMatch(ms, ip, iend, offsetPtr, mls, dictMode, rowLog);
  end;
end;

function ZSTD_compressBlock_lazy_generic(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer;
  srcSize: size_t; searchMethod: Integer; depth: U32; dictMode: Integer): size_t;
label
  _storeSequence;
var
  istart, ip, anchor, iend, ilimit, base, prefixLowest, dictBase, dictLowest, dictEnd: PByte;
  start, repMatch, repMatchEnd, match, mStart, repEnd2: PByte;
  prefixLowestIndex, mls, rowLog, offset_1, offset_2, offsetSaved1, offsetSaved2: U32;
  dictLowestIndex, dictIndexDelta, dictAndPrefixLength, curr, windowLow, maxRep, repIndex, matchIndex, current2: U32;
  isDxS: Boolean;
  dms: PZSTD_MatchState;
  matchLength, offBase, offbaseFound, ml2, step, mlRep, ofbCandidate, litLength: size_t;
  gain1, gain2: Integer;
begin
  istart := src;
  ip := istart;
  anchor := istart;
  iend := istart + srcSize;
  if searchMethod = search_rowHash then
    ilimit := iend - 8 - ZSTD_ROW_HASH_CACHE_SIZE
  else
    ilimit := iend - 8;
  base := ms^.window.base;
  prefixLowestIndex := ms^.window.dictLimit;
  prefixLowest := base + prefixLowestIndex;
  mls := BoundedU32(4, ms^.cParams.minMatch, 6);
  rowLog := BoundedU32(4, ms^.cParams.searchLog, 6);
  offset_1 := rep[0];
  offset_2 := rep[1];
  offsetSaved1 := 0;
  offsetSaved2 := 0;
  isDxS := dictMode = ZSTD_dictMatchState;
  dms := ms^.dictMatchState;
  if isDxS then
  begin
    dictLowestIndex := dms^.window.dictLimit;
    dictBase := dms^.window.base;
    dictLowest := dictBase + dictLowestIndex;
    dictEnd := dms^.window.nextSrc;
    dictIndexDelta := prefixLowestIndex - U32(size_t(dictEnd - dictBase));
    dictAndPrefixLength := U32(size_t((ip - prefixLowest) + (dictEnd - dictLowest)));
  end
  else
  begin
    dictBase := nil;
    dictLowest := nil;
    dictEnd := nil;
    dictIndexDelta := 0;
    dictAndPrefixLength := U32(size_t(ip - prefixLowest));
  end;

  if dictAndPrefixLength = 0 then
    Inc(ip);
  if dictMode = ZSTD_noDict then
  begin
    curr := U32(size_t(ip - base));
    windowLow := ZSTD_getLowestPrefixIndex(ms, curr, ms^.cParams.windowLog);
    maxRep := curr - windowLow;
    if offset_2 > maxRep then begin offsetSaved2 := offset_2; offset_2 := 0; end;
    if offset_1 > maxRep then begin offsetSaved1 := offset_1; offset_1 := 0; end;
  end;

  { Reset the lazy skipping state }
  ms^.lazySkipping := 0;

  if searchMethod = search_rowHash then
    ZSTD_row_fillHashCache(ms, base, rowLog, mls, ms^.nextToUpdate, ilimit);

  { Match Loop }
  while ip < ilimit do
  begin
    matchLength := 0;
    offBase := OFFBASE_REPCODE1;
    start := ip + 1;

    { check repCode }
    if isDxS then
    begin
      repIndex := U32(size_t(ip - base)) + 1 - offset_1;
      if repIndex < prefixLowestIndex then
        repMatch := dictBase + U32(repIndex - dictIndexDelta)
      else
        repMatch := base + repIndex;
      if ZSTD_index_overlap_check(prefixLowestIndex, repIndex) and (MEM_read32(repMatch) = MEM_read32(ip + 1)) then
      begin
        if repIndex < prefixLowestIndex then repMatchEnd := dictEnd else repMatchEnd := iend;
        matchLength := ZSTD_count_2segments(ip + 1 + 4, repMatch + 4, iend, repMatchEnd, prefixLowest) + 4;
        if depth = 0 then goto _storeSequence;
      end;
    end;
    if (dictMode = ZSTD_noDict) and (offset_1 > 0) and (MEM_read32(ip + 1 - offset_1) = MEM_read32(ip + 1)) then
    begin
      matchLength := ZSTD_count(ip + 1 + 4, ip + 1 + 4 - offset_1, iend) + 4;
      if depth = 0 then goto _storeSequence;
    end;

    { first search (depth 0) }
    offbaseFound := 999999999;
    ml2 := ZSTD_searchMax(ms, ip, iend, @offbaseFound, mls, rowLog, searchMethod, dictMode);
    if ml2 > matchLength then
    begin
      matchLength := ml2;
      start := ip;
      offBase := offbaseFound;
    end;

    if matchLength < 4 then
    begin
      step := (size_t(ip - anchor) shr kSearchStrength) + 1; { jump faster over incompressible sections }
      Inc(ip, step);
      { Enter the lazy skipping mode once we are skipping more than 8 bytes at a time.
        In this mode we stop inserting every position into our tables, and only insert
        positions that we search, which is one in step positions. }
      ms^.lazySkipping := Ord(step > kLazySkippingStep);
      Continue;
    end;

    { let's try to find a better solution }
    if depth >= 1 then
      while ip < ilimit do
      begin
        Inc(ip);
        if (dictMode = ZSTD_noDict) and (offBase <> 0) and (offset_1 > 0) and
           (MEM_read32(ip) = MEM_read32(ip - offset_1)) then
        begin
          mlRep := ZSTD_count(ip + 4, ip + 4 - offset_1, iend) + 4;
          gain2 := Integer(mlRep * 3);
          gain1 := Integer(matchLength * 3 - ZSTD_highbit32(U32(offBase)) + 1);
          if (mlRep >= 4) and (gain2 > gain1) then
          begin
            matchLength := mlRep; offBase := OFFBASE_REPCODE1; start := ip;
          end;
        end;
        if isDxS then
        begin
          repIndex := U32(size_t(ip - base)) - offset_1;
          if repIndex < prefixLowestIndex then
            repMatch := dictBase + U32(repIndex - dictIndexDelta)
          else
            repMatch := base + repIndex;
          if ZSTD_index_overlap_check(prefixLowestIndex, repIndex) and (MEM_read32(repMatch) = MEM_read32(ip)) then
          begin
            if repIndex < prefixLowestIndex then repMatchEnd := dictEnd else repMatchEnd := iend;
            mlRep := ZSTD_count_2segments(ip + 4, repMatch + 4, iend, repMatchEnd, prefixLowest) + 4;
            gain2 := Integer(mlRep * 3);
            gain1 := Integer(matchLength * 3 - ZSTD_highbit32(U32(offBase)) + 1);
            if (mlRep >= 4) and (gain2 > gain1) then
            begin
              matchLength := mlRep; offBase := OFFBASE_REPCODE1; start := ip;
            end;
          end;
        end;
        ofbCandidate := 999999999;
        ml2 := ZSTD_searchMax(ms, ip, iend, @ofbCandidate, mls, rowLog, searchMethod, dictMode);
        gain2 := Integer(ml2 * 4 - ZSTD_highbit32(U32(ofbCandidate))); { raw approx }
        gain1 := Integer(matchLength * 4 - ZSTD_highbit32(U32(offBase)) + 4);
        if (ml2 >= 4) and (gain2 > gain1) then
        begin
          matchLength := ml2; offBase := ofbCandidate; start := ip;
          Continue; { search a better one }
        end;

        { let's find an even better one }
        if (depth = 2) and (ip < ilimit) then
        begin
          Inc(ip);
          if (dictMode = ZSTD_noDict) and (offBase <> 0) and (offset_1 > 0) and
             (MEM_read32(ip) = MEM_read32(ip - offset_1)) then
          begin
            mlRep := ZSTD_count(ip + 4, ip + 4 - offset_1, iend) + 4;
            gain2 := Integer(mlRep * 4);
            gain1 := Integer(matchLength * 4 - ZSTD_highbit32(U32(offBase)) + 1);
            if (mlRep >= 4) and (gain2 > gain1) then
            begin
              matchLength := mlRep; offBase := OFFBASE_REPCODE1; start := ip;
            end;
          end;
          if isDxS then
          begin
            repIndex := U32(size_t(ip - base)) - offset_1;
            if repIndex < prefixLowestIndex then
              repMatch := dictBase + U32(repIndex - dictIndexDelta)
            else
              repMatch := base + repIndex;
            if ZSTD_index_overlap_check(prefixLowestIndex, repIndex) and (MEM_read32(repMatch) = MEM_read32(ip)) then
            begin
              if repIndex < prefixLowestIndex then repMatchEnd := dictEnd else repMatchEnd := iend;
              mlRep := ZSTD_count_2segments(ip + 4, repMatch + 4, iend, repMatchEnd, prefixLowest) + 4;
              gain2 := Integer(mlRep * 4);
              gain1 := Integer(matchLength * 4 - ZSTD_highbit32(U32(offBase)) + 1);
              if (mlRep >= 4) and (gain2 > gain1) then
              begin
                matchLength := mlRep; offBase := OFFBASE_REPCODE1; start := ip;
              end;
            end;
          end;
          ofbCandidate := 999999999;
          ml2 := ZSTD_searchMax(ms, ip, iend, @ofbCandidate, mls, rowLog, searchMethod, dictMode);
          gain2 := Integer(ml2 * 4 - ZSTD_highbit32(U32(ofbCandidate))); { raw approx }
          gain1 := Integer(matchLength * 4 - ZSTD_highbit32(U32(offBase)) + 7);
          if (ml2 >= 4) and (gain2 > gain1) then
          begin
            matchLength := ml2; offBase := ofbCandidate; start := ip;
            Continue;
          end;
        end;
        Break; { nothing found : store previous solution }
      end;

    { NOTE:
      Pay attention that `start[-value]` can lead to strange undefined behavior
      notably if `value` is unsigned, resulting in a large positive `-value`. }
    { catch up }
    if offBase > ZSTD_REP_NUM then
    begin
      if dictMode = ZSTD_noDict then
        while (start > anchor) and (start - (offBase - ZSTD_REP_NUM) > prefixLowest) and
              (start[-1] = (start - (offBase - ZSTD_REP_NUM))[-1]) do { only search for offset within prefix }
        begin
          Dec(start);
          Inc(matchLength);
        end;
      if isDxS then
      begin
        matchIndex := U32(size_t(start - base) - (offBase - ZSTD_REP_NUM));
        if matchIndex < prefixLowestIndex then
        begin
          match := dictBase + matchIndex - dictIndexDelta;
          mStart := dictLowest;
        end
        else
        begin
          match := base + matchIndex;
          mStart := prefixLowest;
        end;
        while (start > anchor) and (match > mStart) and (start[-1] = match[-1]) do
        begin
          Dec(start); Dec(match); Inc(matchLength);
        end; { catch up }
      end;
      offset_2 := offset_1;
      offset_1 := U32(offBase - ZSTD_REP_NUM);
    end;

    { store sequence }
_storeSequence:
    litLength := size_t(start - anchor);
    ZSTD_storeSeq(seqStore, litLength, anchor, iend, U32(offBase), matchLength);
    ip := start + matchLength;
    anchor := ip;
    if ms^.lazySkipping <> 0 then
    begin
      { We've found a match, disable lazy skipping mode, and refill the hash cache. }
      if searchMethod = search_rowHash then
        ZSTD_row_fillHashCache(ms, base, rowLog, mls, ms^.nextToUpdate, ilimit);
      ms^.lazySkipping := 0;
    end;

    { check immediate repcode }
    if isDxS then
    begin
      while ip <= ilimit do
      begin
        current2 := U32(size_t(ip - base));
        repIndex := current2 - offset_2;
        if repIndex < prefixLowestIndex then
          repMatch := dictBase - dictIndexDelta + repIndex
        else
          repMatch := base + repIndex;
        if ZSTD_index_overlap_check(prefixLowestIndex, repIndex) and (MEM_read32(repMatch) = MEM_read32(ip)) then
        begin
          if repIndex < prefixLowestIndex then repEnd2 := dictEnd else repEnd2 := iend;
          matchLength := ZSTD_count_2segments(ip + 4, repMatch + 4, iend, repEnd2, prefixLowest) + 4;
          offBase := offset_2; offset_2 := offset_1; offset_1 := U32(offBase); { swap offset_2 <=> offset_1 }
          ZSTD_storeSeq(seqStore, 0, anchor, iend, OFFBASE_REPCODE1, matchLength);
          Inc(ip, matchLength);
          anchor := ip;
          Continue;
        end;
        Break;
      end;
    end;

    if dictMode = ZSTD_noDict then
      while (ip <= ilimit) and (offset_2 > 0) and (MEM_read32(ip) = MEM_read32(ip - offset_2)) do
      begin
        { store sequence }
        matchLength := ZSTD_count(ip + 4, ip + 4 - offset_2, iend) + 4;
        offBase := offset_2; offset_2 := offset_1; offset_1 := U32(offBase); { swap repcodes }
        ZSTD_storeSeq(seqStore, 0, anchor, iend, OFFBASE_REPCODE1, matchLength);
        Inc(ip, matchLength);
        anchor := ip;
      end;
  end;

  { If offset_1 started invalid (offsetSaved1 != 0) and became valid (offset_1 != 0),
    rotate saved offsets. See comment in ZSTD_compressBlock_fast_noDict for more context. }
  if (offsetSaved1 <> 0) and (offset_1 <> 0) then
    offsetSaved2 := offsetSaved1;

  { save reps for next block }
  if offset_1 <> 0 then rep[0] := offset_1 else rep[0] := offsetSaved1;
  if offset_2 <> 0 then rep[1] := offset_2 else rep[1] := offsetSaved2;

  { Return the last literals size }
  Result := size_t(iend - anchor);
end;

function ZSTD_compressBlock_lazy_extDict_generic(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t; searchMethod: Integer; depth: U32): size_t;
label
  _storeSequence;
var
  istart, ip, anchor, iend, ilimit, base, prefixStart, dictBase, dictEnd, dictStart: PByte;
  start, repBase, repMatch, repEnd, match, mStart: PByte;
  dictLimit, windowLog, mls, rowLog, offset_1, offset_2, curr, windowLow, repIndex, matchIndex, repCurrent: U32;
  matchLength, offBase, ofbCandidate, ml2, step, repLength, litLength: size_t;
  gain1, gain2: Integer;
begin
  istart := src;
  ip := istart;
  anchor := istart;
  iend := istart + srcSize;
  if searchMethod = search_rowHash then
    ilimit := iend - 8 - ZSTD_ROW_HASH_CACHE_SIZE
  else
    ilimit := iend - 8;
  base := ms^.window.base;
  dictLimit := ms^.window.dictLimit;
  prefixStart := base + dictLimit;
  dictBase := ms^.window.dictBase;
  dictEnd := dictBase + dictLimit;
  dictStart := dictBase + ms^.window.lowLimit;
  windowLog := ms^.cParams.windowLog;
  mls := BoundedU32(4, ms^.cParams.minMatch, 6);
  rowLog := BoundedU32(4, ms^.cParams.searchLog, 6);
  offset_1 := rep[0];
  offset_2 := rep[1];

  { Reset the lazy skipping state }
  ms^.lazySkipping := 0;

  { init }
  if ip = prefixStart then
    Inc(ip);
  if searchMethod = search_rowHash then
    ZSTD_row_fillHashCache(ms, base, rowLog, mls, ms^.nextToUpdate, ilimit);

  { Match Loop }
  while ip < ilimit do
  begin
    matchLength := 0;
    offBase := OFFBASE_REPCODE1;
    start := ip + 1;
    curr := U32(size_t(ip - base));

    { check repCode }
    windowLow := ZSTD_getLowestMatchIndex(ms, curr + 1, windowLog);
    repIndex := U32(curr + 1 - offset_1);
    if repIndex < dictLimit then repBase := dictBase else repBase := base;
    repMatch := repBase + repIndex;
    if ZSTD_index_overlap_check(dictLimit, repIndex) and (offset_1 <= U32(curr + 1 - windowLow)) then
      if MEM_read32(ip + 1) = MEM_read32(repMatch) then
      begin
        { repcode detected we should take it }
        if repIndex < dictLimit then repEnd := dictEnd else repEnd := iend;
        matchLength := ZSTD_count_2segments(ip + 1 + 4, repMatch + 4, iend, repEnd, prefixStart) + 4;
        if depth = 0 then goto _storeSequence;
      end;

    { first search (depth 0) }
    ofbCandidate := 999999999;
    ml2 := ZSTD_searchMax(ms, ip, iend, @ofbCandidate, mls, rowLog, searchMethod, ZSTD_extDict);
    if ml2 > matchLength then
    begin
      matchLength := ml2;
      start := ip;
      offBase := ofbCandidate;
    end;

    if matchLength < 4 then
    begin
      step := size_t(ip - anchor) shr kSearchStrength;
      Inc(ip, step + 1); { jump faster over incompressible sections }
      { Enter the lazy skipping mode once we are skipping more than 8 bytes at a time. }
      ms^.lazySkipping := Ord(step > kLazySkippingStep);
      Continue;
    end;

    { let's try to find a better solution }
    if depth >= 1 then
      while ip < ilimit do
      begin
        Inc(ip);
        Inc(curr);
        { check repCode }
        if offBase <> 0 then
        begin
          windowLow := ZSTD_getLowestMatchIndex(ms, curr, windowLog);
          repIndex := U32(curr - offset_1);
          if repIndex < dictLimit then repBase := dictBase else repBase := base;
          repMatch := repBase + repIndex;
          if ZSTD_index_overlap_check(dictLimit, repIndex) and (offset_1 <= U32(curr - windowLow)) then
            if MEM_read32(ip) = MEM_read32(repMatch) then
            begin
              { repcode detected }
              if repIndex < dictLimit then repEnd := dictEnd else repEnd := iend;
              repLength := ZSTD_count_2segments(ip + 4, repMatch + 4, iend, repEnd, prefixStart) + 4;
              gain2 := Integer(repLength * 3);
              gain1 := Integer(matchLength * 3 - ZSTD_highbit32(U32(offBase)) + 1);
              if (repLength >= 4) and (gain2 > gain1) then
              begin
                matchLength := repLength; offBase := OFFBASE_REPCODE1; start := ip;
              end;
            end;
        end;

        { search match, depth 1 }
        ofbCandidate := 999999999;
        ml2 := ZSTD_searchMax(ms, ip, iend, @ofbCandidate, mls, rowLog, searchMethod, ZSTD_extDict);
        gain2 := Integer(ml2 * 4 - ZSTD_highbit32(U32(ofbCandidate))); { raw approx }
        gain1 := Integer(matchLength * 4 - ZSTD_highbit32(U32(offBase)) + 4);
        if (ml2 >= 4) and (gain2 > gain1) then
        begin
          matchLength := ml2; offBase := ofbCandidate; start := ip;
          Continue; { search a better one }
        end;

        { let's find an even better one }
        if (depth = 2) and (ip < ilimit) then
        begin
          Inc(ip);
          Inc(curr);
          { check repCode }
          if offBase <> 0 then
          begin
            windowLow := ZSTD_getLowestMatchIndex(ms, curr, windowLog);
            repIndex := U32(curr - offset_1);
            if repIndex < dictLimit then repBase := dictBase else repBase := base;
            repMatch := repBase + repIndex;
            if ZSTD_index_overlap_check(dictLimit, repIndex) and (offset_1 <= U32(curr - windowLow)) then
              if MEM_read32(ip) = MEM_read32(repMatch) then
              begin
                { repcode detected }
                if repIndex < dictLimit then repEnd := dictEnd else repEnd := iend;
                repLength := ZSTD_count_2segments(ip + 4, repMatch + 4, iend, repEnd, prefixStart) + 4;
                gain2 := Integer(repLength * 4);
                gain1 := Integer(matchLength * 4 - ZSTD_highbit32(U32(offBase)) + 1);
                if (repLength >= 4) and (gain2 > gain1) then
                begin
                  matchLength := repLength; offBase := OFFBASE_REPCODE1; start := ip;
                end;
              end;
          end;

          { search match, depth 2 }
          ofbCandidate := 999999999;
          ml2 := ZSTD_searchMax(ms, ip, iend, @ofbCandidate, mls, rowLog, searchMethod, ZSTD_extDict);
          gain2 := Integer(ml2 * 4 - ZSTD_highbit32(U32(ofbCandidate))); { raw approx }
          gain1 := Integer(matchLength * 4 - ZSTD_highbit32(U32(offBase)) + 7);
          if (ml2 >= 4) and (gain2 > gain1) then
          begin
            matchLength := ml2; offBase := ofbCandidate; start := ip;
            Continue;
          end;
        end;
        Break; { nothing found : store previous solution }
      end;

    { catch up }
    if offBase > ZSTD_REP_NUM then
    begin
      matchIndex := U32(size_t(start - base) - (offBase - ZSTD_REP_NUM));
      if matchIndex < dictLimit then
      begin
        match := dictBase + matchIndex;
        mStart := dictStart;
      end
      else
      begin
        match := base + matchIndex;
        mStart := prefixStart;
      end;
      while (start > anchor) and (match > mStart) and (start[-1] = match[-1]) do
      begin
        Dec(start); Dec(match); Inc(matchLength);
      end; { catch up }
      offset_2 := offset_1;
      offset_1 := U32(offBase - ZSTD_REP_NUM);
    end;

    { store sequence }
_storeSequence:
    litLength := size_t(start - anchor);
    ZSTD_storeSeq(seqStore, litLength, anchor, iend, U32(offBase), matchLength);
    ip := start + matchLength;
    anchor := ip;
    if ms^.lazySkipping <> 0 then
    begin
      { We've found a match, disable lazy skipping mode, and refill the hash cache. }
      if searchMethod = search_rowHash then
        ZSTD_row_fillHashCache(ms, base, rowLog, mls, ms^.nextToUpdate, ilimit);
      ms^.lazySkipping := 0;
    end;

    { check immediate repcode }
    while ip <= ilimit do
    begin
      repCurrent := U32(size_t(ip - base));
      windowLow := ZSTD_getLowestMatchIndex(ms, repCurrent, windowLog);
      repIndex := repCurrent - offset_2;
      if repIndex < dictLimit then repBase := dictBase else repBase := base;
      repMatch := repBase + repIndex;
      if ZSTD_index_overlap_check(dictLimit, repIndex) and (offset_2 <= U32(repCurrent - windowLow)) and
         (MEM_read32(ip) = MEM_read32(repMatch)) then
      begin
        { repcode detected we should take it }
        if repIndex < dictLimit then repEnd := dictEnd else repEnd := iend;
        matchLength := ZSTD_count_2segments(ip + 4, repMatch + 4, iend, repEnd, prefixStart) + 4;
        offBase := offset_2; offset_2 := offset_1; offset_1 := U32(offBase); { swap offset history }
        ZSTD_storeSeq(seqStore, 0, anchor, iend, OFFBASE_REPCODE1, matchLength);
        Inc(ip, matchLength);
        anchor := ip;
        Continue; { faster when present ... (?) }
      end;
      Break;
    end;
  end;

  { Save reps for next block }
  rep[0] := offset_1;
  rep[1] := offset_2;

  { Return the last literals size }
  Result := size_t(iend - anchor);
end;

{ ---- exported block compressors ---- }

function ZSTD_compressBlock_greedy(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_generic(ms, seqStore, rep, src, srcSize, search_hashChain, 0, ZSTD_noDict); end;
function ZSTD_compressBlock_greedy_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_generic(ms, seqStore, rep, src, srcSize, search_hashChain, 0, ZSTD_dictMatchState); end;
function ZSTD_compressBlock_greedy_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_extDict_generic(ms, seqStore, rep, src, srcSize, search_hashChain, 0); end;
function ZSTD_compressBlock_greedy_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_generic(ms, seqStore, rep, src, srcSize, search_rowHash, 0, ZSTD_noDict); end;
function ZSTD_compressBlock_greedy_dictMatchState_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_generic(ms, seqStore, rep, src, srcSize, search_rowHash, 0, ZSTD_dictMatchState); end;
function ZSTD_compressBlock_greedy_extDict_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_extDict_generic(ms, seqStore, rep, src, srcSize, search_rowHash, 0); end;

function ZSTD_compressBlock_lazy(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_generic(ms, seqStore, rep, src, srcSize, search_hashChain, 1, ZSTD_noDict); end;
function ZSTD_compressBlock_lazy_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_generic(ms, seqStore, rep, src, srcSize, search_hashChain, 1, ZSTD_dictMatchState); end;
function ZSTD_compressBlock_lazy_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_extDict_generic(ms, seqStore, rep, src, srcSize, search_hashChain, 1); end;
function ZSTD_compressBlock_lazy_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_generic(ms, seqStore, rep, src, srcSize, search_rowHash, 1, ZSTD_noDict); end;
function ZSTD_compressBlock_lazy_dictMatchState_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_generic(ms, seqStore, rep, src, srcSize, search_rowHash, 1, ZSTD_dictMatchState); end;
function ZSTD_compressBlock_lazy_extDict_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_extDict_generic(ms, seqStore, rep, src, srcSize, search_rowHash, 1); end;

function ZSTD_compressBlock_lazy2(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_generic(ms, seqStore, rep, src, srcSize, search_hashChain, 2, ZSTD_noDict); end;
function ZSTD_compressBlock_lazy2_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_generic(ms, seqStore, rep, src, srcSize, search_hashChain, 2, ZSTD_dictMatchState); end;
function ZSTD_compressBlock_lazy2_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_extDict_generic(ms, seqStore, rep, src, srcSize, search_hashChain, 2); end;
function ZSTD_compressBlock_lazy2_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_generic(ms, seqStore, rep, src, srcSize, search_rowHash, 2, ZSTD_noDict); end;
function ZSTD_compressBlock_lazy2_dictMatchState_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_generic(ms, seqStore, rep, src, srcSize, search_rowHash, 2, ZSTD_dictMatchState); end;
function ZSTD_compressBlock_lazy2_extDict_row(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_extDict_generic(ms, seqStore, rep, src, srcSize, search_rowHash, 2); end;

function ZSTD_compressBlock_btlazy2(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_generic(ms, seqStore, rep, src, srcSize, search_binaryTree, 2, ZSTD_noDict); end;
function ZSTD_compressBlock_btlazy2_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_generic(ms, seqStore, rep, src, srcSize, search_binaryTree, 2, ZSTD_dictMatchState); end;
function ZSTD_compressBlock_btlazy2_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32; src: Pointer; srcSize: size_t): size_t;
begin Result := ZSTD_compressBlock_lazy_extDict_generic(ms, seqStore, rep, src, srcSize, search_binaryTree, 2); end;

end.
