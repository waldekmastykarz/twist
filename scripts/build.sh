#!/bin/zsh
# Builds Twist.app and installs it into /Applications.
set -euo pipefail
cd "${0:A:h}/.."

swift build -c release --product Twist

app=build/Twist.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/Twist" "$app/Contents/MacOS/Twist"
cp Resources/Info.plist "$app/Contents/Info.plist"

iconset=build/AppIcon.iconset
rm -rf "$iconset" && mkdir -p "$iconset"
swift scripts/make-icon.swift build/icon-1024.png
for s in 16 32 128 256 512; do
  sips -z $s $s build/icon-1024.png --out "$iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s * 2)) $((s * 2)) build/icon-1024.png --out "$iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$app/Contents/Resources/AppIcon.icns"

codesign --force --sign - --timestamp=none "$app"

if [[ "${1:-}" != "--no-install" ]]; then
  rm -rf /Applications/Twist.app
  cp -R "$app" /Applications/Twist.app
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f /Applications/Twist.app
  /System/Library/CoreServices/pbs -update
  echo "Installed /Applications/Twist.app"
fi
