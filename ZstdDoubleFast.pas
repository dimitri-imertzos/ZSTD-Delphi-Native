{ ZstdDoubleFast.pas - Pure Pascal port of zstd 1.5.7 lib/compress/zstd_double_fast.c
  (strategy ZSTD_dfast: levels 3-4)

  Copyright (c) Meta Platforms, Inc. and affiliates (original C code, BSD).
  Pascal translation for Delphi (XE2+) and Free Pascal (Delphi mode). }
unit ZstdDoubleFast;

{$I ZstdDefines.inc}

interface

uses
  ZstdCommon, ZstdCompressInternal;

procedure ZSTD_fillDoubleHashTable(ms: PZSTD_MatchState; pEnd: Pointer; dtlm, tfp: Integer);

function ZSTD_compressBlock_doubleFast(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_doubleFast_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t): size_t;
function ZSTD_compressBlock_doubleFast_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t): size_t;

implementation

procedure ZSTD_fillDoubleHashTableForCDict(ms: PZSTD_MatchState; pEnd: Pointer; dtlm: Integer);
var
  hashLarge, hashSmall: PU32;
  hBitsL, hBitsS, mls, curr, i: U32;
  base, ip, iend: PByte;
  smHashAndTag, lgHashAndTag: size_t;
const
  fastHashFillStep = 3;
begin
  hashLarge := ms^.hashTable;
  hBitsL := ms^.cParams.hashLog + ZSTD_SHORT_CACHE_TAG_BITS;
  mls := ms^.cParams.minMatch;
  hashSmall := ms^.chainTable;
  hBitsS := ms^.cParams.chainLog + ZSTD_SHORT_CACHE_TAG_BITS;
  base := ms^.window.base;
  ip := base + ms^.nextToUpdate;
  iend := PByte(pEnd) - HASH_READ_SIZE;
  while ip + fastHashFillStep - 1 <= iend do
  begin
    curr := U32(size_t(ip - base));
    for i := 0 to fastHashFillStep - 1 do
    begin
      smHashAndTag := ZSTD_hashPtr(ip + i, hBitsS, mls);
      lgHashAndTag := ZSTD_hashPtr(ip + i, hBitsL, 8);
      if i = 0 then
        ZSTD_writeTaggedIndex(hashSmall, smHashAndTag, curr + i);
      if (i = 0) or (hashLarge[lgHashAndTag shr ZSTD_SHORT_CACHE_TAG_BITS] = 0) then
        ZSTD_writeTaggedIndex(hashLarge, lgHashAndTag, curr + i);
      if dtlm = ZSTD_dtlm_fast then
        Break;
    end;
    Inc(ip, fastHashFillStep);
  end;
end;

procedure ZSTD_fillDoubleHashTableForCCtx(ms: PZSTD_MatchState; pEnd: Pointer; dtlm: Integer);
var
  hashLarge, hashSmall: PU32;
  hBitsL, hBitsS, mls, curr, i: U32;
  base, ip, iend: PByte;
  smHash, lgHash: size_t;
const
  fastHashFillStep = 3;
begin
  hashLarge := ms^.hashTable;
  hBitsL := ms^.cParams.hashLog;
  mls := ms^.cParams.minMatch;
  hashSmall := ms^.chainTable;
  hBitsS := ms^.cParams.chainLog;
  base := ms^.window.base;
  ip := base + ms^.nextToUpdate;
  iend := PByte(pEnd) - HASH_READ_SIZE;
  while ip + fastHashFillStep - 1 <= iend do
  begin
    curr := U32(size_t(ip - base));
    for i := 0 to fastHashFillStep - 1 do
    begin
      smHash := ZSTD_hashPtr(ip + i, hBitsS, mls);
      lgHash := ZSTD_hashPtr(ip + i, hBitsL, 8);
      if i = 0 then
        hashSmall[smHash] := curr + i;
      if (i = 0) or (hashLarge[lgHash] = 0) then
        hashLarge[lgHash] := curr + i;
      if dtlm = ZSTD_dtlm_fast then
        Break;
    end;
    Inc(ip, fastHashFillStep);
  end;
end;

procedure ZSTD_fillDoubleHashTable(ms: PZSTD_MatchState; pEnd: Pointer; dtlm, tfp: Integer);
begin
  if tfp = ZSTD_tfp_forCDict then
    ZSTD_fillDoubleHashTableForCDict(ms, pEnd, dtlm)
  else
    ZSTD_fillDoubleHashTableForCCtx(ms, pEnd, dtlm);
end;

function DFastMLS(minMatch: U32): U32; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  if (minMatch >= 5) and (minMatch <= 7) then
    Result := minMatch
  else
    Result := 4;
end;

{ ---------------------------------------------------------------------- }

function ZSTD_compressBlock_doubleFast_noDict_generic(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t; mls: U32): size_t;
label
  _cleanup, _search_next_long, _match_found, _match_stored;
const
  kStepIncr = 1 shl kSearchStrength;
var
  hashLong, hashSmall: PU32;
  hBitsL, hBitsS, endIndex, prefixLowestIndex, offset_1, offset_2, offsetSaved1, offsetSaved2: U32;
  offset, curr, idxl0, idxl1, idxs0, windowLow, maxRep, indexToInsert, tmpOff: U32;
  base, istart, anchor, prefixLowest, iend, ilimit, nextStep, matchl0, matchs0, matchl1, ip, ip1: PByte;
  mLength, step, hl0, hl1, hs0, l1len, rLength: size_t;
begin
  hashLong := ms^.hashTable;
  hBitsL := ms^.cParams.hashLog;
  hashSmall := ms^.chainTable;
  hBitsS := ms^.cParams.chainLog;
  base := ms^.window.base;
  istart := src;
  anchor := istart;
  endIndex := U32(size_t(istart - base) + srcSize);
  prefixLowestIndex := ZSTD_getLowestPrefixIndex(ms, endIndex, ms^.cParams.windowLog);
  prefixLowest := base + prefixLowestIndex;
  iend := istart + srcSize;
  ilimit := iend - HASH_READ_SIZE;
  offset_1 := rep[0];
  offset_2 := rep[1];
  offsetSaved1 := 0;
  offsetSaved2 := 0;
  ip := istart;
  curr := 0;
  mLength := 0;
  offset := 0;
  idxl1 := 0;
  hl1 := 0;
  matchl1 := nil;
  step := 1;

  if ip = prefixLowest then
    Inc(ip);
  curr := U32(size_t(ip - base));
  windowLow := ZSTD_getLowestPrefixIndex(ms, curr, ms^.cParams.windowLog);
  maxRep := curr - windowLow;
  if offset_2 > maxRep then begin offsetSaved2 := offset_2; offset_2 := 0; end;
  if offset_1 > maxRep then begin offsetSaved1 := offset_1; offset_1 := 0; end;

  while True do
  begin
    step := 1;
    nextStep := ip + kStepIncr;
    ip1 := ip + step;
    if ip1 > ilimit then
      goto _cleanup;

    hl0 := ZSTD_hashPtr(ip, hBitsL, 8);
    idxl0 := hashLong[hl0];
    matchl0 := base + idxl0;

    repeat
      hs0 := ZSTD_hashPtr(ip, hBitsS, mls);
      idxs0 := hashSmall[hs0];
      curr := U32(size_t(ip - base));
      matchs0 := base + idxs0;
      hashSmall[hs0] := curr;
      hashLong[hl0] := curr;

      { check noDict repcode }
      if (offset_1 > 0) and (MEM_read32(ip + 1 - offset_1) = MEM_read32(ip + 1)) then
      begin
        mLength := ZSTD_count(ip + 1 + 4, ip + 1 + 4 - offset_1, iend) + 4;
        Inc(ip);
        ZSTD_storeSeq(seqStore, size_t(ip - anchor), anchor, iend, OFFBASE_REPCODE1, mLength);
        goto _match_stored;
      end;

      hl1 := ZSTD_hashPtr(ip1, hBitsL, 8);

      { idxl0 > 0 check is implied by prefixLowestIndex >= 2 }
      if (idxl0 >= prefixLowestIndex) and (MEM_read64(matchl0) = MEM_read64(ip)) then
      begin
        mLength := ZSTD_count(ip + 8, matchl0 + 8, iend) + 8;
        offset := U32(size_t(ip - matchl0));
        while (ip > anchor) and (matchl0 > prefixLowest) and (ip[-1] = matchl0[-1]) do
        begin
          Dec(ip); Dec(matchl0); Inc(mLength);
        end;
        goto _match_found;
      end;

      idxl1 := hashLong[hl1];
      matchl1 := base + idxl1;

      if (idxs0 >= prefixLowestIndex) and (MEM_read32(matchs0) = MEM_read32(ip)) then
        goto _search_next_long;

      if ip1 >= nextStep then
      begin
        Inc(step);
        Inc(nextStep, kStepIncr);
      end;
      ip := ip1;
      Inc(ip1, step);

      hl0 := hl1;
      idxl0 := idxl1;
      matchl0 := matchl1;
    until not (ip1 <= ilimit);

_cleanup:
    if (offsetSaved1 <> 0) and (offset_1 <> 0) then
      offsetSaved2 := offsetSaved1;
    if offset_1 <> 0 then rep[0] := offset_1 else rep[0] := offsetSaved1;
    if offset_2 <> 0 then rep[1] := offset_2 else rep[1] := offsetSaved2;
    Result := size_t(iend - anchor);
    Exit;

_search_next_long:
    mLength := ZSTD_count(ip + 4, matchs0 + 4, iend) + 4;
    offset := U32(size_t(ip - matchs0));
    if (idxl1 > prefixLowestIndex) and (MEM_read64(matchl1) = MEM_read64(ip1)) then
    begin
      l1len := ZSTD_count(ip1 + 8, matchl1 + 8, iend) + 8;
      if l1len > mLength then
      begin
        ip := ip1;
        mLength := l1len;
        offset := U32(size_t(ip - matchl1));
        matchs0 := matchl1;
      end;
    end;
    while (ip > anchor) and (matchs0 > prefixLowest) and (ip[-1] = matchs0[-1]) do
    begin
      Dec(ip); Dec(matchs0); Inc(mLength);
    end;

_match_found:
    offset_2 := offset_1;
    offset_1 := offset;
    if step < 4 then
      hashLong[hl1] := U32(size_t(ip1 - base));
    ZSTD_storeSeq(seqStore, size_t(ip - anchor), anchor, iend, offset + ZSTD_REP_NUM, mLength);

_match_stored:
    Inc(ip, mLength);
    anchor := ip;

    if ip <= ilimit then
    begin
      indexToInsert := curr + 2;
      hashLong[ZSTD_hashPtr(base + indexToInsert, hBitsL, 8)] := indexToInsert;
      hashLong[ZSTD_hashPtr(ip - 2, hBitsL, 8)] := U32(size_t(ip - 2 - base));
      hashSmall[ZSTD_hashPtr(base + indexToInsert, hBitsS, mls)] := indexToInsert;
      hashSmall[ZSTD_hashPtr(ip - 1, hBitsS, mls)] := U32(size_t(ip - 1 - base));

      while (ip <= ilimit) and (offset_2 > 0) and (MEM_read32(ip) = MEM_read32(ip - offset_2)) do
      begin
        rLength := ZSTD_count(ip + 4, ip + 4 - offset_2, iend) + 4;
        tmpOff := offset_2; offset_2 := offset_1; offset_1 := tmpOff;
        hashSmall[ZSTD_hashPtr(ip, hBitsS, mls)] := U32(size_t(ip - base));
        hashLong[ZSTD_hashPtr(ip, hBitsL, 8)] := U32(size_t(ip - base));
        ZSTD_storeSeq(seqStore, 0, anchor, iend, OFFBASE_REPCODE1, rLength);
        Inc(ip, rLength);
        anchor := ip;
      end;
    end;
  end;
end;

function ZSTD_compressBlock_doubleFast(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_compressBlock_doubleFast_noDict_generic(ms, seqStore, rep, src, srcSize,
    DFastMLS(ms^.cParams.minMatch));
end;

{ ---------------------------------------------------------------------- }

function ZSTD_compressBlock_doubleFast_dictMatchState_generic(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t; mls: U32): size_t;
label
  _search_next_long, _match_found, _match_stored;
var
  hashLong, hashSmall, dictHashLong, dictHashSmall: PU32;
  dms: PZSTD_MatchState;
  hBitsL, hBitsS, endIndex, prefixLowestIndex, offset_1, offset_2, dictStartIndex, dictIndexDelta: U32;
  dictHBitsL, dictHBitsS, dictAndPrefixLength, offset: U32;
  dictMatchIndexAndTagL, dictMatchIndexAndTagS, curr, matchIndexL, matchIndexS, repIndex: U32;
  dictMatchIndexL, dictMatchIndexS, matchIndexL3, dictMatchIndexAndTagL3, dictMatchIndexL3: U32;
  indexToInsert, current2, repIndex2, tmpOffset: U32;
  base, istart, ip, anchor, prefixLowest, iend, ilimit, dictBase, dictStart, dictEnd: PByte;
  matchLong, match, repMatch, repMatchEnd, dictMatchL, matchL3, dictMatchL3, repMatch2, repEnd2: PByte;
  mLength, h2, h, dictHashAndTagL, dictHashAndTagS, hl3, dictHashAndTagL3, repLength2: size_t;
  dictTagsMatchL, dictTagsMatchS, dictTagsMatchL3: Boolean;
begin
  hashLong := ms^.hashTable;
  hBitsL := ms^.cParams.hashLog;
  hashSmall := ms^.chainTable;
  hBitsS := ms^.cParams.chainLog;
  base := ms^.window.base;
  istart := src;
  ip := istart;
  anchor := istart;
  endIndex := U32(size_t(istart - base) + srcSize);
  prefixLowestIndex := ZSTD_getLowestPrefixIndex(ms, endIndex, ms^.cParams.windowLog);
  prefixLowest := base + prefixLowestIndex;
  iend := istart + srcSize;
  ilimit := iend - HASH_READ_SIZE;
  offset_1 := rep[0];
  offset_2 := rep[1];
  dms := ms^.dictMatchState;
  dictHashLong := dms^.hashTable;
  dictHashSmall := dms^.chainTable;
  dictStartIndex := dms^.window.dictLimit;
  dictBase := dms^.window.base;
  dictStart := dictBase + dictStartIndex;
  dictEnd := dms^.window.nextSrc;
  dictIndexDelta := prefixLowestIndex - U32(size_t(dictEnd - dictBase));
  dictHBitsL := dms^.cParams.hashLog + ZSTD_SHORT_CACHE_TAG_BITS;
  dictHBitsS := dms^.cParams.chainLog + ZSTD_SHORT_CACHE_TAG_BITS;
  dictAndPrefixLength := U32(size_t((ip - prefixLowest) + (dictEnd - dictStart)));
  mLength := 0;
  offset := 0;

  if dictAndPrefixLength = 0 then
    Inc(ip);

  while ip < ilimit do
  begin
    h2 := ZSTD_hashPtr(ip, hBitsL, 8);
    h := ZSTD_hashPtr(ip, hBitsS, mls);
    dictHashAndTagL := ZSTD_hashPtr(ip, dictHBitsL, 8);
    dictHashAndTagS := ZSTD_hashPtr(ip, dictHBitsS, mls);
    dictMatchIndexAndTagL := dictHashLong[dictHashAndTagL shr ZSTD_SHORT_CACHE_TAG_BITS];
    dictMatchIndexAndTagS := dictHashSmall[dictHashAndTagS shr ZSTD_SHORT_CACHE_TAG_BITS];
    dictTagsMatchL := ZSTD_comparePackedTags(dictMatchIndexAndTagL, dictHashAndTagL);
    dictTagsMatchS := ZSTD_comparePackedTags(dictMatchIndexAndTagS, dictHashAndTagS);
    curr := U32(size_t(ip - base));
    matchIndexL := hashLong[h2];
    matchIndexS := hashSmall[h];
    matchLong := base + matchIndexL;
    match := base + matchIndexS;
    repIndex := curr + 1 - offset_1;
    if repIndex < prefixLowestIndex then
      repMatch := dictBase + U32(repIndex - dictIndexDelta)
    else
      repMatch := base + repIndex;
    hashLong[h2] := curr;
    hashSmall[h] := curr;

    { check repcode }
    if ZSTD_index_overlap_check(prefixLowestIndex, repIndex) and
       (MEM_read32(repMatch) = MEM_read32(ip + 1)) then
    begin
      if repIndex < prefixLowestIndex then repMatchEnd := dictEnd else repMatchEnd := iend;
      mLength := ZSTD_count_2segments(ip + 1 + 4, repMatch + 4, iend, repMatchEnd, prefixLowest) + 4;
      Inc(ip);
      ZSTD_storeSeq(seqStore, size_t(ip - anchor), anchor, iend, OFFBASE_REPCODE1, mLength);
      goto _match_stored;
    end;

    if (matchIndexL >= prefixLowestIndex) and (MEM_read64(matchLong) = MEM_read64(ip)) then
    begin
      mLength := ZSTD_count(ip + 8, matchLong + 8, iend) + 8;
      offset := U32(size_t(ip - matchLong));
      while (ip > anchor) and (matchLong > prefixLowest) and (ip[-1] = matchLong[-1]) do
      begin
        Dec(ip); Dec(matchLong); Inc(mLength);
      end;
      goto _match_found;
    end
    else if dictTagsMatchL then
    begin
      dictMatchIndexL := dictMatchIndexAndTagL shr ZSTD_SHORT_CACHE_TAG_BITS;
      dictMatchL := dictBase + dictMatchIndexL;
      if (dictMatchL > dictStart) and (MEM_read64(dictMatchL) = MEM_read64(ip)) then
      begin
        mLength := ZSTD_count_2segments(ip + 8, dictMatchL + 8, iend, dictEnd, prefixLowest) + 8;
        offset := U32(curr - dictMatchIndexL - dictIndexDelta);
        while (ip > anchor) and (dictMatchL > dictStart) and (ip[-1] = dictMatchL[-1]) do
        begin
          Dec(ip); Dec(dictMatchL); Inc(mLength);
        end;
        goto _match_found;
      end;
    end;

    if matchIndexS > prefixLowestIndex then
    begin
      if MEM_read32(match) = MEM_read32(ip) then
        goto _search_next_long;
    end
    else if dictTagsMatchS then
    begin
      dictMatchIndexS := dictMatchIndexAndTagS shr ZSTD_SHORT_CACHE_TAG_BITS;
      match := dictBase + dictMatchIndexS;
      matchIndexS := dictMatchIndexS + dictIndexDelta;
      if (match > dictStart) and (MEM_read32(match) = MEM_read32(ip)) then
        goto _search_next_long;
    end;

    Inc(ip, (size_t(ip - anchor) shr kSearchStrength) + 1);
    Continue;

_search_next_long:
    hl3 := ZSTD_hashPtr(ip + 1, hBitsL, 8);
    dictHashAndTagL3 := ZSTD_hashPtr(ip + 1, dictHBitsL, 8);
    matchIndexL3 := hashLong[hl3];
    dictMatchIndexAndTagL3 := dictHashLong[dictHashAndTagL3 shr ZSTD_SHORT_CACHE_TAG_BITS];
    dictTagsMatchL3 := ZSTD_comparePackedTags(dictMatchIndexAndTagL3, dictHashAndTagL3);
    matchL3 := base + matchIndexL3;
    hashLong[hl3] := curr + 1;

    if (matchIndexL3 >= prefixLowestIndex) and (MEM_read64(matchL3) = MEM_read64(ip + 1)) then
    begin
      mLength := ZSTD_count(ip + 9, matchL3 + 8, iend) + 8;
      Inc(ip);
      offset := U32(size_t(ip - matchL3));
      while (ip > anchor) and (matchL3 > prefixLowest) and (ip[-1] = matchL3[-1]) do
      begin
        Dec(ip); Dec(matchL3); Inc(mLength);
      end;
      goto _match_found;
    end
    else if dictTagsMatchL3 then
    begin
      dictMatchIndexL3 := dictMatchIndexAndTagL3 shr ZSTD_SHORT_CACHE_TAG_BITS;
      dictMatchL3 := dictBase + dictMatchIndexL3;
      if (dictMatchL3 > dictStart) and (MEM_read64(dictMatchL3) = MEM_read64(ip + 1)) then
      begin
        mLength := ZSTD_count_2segments(ip + 1 + 8, dictMatchL3 + 8, iend, dictEnd, prefixLowest) + 8;
        Inc(ip);
        offset := U32(curr + 1 - dictMatchIndexL3 - dictIndexDelta);
        while (ip > anchor) and (dictMatchL3 > dictStart) and (ip[-1] = dictMatchL3[-1]) do
        begin
          Dec(ip); Dec(dictMatchL3); Inc(mLength);
        end;
        goto _match_found;
      end;
    end;

    if matchIndexS < prefixLowestIndex then
    begin
      mLength := ZSTD_count_2segments(ip + 4, match + 4, iend, dictEnd, prefixLowest) + 4;
      offset := U32(curr - matchIndexS);
      while (ip > anchor) and (match > dictStart) and (ip[-1] = match[-1]) do
      begin
        Dec(ip); Dec(match); Inc(mLength);
      end;
    end
    else
    begin
      mLength := ZSTD_count(ip + 4, match + 4, iend) + 4;
      offset := U32(size_t(ip - match));
      while (ip > anchor) and (match > prefixLowest) and (ip[-1] = match[-1]) do
      begin
        Dec(ip); Dec(match); Inc(mLength);
      end;
    end;

_match_found:
    offset_2 := offset_1;
    offset_1 := offset;
    ZSTD_storeSeq(seqStore, size_t(ip - anchor), anchor, iend, offset + ZSTD_REP_NUM, mLength);

_match_stored:
    Inc(ip, mLength);
    anchor := ip;

    if ip <= ilimit then
    begin
      indexToInsert := curr + 2;
      hashLong[ZSTD_hashPtr(base + indexToInsert, hBitsL, 8)] := indexToInsert;
      hashLong[ZSTD_hashPtr(ip - 2, hBitsL, 8)] := U32(size_t(ip - 2 - base));
      hashSmall[ZSTD_hashPtr(base + indexToInsert, hBitsS, mls)] := indexToInsert;
      hashSmall[ZSTD_hashPtr(ip - 1, hBitsS, mls)] := U32(size_t(ip - 1 - base));

      while ip <= ilimit do
      begin
        current2 := U32(size_t(ip - base));
        repIndex2 := current2 - offset_2;
        if repIndex2 < prefixLowestIndex then
          repMatch2 := dictBase + repIndex2 - dictIndexDelta
        else
          repMatch2 := base + repIndex2;
        if ZSTD_index_overlap_check(prefixLowestIndex, repIndex2) and
           (MEM_read32(repMatch2) = MEM_read32(ip)) then
        begin
          if repIndex2 < prefixLowestIndex then repEnd2 := dictEnd else repEnd2 := iend;
          repLength2 := ZSTD_count_2segments(ip + 4, repMatch2 + 4, iend, repEnd2, prefixLowest) + 4;
          tmpOffset := offset_2; offset_2 := offset_1; offset_1 := tmpOffset;
          ZSTD_storeSeq(seqStore, 0, anchor, iend, OFFBASE_REPCODE1, repLength2);
          hashSmall[ZSTD_hashPtr(ip, hBitsS, mls)] := current2;
          hashLong[ZSTD_hashPtr(ip, hBitsL, 8)] := current2;
          Inc(ip, repLength2);
          anchor := ip;
          Continue;
        end;
        Break;
      end;
    end;
  end;

  rep[0] := offset_1;
  rep[1] := offset_2;
  Result := size_t(iend - anchor);
end;

function ZSTD_compressBlock_doubleFast_dictMatchState(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_compressBlock_doubleFast_dictMatchState_generic(ms, seqStore, rep, src, srcSize,
    DFastMLS(ms^.cParams.minMatch));
end;

{ ---------------------------------------------------------------------- }

function ZSTD_compressBlock_doubleFast_extDict_generic(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t; mls: U32): size_t;
var
  hashLong, hashSmall: PU32;
  hBitsL, hBitsS, endIndex, lowLimit, dictStartIndex, dictLimit, prefixStartIndex: U32;
  offset_1, offset_2, matchIndex, matchLongIndex, curr, repIndex, offset, matchIndex3: U32;
  indexToInsert, current2, repIndex2, tmpOffset: U32;
  istart, ip, anchor, iend, ilimit, base, prefixStart, dictBase, dictStart, dictEnd: PByte;
  matchBase, match, matchLongBase, matchLong, repBase, repMatch, repMatchEnd, matchEnd, lowMatchPtr: PByte;
  match3Base, match3, repMatch2, repEnd2: PByte;
  hSmall, hLong, mLength, h3, repLength2: size_t;
begin
  hashLong := ms^.hashTable;
  hBitsL := ms^.cParams.hashLog;
  hashSmall := ms^.chainTable;
  hBitsS := ms^.cParams.chainLog;
  istart := src;
  ip := istart;
  anchor := istart;
  iend := istart + srcSize;
  ilimit := iend - 8;
  base := ms^.window.base;
  endIndex := U32(size_t(istart - base) + srcSize);
  lowLimit := ZSTD_getLowestMatchIndex(ms, endIndex, ms^.cParams.windowLog);
  dictStartIndex := lowLimit;
  dictLimit := ms^.window.dictLimit;
  if dictLimit > lowLimit then prefixStartIndex := dictLimit else prefixStartIndex := lowLimit;
  prefixStart := base + prefixStartIndex;
  dictBase := ms^.window.dictBase;
  dictStart := dictBase + dictStartIndex;
  dictEnd := dictBase + prefixStartIndex;
  offset_1 := rep[0];
  offset_2 := rep[1];

  if prefixStartIndex = dictStartIndex then
  begin
    Result := ZSTD_compressBlock_doubleFast(ms, seqStore, rep, src, srcSize);
    Exit;
  end;

  while ip < ilimit do
  begin
    hSmall := ZSTD_hashPtr(ip, hBitsS, mls);
    matchIndex := hashSmall[hSmall];
    if matchIndex < prefixStartIndex then matchBase := dictBase else matchBase := base;
    match := matchBase + matchIndex;

    hLong := ZSTD_hashPtr(ip, hBitsL, 8);
    matchLongIndex := hashLong[hLong];
    if matchLongIndex < prefixStartIndex then matchLongBase := dictBase else matchLongBase := base;
    matchLong := matchLongBase + matchLongIndex;

    curr := U32(size_t(ip - base));
    repIndex := curr + 1 - offset_1;
    if repIndex < prefixStartIndex then repBase := dictBase else repBase := base;
    repMatch := repBase + repIndex;
    hashSmall[hSmall] := curr;
    hashLong[hLong] := curr;

    if ZSTD_index_overlap_check(prefixStartIndex, repIndex) and
       (offset_1 <= U32(curr + 1 - dictStartIndex)) and
       (MEM_read32(repMatch) = MEM_read32(ip + 1)) then
    begin
      if repIndex < prefixStartIndex then repMatchEnd := dictEnd else repMatchEnd := iend;
      mLength := ZSTD_count_2segments(ip + 1 + 4, repMatch + 4, iend, repMatchEnd, prefixStart) + 4;
      Inc(ip);
      ZSTD_storeSeq(seqStore, size_t(ip - anchor), anchor, iend, OFFBASE_REPCODE1, mLength);
    end
    else
    begin
      if (matchLongIndex > dictStartIndex) and (MEM_read64(matchLong) = MEM_read64(ip)) then
      begin
        if matchLongIndex < prefixStartIndex then
        begin
          matchEnd := dictEnd; lowMatchPtr := dictStart;
        end
        else
        begin
          matchEnd := iend; lowMatchPtr := prefixStart;
        end;
        mLength := ZSTD_count_2segments(ip + 8, matchLong + 8, iend, matchEnd, prefixStart) + 8;
        offset := curr - matchLongIndex;
        while (ip > anchor) and (matchLong > lowMatchPtr) and (ip[-1] = matchLong[-1]) do
        begin
          Dec(ip); Dec(matchLong); Inc(mLength);
        end;
        offset_2 := offset_1;
        offset_1 := offset;
        ZSTD_storeSeq(seqStore, size_t(ip - anchor), anchor, iend, offset + ZSTD_REP_NUM, mLength);
      end
      else if (matchIndex > dictStartIndex) and (MEM_read32(match) = MEM_read32(ip)) then
      begin
        h3 := ZSTD_hashPtr(ip + 1, hBitsL, 8);
        matchIndex3 := hashLong[h3];
        if matchIndex3 < prefixStartIndex then match3Base := dictBase else match3Base := base;
        match3 := match3Base + matchIndex3;
        hashLong[h3] := curr + 1;
        if (matchIndex3 > dictStartIndex) and (MEM_read64(match3) = MEM_read64(ip + 1)) then
        begin
          if matchIndex3 < prefixStartIndex then
          begin
            matchEnd := dictEnd; lowMatchPtr := dictStart;
          end
          else
          begin
            matchEnd := iend; lowMatchPtr := prefixStart;
          end;
          mLength := ZSTD_count_2segments(ip + 9, match3 + 8, iend, matchEnd, prefixStart) + 8;
          Inc(ip);
          offset := curr + 1 - matchIndex3;
          while (ip > anchor) and (match3 > lowMatchPtr) and (ip[-1] = match3[-1]) do
          begin
            Dec(ip); Dec(match3); Inc(mLength);
          end;
        end
        else
        begin
          if matchIndex < prefixStartIndex then
          begin
            matchEnd := dictEnd; lowMatchPtr := dictStart;
          end
          else
          begin
            matchEnd := iend; lowMatchPtr := prefixStart;
          end;
          mLength := ZSTD_count_2segments(ip + 4, match + 4, iend, matchEnd, prefixStart) + 4;
          offset := curr - matchIndex;
          while (ip > anchor) and (match > lowMatchPtr) and (ip[-1] = match[-1]) do
          begin
            Dec(ip); Dec(match); Inc(mLength);
          end;
        end;
        offset_2 := offset_1;
        offset_1 := offset;
        ZSTD_storeSeq(seqStore, size_t(ip - anchor), anchor, iend, offset + ZSTD_REP_NUM, mLength);
      end
      else
      begin
        Inc(ip, (size_t(ip - anchor) shr kSearchStrength) + 1);
        Continue;
      end;
    end;

    Inc(ip, mLength);
    anchor := ip;

    if ip <= ilimit then
    begin
      indexToInsert := curr + 2;
      hashLong[ZSTD_hashPtr(base + indexToInsert, hBitsL, 8)] := indexToInsert;
      hashLong[ZSTD_hashPtr(ip - 2, hBitsL, 8)] := U32(size_t(ip - 2 - base));
      hashSmall[ZSTD_hashPtr(base + indexToInsert, hBitsS, mls)] := indexToInsert;
      hashSmall[ZSTD_hashPtr(ip - 1, hBitsS, mls)] := U32(size_t(ip - 1 - base));
      while ip <= ilimit do
      begin
        current2 := U32(size_t(ip - base));
        repIndex2 := current2 - offset_2;
        if repIndex2 < prefixStartIndex then repMatch2 := dictBase + repIndex2 else repMatch2 := base + repIndex2;
        if ZSTD_index_overlap_check(prefixStartIndex, repIndex2) and
           (offset_2 <= U32(current2 - dictStartIndex)) and
           (MEM_read32(repMatch2) = MEM_read32(ip)) then
        begin
          if repIndex2 < prefixStartIndex then repEnd2 := dictEnd else repEnd2 := iend;
          repLength2 := ZSTD_count_2segments(ip + 4, repMatch2 + 4, iend, repEnd2, prefixStart) + 4;
          tmpOffset := offset_2; offset_2 := offset_1; offset_1 := tmpOffset;
          ZSTD_storeSeq(seqStore, 0, anchor, iend, OFFBASE_REPCODE1, repLength2);
          hashSmall[ZSTD_hashPtr(ip, hBitsS, mls)] := current2;
          hashLong[ZSTD_hashPtr(ip, hBitsL, 8)] := current2;
          Inc(ip, repLength2);
          anchor := ip;
          Continue;
        end;
        Break;
      end;
    end;
  end;

  rep[0] := offset_1;
  rep[1] := offset_2;
  Result := size_t(iend - anchor);
end;

function ZSTD_compressBlock_doubleFast_extDict(ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  src: Pointer; srcSize: size_t): size_t;
begin
  Result := ZSTD_compressBlock_doubleFast_extDict_generic(ms, seqStore, rep, src, srcSize,
    DFastMLS(ms^.cParams.minMatch));
end;

end.
