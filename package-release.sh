#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
DESTINATION="${1:?Usage: bash package-release.sh /absolute/path/new-release-directory}"
[[ "$DESTINATION" = /* && ! -e "$DESTINATION" && ! -L "$DESTINATION" ]] || { echo 'Use a new absolute output directory' >&2; exit 1; }
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z]+(\.[0-9A-Za-z]+)*)?$ ]]; then
    echo 'Info.plist의 배포 버전을 확인하세요.' >&2
    exit 2
fi
# Match build.sh's single local development identity. Resolve it once before
# building so a different certificate in the packaged app is always rejected.
if [[ -z "${PLUSCODEX_SIGN_IDENTITY:-}" && -z "${CI:-}" ]]; then
    PLUSCODEX_SIGN_IDENTITY=$(security find-identity -v -p codesigning | awk '/"Apple Development:/ { print $2 }')
fi
if [[ ! "${PLUSCODEX_SIGN_IDENTITY:-}" =~ ^[0-9A-Fa-f]{40}$ ]]; then
    echo '배포 서명 인증서를 하나로 지정하세요. PLUSCODEX_SIGN_IDENTITY에 인증서의 SHA-1 지문 40자리를 넣을 수 있습니다.' >&2
    exit 2
fi
export PLUSCODEX_SIGN_IDENTITY

PARENT=$(dirname "$DESTINATION")
mkdir -p "$PARENT"
STAGE=$(mktemp -d "$PARENT/.pluscodex-release.XXXXXX")
DMG="$STAGE/PlusCodex-$VERSION.dmg"
MOUNT_PATH="$STAGE/mount"
APPCAST_STAGE="$STAGE/appcast"
ZIP="$APPCAST_STAGE/PlusCodex-$VERSION.zip"
MOUNTED=false
cleanup() {
    if [[ "$MOUNTED" == true ]]; then
        hdiutil detach "$MOUNT_PATH" >/dev/null || return 1
    fi
    rm -rf "$STAGE"
}
trap cleanup EXIT
mkdir "$MOUNT_PATH" "$APPCAST_STAGE"
bash package-dmg.sh "$DMG"

# package-dmg.sh rebuilds the app. Verify the final DMG copy and use that same copy for Sparkle.
hdiutil attach "$DMG" -readonly -nobrowse -mountpoint "$MOUNT_PATH"
MOUNTED=true
APP="$MOUNT_PATH/PlusCodex.app"
codesign --verify --deep --strict "$APP"
codesign --verify --strict -R="anchor apple generic and certificate leaf = H\"$PLUSCODEX_SIGN_IDENTITY\"" "$APP"
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"
hdiutil detach "$MOUNT_PATH"
MOUNTED=false

cp RELEASE_NOTES.md "$APPCAST_STAGE/PlusCodex-$VERSION.md"
build/sparkle/bin/generate_appcast --account PlusCodex --maximum-deltas 0 \
    --embed-release-notes \
    --download-url-prefix "https://github.com/hyxx-su/PlusCodex/releases/download/v$VERSION/" \
    --link https://github.com/hyxx-su/PlusCodex "$APPCAST_STAGE"
xcrun swift VerifyRelease.swift "$APPCAST_STAGE"
mkdir "$DESTINATION"
mv "$DMG" "$ZIP" "$APPCAST_STAGE/appcast.xml" "$DESTINATION/"
echo "Release artifacts: $DESTINATION"
