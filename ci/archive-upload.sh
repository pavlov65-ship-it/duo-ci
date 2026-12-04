#!/bin/bash
# TinyFlips -> TestFlight. Usage: ci/archive-upload.sh signing|archive|upload|cleanup
# Runs on a public repo: never add `set -x`, never print secrets, never upload anything from $WORK as an artifact.
# The app source (private repo) has no Xcode project: one is generated here with xcodegen from app/TinyFlips.
set -euo pipefail

APP=TinyFlips
BUNDLE=com.yaropvlv.tinyflips
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/app/$APP"
BUILD="$ROOT/build/tf"
WORK="${RUNNER_TEMP:?}/tf-signing"
KEYCHAIN="$WORK/tf.keychain-db"
PROFILES="$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"
PB=/usr/libexec/PlistBuddy

need() { for v in "$@"; do [ -n "${!v:-}" ] || { echo "missing secret $v" >&2; exit 1; }; done; }

signing() {
  umask 077
  need DIST_P12_BASE64 DIST_P12_PASSWORD PROFILE_BASE64
  mkdir -p "$WORK" "$PROFILES"
  printf '%s' "$DIST_P12_BASE64" | base64 -D > "$WORK/dist.p12"
  printf '%s' "$PROFILE_BASE64" | base64 -D > "$WORK/profile.mobileprovision"
  local kp; kp="$(openssl rand -hex 24)"
  security create-keychain -p "$kp" "$KEYCHAIN"
  security set-keychain-settings -lut 3600 "$KEYCHAIN"
  security unlock-keychain -p "$kp" "$KEYCHAIN"
  security import "$WORK/dist.p12" -k "$KEYCHAIN" -P "$DIST_P12_PASSWORD" -T /usr/bin/codesign -T /usr/bin/security >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$kp" "$KEYCHAIN" >/dev/null
  # shellcheck disable=SC2046
  security list-keychains -d user -s "$KEYCHAIN" $(security list-keychains -d user | tr -d '"')
  rm -f "$WORK/dist.p12"
  security cms -D -i "$WORK/profile.mobileprovision" > "$WORK/profile.plist" 2>/dev/null
  local uuid; uuid="$($PB -c 'Print :UUID' "$WORK/profile.plist")"
  cp "$WORK/profile.mobileprovision" "$PROFILES/$uuid.mobileprovision"
  security find-identity -v -p codesigning "$KEYCHAIN" | grep -c "Apple Distribution" >/dev/null \
    || { echo "no valid Apple Distribution identity in the keychain" >&2; exit 1; }
  echo "signing material installed"
}

icon() { # $1 = asset catalog to create. The app's own icon wins; otherwise a placeholder cut from the watch lid render.
  if [ -d "$SRC/Assets.xcassets/AppIcon.appiconset" ]; then cp -R "$SRC/Assets.xcassets" "$1"; echo "icon: app asset catalog"; return; fi
  local set="$1/AppIcon.appiconset" from
  mkdir -p "$set"
  if [ -f "$SRC/AppIcon.png" ]; then
    sips -s format png -z 1024 1024 "$SRC/AppIcon.png" --out "$set/icon.png" >/dev/null; echo "icon: app AppIcon.png"
  else
    from="$SRC/Resources/b4_cover.jpg"
    [ -f "$from" ] || from="$(find "$SRC/Resources" -maxdepth 1 -name '*.jpg' | sort | head -n 1)"
    [ -f "$from" ] || { echo "no image for the app icon" >&2; exit 1; }
    sips -s format png -c 1160 1160 "$from" --out "$WORK/icon-crop.png" >/dev/null
    sips -z 1024 1024 "$WORK/icon-crop.png" --out "$set/icon.png" >/dev/null; echo "icon: placeholder"
  fi
  printf '{"info":{"author":"xcode","version":1}}\n' > "$1/Contents.json"
  printf '{"images":[{"filename":"icon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}\n' > "$set/Contents.json"
}

archive() {
  need BUILD_NUMBER
  rm -rf "$BUILD"; mkdir -p "$BUILD/src" "$BUILD/gen" "$WORK"
  cp "$SRC"/*.swift "$BUILD/src/"
  # Info.plist: drop the simulator-only keys, set build number and export compliance (no non-exempt encryption).
  local plist="$BUILD/gen/Info.plist"
  cp "$SRC/Info.plist" "$plist"
  for k in CFBundleSupportedPlatforms DTPlatformName ITSAppUsesNonExemptEncryption; do $PB -c "Delete :$k" "$plist" 2>/dev/null || true; done
  $PB -c "Set :CFBundleVersion $BUILD_NUMBER" "$plist"
  $PB -c "Add :ITSAppUsesNonExemptEncryption bool false" "$plist"
  local min; min="$($PB -c 'Print :MinimumOSVersion' "$plist" 2>/dev/null || echo 18.0)"
  $PB -c "Delete :MinimumOSVersion" "$plist" 2>/dev/null || true
  icon "$BUILD/gen/Assets.xcassets"
  # Privacy manifest (required-reason APIs: UserDefaults, system uptime) unless the app ships its own.
  if [ ! -f "$SRC/Resources/PrivacyInfo.xcprivacy" ]; then
    cat > "$BUILD/gen/PrivacyInfo.xcprivacy" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>NSPrivacyTracking</key><false/>
<key>NSPrivacyTrackingDomains</key><array/>
<key>NSPrivacyCollectedDataTypes</key><array/>
<key>NSPrivacyAccessedAPITypes</key><array>
<dict><key>NSPrivacyAccessedAPIType</key><string>NSPrivacyAccessedAPICategoryUserDefaults</string>
<key>NSPrivacyAccessedAPITypeReasons</key><array><string>CA92.1</string></array></dict>
<dict><key>NSPrivacyAccessedAPIType</key><string>NSPrivacyAccessedAPICategorySystemBootTime</string>
<key>NSPrivacyAccessedAPITypeReasons</key><array><string>35F9.1</string></array></dict>
</array>
</dict></plist>
XML
  fi
  security cms -D -i "$WORK/profile.mobileprovision" > "$WORK/profile.plist" 2>/dev/null
  local team pname
  team="$($PB -c 'Print :TeamIdentifier:0' "$WORK/profile.plist")"
  pname="$($PB -c 'Print :Name' "$WORK/profile.plist")"
  local privacy=""
  [ -f "$BUILD/gen/PrivacyInfo.xcprivacy" ] && privacy='      - path: gen/PrivacyInfo.xcprivacy
        buildPhase: resources'
  cat > "$BUILD/project.yml" <<YML
name: $APP
targets:
  $APP:
    type: application
    platform: iOS
    deploymentTarget: "$min"
    sources:
      - path: src
      - path: gen/Assets.xcassets
$privacy
    postBuildScripts:
      # Same layout as ci/build-sim.sh: everything in Resources/ goes to the bundle root, untouched.
      - name: Flat resources
        basedOnDependencyAnalysis: false
        script: |
          if [ -d "$SRC/Resources" ]; then cp -R "$SRC/Resources/." "\$TARGET_BUILD_DIR/\$UNLOCALIZED_RESOURCES_FOLDER_PATH/"; fi
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: $BUNDLE
        INFOPLIST_FILE: gen/Info.plist
        GENERATE_INFOPLIST_FILE: NO
        ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon
        TARGETED_DEVICE_FAMILY: "1"
        SWIFT_VERSION: "5.0"
        ENABLE_USER_SCRIPT_SANDBOXING: NO
        CODE_SIGN_STYLE: Manual
        CODE_SIGN_IDENTITY: "Apple Distribution"
        DEVELOPMENT_TEAM: $team
        PROVISIONING_PROFILE_SPECIFIER: "$pname"
        OTHER_CODE_SIGN_FLAGS: "--keychain $KEYCHAIN"
YML
  (cd "$BUILD" && xcodegen generate --quiet)
  xcodebuild -project "$BUILD/$APP.xcodeproj" -scheme "$APP" -configuration Release \
    -destination 'generic/platform=iOS' -derivedDataPath "$BUILD/dd" -archivePath "$BUILD/$APP.xcarchive" \
    archive > "$BUILD/archive.log" 2>&1 || fail "archive" "$BUILD/archive.log"
  cat > "$BUILD/ExportOptions.plist" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>destination</key><string>export</string>
<key>teamID</key><string>$team</string>
<key>signingStyle</key><string>manual</string>
<key>signingCertificate</key><string>Apple Distribution</string>
<key>provisioningProfiles</key><dict><key>$BUNDLE</key><string>$pname</string></dict>
<key>uploadSymbols</key><true/>
<key>manageAppVersionAndBuildNumber</key><false/>
</dict></plist>
XML
  xcodebuild -exportArchive -archivePath "$BUILD/$APP.xcarchive" -exportPath "$BUILD/export" \
    -exportOptionsPlist "$BUILD/ExportOptions.plist" > "$BUILD/export.log" 2>&1 || fail "export" "$BUILD/export.log"
  ls "$BUILD/export/"*.ipa >/dev/null
  echo "archived and exported build $BUILD_NUMBER ($(du -sh "$BUILD/export/"*.ipa | cut -f1))"
}

fail() { # public log: error lines only, paths stripped, no source lines
  echo "$1 failed (full log hidden, public repo):" >&2
  grep -E '(^|: )(error|fatal error):|^error |error:' "$2" | sed -E 's#(/[^ /:]+)+/##g' | sort -u | head -n 40 >&2 || true
  exit 1
}

upload() {
  umask 077
  need ASC_KEY_ID ASC_ISSUER_ID ASC_API_KEY_P8
  mkdir -p "$WORK/private_keys"
  printf '%s\n' "$ASC_API_KEY_P8" > "$WORK/private_keys/AuthKey_$ASC_KEY_ID.p8"
  local log="$WORK/upload.log" rc=0
  API_PRIVATE_KEYS_DIR="$WORK/private_keys" xcrun altool --upload-app -t ios -f "$BUILD/export/"*.ipa \
    --apiKey "$ASC_KEY_ID" --apiIssuer "$ASC_ISSUER_ID" > "$log" 2>&1 || rc=$?
  rm -rf "$WORK/private_keys"
  if [ "$rc" -ne 0 ] || grep -qE 'UPLOAD FAILED|ERROR ITMS|\*\*\* Error|Failed to upload' "$log"; then
    echo "upload failed (exit $rc):" >&2
    grep -iE 'error|ITMS|failed|reason' "$log" | grep -viE 'bearer|token|authorization|private' | sed -E 's#(/[^ /:]+)+/##g' | cut -c1-400 | head -n 30 >&2 || true
    exit 1
  fi
  grep -E 'UPLOAD SUCCEEDED|No errors|Delivery UUID|WARNING ITMS' "$log" | cut -c1-300 | head -n 15 || true
  echo "uploaded"
}

cleanup() {
  security delete-keychain "$KEYCHAIN" 2>/dev/null || true
  if [ -f "$WORK/profile.plist" ]; then rm -f "$PROFILES/$($PB -c 'Print :UUID' "$WORK/profile.plist").mobileprovision"; fi
  rm -rf "$WORK" "$BUILD"
  echo "signing material removed"
}

case "${1:-}" in signing|archive|upload|cleanup) "$1";; *) echo "usage: $0 signing|archive|upload|cleanup" >&2; exit 2;; esac
