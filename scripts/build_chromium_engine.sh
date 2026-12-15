#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 ]]; then
    echo "Usage: $0 APP_BUNDLE CACHE_DIRECTORY" >&2
    exit 2
fi

repo_dir="$(cd "$(dirname "$0")/.." && pwd)"
app_bundle="$1"
mkdir -p "$2"
cache_dir="$(cd "$2" && pwd)"
frameworks="$app_bundle/Contents/Frameworks"
notices="$app_bundle/Contents/Resources/ThirdParty/Chromium"
sources="$repo_dir/Sources/WebEngineBridges/Chromium"

# Official stable arm64 minimal build. The SHA-256 is pinned for the archive
# whose SHA-1 matches the CEF build index.
sdk_name='cef_binary_156.0.35+gee5e2fa+chromium-156.0.8078.149_macosarm64_minimal'
sdk_sha256='0e5581353f2afa0dcc514a11e64a69e3b168da04d5e85d92b8c820b69847d6fd'
archive="$cache_dir/$sdk_name.tar.xz"
sdk_dir="$cache_dir/$sdk_name"
framework='Chromium Embedded Framework.framework'

work_dir="$(mktemp -d "$cache_dir/chromium-stage.XXXXXX")"
trap 'rm -rf "$work_dir"' EXIT

verify_archive() {
    printf '%s  %s\n' "$sdk_sha256" "$1" | /usr/bin/shasum -a 256 -c >/dev/null
}

if [[ ! -d "$sdk_dir/Release/$framework" || ! -f "$sdk_dir/include/cef_api_hash.h" ]]; then
    if [[ ! -f "$archive" ]]; then
        url_name="${sdk_name//+/%2B}"
        /usr/bin/curl --fail --silent --show-error --location --retry 2 \
            "https://cef-builds.spotifycdn.com/$url_name.tar.xz" -o "$work_dir/cef.tar.xz"
        verify_archive "$work_dir/cef.tar.xz"
        mv "$work_dir/cef.tar.xz" "$archive"
    else
        verify_archive "$archive"
    fi
    /usr/bin/tar -xf "$archive" -C "$work_dir"
    # Two separate app builds may share the SDK cache.
    if ! mv -n "$work_dir/$sdk_name" "$cache_dir/" && [[ ! -d "$sdk_dir/Release/$framework" ]]; then
        exit 1
    fi
fi

developer_dir=/Library/Developer/CommandLineTools
if [[ ! -d "$developer_dir/SDKs/MacOSX.sdk" ]]; then
    developer_dir=/Applications/Xcode.app/Contents/Developer
fi
export DEVELOPER_DIR="$developer_dir"

flags=(-std=c++20 -O2 -target arm64-apple-macosx14.0 -I "$sdk_dir")
mkdir -p "$frameworks" "$notices"

/usr/bin/xcrun clang++ "${flags[@]}" -fobjc-arc -dynamiclib \
    "$sources/ChromiumBridge.mm" -F "$sdk_dir/Release" -framework 'Chromium Embedded Framework' \
    -framework AppKit -install_name '@rpath/IslandChromium.dylib' \
    -o "$frameworks/IslandChromium.dylib"
/usr/bin/xcrun clang++ "${flags[@]}" "$sources/ChromiumHelper.cc" -o "$work_dir/helper"

/usr/bin/ditto "$sdk_dir/Release/$framework" "$frameworks/$framework"
/bin/cp "$sdk_dir/LICENSE.txt" "$sdk_dir/CREDITS.html" "$notices/"

# Chromium chooses helpers by the main executable name and process type.
for suffix in '' ' (Alerts)' ' (GPU)' ' (Plugin)' ' (Renderer)'; do
    name="DynamicIsland Helper$suffix"
    identifier="com.dynamicisland.mac.helper"
    case "$suffix" in
        ' (Alerts)') identifier+=.alerts ;;
        ' (GPU)') identifier+=.gpu ;;
        ' (Plugin)') identifier+=.plugin ;;
        ' (Renderer)') identifier+=.renderer ;;
    esac
    helper="$frameworks/$name.app"
    mkdir -p "$helper/Contents/MacOS"
    /bin/cp "$work_dir/helper" "$helper/Contents/MacOS/$name"
    cat > "$helper/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key>
    <string>$name</string>
    <key>CFBundleIdentifier</key>
    <string>$identifier</string>
    <key>CFBundleName</key>
    <string>$name</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSBackgroundOnly</key>
    <true/>
</dict>
</plist>
PLIST
    /usr/bin/codesign --force --sign - "$helper"
done
