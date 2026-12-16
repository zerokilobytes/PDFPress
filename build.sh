#!/bin/zsh
# Builds "PDF Press.app" (Apple Silicon + Intel) into ./build.
# Usage: ./build.sh            build the app
#        ./build.sh --zip      also make build/PDF-Press.zip for a GitHub release
set -e
cd "$(dirname "$0")"
APP="build/PDF Press.app"
rm -rf "$APP" build/AppIcon.iconset build/obj
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" build/obj

for arch in arm64 x86_64; do
  swiftc -parse-as-library -O -swift-version 5 -target $arch-apple-macos14.0 \
    -o build/obj/PDFPress-$arch Sources/PDFPress.swift
done
lipo -create -output "$APP/Contents/MacOS/PDFPress" build/obj/PDFPress-arm64 build/obj/PDFPress-x86_64

cp Info.plist "$APP/Contents/Info.plist"
swift make_icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force --deep -s - "$APP"
echo "Built $APP"

if [[ "$1" == "--zip" ]]; then
  rm -f build/PDF-Press.zip
  ditto -c -k --keepParent "$APP" build/PDF-Press.zip
  echo "Zipped build/PDF-Press.zip"
fi
