#!/bin/bash
# Build the optional arm64 iOS audio downloader on macOS with Xcode.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

git clone --quiet --depth 1 --branch 0.4.12 https://github.com/alexeichhorn/YouTubeKit.git "$OUT/YouTubeKit"
if [[ "$(git -C "$OUT/YouTubeKit" rev-parse HEAD)" != 7618e15c0fe10c8b0aff86b7241cd90cbe447f35 ]]; then
    echo "Unexpected YouTubeKit revision" >&2
    exit 1
fi

KIT="$OUT/YouTubeKit/Sources/YouTubeKit"
mkdir -p "$OUT/audio" "$ROOT/packages"
SOURCES=()
while IFS= read -r -d '' file; do
    SOURCES+=("$file")
done < <(find "$KIT" -name '*.swift' -print0)

cd "$OUT"
xcrun --sdk iphoneos swiftc -target arm64-apple-ios16.0 -parse-as-library \
    -module-name YouTubeKit -O -whole-module-optimization \
    -emit-object "${SOURCES[@]}" "$ROOT/src/MIYouTubeDownload.swift" \
    -emit-objc-header-path "$OUT/audio/MIYouTubeDownload.h" -o "$OUT/audio/YouTubeKit.o"
cp "$KIT"/Resources/*.js "$OUT/audio/"
cp "$OUT/YouTubeKit/LICENSE" "$OUT/audio/YouTubeKit-LICENSE"
(cd "$OUT/audio" && zip -q "$OUT/YouTubeAudio.zip" ./*)
mv "$OUT/YouTubeAudio.zip" "$ROOT/packages/YouTubeAudio.zip"
