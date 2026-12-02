#!/usr/bin/env bash
# Usage: ./build.sh /path/to/Minecraft-decrypted.ipa
# Needs: macOS, Xcode with the iOS 26 SDK (for UIGlassEffect), insert_dylib (Tyilo) on PATH.
# The output IPA is unsigned/ad-hoc: sign it with Sideloadly, AltStore, Feather, or your own cert.
set -euo pipefail

IN_IPA="${1:?usage: build.sh <decrypted game .ipa>}"
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$HERE/out"
rm -rf "$OUT" && mkdir -p "$OUT/work"

echo "[1/4] compiling GlacierClient.dylib"
xcrun -sdk iphoneos clang++ -arch arm64 -std=c++20 -fobjc-arc -O2 \
  -miphoneos-version-min=15.0 -dynamiclib \
  -install_name @executable_path/Frameworks/GlacierClient.dylib \
  -framework UIKit -framework Foundation -framework QuartzCore -framework CoreGraphics \
  -I"$HERE" \
  -o "$OUT/GlacierClient.dylib" \
  "$HERE/Overlay.mm" \
  "$HERE/Engine/GameCore.mm" \
  "$HERE/Engine/CombatModules.mm" \
  "$HERE/Engine/RenderModules.mm" \
  "$HERE/Engine/MovementModules.mm" \
  "$HERE/Engine/PlayerModules.mm" \
  "$HERE/Engine/OtherModules.mm"

echo "[2/4] unpacking IPA"
unzip -q "$IN_IPA" -d "$OUT/work"
APP="$(find "$OUT/work/Payload" -maxdepth 1 -name '*.app' | head -n1)"
[ -n "$APP" ] || { echo "no .app inside IPA"; exit 1; }
EXE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Info.plist")"

echo "[3/4] injecting into $EXE"
mkdir -p "$APP/Frameworks"
cp "$OUT/GlacierClient.dylib" "$APP/Frameworks/"
insert_dylib --strip-codesign --inplace --all-yes \
  "@executable_path/Frameworks/GlacierClient.dylib" "$APP/$EXE"
if command -v ldid >/dev/null; then ldid -S "$APP/Frameworks/GlacierClient.dylib"; fi

echo "[4/4] repacking"
( cd "$OUT/work" && zip -qry "$OUT/Minecraft-GlacierClient.ipa" Payload )
echo "done: $OUT/Minecraft-GlacierClient.ipa (re-sign before installing)"
