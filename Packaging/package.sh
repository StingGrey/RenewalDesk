#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="${1:-$PWD/.build}"
out="${2:-$PWD/dist}"
identity="${SIGN_IDENTITY:--}"
swift build -c release --scratch-path "$scratch" -j 3
bin="$scratch/release"
mkdir -p "$out"
tmp="$(mktemp -d "$scratch/export.XXXXXX")"
app="$tmp/签名助手.app"
helpers="$app/Contents/Helpers"
manager="$helpers/RenewalDesk.app"
make_bundle() {
    local path="$1" executable="$2" bundle="$3" name="$4" accessory="$5"
    mkdir -p "$path/Contents/MacOS" "$path/Contents/Resources"
    cp "$bin/$executable" "$path/Contents/MacOS/$executable"
    cp Packaging/Renewal.icns "$path/Contents/Resources/Renewal.icns"
    cat >"$path/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>$bundle</string>
<key>CFBundleExecutable</key><string>$executable</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleDisplayName</key><string>$name</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>Renewal.icns</string>
<key>CFBundleDevelopmentRegion</key><string>zh-Hans</string>
<key>CFBundleShortVersionString</key><string>1.4.0</string>
<key>CFBundleVersion</key><string>10</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><$accessory/>
<key>NSHighResolutionCapable</key><true/>
<key>NSPrincipalClass</key><string>NSApplication</string>
<key>NSLocalNetworkUsageDescription</key><string>通过 Xcode 连接已配对的 iPhone 或 iPad，核对版本并安装已签名应用。</string>
</dict></plist>
EOF
    plutil -lint "$path/Contents/Info.plist"
}
make_bundle "$app" RenewMenu com.btorn.RenewalDesk 签名助手 true
make_bundle "$manager" RenewalDesk com.btorn.RenewalDesk.Manager 签名管理 false
cp "$bin/RenewWorker" "$helpers/RenewWorker"
for path in "$manager" "$helpers/RenewWorker" "$app"; do
    codesign --force --options runtime --timestamp=none --sign "$identity" "$path"
done
codesign --verify --strict --deep "$app"
if test -e "$out/签名助手.app"; then
    mv "$out/签名助手.app" "$tmp/previous.app"
fi
ditto "$app" "$out/签名助手.app"
codesign --verify --strict --deep "$out/签名助手.app"
