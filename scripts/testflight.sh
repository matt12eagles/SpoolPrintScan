#!/bin/bash
# Builds the app for the App Store and, with --upload, sends it to App Store Connect, where TestFlight picks it up.
# It never submits anything for review.
#
#   scripts/testflight.sh TEAMID            builds and checks only
#   scripts/testflight.sh TEAMID --upload   builds, checks and uploads
#
# Set ENGINE_DSYM to the path of BambuEngineCore.framework.dSYM to send the engine's debug symbols along.
# TEAMID is the paid Apple team. Xcode has to be signed in to it, and the app's record has to exist in App Store Connect.
set -euo pipefail
cd "$(dirname "$0")/.."
stop() { echo "Stopped: $1" >&2; exit 1; }

team=${1:-}; mode=${2:-}
id=com.matt12eagles.bambuhelper
[[ $team =~ ^[A-Z0-9]{10}$ ]] || stop "give the paid team's 10-character ID first."
[ -z "$mode" ] || [ "$mode" = --upload ] || stop "unknown option $mode."
[ "$(grep -c "PRODUCT_BUNDLE_IDENTIFIER = $id;" App/BambuHelper.xcodeproj/project.pbxproj)" = 2 ] || stop "the project doesn't use $id."
[ -d App/BambuHelper/Models/DepthAnythingV2Small_1064x616_F16.mlpackage ] || stop "the depth model is missing from App/BambuHelper/Models. It isn't in git."
core=BambuEngine/BambuEngineCore.xcframework
grep -qs NSPrivacyAccessedAPICategoryDiskSpace "$core/ios-arm64/BambuEngineCore.framework/PrivacyInfo.xcprivacy" || stop "the engine has no privacy file, or an old one. The copy in git is old; put the rebuilt one in $core."
# The rebuilt engine may differ from the copy in git. Everything else has to be committed.
[ -z "$(git status --porcelain -- . ":(exclude)$core")" ] || stop "there are changes that aren't committed."

out=$(mktemp -d "${TMPDIR:-/tmp}/testflight.XXXXXX")
echo "Building $(git rev-parse --short HEAD) in $out"
xcodebuild archive -project App/BambuHelper.xcodeproj -scheme BambuHelper -configuration Release -destination 'generic/platform=iOS' \
  -archivePath "$out/app.xcarchive" -derivedDataPath "$out/build" -allowProvisioningUpdates DEVELOPMENT_TEAM="$team" > "$out/archive.log" 2>&1 \
  || { grep "error:" "$out/archive.log" | sort -u | head -20 || true; stop "the build failed, see $out/archive.log."; }

app="$out/app.xcarchive/Products/Applications/SpoolPrintScan.app"
[ "$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")" = "$id" ] || stop "the built app has another ID."
for file in PrivacyInfo.xcprivacy Licenses.txt; do [ -f "$app/$file" ] || stop "$file is missing from the app."; done
engine="$app/Frameworks/BambuEngineCore.framework"
plutil -convert xml1 -o - "$engine/PrivacyInfo.xcprivacy" 2>/dev/null | grep -q NSPrivacyAccessedAPICategoryDiskSpace || stop "the engine in the app has no privacy file, or an old one."
codesign --verify --deep --strict "$app" || stop "the signature isn't valid."
echo "Built version $(plutil -extract CFBundleShortVersionString raw "$app/Info.plist"), build $(plutil -extract CFBundleVersion raw "$app/Info.plist")"

# The engine's debug symbols make crash reports readable. They are only used if they belong to this engine.
if [ -n "${ENGINE_DSYM:-}" ]; then
  uuid=$(dwarfdump --uuid "$engine/BambuEngineCore" | awk '{print $2; exit}')
  [ -n "$uuid" ] && [ "$(dwarfdump --uuid "$ENGINE_DSYM" | awk '{print $2; exit}')" = "$uuid" ] || stop "ENGINE_DSYM belongs to another engine."
  mkdir -p "$out/app.xcarchive/dSYMs"; cp -R "$ENGINE_DSYM" "$out/app.xcarchive/dSYMs/"
else echo "Note: ENGINE_DSYM isn't set, so Apple's crash reports won't name places inside the engine."; fi

if [ "$mode" = --upload ]; then destination=upload; else destination=export; fi
plutil -create xml1 "$out/options.plist"
plutil -insert method -string app-store-connect "$out/options.plist"
plutil -insert destination -string "$destination" "$out/options.plist"
plutil -insert teamID -string "$team" "$out/options.plist"
plutil -insert signingStyle -string automatic "$out/options.plist"
plutil -insert manageAppVersionAndBuildNumber -bool NO "$out/options.plist"
xcodebuild -exportArchive -archivePath "$out/app.xcarchive" -exportOptionsPlist "$out/options.plist" -exportPath "$out/export" -allowProvisioningUpdates > "$out/export.log" 2>&1 \
  || { grep -iE "error" "$out/export.log" | sort -u | head -20 || true; stop "the $destination failed, see $out/export.log."; }
echo "Done: $destination finished. Files are in $out"
