{ ZstdLdm.pas - Pure Pascal port of zstd 1.5.7 lib/compress/zstd_ldm.c
  (long distance matching)

  Copyright (c) Meta Platforms, Inc. and affiliates (original C code, BSD).
  Pascal translation for Delphi (XE2+) and Free Pascal (Delphi mode). }
unit ZstdLdm;

{$I ZstdDefines.inc}

interface

uses
  ZstdCommon, ZstdCompressInternal, ZstdFast, ZstdDoubleFast;

procedure ZSTD_ldm_fillHashTable(ldmState: PLdmState; ip, iend: PByte; const params: TLdmParams);
function ZSTD_ldm_generateSequences(ldmState: PLdmState; sequences: PRawSeqStore; const params: TLdmParams;
  src: Pointer; srcSize: size_t): size_t;
procedure ZSTD_ldm_skipSequences(rawSeqStore: PRawSeqStore; srcSize: size_t; minMatch: U32);
procedure ZSTD_ldm_skipRawSeqStoreBytes(rawSeqStore: PRawSeqStore; nbBytes: size_t);
function ZSTD_ldm_blockCompress(rawSeqStore: PRawSeqStore; ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  blockCompressor: TZSTD_BlockCompressor; src: Pointer; srcSize: size_t): size_t;

implementation

const
  ZSTD_ldm_gearTab: array[0..255] of UInt64 = (
    UInt64($F5B8F72C5F77775C), UInt64($84935F266B7AC412), UInt64($B647ADA9CA730CCC),
    UInt64($B065BB4B114FB1DE), UInt64($34584E7E8C3A9FD0), UInt64($4E97E17C6AE26B05),
    UInt64($3A03D743BC99A604), UInt64($CECD042422C4044F), UInt64($76DE76C58524259E),
    UInt64($9C8528F65BADEACA), UInt64($86563706E2097529), UInt64($2902475FA375D889),
    UInt64($AFB32A9739A5EBE6), UInt64($CE2714DA3883E639), UInt64($21EAF821722E69E),
    UInt64($37B628620B628), UInt64($49A8D455D88CAF5), UInt64($8556D711E6958140),
    UInt64($4F7AE74FC605C1F), UInt64($829F0C3468BD3A20), UInt64($4FFDC885C625179E),
    UInt64($8473DE048A3DAF1B), UInt64($51008822B05646B2), UInt64($69D75D12B2D1CC5F),
    UInt64($8C9D4A19159154BC), UInt64($C3CC10F4ABBD4003), UInt64($D06DDC1CECB97391),
    UInt64($BE48E6E7ED80302E), UInt64($3481DB31CEE03547), UInt64($ACC3F67CDAA1D210),
    UInt64($65CB771D8C7F96CC), UInt64($8EB27177055723DD), UInt64($C789950D44CD94BE),
    UInt64($934FEADC3700B12B), UInt64($5E485F11EDBDF182), UInt64($1E2E2A46FD64767A),
    UInt64($2969CA71D82EFA7C), UInt64($9D46E9935EBBBA2E), UInt64($E056B67E05E6822B),
    UInt64($94D73F55739D03A0), UInt64($CD7010BDB69B5A03), UInt64($455EF9FCD79B82F4),
    UInt64($869CB54A8749C161), UInt64($38D1A4FA6185D225), UInt64($B475166F94BBE9BB),
    UInt64($A4143548720959F1), UInt64($7AED4780BA6B26BA), UInt64($D0CE264439E02312),
    UInt64($84366D746078D508), UInt64($A8CE973C72ED17BE), UInt64($21C323A29A430B01),
    UInt64($9962D617E3AF80EE), UInt64($AB0CE91D9C8CF75B), UInt64($530E8EE6D19A4DBC),
    UInt64($2EF68C0CF53F5D72), UInt64($C03A681640A85506), UInt64($496E4E9F9C310967),
    UInt64($78580472B59B14A0), UInt64($273824C23B388577), UInt64($66BF923AD45CB553),
    UInt64($47AE1A5A2492BA86), UInt64($35E304569E229659), UInt64($4765182A46870B6F),
    UInt64($6CBAB625E9099412), UInt64($DDAC9A2E598522C1), UInt64($7172086E666624F2),
    UInt64($DF5003CA503B7837), UInt64($88C0C1DB78563D09), UInt64($58D51865ACFC289D),
    UInt64($177671AEC65224F1), UInt64($FB79D8A241E967D7), UInt64($2BE1E101CAD9A49A),
    UInt64($6625682F6E29186B), UInt64($399553457AC06E50), UInt64($35DFFB4C23ABB74),
    UInt64($429DB2591F54AADE), UInt64($C52802A8037D1009), UInt64($6ACB27381F0B25F3),
    UInt64($F45E2551EE4F823B), UInt64($8B0EA2D99580C2F7), UInt64($3BED519CBCB4E1E1),
    UInt64($FF452823DBB010A), UInt64($9D42ED614F3DD267), UInt64($5B9313C06257C57B),
    UInt64($A114B8008B5E1442), UInt64($C1FE311C11C13D4B), UInt64($66E8763EA34C5568),
    UInt64($8B982AF1C262F05D), UInt64($EE8876FAAA75FBB7), UInt64($8A62A4D0D172BB2A),
    UInt64($C13D94A3B7449A97), UInt64($6DBBBA9DC15D037C), UInt64($C786101F1D92E0F1),
    UInt64($D78681A907A0B79B), UInt64($F61AAF2962C9ABB9), UInt64($2CFD16FCD3CB7AD9),
    UInt64($868C5B6744624D21), UInt64($25E650899C74DDD7), UInt64($BA042AF4A7C37463),
    UInt64($4EB1A539465A3ECA), UInt64($BE09DBF03B05D5CA), UInt64($774E5A362B5472BA),
    UInt64($47A1221229D183CD), UInt64($504B0CA18EF5A2DF), UInt64($DFFBDFBDE2456EB9),
    UInt64($46CD2B2FBEE34634), UInt64($F2AEF8FE819D98C3), UInt64($357F5276D4599D61),
    UInt64($24A5483879C453E3), UInt64($88026889192B4B9), UInt64($28DA96671782DBEC),
    UInt64($4EF37C40588E9AAA), UInt64($8837B90651BC9FB3), UInt64($C164F741D3F0E5D6),
    UInt64($BC135A0A704B70BA), UInt64($69CD868F7622ADA), UInt64($BC37BA89E0B9C0AB),
    UInt64($47C14A01323552F6), UInt64($4F00794BACEE98BB), UInt64($7107DE7D637A69D5),
    UInt64($88AF793BB6F2255E), UInt64($F3C6466B8799B598), UInt64($C288C616AA7F3B59),
    UInt64($81CA63CF42FCA3FD), UInt64($88D85ACE36A2674B), UInt64($D056BD3792389E7),
    UInt64($E55C396C4E9DD32D), UInt64($BEFB504571E6C0A6), UInt64($96AB32115E91E8CC),
    UInt64($BF8ACB18DE8F38D1), UInt64($66DAE58801672606), UInt64($833B6017872317FB),
    UInt64($B87C16F2D1C92864), UInt64($DB766A74E58B669C), UInt64($89659F85C61417BE),
    UInt64($C8DAAD856011EA0C), UInt64($76A4B565B6FE7EAE), UInt64($A469D085F6237312),
    UInt64($AAF0365683A3E96C), UInt64($4DBB746F8424F7B8), UInt64($638755AF4E4ACC1),
    UInt64($3D7807F5BDE64486), UInt64($17BE6D8F5BBB7639), UInt64($903F0CD44DC35DC),
    UInt64($67B672EAFDF1196C), UInt64($A676FF93ED4C82F1), UInt64($521D1004C5053D9D),
    UInt64($37BA9AD09CCC9202), UInt64($84E54D297AACFB51), UInt64($A0B4B776A143445),
    UInt64($820D471E20B348E), UInt64($1874383CB83D46DC), UInt64($97EDEEC7A1EFE11C),
    UInt64($B330E50B1BDC42AA), UInt64($1DD91955CE70E032), UInt64($A514CDB88F2939D5),
    UInt64($2791233FD90DB9D3), UInt64($7B670A4CC50F7A9B), UInt64($77C07D2A05C6DFA5),
    UInt64($E3778B6646D0A6FA), UInt64($B39C8EDA47B56749), UInt64($933ED448ADDBEF28),
    UInt64($AF846AF6AB7D0BF4), UInt64($E5AF208EB666E49), UInt64($5E6622F73534CD6A),
    UInt64($297DAECA42EF5B6E), UInt64($862DAEF3D35539A6), UInt64($E68722498F8E1EA9),
    UInt64($981C53093DC0D572), UInt64($FA09B0BFBF86FBF5), UInt64($30B1E96166219F15),
    UInt64($70E7D466BDC4FB83), UInt64($5A66736E35F2A8E9), UInt64($CDDB59D2B7C1BAEF),
    UInt64($D6C7D247D26D8996), UInt64($EA4E39EAC8DE1BA3), UInt64($539C8BB19FA3AFF2),
    UInt64($9F90E4C5FD508D8), UInt64($A34E5956FBAF3385), UInt64($2E2F8E151D3EF375),
    UInt64($173691E9B83FAEC1), UInt64($B85A8D56BF016379), UInt64($8382381267408AE3),
    UInt64($B90F901BBDC0096D), UInt64($7C6AD32933BCEC65), UInt64($76BB5E2F2C8AD595),
    UInt64($390F851A6CF46D28), UInt64($C3E6064DA1C2DA72), UInt64($C52A0C101CFA5389),
    UInt64($D78EAF84A3FBC530), UInt64($3781B9E2288B997E), UInt64($73C2F6DEA83D05C4),
    UInt64($4228E364C5B5ED7), UInt64($9D7A3EDF0DA43911), UInt64($8EDCFEDA24686756),
    UInt64($5E7667A7B7A9B3A1), UInt64($4C4F389FA143791D), UInt64($B08BC1023DA7CDDC),
    UInt64($7AB4BE3AE529B1CC), UInt64($754E6132DBE74FF9), UInt64($71635442A839DF45),
    UInt64($2F6FB1643FBE52DE), UInt64($961E0A42CF7A8177), UInt64($F3B45D83D89EF2EA),
    UInt64($EE3DE4CF4A6E3E9B), UInt64($CD6848542C3295E7), UInt64($E4CEE1664C78662F),
    UInt64($9947548B474C68C4), UInt64($25D73777A5ED8B0B), UInt64($C915B1D636B7FC),
    UInt64($21C2BA75D9B0D2DA), UInt64($5F6B5DCF608A64A1), UInt64($DCF333255FF9570C),
    UInt64($633B922418CED4EE), UInt64($C136DDE0B004B34A), UInt64($58CC83B05D4B2F5A),
    UInt64($5EB424DDA28E42D2), UInt64($62DF47369739CD98), UInt64($B4E0B42485E4CE17),
    UInt64($16E1F0C1F9A8D1E7), UInt64($8EC3916707560EBF), UInt64($62BA6E2DF2CC9DB3),
    UInt64($CBF9F4FF77D83A16), UInt64($78D9D7D07D2BBCC4), UInt64($EF554CE1E02C41F4),
    UInt64($8D7581127ECCF94D), UInt64($A9B53336CB3C8A05), UInt64($38C42C0BF45C4F91),
    UInt64($640893CDF4488863), UInt64($80EC34BC575EA568), UInt64($39F324F5B48EAA40),
    UInt64($E9D9ED1F8EFF527F), UInt64($9224FC058CC5A214), UInt64($BABA00B04CFE7741),
    UInt64($309A9F120FCF52AF), UInt64($A558F3EC65626212), UInt64($424BEC8B7ADABE2F),
    UInt64($41622513A6AEA433), UInt64($B88DA2D5324CA798), UInt64($D287733B245528A4),
    UInt64($9A44697E6D68AEC3), UInt64($7B1093BE2F49BB28), UInt64($50BBEC632E3D8AAD),
    UInt64($6CD90723E1EA8283), UInt64($897B9E7431B02BF3), UInt64($219EFDCB338A7047),
    UInt64($3B0311F0A27C0656), UInt64($DB17BF91C0DB96E7), UInt64($8CD4FD6B4E85A5B2),
    UInt64($FAB071054BA6409D), UInt64($40D6FE831FA9DFD9), UInt64($AF358DEBAD7D791E),
    UInt64($EB8D0E25A65E3E58), UInt64($BBCBD3DF14E08580), UInt64($CF751F27ECDAB2B),
    UInt64($2B4DA14F2613D8F4));

type
  TLdmRollingHashState = record
    rolling: UInt64;
    stopMask: UInt64;
  end;

{ ZSTD_ldm_gear_init():
  Initializes the rolling hash state such that it will honor the
  settings in params. }
procedure ZSTD_ldm_gear_init(var state: TLdmRollingHashState; const params: TLdmParams);
var
  maxBitsInMask, hashRateLog: U32;
begin
  maxBitsInMask := params.minMatchLength;
  if maxBitsInMask > 64 then maxBitsInMask := 64;
  hashRateLog := params.hashRateLog;
  state.rolling := UInt64(U32($FFFFFFFF));
  { The choice of the splitting criterion is subject to two conditions:
      1. it has to trigger on average every 2^(hashRateLog) bytes;
      2. ideally, it has to depend on a window of minMatchLength bytes. }
  if (hashRateLog > 0) and (hashRateLog <= maxBitsInMask) then
    state.stopMask := ((UInt64(1) shl hashRateLog) - 1) shl (maxBitsInMask - hashRateLog)
  else
    { In this degenerate case we simply honor the hash rate. }
    state.stopMask := (UInt64(1) shl hashRateLog) - 1;
end;

{ ZSTD_ldm_gear_reset()
  Feeds [data, data + minMatchLength) into the hash without registering any
  splits. This effectively resets the hash state. This is used when skipping
  over data, either at the beginning of a block, or skipping sections.
  Note: in the reference code the computed hash is never stored back into
  the state, so this is a no-op; kept for fidelity. }
procedure ZSTD_ldm_gear_reset(var state: TLdmRollingHashState; data: PByte; minMatchLength: size_t);
begin
end;

{ ZSTD_ldm_gear_feed():
  Registers in the splits array all the split points found in the first
  size bytes following the data pointer. This function terminates when
  either all the data has been processed or LDM_BATCH_SIZE splits are
  present in the splits array.
  Precondition: The splits array must not be full.
  Returns: The number of bytes processed. }
function ZSTD_ldm_gear_feed(var state: TLdmRollingHashState; data: PByte; size: size_t; splits: PNativeUInt;
  var numSplits: U32): size_t;
var
  n: size_t;
  hash, mask: UInt64;
begin
  hash := state.rolling;
  mask := state.stopMask;
  n := 0;
  while n < size do
  begin
    hash := (hash shl 1) + ZSTD_ldm_gearTab[data[n]];
    Inc(n);
    if (hash and mask) = 0 then
    begin
      splits[numSplits] := n;
      Inc(numSplits);
      if numSplits = LDM_BATCH_SIZE then
        Break;
    end;
  end;
  state.rolling := hash;
  Result := n;
end;

function ZSTD_ldm_getBucket(ldmState: PLdmState; hash: size_t; bucketSizeLog: U32): PLdmEntry; {$IFDEF HAS_INLINE}inline;{$ENDIF}
begin
  Result := ldmState^.hashTable + (hash shl bucketSizeLog);
end;

procedure ZSTD_ldm_insertEntry(ldmState: PLdmState; hash: size_t; const entry: TLdmEntry; bucketSizeLog: U32);
var
  pOffset: PByte;
  offset: U32;
begin
  pOffset := ldmState^.bucketOffsets + hash;
  offset := pOffset^;
  (ZSTD_ldm_getBucket(ldmState, hash, bucketSizeLog) + offset)^ := entry;
  pOffset^ := Byte((offset + 1) and ((U32(1) shl bucketSizeLog) - 1));
end;

{ ZSTD_ldm_countBackwardsMatch() :
  Returns the number of bytes that match backwards before pIn and pMatch.
  We count only bytes where pMatch >= pBase and pIn >= pAnchor. }
function ZSTD_ldm_countBackwardsMatch(pIn, pAnchor, pMatch, pMatchBase: PByte): size_t;
begin
  Result := 0;
  while (pIn > pAnchor) and (pMatch > pMatchBase) and (pIn[-1] = pMatch[-1]) do
  begin
    Dec(pIn);
    Dec(pMatch);
    Inc(Result);
  end;
end;

{ ZSTD_ldm_countBackwardsMatch_2segments() :
  Returns the number of bytes that match backwards from pMatch,
  even with the backwards match spanning 2 different segments. }
function ZSTD_ldm_countBackwardsMatch_2segments(pIn, pAnchor, pMatch, pMatchBase, pExtDictStart,
  pExtDictEnd: PByte): size_t;
begin
  Result := ZSTD_ldm_countBackwardsMatch(pIn, pAnchor, pMatch, pMatchBase);
  if (pMatch - Result <> pMatchBase) or (pMatchBase = pExtDictStart) then
    Exit; { If backwards match is entirely in the extDict or prefix, immediately return }
  Inc(Result, ZSTD_ldm_countBackwardsMatch(pIn - Result, pAnchor, pExtDictEnd, pExtDictStart));
end;

{ ZSTD_ldm_fillFastTables() :
  Only ZSTD_fast and ZSTD_dfast are supported by this function. }
procedure ZSTD_ldm_fillFastTables(ms: PZSTD_MatchState; pEnd: Pointer);
begin
  case ms^.cParams.strategy of
    ZSTD_fast:
      ZSTD_fillHashTable(ms, pEnd, ZSTD_dtlm_fast, ZSTD_tfp_forCCtx);
    ZSTD_dfast:
      ZSTD_fillDoubleHashTable(ms, pEnd, ZSTD_dtlm_fast, ZSTD_tfp_forCCtx);
  end;
end;

procedure ZSTD_ldm_fillHashTable(ldmState: PLdmState; ip, iend: PByte; const params: TLdmParams);
var
  minMatchLength, bucketSizeLog, hBits, hash: U32;
  base, istart, split: PByte;
  hashState: TLdmRollingHashState;
  splits: PNativeUInt;
  numSplits, n: U32;
  hashed: size_t;
  xxhash: UInt64;
  entry: TLdmEntry;
begin
  minMatchLength := params.minMatchLength;
  bucketSizeLog := params.bucketSizeLog;
  hBits := params.hashLog - bucketSizeLog;
  base := ldmState^.window.base;
  istart := ip;
  splits := @ldmState^.splitIndices[0];
  ZSTD_ldm_gear_init(hashState, params);
  while ip < iend do
  begin
    numSplits := 0;
    hashed := ZSTD_ldm_gear_feed(hashState, ip, size_t(iend - ip), splits, numSplits);
    if numSplits > 0 then
      for n := 0 to numSplits - 1 do
      begin
        if ip + splits[n] >= istart + minMatchLength then
        begin
          split := ip + splits[n] - minMatchLength;
          xxhash := XXH64(split, minMatchLength, 0);
          hash := U32(xxhash and ((U32(1) shl hBits) - 1));
          entry.offset := U32(size_t(split - base));
          entry.checksum := U32(xxhash shr 32);
          ZSTD_ldm_insertEntry(ldmState, hash, entry, params.bucketSizeLog);
        end;
      end;
    Inc(ip, hashed);
  end;
end;

{ ZSTD_ldm_limitTableUpdate() :
  Sets cctx->nextToUpdate to a position corresponding closer to anchor
  if it is far way
  (after a long match, only update tables a limited amount). }
procedure ZSTD_ldm_limitTableUpdate(ms: PZSTD_MatchState; anchor: PByte);
var
  curr, d: U32;
begin
  curr := U32(size_t(anchor - ms^.window.base));
  if curr > U32(ms^.nextToUpdate + 1024) then
  begin
    d := curr - ms^.nextToUpdate - 1024;
    if d > 512 then d := 512;
    ms^.nextToUpdate := curr - d;
  end;
end;

function ZSTD_ldm_generateSequences_internal(ldmState: PLdmState; rawSeqStore: PRawSeqStore;
  const params: TLdmParams; src: Pointer; srcSize: size_t): size_t;
var
  extDict: Boolean;
  minMatchLength, entsPerBucket, hBits, dictLimit, lowestIndex, numSplits, n, checksum, hash, offset: U32;
  base, dictBase, dictStart, dictEnd, lowPrefixPtr, istart, iend, ilimit, anchor, ip, split: PByte;
  curMatchBase, pMatch, matchEnd, lowMatchPtr: PByte;
  hashState: TLdmRollingHashState;
  splits: PNativeUInt;
  hashed, forwardMatchLength, backwardMatchLength, bestMatchLength, mLength: size_t;
  curForwardMatchLength, curBackwardMatchLength, curTotalMatchLength: size_t;
  xxhash: UInt64;
  bucket, cur, bestEntry: PLdmEntry;
  newEntry: TLdmEntry;
  seq: PRawSeq;
begin
  extDict := ZSTD_window_hasExtDict(ldmState^.window);
  minMatchLength := params.minMatchLength;
  entsPerBucket := U32(1) shl params.bucketSizeLog;
  hBits := params.hashLog - params.bucketSizeLog;
  { Prefix and extDict parameters }
  dictLimit := ldmState^.window.dictLimit;
  if extDict then lowestIndex := ldmState^.window.lowLimit else lowestIndex := dictLimit;
  base := ldmState^.window.base;
  if extDict then
  begin
    dictBase := ldmState^.window.dictBase;
    dictStart := dictBase + lowestIndex;
    dictEnd := dictBase + dictLimit;
  end
  else
  begin
    dictBase := nil;
    dictStart := nil;
    dictEnd := nil;
  end;
  lowPrefixPtr := base + dictLimit;
  { Input bounds }
  istart := src;
  iend := istart + srcSize;
  ilimit := iend - HASH_READ_SIZE;
  { Input positions }
  anchor := istart;
  ip := istart;
  { Rolling hash state }
  splits := @ldmState^.splitIndices[0];

  { Initialize the rolling hash state with the first minMatchLength bytes }
  if srcSize < minMatchLength then
  begin
    Result := size_t(iend - anchor);
    Exit;
  end;
  ZSTD_ldm_gear_init(hashState, params);
  ZSTD_ldm_gear_reset(hashState, ip, minMatchLength);
  Inc(ip, minMatchLength);

  while ip < ilimit do
  begin
    numSplits := 0;
    hashed := ZSTD_ldm_gear_feed(hashState, ip, size_t(ilimit - ip), splits, numSplits);

    if numSplits > 0 then
      for n := 0 to numSplits - 1 do
      begin
        split := ip + splits[n] - minMatchLength;
        xxhash := XXH64(split, minMatchLength, 0);
        hash := U32(xxhash and ((U32(1) shl hBits) - 1));
        ldmState^.matchCandidates[n].split := split;
        ldmState^.matchCandidates[n].hash := hash;
        ldmState^.matchCandidates[n].checksum := U32(xxhash shr 32);
        ldmState^.matchCandidates[n].bucket := ZSTD_ldm_getBucket(ldmState, hash, params.bucketSizeLog);
      end;

    n := 0;
    while n < numSplits do
    begin
      forwardMatchLength := 0;
      backwardMatchLength := 0;
      bestMatchLength := 0;
      split := ldmState^.matchCandidates[n].split;
      checksum := ldmState^.matchCandidates[n].checksum;
      hash := ldmState^.matchCandidates[n].hash;
      bucket := ldmState^.matchCandidates[n].bucket;
      bestEntry := nil;

      newEntry.offset := U32(size_t(split - base));
      newEntry.checksum := checksum;

      { If a split point would generate a sequence overlapping with
        the previous one, we merely register it in the hash table and
        move on }
      if split < anchor then
      begin
        ZSTD_ldm_insertEntry(ldmState, hash, newEntry, params.bucketSizeLog);
        Inc(n);
        Continue;
      end;

      cur := bucket;
      while cur < bucket + entsPerBucket do
      begin
        if (cur^.checksum <> checksum) or (cur^.offset <= lowestIndex) then
        begin
          Inc(cur);
          Continue;
        end;
        if extDict then
        begin
          if cur^.offset < dictLimit then
          begin
            curMatchBase := dictBase;
            matchEnd := dictEnd;
            lowMatchPtr := dictStart;
          end
          else
          begin
            curMatchBase := base;
            matchEnd := iend;
            lowMatchPtr := lowPrefixPtr;
          end;
          pMatch := curMatchBase + cur^.offset;
          curForwardMatchLength := ZSTD_count_2segments(split, pMatch, iend, matchEnd, lowPrefixPtr);
          if curForwardMatchLength < minMatchLength then
          begin
            Inc(cur);
            Continue;
          end;
          curBackwardMatchLength := ZSTD_ldm_countBackwardsMatch_2segments(split, anchor, pMatch, lowMatchPtr,
            dictStart, dictEnd);
        end
        else
        begin
          { !extDict }
          pMatch := base + cur^.offset;
          curForwardMatchLength := ZSTD_count(split, pMatch, iend);
          if curForwardMatchLength < minMatchLength then
          begin
            Inc(cur);
            Continue;
          end;
          curBackwardMatchLength := ZSTD_ldm_countBackwardsMatch(split, anchor, pMatch, lowPrefixPtr);
        end;
        curTotalMatchLength := curForwardMatchLength + curBackwardMatchLength;

        if curTotalMatchLength > bestMatchLength then
        begin
          bestMatchLength := curTotalMatchLength;
          forwardMatchLength := curForwardMatchLength;
          backwardMatchLength := curBackwardMatchLength;
          bestEntry := cur;
        end;
        Inc(cur);
      end;

      { No match found -- insert an entry into the hash table
        and process the next candidate match }
      if bestEntry = nil then
      begin
        ZSTD_ldm_insertEntry(ldmState, hash, newEntry, params.bucketSizeLog);
        Inc(n);
        Continue;
      end;

      { Match found }
      offset := U32(size_t(split - base)) - bestEntry^.offset;
      mLength := forwardMatchLength + backwardMatchLength;
      seq := rawSeqStore^.seq + rawSeqStore^.size;
      { Out of sequence storage }
      if rawSeqStore^.size = rawSeqStore^.capacity then
      begin
        Result := ZSTD_ERROR(ZSTD_error_dstSize_tooSmall);
        Exit;
      end;
      seq^.litLength := U32(size_t(split - backwardMatchLength - anchor));
      seq^.matchLength := U32(mLength);
      seq^.offset := offset;
      Inc(rawSeqStore^.size);

      { Insert the current entry into the hash table --- it must be
        done after the previous block to avoid clobbering bestEntry }
      ZSTD_ldm_insertEntry(ldmState, hash, newEntry, params.bucketSizeLog);

      anchor := split + forwardMatchLength;

      { If we find a match that ends after the data that we've hashed
        then we have a repeating, overlapping, pattern. E.g. all zeros.
        If one repetition of the pattern matches our `stopMask` then all
        repetitions will. We don't need to insert them all into out table,
        only the first one. So skip over overlapping matches.
        This is a major speed boost (20x) for compressing a single byte
        repeated, when that byte ends up in the table. }
      if anchor > ip + hashed then
      begin
        ZSTD_ldm_gear_reset(hashState, anchor - minMatchLength, minMatchLength);
        { Continue the outer loop at anchor (ip + hashed == anchor). }
        ip := anchor - hashed;
        Break;
      end;
      Inc(n);
    end;

    Inc(ip, hashed);
  end;

  Result := size_t(iend - anchor);
end;

{ ZSTD_ldm_reduceTable() :
  reduce table indexes by `reducerValue` }
procedure ZSTD_ldm_reduceTable(table: PLdmEntry; size, reducerValue: U32);
var
  u: U32;
begin
  for u := 0 to size - 1 do
    if table[u].offset < reducerValue then
      table[u].offset := 0
    else
      Dec(table[u].offset, reducerValue);
end;

function ZSTD_ldm_generateSequences(ldmState: PLdmState; sequences: PRawSeqStore; const params: TLdmParams;
  src: Pointer; srcSize: size_t): size_t;
const
  kMaxChunkSize = 1 shl 20;
var
  maxDist, ldmHSize, correction: U32;
  istart, iend, chunkStart, chunkEnd: PByte;
  nbChunks, chunk, leftoverSize, remaining, chunkSize, newLeftoverSize, prevSize: size_t;
begin
  maxDist := U32(1) shl params.windowLog;
  istart := src;
  iend := istart + srcSize;
  nbChunks := (srcSize div kMaxChunkSize) + Ord((srcSize mod kMaxChunkSize) <> 0);
  leftoverSize := 0;

  { Check that ZSTD_window_update() has been called for this chunk prior
    to passing it to this function. }
  { Loop through each chunk and generate sequences: }
  chunk := 0;
  while (chunk < nbChunks) and (sequences^.size < sequences^.capacity) do
  begin
    chunkStart := istart + chunk * kMaxChunkSize;
    remaining := size_t(iend - chunkStart);
    if remaining < kMaxChunkSize then chunkEnd := iend else chunkEnd := chunkStart + kMaxChunkSize;
    chunkSize := size_t(chunkEnd - chunkStart);
    prevSize := sequences^.size;

    { 1. Perform overflow correction if necessary. }
    if ZSTD_window_needOverflowCorrection(ldmState^.window, 0, maxDist, ldmState^.loadedDictEnd,
      chunkStart, chunkEnd) then
    begin
      ldmHSize := U32(1) shl params.hashLog;
      correction := ZSTD_window_correctOverflow(ldmState^.window, 0, maxDist, chunkStart);
      ZSTD_ldm_reduceTable(ldmState^.hashTable, ldmHSize, correction);
      { invalidate dictionaries on overflow correction }
      ldmState^.loadedDictEnd := 0;
    end;
    { 2. We enforce the maximum offset allowed. }
    ZSTD_window_enforceMaxDist(ldmState^.window, chunkEnd, maxDist, @ldmState^.loadedDictEnd, nil);
    { 3. Generate the sequences for the chunk, and get newLeftoverSize. }
    newLeftoverSize := ZSTD_ldm_generateSequences_internal(ldmState, sequences, params, chunkStart, chunkSize);
    if ERR_isError(newLeftoverSize) then
    begin
      Result := newLeftoverSize;
      Exit;
    end;
    { 4. We add the leftover literals from previous iterations to the first
         newly generated sequence, or add the `newLeftoverSize` if none are
         generated. }
    { Prepend the leftover literals from the last call }
    if prevSize < sequences^.size then
    begin
      Inc(sequences^.seq[prevSize].litLength, U32(leftoverSize));
      leftoverSize := newLeftoverSize;
    end
    else
      Inc(leftoverSize, chunkSize);
    Inc(chunk);
  end;
  Result := 0;
end;

procedure ZSTD_ldm_skipSequences(rawSeqStore: PRawSeqStore; srcSize: size_t; minMatch: U32);
var
  seq: PRawSeq;
begin
  while (srcSize > 0) and (rawSeqStore^.pos < rawSeqStore^.size) do
  begin
    seq := rawSeqStore^.seq + rawSeqStore^.pos;
    if srcSize <= seq^.litLength then
    begin
      { Skip past srcSize literals }
      Dec(seq^.litLength, U32(srcSize));
      Exit;
    end;
    Dec(srcSize, seq^.litLength);
    seq^.litLength := 0;
    if srcSize < seq^.matchLength then
    begin
      { Skip past the first srcSize of the match }
      Dec(seq^.matchLength, U32(srcSize));
      if seq^.matchLength < minMatch then
      begin
        { The match is too short, omit it }
        if rawSeqStore^.pos + 1 < rawSeqStore^.size then
          Inc(seq[1].litLength, seq[0].matchLength);
        Inc(rawSeqStore^.pos);
      end;
      Exit;
    end;
    Dec(srcSize, seq^.matchLength);
    seq^.matchLength := 0;
    Inc(rawSeqStore^.pos);
  end;
end;

{ If the sequence length is longer than remaining then the sequence is split
  between this block and the next.
  Returns the current sequence to handle, or if the rest of the block should
  be literals, it returns a sequence with offset == 0. }
function maybeSplitSequence(rawSeqStore: PRawSeqStore; remaining, minMatch: U32): TRawSeq;
var
  sequence: TRawSeq;
begin
  sequence := rawSeqStore^.seq[rawSeqStore^.pos];
  { Likely: No partial sequence }
  if remaining >= sequence.litLength + sequence.matchLength then
  begin
    Inc(rawSeqStore^.pos);
    Result := sequence;
    Exit;
  end;
  { Cut the sequence short (offset == 0 ==> rest is literals). }
  if remaining <= sequence.litLength then
    sequence.offset := 0
  else if remaining < sequence.litLength + sequence.matchLength then
  begin
    sequence.matchLength := remaining - sequence.litLength;
    if sequence.matchLength < minMatch then
      sequence.offset := 0;
  end;
  { Skip past `remaining` bytes for the future sequences. }
  ZSTD_ldm_skipSequences(rawSeqStore, remaining, minMatch);
  Result := sequence;
end;

procedure ZSTD_ldm_skipRawSeqStoreBytes(rawSeqStore: PRawSeqStore; nbBytes: size_t);
var
  currPos: U32;
  currSeq: TRawSeq;
begin
  currPos := U32(rawSeqStore^.posInSequence + nbBytes);
  while (currPos <> 0) and (rawSeqStore^.pos < rawSeqStore^.size) do
  begin
    currSeq := rawSeqStore^.seq[rawSeqStore^.pos];
    if currPos >= currSeq.litLength + currSeq.matchLength then
    begin
      Dec(currPos, currSeq.litLength + currSeq.matchLength);
      Inc(rawSeqStore^.pos);
    end
    else
    begin
      rawSeqStore^.posInSequence := currPos;
      Break;
    end;
  end;
  if (currPos = 0) or (rawSeqStore^.pos = rawSeqStore^.size) then
    rawSeqStore^.posInSequence := 0;
end;

function ZSTD_ldm_blockCompress(rawSeqStore: PRawSeqStore; ms: PZSTD_MatchState; seqStore: PSeqStore; rep: PU32;
  blockCompressor: TZSTD_BlockCompressor; src: Pointer; srcSize: size_t): size_t;
var
  minMatch: U32;
  istart, iend, ip: PByte;
  lastLLSize, newLitLength: size_t;
  sequence: TRawSeq;
  i: Integer;
begin
  minMatch := ms^.cParams.minMatch;
  istart := src;
  iend := istart + srcSize;
  ip := istart;

  { If using opt parser, use LDMs only as candidates rather than always accepting them }
  if ms^.cParams.strategy >= ZSTD_btopt then
  begin
    ms^.ldmSeqStore := rawSeqStore;
    lastLLSize := blockCompressor(ms, seqStore, rep, src, srcSize);
    ZSTD_ldm_skipRawSeqStoreBytes(rawSeqStore, srcSize);
    Result := lastLLSize;
    Exit;
  end;

  { Loop through each sequence and apply the block compressor to the literals }
  while (rawSeqStore^.pos < rawSeqStore^.size) and (ip < iend) do
  begin
    { maybeSplitSequence updates rawSeqStore->pos }
    sequence := maybeSplitSequence(rawSeqStore, U32(size_t(iend - ip)), minMatch);
    { End signal }
    if sequence.offset = 0 then
      Break;

    { Fill tables for block compressor }
    ZSTD_ldm_limitTableUpdate(ms, ip);
    ZSTD_ldm_fillFastTables(ms, ip);
    { Run the block compressor }
    newLitLength := blockCompressor(ms, seqStore, rep, ip, sequence.litLength);
    Inc(ip, sequence.litLength);
    { Update the repcodes }
    for i := ZSTD_REP_NUM - 1 downto 1 do
      rep[i] := rep[i - 1];
    rep[0] := sequence.offset;
    { Store the sequence }
    ZSTD_storeSeq(seqStore, newLitLength, ip - newLitLength, iend, sequence.offset + ZSTD_REP_NUM,
      sequence.matchLength);
    Inc(ip, sequence.matchLength);
  end;
  { Fill the tables for the block compressor }
  ZSTD_ldm_limitTableUpdate(ms, ip);
  ZSTD_ldm_fillFastTables(ms, ip);
  { Compress the last literals }
  Result := blockCompressor(ms, seqStore, rep, ip, size_t(iend - ip));
end;

end.
