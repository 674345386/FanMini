#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

if [[ "$(uname -m)" != arm64 ]]; then
  echo "请使用 Apple 芯片 Mac 的原生终端构建。" >&2
  exit 1
fi

mkdir -p dist
BUILD="$(mktemp -d "$PWD/dist/.fanmini.XXXXXXXX")"
trap 'rm -rf "$BUILD"' EXIT
STAGE="$BUILD/风扇.app"
mkdir -p "$STAGE/Contents/MacOS" "$STAGE/Contents/Resources"

clang -c -O2 -Wall -Wextra -mmacosx-version-min=14.0 -o "$BUILD/smc.o" smc.c

swiftc -O -target arm64-apple-macosx14.0 \
  -import-objc-header smc.h \
  -framework AppKit -framework SwiftUI -framework IOKit \
  "$BUILD/smc.o" main.swift SMCClient.swift ContentView.swift \
  -o "$STAGE/Contents/MacOS/FanMini"

cat > "$STAGE/Contents/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>zh-Hans</string>
  <key>CFBundleExecutable</key>
  <string>FanMini</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>local.cppeng.fanmini</string>
  <key>CFBundleDisplayName</key>
  <string>风扇</string>
  <key>CFBundleName</key>
  <string>风扇</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>1.0.0</string>
  <key>CFBundleVersion</key>
  <string>1</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.utilities</string>
</dict>
</plist>
EOF

swiftc -O -framework AppKit IconDraw.swift -o "$BUILD/icondraw"
"$BUILD/icondraw" "$BUILD/icon.png"
iconset="$BUILD/FanMini.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" "$BUILD/icon.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z "$((size*2))" "$((size*2))" "$BUILD/icon.png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$STAGE/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$STAGE"
ditto -c -k --keepParent --norsrc "$STAGE" "$BUILD/FanMini.zip"
rm -rf "dist/风扇.app"
mv "$STAGE" dist/
mv "$BUILD/FanMini.zip" dist/
echo "已生成 dist/风扇.app 和 dist/FanMini.zip"
