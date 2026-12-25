#!/usr/bin/env bash
set -euo pipefail

# Called by build-flutter-ios.sh with the pinned Flutter SDK and host Xcode.
build_number=${1:-}
if [[ ! "$build_number" =~ ^[1-9][0-9]{0,3}$ ]] ||
  [[ $# -gt 2 || ( $# -eq 2 && "$2" != --upload ) ]]; then
  echo 'error: expected a build number from 1 to 9999, optionally followed by --upload' >&2
  exit 2
fi

if [[ $# -eq 2 ]]; then
  : "${APPLE_TEAM_ID:?Missing Apple Developer team ID}"
  : "${ASC_KEY_ID:?Missing App Store Connect key ID}"
  : "${ASC_ISSUER_ID:?Missing App Store Connect issuer ID}"
  : "${ASC_PRIVATE_KEY:?Missing App Store Connect private key}"
  : "${GOOGLE_DRIVE_IOS_CLIENT_ID:?Missing production iOS Drive client ID}"
else
  GOOGLE_DRIVE_IOS_CLIENT_ID=unsigned-archive-check.apps.googleusercontent.com
fi
if [[ ! "$GOOGLE_DRIVE_IOS_CLIENT_ID" =~ ^([a-zA-Z0-9-]+)\.apps\.googleusercontent\.com$ ]]; then
  echo 'error: expected an iOS Google OAuth client ID' >&2
  exit 2
fi
callback_scheme="com.googleusercontent.apps.${BASH_REMATCH[1]}"

umask 077
scratch=$(mktemp -d "${TMPDIR:-/tmp}/shosai-ios.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
export XCODE_XCCONFIG_FILE="$scratch/Production.xcconfig"
printf '#include "%s/darwin/Production.xcconfig"\nGOOGLE_DRIVE_IOS_CALLBACK_SCHEME = %s\n' \
  "$PWD" "$callback_scheme" > "$XCODE_XCCONFIG_FILE"

if [[ $# -eq 2 ]]; then
  key_path="$scratch/AuthKey_$ASC_KEY_ID.p8"
  printf '%s\n' "$ASC_PRIVATE_KEY" > "$key_path"
  unset ASC_PRIVATE_KEY
  auth=(-allowProvisioningUpdates -authenticationKeyPath "$key_path"
    -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
  signing=("${auth[@]}" "DEVELOPMENT_TEAM=$APPLE_TEAM_ID" CODE_SIGN_STYLE=Automatic)
else
  signing=(CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO)
fi

flutter pub get --enforce-lockfile
flutter build ios --release --config-only --no-codesign --no-pub \
  --build-number="$build_number" --dart-define=SHOSAI_PRODUCTION=true \
  --dart-define="GOOGLE_DRIVE_IOS_CLIENT_ID=$GOOGLE_DRIVE_IOS_CLIENT_ID" \
  --dart-define="SHOSAI_DROPBOX_APP_KEY=${SHOSAI_DROPBOX_APP_KEY:-}"

archive="$PWD/build/ios/archive/Shosai.xcarchive"
xcodebuild archive -workspace ios/Runner.xcworkspace -scheme Runner \
  -configuration Release -destination 'generic/platform=iOS' -archivePath "$archive" \
  "${signing[@]}"

app="$archive/Products/Applications/Runner.app"
plist_value() { /usr/libexec/PlistBuddy -c "Print :$1" "$app/Info.plist"; }
version=$(sed -n 's/^version: \([^+]*\).*/\1/p' pubspec.yaml)
if [[ $(plist_value CFBundleIdentifier) != dev.shosai.reader ||
  $(plist_value CFBundleShortVersionString) != "$version" ||
  $(plist_value CFBundleVersion) != "$build_number" ||
  $(plist_value CFBundleURLTypes:0:CFBundleURLSchemes:0) != "$callback_scheme" ]]; then
  echo 'error: archive identity, version, build number or OAuth callback does not match' >&2
  exit 1
fi
plutil -lint "$app/PrivacyInfo.xcprivacy" \
  "$app/Frameworks/PDFium.framework/PrivacyInfo.xcprivacy" \
  "$app/Frameworks/sqlite3.framework/PrivacyInfo.xcprivacy"
echo "Verified iOS production archive dev.shosai.reader $version ($build_number)"

if [[ $# -eq 2 ]]; then
  codesign --verify --deep --strict "$app"
  cat > "$scratch/ExportOptions.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>app-store-connect</string>
  <key>destination</key><string>upload</string>
  <key>signingStyle</key><string>automatic</string>
  <key>teamID</key><string>$APPLE_TEAM_ID</string>
  <key>manageAppVersionAndBuildNumber</key><false/>
  <key>testFlightInternalTestingOnly</key><true/>
</dict></plist>
EOF
  xcodebuild -exportArchive -archivePath "$archive" \
    -exportPath "$scratch/export" -exportOptionsPlist "$scratch/ExportOptions.plist" \
    "${auth[@]}"
fi
