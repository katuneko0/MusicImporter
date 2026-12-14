#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_BIN="/tmp/musicimporter-host-tests"
TC="${TC:-$HOME/theos/toolchain19/linux/iphone/bin}"
SDK="${SDK:-$HOME/theos/sdks/iPhoneOS26.0.sdk}"

echo "=== 1. Host DB Core + Backup Unit Tests (x86_64 Linux) ==="
clang \
  -std=gnu11 \
  -O2 -g \
  -Wall -Wextra \
  -Wno-objc-root-class \
  -Wno-nullability-completeness \
  -fobjc-runtime=gcc \
  -fconstant-string-class=MIConstantString \
  -fblocks \
  -I"$ROOT/tests/host_shim" \
  -I"$ROOT/tests/host_shim/include" \
  -I"$ROOT/src" \
  -I/usr/lib/gcc/x86_64-linux-gnu/13/include \
  "$ROOT/tests/host_shim/HostFoundation.m" \
  "$ROOT/src/MITypes.m" \
  "$ROOT/src/MILogger.m" \
  "$ROOT/src/MIBackupManager.m" \
  "$ROOT/src/MIHistoryManager.m" \
  "$ROOT/src/MISigningDetector.m" \
  "$ROOT/src/MIDiagnostics.m" \
  "$ROOT/src/Hotd0gCarrier.m" \
  "$ROOT/src/MIDBCore.m" \
  "$ROOT/tests/test_db_core.m" \
  -L/usr/lib/x86_64-linux-gnu \
  -l:libobjc.so.4 \
  -l:libsqlite3.so.0 \
  -lpthread \
  -lm \
  -o "$OUT_BIN"

"$OUT_BIN"

echo ""
echo "=== 2. iOS Target Compile-Time & Symbol Check for src/Hotd0gShim.m & MIMediaBridge.m (XPC is device-only) ==="
if [ -x "$TC/clang" ] && [ -d "$SDK" ]; then
  SHIM_OBJ="/tmp/musicimporter-shim-check.o"
  CARRIER_OBJ="/tmp/musicimporter-carrier-check.o"
  BRIDGE_OBJ="/tmp/musicimporter-bridge-check.o"
  "$TC/clang" -target arm64-apple-ios16.0 -isysroot "$SDK" -fobjc-arc -Wall -Wextra \
    -Werror=implicit-function-declaration -F"$SDK/System/Library/SubFrameworks" \
    -I"$ROOT/src" -c "$ROOT/src/Hotd0gShim.m" -o "$SHIM_OBJ"
  "$TC/clang" -target arm64-apple-ios16.0 -isysroot "$SDK" -fobjc-arc -Wall -Wextra \
    -Werror=implicit-function-declaration -F"$SDK/System/Library/SubFrameworks" \
    -I"$ROOT/src" -c "$ROOT/src/Hotd0gCarrier.m" -o "$CARRIER_OBJ"
  "$TC/clang" -target arm64-apple-ios16.0 -isysroot "$SDK" -fobjc-arc -Wall -Wextra \
    -Werror=implicit-function-declaration -F"$SDK/System/Library/SubFrameworks" \
    -I"$ROOT/src" -c "$ROOT/src/MIMediaBridge.m" -o "$BRIDGE_OBJ"

  # Avoid grep -q with pipefail (SIGPIPE when echo exceeds pipe buffer) by draining stdin via >/dev/null
  NM_OUT="$("$TC/nm" "$SHIM_OBJ" "$CARRIER_OBJ")"
  for sym in _hd_connect _hd_grant _hd_photos_grant _hd_fid_grant _hd_control_diagnostic _hd_reset_connection _hd_connect_privileged _hd_probe_carrier_privileged _HDRebuildBookmarkWithKey '_OBJC_CLASS_$_HDCarrierResolver'; do
    printf '%s\n' "$NM_OUT" | grep -F -- "$sym" >/dev/null || { echo "Missing symbol: $sym"; exit 1; }
  done
  SHIM_STR="$("$TC/strings" "$SHIM_OBJ" "$CARRIER_OBJ")"
  for needle in "attempt=1/2" "attempt=2/2" "setClasses:forSelector:argumentIndex:ofReply:" "FPSandboxingURLWrapper" "VCVoiceShortcutManagerXPCInterface" ".carrier" "iCloud Drive" "own Documents/.carrier"; do
    printf '%s\n' "$SHIM_STR" | grep -F -- "$needle" >/dev/null || { echo "Missing shim/carrier string: $needle"; exit 1; }
  done
  BRIDGE_STR="$("$TC/strings" "$BRIDGE_OBJ")"
  for needle in "MusicImporter 1.0.1" "inspectTemplateForDatabaseAtPath:tempCopyDir:mediaRoot:grantBlock:logger:error:" "readAudioMetadataAtURL:completion:" "executeBatchImportWithTracks:logger:progress:" "deleteHistoryEntry:logger:outSiriGuidance:error:" "normalizeArtworkFromImage:" "runReadOnlyDiagnosticsWithSigningInfo:" "restoreDiagnosticCandidates:outAddedCount:error:"; do
    printf '%s\n' "$BRIDGE_STR" | grep -F -- "$needle" >/dev/null || { echo "Missing bridge string: $needle"; exit 1; }
  done
  rm -f "$SHIM_OBJ" "$CARRIER_OBJ" "$BRIDGE_OBJ"
  echo "  [PASS] src/Hotd0gShim.m, Hotd0gCarrier.m & MIMediaBridge.m arm64-apple-ios16.0 compile + symbol/string check (runtime XPC requires real iOS device)"
else
  echo "  [SKIP] Theos iOS toolchain/SDK not found at $TC / $SDK"
fi
