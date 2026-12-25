{ ZstdDefines.inc - shared compiler settings for the pure Pascal zstd port }

{$IFDEF FPC}
  {$MODE DELPHI}
  {$ASMMODE INTEL}
  {$IFDEF CPU64}{$DEFINE CPU64BITS}{$ENDIF}
  {$DEFINE HAS_INLINE}
{$ELSE}
  { Delphi: CPU64BITS exists since XE8; older 64-bit compilers define CPUX64 / WIN64 }
  {$IFDEF CPUX64}{$DEFINE CPU64BITS}{$ENDIF}
  {$IFDEF WIN64}{$DEFINE CPU64BITS}{$ENDIF}
  {$IF CompilerVersion >= 18}{$DEFINE HAS_INLINE}{$IFEND}
{$ENDIF}

{$POINTERMATH ON}   { pointer arithmetic / indexing on typed pointers }
{$Q-}               { overflow checks off : the algorithms rely on wrap-around }
{$R-}               { range checks off : arrays are indexed through pointers }
{$B-}               { short-circuit boolean evaluation }
{$T-}               { untyped @ operator }
{$Z1}               { 1-byte enums (internal structures only) }

{ Multithreaded compression (ZSTD_c_nbWorkers >= 1).
  Available on Windows (Delphi / FPC) and on Unix with FPC.
  Define ZSTD_NO_MULTITHREAD in the project options to build without it:
  setting nbWorkers <> 0 then returns parameter_unsupported, as in a C build
  without ZSTD_MULTITHREAD. }
{$IFNDEF MSWINDOWS}
  {$IFNDEF FPC}{$DEFINE ZSTD_NO_MULTITHREAD}{$ENDIF}
  {$IFNDEF UNIX}{$DEFINE ZSTD_NO_MULTITHREAD}{$ENDIF}
{$ENDIF}
