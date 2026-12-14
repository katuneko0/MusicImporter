#!/bin/bash
# MusicImporter (Objective-C / UIKit) cross-compilation build script on Linux
# Pipeline: clang19 (L1ghtmann / theos toolchain19 + iPhoneOS26.0.sdk) -> ldid -S (no entitlements) -> .ipa + project zip
set -euo pipefail

PROJ="$(cd "$(dirname "$0")" && pwd)"
SDK="${SDK:-$HOME/theos/sdks/iPhoneOS26.0.sdk}"
TC="${TC:-$HOME/theos/toolchain19/linux/iphone/bin}"
B="/tmp/musicimporter-build"

rm -rf "$B" && mkdir -p "$B/obj" "$PROJ/packages"

COMMON_CFLAGS=(
  -target arm64-apple-ios16.0
  -isysroot "$SDK"
  -fobjc-arc
  -O2
  -Wall -Wextra
  -F"$SDK/System/Library/SubFrameworks"
  -I"$PROJ/src"
)

SRCS=(
  "$PROJ/src/main.m"
  "$PROJ/src/AppDelegate.m"
  "$PROJ/src/ViewController.m"
  "$PROJ/src/MITrackEditorViewController.m"
  "$PROJ/src/MIHistoryViewController.m"
  "$PROJ/src/MIAboutViewController.m"
  "$PROJ/src/MIDiagnosticsViewController.m"
  "$PROJ/src/MIIslandToast.m"
  "$PROJ/src/MITypes.m"
  "$PROJ/src/MILogger.m"
  "$PROJ/src/MIBackupManager.m"
  "$PROJ/src/MIHistoryManager.m"
  "$PROJ/src/MISigningDetector.m"
  "$PROJ/src/MIDiagnostics.m"
  "$PROJ/src/MIDBCore.m"
  "$PROJ/src/MIMediaBridge.m"
  "$PROJ/src/Hotd0gCarrier.m"
  "$PROJ/src/Hotd0gShim.m"
)

OBJS=()
YOUTUBE="$PROJ/packages/YouTubeAudio.zip"
if [[ -f "$YOUTUBE" ]]; then
  mkdir -p "$B/youtube"
  unzip -q "$YOUTUBE" -d "$B/youtube"
  COMMON_CFLAGS+=(-I"$B/youtube" -DMI_YOUTUBE_AUDIO=1)
  OBJS+=("$B/youtube/YouTubeKit.o" -L"$SDK/usr/lib/swift" -Wl,-rpath,/usr/lib/swift)
else
  echo "Building without YouTube audio (see build-youtube.sh)"
fi
for src in "${SRCS[@]}"; do
  base="$(basename "$src" .m)"
  echo "[compile] $base.m"
  "$TC/clang" "${COMMON_CFLAGS[@]}" -c "$src" -o "$B/obj/${base}.o"
  OBJS+=("$B/obj/${base}.o")
done

echo "[link] MusicImporter (plain arm64, minOS 16.0)"
"$TC/clang" -target arm64-apple-ios16.0 -isysroot "$SDK" \
  "${OBJS[@]}" -o "$B/MusicImporter" \
  -framework UIKit \
  -framework QuartzCore \
  -framework CoreGraphics \
  -framework Foundation \
  -framework FileProvider \
  -framework PhotosUI \
  -framework AVFoundation \
  -framework CoreMedia \
  -framework UniformTypeIdentifiers \
  -lsqlite3 \
  -F"$SDK/System/Library/SubFrameworks"

echo "[sign] ad-hoc sign via ldid -S (no entitlements)"
"$TC/ldid" -S "$B/MusicImporter"

# Stage Payload under /tmp to avoid workspace setgid/permission quirks
rm -rf "$B/ipa" && mkdir -p "$B/ipa/Payload/MusicImporter.app"
cp "$B/MusicImporter" "$B/ipa/Payload/MusicImporter.app/MusicImporter"
cp "$PROJ/Resources/Info.plist" "$B/ipa/Payload/MusicImporter.app/Info.plist"
cp "$PROJ/LICENSE" "$B/ipa/Payload/MusicImporter.app/LICENSE"
if [[ -d "$B/youtube" ]]; then
  cp "$B/youtube/"*.js "$B/youtube/YouTubeKit-LICENSE" "$B/ipa/Payload/MusicImporter.app/"
fi
for icon in "$PROJ"/assets/Icon*.png; do
  cp "$icon" "$B/ipa/Payload/MusicImporter.app/"
done

find "$B/ipa" -type d -exec chmod g-s {} +
find "$B/ipa" -type d -exec chmod 0755 {} +
chmod 0755 "$B/ipa/Payload/MusicImporter.app/MusicImporter"
chmod 0644 "$B/ipa/Payload/MusicImporter.app/Info.plist"
chmod 0644 "$B/ipa/Payload/MusicImporter.app/LICENSE"
chmod 0644 "$B/ipa/Payload/MusicImporter.app/"Icon*.png

rm -f "$PROJ/packages/MusicImporter.ipa" "$PROJ/packages/MusicImporter-project.zip"
(cd "$B/ipa" && zip -qr "$PROJ/packages/MusicImporter.ipa" Payload)

# Stage MusicImporter-project.zip (source + build script + README + LICENSE + tests + vendor without .git)
rm -rf "$B/srczip" && mkdir -p "$B/srczip/MusicImporter"
cp -R "$PROJ/src" "$B/srczip/MusicImporter/"
cp -R "$PROJ/Resources" "$B/srczip/MusicImporter/"
cp -R "$PROJ/assets" "$B/srczip/MusicImporter/"
cp -R "$PROJ/tests" "$B/srczip/MusicImporter/"
mkdir -p "$B/srczip/MusicImporter/vendor/hotd0g"
(cd "$PROJ/vendor/hotd0g" && tar --exclude='.git' -cf - .) | (cd "$B/srczip/MusicImporter/vendor/hotd0g" && tar -xf -)

for f in build.sh build-youtube.sh build-files.sh README.md LICENSE .gitignore; do
  if [ -f "$PROJ/$f" ]; then
    cp "$PROJ/$f" "$B/srczip/MusicImporter/"
  fi
done

find "$B/srczip" -type d -exec chmod g-s {} +
find "$B/srczip" -type d -exec chmod 0755 {} +
find "$B/srczip" -type f -exec chmod 0644 {} +
chmod 0755 "$B/srczip/MusicImporter/build.sh"
chmod 0755 "$B/srczip/MusicImporter/build-youtube.sh"
chmod 0755 "$B/srczip/MusicImporter/build-files.sh"
chmod 0755 "$B/srczip/MusicImporter/tests/run_tests.sh"

(cd "$B/srczip" && zip -qr "$PROJ/packages/MusicImporter-project.zip" MusicImporter)

echo "Built packages:"
ls -lh "$PROJ/packages/MusicImporter.ipa" "$PROJ/packages/MusicImporter-project.zip"
