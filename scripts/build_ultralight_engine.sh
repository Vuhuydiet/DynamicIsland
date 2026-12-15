#!/usr/bin/env bash
set -euo pipefail

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 <app-bundle-path> <cache-dir>" >&2
    exit 2
fi

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$1"
CACHE="$2"
VERSION="2.0.0-beta.3"
SHA256="48be6b4788e1f6df8dcdf748aa0c2f67ff0fd84608e32d1e97549124b115feb8"
ARCHIVE="$CACHE/ul-sdk-$VERSION-mac-arm64-free.7z"
SDK="$CACHE/ul-sdk-$VERSION-mac-arm64-free"

mkdir -p "$CACHE"

verify() {
    local checksum
    checksum=$(shasum -a 256 "$1")
    [ "${checksum%% *}" = "$SHA256" ]
}

if [ ! -f "$SDK/VERSION.txt" ]; then
    SCRATCH="$(mktemp -d "$CACHE/ultralight.XXXXXX")"
    trap 'rm -rf "$SCRATCH"' EXIT
    if [ ! -f "$ARCHIVE" ] || ! verify "$ARCHIVE"; then
        curl -fLsS --retry 2 -o "$SCRATCH/sdk.7z" \
            "https://ultralig.ht/api/v1/sdk/download?platform=macos-arm64&version=$VERSION"
        if ! verify "$SCRATCH/sdk.7z"; then
            echo "Ultralight SDK download failed checksum verification." >&2
            exit 1
        fi
        mv -f "$SCRATCH/sdk.7z" "$ARCHIVE"
    fi
    mkdir "$SCRATCH/sdk"
    tar -xf "$ARCHIVE" -C "$SCRATCH/sdk"
    mv "$SCRATCH/sdk" "$SDK"
fi

if [ "$(cat "$SDK/VERSION.txt")" != "$VERSION" ]; then
    echo "Wrong Ultralight SDK version in $SDK." >&2
    exit 1
fi

FRAMEWORKS="$APP/Contents/Frameworks"
RESOURCES="$APP/Contents/Resources/Ultralight"
mkdir -p "$FRAMEWORKS/Ultralight" "$RESOURCES"

DEVTOOLS="${DEVELOPER_DIR:-/Library/Developer/CommandLineTools}"
if [ ! -d "$DEVTOOLS" ]; then
    DEVTOOLS="/Applications/Xcode.app/Contents/Developer"
fi

DEVELOPER_DIR="$DEVTOOLS" xcrun --sdk macosx clang -arch arm64 -mmacosx-version-min=14.0 \
    -O2 -fobjc-arc -dynamiclib -I "$SDK/include" -L "$SDK/bin" \
    -framework AppKit -framework CoreGraphics -lAppCore -lUltralight -lUltralightCore -lWebCore \
    -Wl,-rpath,@loader_path/Ultralight -Wl,-install_name,@rpath/IslandUltralight.dylib \
    "$ROOT/Sources/WebEngineBridges/Ultralight/IslandUltralight.m" -o "$FRAMEWORKS/IslandUltralight.dylib"

# Stage runtime libraries and resources only. The SDK's license and attribution
# accompany the app because they govern use and redistribution of these files.
cp "$SDK/bin/"*.dylib "$FRAMEWORKS/Ultralight/"
cp "$SDK/resources/"* "$SDK/license/"* "$RESOURCES/"
