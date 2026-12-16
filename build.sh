#!/bin/zsh
# Builds "PDF Press.app" (Apple Silicon + Intel) into ./build.
# Usage: ./build.sh            build the app
#        ./build.sh --zip      also make build/PDF-Press.zip for a GitHub release
set -e
cd "$(dirname "$0")"
APP="build/PDF Press.app"

swift build -c release --arch arm64 --arch x86_64
BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/PDFPress"

rm -rf "$APP" build/AppIcon.iconset
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/PDFPress"
cp Support/Info.plist "$APP/Contents/Info.plist"
swift Scripts/make_icon.swift build/AppIcon.iconset
iconutil -c icns build/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"
codesign --force --deep -s - "$APP"
echo "Built $APP ($(lipo -archs "$APP/Contents/MacOS/PDFPress"))"

if [[ "$1" == "--zip" ]]; then
  rm -f build/PDF-Press.zip
  ditto -c -k --keepParent "$APP" build/PDF-Press.zip
  echo "Zipped build/PDF-Press.zip"
fi
