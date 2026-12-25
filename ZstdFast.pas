{ ZstdFast.pas - Pure Pascal port of zstd 1.5.7 lib/compress/zstd_fast.c
  (strategy ZSTD_fast: levels 1-2 and all negative levels)

  Copyright (c) Meta Platforms, Inc. and affiliates (original C code, BSD).
  Pascal translation for Delphi (XE2+) and Free Pascal (Delphi mode). }
unit ZstdFast;

{$I ZstdDefines.inc}

interface

uses
  ZstdCommon, ZstdCompressInternal;

procedure ZSTD_fillHashTable(ms: PZSTD_MatchState; pEnd: Pointer; dtlm, tfp: Integer);

function ZSTD_compressBlock_fast(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_fast_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_fast_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t): size_t;

implementation

procedure ZSTD_fillHashTableForCDict(ms: PZSTD_MatchState; pEnd: Pointer; dtlm: Integer);
var
  hashTable: PU32;
  hBits, mls, curr, p: U32;
  base, ip, iend: PByte;
  hashAndTag: size_t;
const
  fastHashFillStep = 3;
begin
  hashTable := ms^.hashTable;
  hBits := ms^.cParams.hashLog + ZSTD_SHORT_CACHE_TAG_BITS;
  mls := ms^.cParams.minMatch;
  base := ms^.window.base;
  ip := base + ms^.nextToUpdate;
  iend := PByte(pEnd) - HASH_READ_SIZE;
  while ip + fastHashFillStep < iend + 2 do
  begin
    curr := U32(size_t(ip - base));
    hashAndTag := ZSTD_hashPtr(ip, hBits, mls);
    ZSTD_writeTaggedIndex(hashTable, hashAndTag, curr);
    if dtlm <> ZSTD_dtlm_fast then
      for p := 1 to fastHashFillStep - 1 do
      begin
        hashAndTag := ZSTD_hashPtr(ip + p, hBits, mls);
        if hashTable[hashAndTag shr ZSTD_SHORT_CACHE_TAG_BITS] = 0 then
          ZSTD_writeTaggedIndex(hashTable, hashAndTag, curr + p);
      end;
    Inc(ip, fastHashFillStep);
  end;
end;

procedure ZSTD_fillHashTableForCCtx(ms: PZSTD_MatchState; pEnd: Pointer; dtlm: Integer);
var
  hashTable: PU32;
  hBits, mls, curr, p: U32;
  base, ip, iend: PByte;
  hash: size_t;
const
  fastHashFillStep = 3;
begin
  hashTable := ms^.hashTable;
  hBits := ms^.cParams.hashLog;
  mls := ms^.cParams.minMatch;
  base := ms^.window.base;
  ip := base + ms^.nextToUpdate;
  iend := PByte(pEnd) - HASH_READ_SIZE;
  while ip + fastHashFillStep < iend + 2 do
  begin
    curr := U32(size_t(ip - base));
    hashTable[ZSTD_hashPtr(ip, hBits, mls)] := curr;
    if dtlm <> ZSTD_dtlm_fast then
      for p := 1 to fastHashFillStep - 1 do
      begin
        hash := ZSTD_hashPtr(ip + p, hBits, mls);
        if hashTable[hash] = 0 then
          hashTable[hash] := curr + p;
      end;
    Inc(ip, fastHashFillStep);
  end;
end;

procedure ZSTD_fillHashTable(ms: PZSTD_MatchState; pEnd: Pointer; dtlm, tfp: Integer);
begin
  if tfp = ZSTD_tfp_forCDict then
    ZSTD_fillHashTableForCDict(ms, pEnd, dtlm)
  else
    ZSTD_fillHashTableForCCtx(ms, pEnd, dtlm);
end;

function FastMLS(minMatch: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if (minMatch >= 5) and (minMatch <= 7) then
    Result := minMatch
  else
    Result := 4;
end;

{ ---------------------------------------------------------------------- }

function ZSTD_compressBlock_fast_noDict_generic(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t; mls: U32): size_t;
label
  _start, _cleanup, _offset, _match;
const
  kStepIncr = 1 shl (kSearchStrength - 1);
var
  hashTable: PU32;
  hlog, endIndex, prefixStartIndex, current0, rep_offset1, rep_offset2: U32;
  offsetSaved1, offsetSaved2, matchIdx, offcode, rval, curr, windowLow, maxRep, tmpOff: U32;
  stepSize, hash0, hash1, mLength, step, rLength: size_t;
  base, istart, prefixStart, iend, ilimit, anchor, ip0, ip1, ip2, ip3, match0, nextStep: PByte;
begin
  hashTable := ms^.hashTable;
  hlog := ms^.cParams.hashLog;
  stepSize := ms^.cParams.targetLength + Ord(ms^.cParams.targetLength = 0) + 1;
  base := ms^.window.base;
  istart := src;
  endIndex := U32(size_t(istart - base) + srcSize);
  prefixStartIndex := ZSTD_getLowestPrefixIndex(ms, endIndex, ms^.cParams.windowLog);
  prefixStart := base + prefixStartIndex;
  iend := istart + srcSize;
  ilimit := iend - HASH_READ_SIZE;
  anchor := istart;
  ip0 := istart;
  rep_offset1 := rep[0];
  rep_offset2 := rep[1];
  offsetSaved1 := 0;
  offsetSaved2 := 0;
  current0 := 0;
  offcode := 0;
  match0 := nil;
  mLength := 0;

  if ip0 = prefixStart then
    Inc(ip0);
  curr := U32(size_t(ip0 - base));
  windowLow := ZSTD_getLowestPrefixIndex(ms, curr, ms^.cParams.windowLog);
  maxRep := curr - windowLow;
  if rep_offset2 > maxRep then begin offsetSaved2 := rep_offset2; rep_offset2 := 0; end;
  if rep_offset1 > maxRep then begin offsetSaved1 := rep_offset1; rep_offset1 := 0; end;

_start:
  step := stepSize;
  nextStep := ip0 + kStepIncr;
  ip1 := ip0 + 1;
  ip2 := ip0 + step;
  ip3 := ip2 + 1;
  if ip3 >= ilimit then
    goto _cleanup;

  hash0 := ZSTD_hashPtr(ip0, hlog, mls);
  hash1 := ZSTD_hashPtr(ip1, hlog, mls);
  matchIdx := hashTable[hash0];

  repeat
    { check repcode at ip[2] }
    rval := MEM_read32(ip2 - rep_offset1);
    current0 := U32(size_t(ip0 - base));
    hashTable[hash0] := current0;
    if (MEM_read32(ip2) = rval) and (rep_offset1 > 0) then
    begin
      ip0 := ip2;
      match0 := ip0 - rep_offset1;
      mLength := Ord(ip0[-1] = match0[-1]);
      Dec(ip0, mLength);
      Dec(match0, mLength);
      offcode := OFFBASE_REPCODE1;
      Inc(mLength, 4);
      hashTable[hash1] := U32(size_t(ip1 - base));
      goto _match;
    end;

    if (matchIdx >= prefixStartIndex) and (MEM_read32(ip0) = MEM_read32(base + matchIdx)) then
    begin
      hashTable[hash1] := U32(size_t(ip1 - base));
      goto _offset;
    end;

    matchIdx := hashTable[hash1];
    hash0 := hash1;
    hash1 := ZSTD_hashPtr(ip2, hlog, mls);
    ip0 := ip1;
    ip1 := ip2;
    ip2 := ip3;

    current0 := U32(size_t(ip0 - base));
    hashTable[hash0] := current0;

    if (matchIdx >= prefixStartIndex) and (MEM_read32(ip0) = MEM_read32(base + matchIdx)) then
    begin
      if step <= 4 then
        hashTable[hash1] := U32(size_t(ip1 - base));
      goto _offset;
    end;

    matchIdx := hashTable[hash1];
    hash0 := hash1;
    hash1 := ZSTD_hashPtr(ip2, hlog, mls);
    ip0 := ip1;
    ip1 := ip2;
    ip2 := ip0 + step;
    ip3 := ip1 + step;

    if ip2 >= nextStep then
    begin
      Inc(step);
      Inc(nextStep, kStepIncr);
    end;
  until not (ip3 < ilimit);

_cleanup:
  if (offsetSaved1 <> 0) and (rep_offset1 <> 0) then
    offsetSaved2 := offsetSaved1;
  if rep_offset1 <> 0 then rep[0] := rep_offset1 else rep[0] := offsetSaved1;
  if rep_offset2 <> 0 then rep[1] := rep_offset2 else rep[1] := offsetSaved2;
  Result := size_t(iend - anchor);
  Exit;

_offset:
  match0 := base + matchIdx;
  rep_offset2 := rep_offset1;
  rep_offset1 := U32(size_t(ip0 - match0));
  offcode := rep_offset1 + ZSTD_REP_NUM;
  mLength := 4;
  while (ip0 > anchor) and (match0 > prefixStart) and (ip0[-1] = match0[-1]) do
  begin
    Dec(ip0);
    Dec(match0);
    Inc(mLength);
  end;

_match:
  Inc(mLength, ZSTD_count(ip0 + mLength, match0 + mLength, iend));
  ZSTD_storeSeq(seqStore, size_t(ip0 - anchor), anchor, iend, offcode, mLength);
  Inc(ip0, mLength);
  anchor := ip0;

  if ip0 <= ilimit then
  begin
    hashTable[ZSTD_hashPtr(base + current0 + 2, hlog, mls)] := current0 + 2;
    hashTable[ZSTD_hashPtr(ip0 - 2, hlog, mls)] := U32(size_t(ip0 - 2 - base));
    if rep_offset2 > 0 then
      while (ip0 <= ilimit) and (MEM_read32(ip0) = MEM_read32(ip0 - rep_offset2)) do
      begin
        rLength := ZSTD_count(ip0 + 4, ip0 + 4 - rep_offset2, iend) + 4;
        tmpOff := rep_offset2; rep_offset2 := rep_offset1; rep_offset1 := tmpOff;
        hashTable[ZSTD_hashPtr(ip0, hlog, mls)] := U32(size_t(ip0 - base));
        Inc(ip0, rLength);
        ZSTD_storeSeq(seqStore, 0, anchor, iend, OFFBASE_REPCODE1, rLength);
        anchor := ip0;
      end;
  end;
  goto _start;
end;

function ZSTD_compressBlock_fast(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t): size_t;
begin
  { the cmov / branch variants of the C code produce identical results }
  Result := ZSTD_compressBlock_fast_noDict_generic(ms, seqStore, rep, src, srcSize,
    FastMLS(ms^.cParams.minMatch));
end;

{ ---------------------------------------------------------------------- }

function ZSTD_compressBlock_fast_dictMatchState_generic(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t; mls: U32): size_t;
label
  _cleanup;
const
  kStepIncr = 1 shl kSearchStrength;
var
  hashTable: PU32;
  dictHashTable: PU32;
  dms: PZSTD_MatchState;
  hlog, stepSize, prefixStartIndex, offset_1, offset_2, dictStartIndex, dictIndexDelta: U32;
  dictAndPrefixLength, dictHBits, dictMatchIndexAndTag, matchIndex, curr, repIndex, dictMatchIndex: U32;
  offset, current2, repIndex2, tmpOffset: U32;
  base, istart, ip0, ip1, anchor, prefixStart, iend, ilimit, dictBase, dictStart, dictEnd: PByte;
  match, repMatch, repMatchEnd, dictMatch, nextStep, repMatch2, repEnd2: PByte;
  mLength, hash0, hash1, dictHashAndTag0, dictHashAndTag1, step, repLength2: size_t;
  dictTagsMatch: Boolean;
begin
  hashTable := ms^.hashTable;
  hlog := ms^.cParams.hashLog;
  stepSize := ms^.cParams.targetLength + Ord(ms^.cParams.targetLength = 0);
  base := ms^.window.base;
  istart := src;
  ip0 := istart;
  ip1 := ip0 + stepSize;
  anchor := istart;
  prefixStartIndex := ms^.window.dictLimit;
  prefixStart := base + prefixStartIndex;
  iend := istart + srcSize;
  ilimit := iend - HASH_READ_SIZE;
  offset_1 := rep[0];
  offset_2 := rep[1];
  dms := ms^.dictMatchState;
  dictHashTable := dms^.hashTable;
  dictStartIndex := dms^.window.dictLimit;
  dictBase := dms^.window.base;
  dictStart := dictBase + dictStartIndex;
  dictEnd := dms^.window.nextSrc;
  dictIndexDelta := prefixStartIndex - U32(size_t(dictEnd - dictBase));
  dictAndPrefixLength := U32(size_t(istart - prefixStart + (dictEnd - dictStart)));
  dictHBits := dms^.cParams.hashLog + ZSTD_SHORT_CACHE_TAG_BITS;

  if dictAndPrefixLength = 0 then
    Inc(ip0);

  while ip1 <= ilimit do
  begin
    hash0 := ZSTD_hashPtr(ip0, hlog, mls);
    dictHashAndTag0 := ZSTD_hashPtr(ip0, dictHBits, mls);
    dictMatchIndexAndTag := dictHashTable[dictHashAndTag0 shr ZSTD_SHORT_CACHE_TAG_BITS];
    dictTagsMatch := ZSTD_comparePackedTags(dictMatchIndexAndTag, dictHashAndTag0);
    matchIndex := hashTable[hash0];
    curr := U32(size_t(ip0 - base));
    step := stepSize;
    nextStep := ip0 + kStepIncr;

    while True do
    begin
      match := base + matchIndex;
      repIndex := curr + 1 - offset_1;
      if repIndex < prefixStartIndex then
        repMatch := dictBase + U32(repIndex - dictIndexDelta)
      else
        repMatch := base + repIndex;
      hash1 := ZSTD_hashPtr(ip1, hlog, mls);
      dictHashAndTag1 := ZSTD_hashPtr(ip1, dictHBits, mls);
      hashTable[hash0] := curr;

      if ZSTD_index_overlap_check(prefixStartIndex, repIndex) and
         (MEM_read32(repMatch) = MEM_read32(ip0 + 1)) then
      begin
        if repIndex < prefixStartIndex then repMatchEnd := dictEnd else repMatchEnd := iend;
        mLength := ZSTD_count_2segments(ip0 + 1 + 4, repMatch + 4, iend, repMatchEnd, prefixStart) + 4;
        Inc(ip0);
        ZSTD_storeSeq(seqStore, size_t(ip0 - anchor), anchor, iend, OFFBASE_REPCODE1, mLength);
        Break;
      end;

      if dictTagsMatch then
      begin
        dictMatchIndex := dictMatchIndexAndTag shr ZSTD_SHORT_CACHE_TAG_BITS;
        dictMatch := dictBase + dictMatchIndex;
        if (dictMatchIndex > dictStartIndex) and (MEM_read32(dictMatch) = MEM_read32(ip0)) then
        begin
          if matchIndex <= prefixStartIndex then
          begin
            offset := U32(curr - dictMatchIndex - dictIndexDelta);
            mLength := ZSTD_count_2segments(ip0 + 4, dictMatch + 4, iend, dictEnd, prefixStart) + 4;
            while (ip0 > anchor) and (dictMatch > dictStart) and (ip0[-1] = dictMatch[-1]) do
            begin
              Dec(ip0); Dec(dictMatch); Inc(mLength);
            end;
            offset_2 := offset_1;
            offset_1 := offset;
            ZSTD_storeSeq(seqStore, size_t(ip0 - anchor), anchor, iend, offset + ZSTD_REP_NUM, mLength);
            Break;
          end;
        end;
      end;

      if (matchIndex >= prefixStartIndex) and (MEM_read32(ip0) = MEM_read32(match)) then
      begin
        offset := U32(size_t(ip0 - match));
        mLength := ZSTD_count(ip0 + 4, match + 4, iend) + 4;
        while (ip0 > anchor) and (match > prefixStart) and (ip0[-1] = match[-1]) do
        begin
          Dec(ip0); Dec(match); Inc(mLength);
        end;
        offset_2 := offset_1;
        offset_1 := offset;
        ZSTD_storeSeq(seqStore, size_t(ip0 - anchor), anchor, iend, offset + ZSTD_REP_NUM, mLength);
        Break;
      end;

      dictMatchIndexAndTag := dictHashTable[dictHashAndTag1 shr ZSTD_SHORT_CACHE_TAG_BITS];
      dictTagsMatch := ZSTD_comparePackedTags(dictMatchIndexAndTag, dictHashAndTag1);
      matchIndex := hashTable[hash1];

      if ip1 >= nextStep then
      begin
        Inc(step);
        Inc(nextStep, kStepIncr);
      end;
      ip0 := ip1;
      ip1 := ip1 + step;
      if ip1 > ilimit then
        goto _cleanup;

      curr := U32(size_t(ip0 - base));
      hash0 := hash1;
    end;

    { match found }
    Inc(ip0, mLength);
    anchor := ip0;

    if ip0 <= ilimit then
    begin
      hashTable[ZSTD_hashPtr(base + curr + 2, hlog, mls)] := curr + 2;
      hashTable[ZSTD_hashPtr(ip0 - 2, hlog, mls)] := U32(size_t(ip0 - 2 - base));
      while ip0 <= ilimit do
      begin
        current2 := U32(size_t(ip0 - base));
        repIndex2 := current2 - offset_2;
        if repIndex2 < prefixStartIndex then
          repMatch2 := dictBase - dictIndexDelta + repIndex2
        else
          repMatch2 := base + repIndex2;
        if ZSTD_index_overlap_check(prefixStartIndex, repIndex2) and
           (MEM_read32(repMatch2) = MEM_read32(ip0)) then
        begin
          if repIndex2 < prefixStartIndex then repEnd2 := dictEnd else repEnd2 := iend;
          repLength2 := ZSTD_count_2segments(ip0 + 4, repMatch2 + 4, iend, repEnd2, prefixStart) + 4;
          tmpOffset := offset_2; offset_2 := offset_1; offset_1 := tmpOffset;
          ZSTD_storeSeq(seqStore, 0, anchor, iend, OFFBASE_REPCODE1, repLength2);
          hashTable[ZSTD_hashPtr(ip0, hlog, mls)] := current2;
          Inc(ip0, repLength2);
          anchor := ip0;
          Continue;
        end;
        Break;
      end;
    end;

    ip1 := ip0 + stepSize;
  end;

_cleanup:
  rep[0] := offset_1;
  rep[1] := offset_2;
  Result := size_t(iend - anchor);
end;

function ZSTD_compressBlock_fast_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_compressBlock_fast_dictMatchState_generic(ms, seqStore, rep, src, srcSize,
    FastMLS(ms^.cParams.minMatch));
end;

{ ---------------------------------------------------------------------- }

function ZSTD_compressBlock_fast_extDict_generic(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t; mls: U32): size_t;
label
  _start, _cleanup, _offset, _match;
const
  kStepIncr = 1 shl (kSearchStrength - 1);
var
  hashTable: PU32;
  hlog, endIndex, lowLimit, dictStartIndex, dictLimit, prefixStartIndex: U32;
  offset_1, offset_2, offsetSaved1, offsetSaved2, current0, idx, offcode, curr, maxRep: U32;
  current2, repIndex, rval, mval, offset, repIndex2, tmpOffset: U32;
  stepSize, hash0, hash1, mLength, step, repLength2: size_t;
  base, dictBase, istart, anchor, dictStart, prefixStart, dictEnd, iend, ilimit: PByte;
  ip0, ip1, ip2, ip3, idxBase, match0, matchEnd, nextStep, repBase, lowMatchPtr, repMatch2, repEnd2: PByte;
begin
  hashTable := ms^.hashTable;
  hlog := ms^.cParams.hashLog;
  stepSize := ms^.cParams.targetLength + Ord(ms^.cParams.targetLength = 0) + 1;
  base := ms^.window.base;
  dictBase := ms^.window.dictBase;
  istart := src;
  anchor := istart;
  endIndex := U32(size_t(istart - base) + srcSize);
  lowLimit := ZSTD_getLowestMatchIndex(ms, endIndex, ms^.cParams.windowLog);
  dictStartIndex := lowLimit;
  dictStart := dictBase + dictStartIndex;
  dictLimit := ms^.window.dictLimit;
  if dictLimit < lowLimit then prefixStartIndex := lowLimit else prefixStartIndex := dictLimit;
  prefixStart := base + prefixStartIndex;
  dictEnd := dictBase + prefixStartIndex;
  iend := istart + srcSize;
  ilimit := iend - 8;
  offset_1 := rep[0];
  offset_2 := rep[1];
  offsetSaved1 := 0;
  offsetSaved2 := 0;
  ip0 := istart;
  matchEnd := nil;
  match0 := nil;
  current0 := 0;
  idx := 0;
  idxBase := nil;
  offcode := 0;
  mLength := 0;

  if prefixStartIndex = dictStartIndex then
  begin
    Result := ZSTD_compressBlock_fast(ms, seqStore, rep, src, srcSize);
    Exit;
  end;

  curr := U32(size_t(ip0 - base));
  maxRep := curr - dictStartIndex;
  if offset_2 >= maxRep then begin offsetSaved2 := offset_2; offset_2 := 0; end;
  if offset_1 >= maxRep then begin offsetSaved1 := offset_1; offset_1 := 0; end;

_start:
  step := stepSize;
  nextStep := ip0 + kStepIncr;
  ip1 := ip0 + 1;
  ip2 := ip0 + step;
  ip3 := ip2 + 1;
  if ip3 >= ilimit then
    goto _cleanup;

  hash0 := ZSTD_hashPtr(ip0, hlog, mls);
  hash1 := ZSTD_hashPtr(ip1, hlog, mls);
  idx := hashTable[hash0];
  if idx < prefixStartIndex then idxBase := dictBase else idxBase := base;

  repeat
    current2 := U32(size_t(ip2 - base));
    repIndex := current2 - offset_1;
    if repIndex < prefixStartIndex then repBase := dictBase else repBase := base;
    if (U32(prefixStartIndex - repIndex) >= 4) and (offset_1 > 0) then
      rval := MEM_read32(repBase + repIndex)
    else
      rval := MEM_read32(ip2) xor 1;
    current0 := U32(size_t(ip0 - base));
    hashTable[hash0] := current0;
    if MEM_read32(ip2) = rval then
    begin
      ip0 := ip2;
      match0 := repBase + repIndex;
      if repIndex < prefixStartIndex then matchEnd := dictEnd else matchEnd := iend;
      mLength := Ord(ip0[-1] = match0[-1]);
      Dec(ip0, mLength);
      Dec(match0, mLength);
      offcode := OFFBASE_REPCODE1;
      Inc(mLength, 4);
      goto _match;
    end;

    if idx >= dictStartIndex then
      mval := MEM_read32(idxBase + idx)
    else
      mval := MEM_read32(ip0) xor 1;
    if MEM_read32(ip0) = mval then
      goto _offset;

    idx := hashTable[hash1];
    if idx < prefixStartIndex then idxBase := dictBase else idxBase := base;
    hash0 := hash1;
    hash1 := ZSTD_hashPtr(ip2, hlog, mls);
    ip0 := ip1;
    ip1 := ip2;
    ip2 := ip3;

    current0 := U32(size_t(ip0 - base));
    hashTable[hash0] := current0;

    if idx >= dictStartIndex then
      mval := MEM_read32(idxBase + idx)
    else
      mval := MEM_read32(ip0) xor 1;
    if MEM_read32(ip0) = mval then
      goto _offset;

    idx := hashTable[hash1];
    if idx < prefixStartIndex then idxBase := dictBase else idxBase := base;
    hash0 := hash1;
    hash1 := ZSTD_hashPtr(ip2, hlog, mls);
    ip0 := ip1;
    ip1 := ip2;
    ip2 := ip0 + step;
    ip3 := ip1 + step;

    if ip2 >= nextStep then
    begin
      Inc(step);
      Inc(nextStep, kStepIncr);
    end;
  until not (ip3 < ilimit);

_cleanup:
  if (offsetSaved1 <> 0) and (offset_1 <> 0) then
    offsetSaved2 := offsetSaved1;
  if offset_1 <> 0 then rep[0] := offset_1 else rep[0] := offsetSaved1;
  if offset_2 <> 0 then rep[1] := offset_2 else rep[1] := offsetSaved2;
  Result := size_t(iend - anchor);
  Exit;

_offset:
  offset := current0 - idx;
  if idx < prefixStartIndex then
  begin
    lowMatchPtr := dictStart;
    matchEnd := dictEnd;
  end
  else
  begin
    lowMatchPtr := prefixStart;
    matchEnd := iend;
  end;
  match0 := idxBase + idx;
  offset_2 := offset_1;
  offset_1 := offset;
  offcode := offset + ZSTD_REP_NUM;
  mLength := 4;
  while (ip0 > anchor) and (match0 > lowMatchPtr) and (ip0[-1] = match0[-1]) do
  begin
    Dec(ip0); Dec(match0); Inc(mLength);
  end;

_match:
  Inc(mLength, ZSTD_count_2segments(ip0 + mLength, match0 + mLength, iend, matchEnd, prefixStart));
  ZSTD_storeSeq(seqStore, size_t(ip0 - anchor), anchor, iend, offcode, mLength);
  Inc(ip0, mLength);
  anchor := ip0;

  if ip1 < ip0 then
    hashTable[hash1] := U32(size_t(ip1 - base));

  if ip0 <= ilimit then
  begin
    hashTable[ZSTD_hashPtr(base + current0 + 2, hlog, mls)] := current0 + 2;
    hashTable[ZSTD_hashPtr(ip0 - 2, hlog, mls)] := U32(size_t(ip0 - 2 - base));
    while ip0 <= ilimit do
    begin
      repIndex2 := U32(size_t(ip0 - base)) - offset_2;
      if repIndex2 < prefixStartIndex then repMatch2 := dictBase + repIndex2 else repMatch2 := base + repIndex2;
      if ZSTD_index_overlap_check(prefixStartIndex, repIndex2) and (offset_2 > 0) and
         (MEM_read32(repMatch2) = MEM_read32(ip0)) then
      begin
        if repIndex2 < prefixStartIndex then repEnd2 := dictEnd else repEnd2 := iend;
        repLength2 := ZSTD_count_2segments(ip0 + 4, repMatch2 + 4, iend, repEnd2, prefixStart) + 4;
        tmpOffset := offset_2; offset_2 := offset_1; offset_1 := tmpOffset;
        ZSTD_storeSeq(seqStore, 0, anchor, iend, OFFBASE_REPCODE1, repLength2);
        hashTable[ZSTD_hashPtr(ip0, hlog, mls)] := U32(size_t(ip0 - base));
        Inc(ip0, repLength2);
        anchor := ip0;
        Continue;
      end;
      Break;
    end;
  end;
  goto _start;
end;

function ZSTD_compressBlock_fast_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_compressBlock_fast_extDict_generic(ms, seqStore, rep, src, srcSize,
    FastMLS(ms^.cParams.minMatch));
end;

end.
