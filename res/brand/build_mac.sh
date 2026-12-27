#!/usr/bin/env bash
# Build OlbelDesk.app and its dmg for Apple silicon, from the repository root.
# Needs Rust 1.81, Flutter 3.44.9, VCPKG_ROOT with the packages of vcpkg.json, create-dmg, GNU sed first in
# PATH, brand.local.env, and the generated bridge. Run it in a throwaway clone: it patches sources in place.
set -euo pipefail
./res/brand/apply_patches.sh
min=12.3
export MACOSX_DEPLOYMENT_TARGET=$min
sed -i -e "s/MACOSX_DEPLOYMENT_TARGET\=[0-9]*.[0-9]*/MACOSX_DEPLOYMENT_TARGET=$min/" build.py
sed -i -e "s/platform :osx, '.*'/platform :osx, '$min'/" flutter/macos/Podfile
sed -i -e "s/MACOSX_DEPLOYMENT_TARGET = [0-9]*.[0-9]*;/MACOSX_DEPLOYMENT_TARGET = $min;/" flutter/macos/Runner.xcodeproj/project.pbxproj
[ -n "${PACKAGE_ONLY:-}" ] || python3 build.py --flutter --hwcodec --unix-file-copy-paste --screencapturekit
app=flutter/build/macos/Build/Products/Release/OlbelDesk.app
# Sign with one lasting certificate, else macOS drops the screen recording and accessibility grants on every
# update. SIGN_KEYCHAIN: a keychain holding the identity SIGN_IDENTITY, its password in SIGN_KEYCHAIN_PASSWORD.
# Without them the signature is ad hoc. No hardened runtime: it would reject frameworks signed without a team.
identity=${SIGN_IDENTITY:--}
if [ -n "${SIGN_KEYCHAIN:-}" ]; then
  security unlock-keychain -p "$SIGN_KEYCHAIN_PASSWORD" "$SIGN_KEYCHAIN"
  old=()
  while IFS= read -r k; do old+=("$k"); done < <(security list-keychains -d user | sed -e 's/^ *"//' -e 's/"$//')
  trap 'security list-keychains -d user -s "${old[@]}"' EXIT
  security list-keychains -d user -s "${old[@]}" "$SIGN_KEYCHAIN"
fi
codesign --force --deep --sign "$identity" "$app"
codesign --force --sign "$identity" --entitlements flutter/macos/Runner/Release.entitlements "$app"
codesign --verify --deep --strict "$app"
# Our own release number, so that packages never replace each other.
version=$(sed -n 's/^pub const RELEASE: &str = "\(.*\)";$/\1/p' src/brand.rs)
[ -n "$version" ]
dmg="OlbelDesk-$version-arm64.dmg"
rm -f "$dmg"
create-dmg --volname "olbel Desk" --icon OlbelDesk.app 200 190 --hide-extension OlbelDesk.app \
  --window-size 800 400 --app-drop-link 600 185 "$dmg" "$app"
shasum -a 256 "$dmg"
