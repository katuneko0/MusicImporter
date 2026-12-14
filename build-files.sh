#!/bin/bash
# macOS + Xcode. Build the iOS Files edition using public frameworks.
set -euo pipefail

cd "$(dirname "$0")"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
app="$work/Payload/MusicImporter.app"
mkdir -p "$app" "$work/audio" packages

if [[ ! -f packages/YouTubeAudio.zip || src/MIYouTubeDownload.swift -nt packages/YouTubeAudio.zip || build-youtube.sh -nt packages/YouTubeAudio.zip ]]; then
    ./build-youtube.sh
fi
unzip -q packages/YouTubeAudio.zip -d "$work/audio"

target=arm64-apple-ios16.0
build=18
sources=(main AppDelegate ViewController MITrackEditorViewController MIIslandToast MITypes MIMediaBridge MIAudioExporter MIHistoryManager MIFileHistoryViewController)
for source in "${sources[@]}"; do
    xcrun --sdk iphoneos clang -target "$target" -fobjc-arc -O2 -Wall -Wextra \
        -Wno-deprecated-declarations -DMI_FILES_ONLY=1 -DMI_YOUTUBE_AUDIO=1 \
        -I"$work/audio" -c "src/$source.m" -o "$work/$source.o"
done
xcrun --sdk iphoneos swiftc -target "$target" "$work"/*.o "$work/audio/YouTubeKit.o" \
    -framework UIKit -framework QuartzCore -framework CoreGraphics -framework Foundation \
    -framework PhotosUI -framework AVFoundation -framework CoreMedia -framework UniformTypeIdentifiers -framework MediaPlayer \
    -o "$app/MusicImporter"

cp Resources/Info.plist LICENSE assets/Icon*.png "$work/audio/"*.js "$work/audio/YouTubeKit-LICENSE" "$app/"
plutil -remove NSSiriUsageDescription "$app/Info.plist"
plutil -insert NSAppleMusicUsageDescription -string "以前取り込んだ曲を探して履歴に戻すため、ミュージック内の曲名や追加日を読み取ります。" "$app/Info.plist"
plutil -replace CFBundleIdentifier -string com.katuneko.musicimporter.files "$app/Info.plist"
plutil -replace CFBundleDisplayName -string "MusicImporter Files" "$app/Info.plist"
plutil -replace CFBundleVersion -string "$build" "$app/Info.plist"
plutil -replace CFBundleShortVersionString -string 1.0.2 "$app/Info.plist"
plutil -insert CFBundleSupportedPlatforms -json '["iPhoneOS"]' "$app/Info.plist"
plutil -lint "$app/Info.plist"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
archive="MusicImporter-Files-$build.ipa"
(cd "$work" && zip -qr "$archive" Payload)
mv "$work/$archive" packages/
