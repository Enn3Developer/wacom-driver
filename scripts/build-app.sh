#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Builds .build/WacomDriver.app.
#
#   scripts/build-app.sh            build for this Mac
#   scripts/build-app.sh 1.2.0      release build: universal, hardened, stamped with a version
#
# Signs with a Developer ID when the keychain has one, then with a "WacomDriver Local Signing"
# certificate if there is one. Otherwise the signature is ad hoc and macOS asks for
# Accessibility again after every rebuild.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION=${1:-}
APP=.build/WacomDriver.app
BUILD=(swift build -c release)
SIGN=(codesign --force)
if [ -n "$VERSION" ]; then
    BUILD+=(--arch arm64 --arch x86_64)
    SIGN+=(--options runtime --timestamp)
fi

"${BUILD[@]}"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$("${BUILD[@]}" --show-bin-path)/wacom-driver" "$APP/Contents/MacOS/"
cp Resources/Info.plist "$APP/Contents/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"
if [ -n "$VERSION" ]; then
    plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
fi

IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')
if [ -z "$IDENTITY" ] && [ -z "$VERSION" ]; then
    # A local self-signed identity (see README) keeps the Accessibility grant across rebuilds,
    # which an ad hoc signature loses every time. Not for releases: Gatekeeper rejects it elsewhere.
    IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/WacomDriver Local Signing/ {print $2; exit}')
fi
if [ -n "$VERSION" ] && [ -z "$IDENTITY" ]; then
    echo "A release needs a Developer ID Application certificate in the keychain." >&2
    exit 1
fi
"${SIGN[@]}" --sign "${IDENTITY:--}" "$APP"
