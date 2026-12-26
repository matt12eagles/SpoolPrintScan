#!/bin/bash
# Double-click in Finder. Gets the newest app, rebuilds its engine if needed (15 to 30 minutes), checks that it
# compiles, and opens Xcode. Installs nothing and changes nothing outside this folder and its cache.
set -uo pipefail
cd "$(dirname "$0")" || exit 1
stop() { echo; echo "Stopped: $1"; echo "Send this text to Claude if you're stuck."; read -r -p "Press Return to close. " _; exit 1; }
[ -d /Applications/Xcode.app ] || stop "Xcode isn't in the Applications folder."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
if [ -d .git ]; then echo "Getting the newest version"; git pull --ff-only || stop "the newest version couldn't be downloaded."; fi

core=BambuEngine/BambuEngineCore.xcframework
if ! nm -gU "$core/ios-arm64/BambuEngineCore.framework/BambuEngineCore" 2>/dev/null | grep -q _bp_slice_project; then
  echo "Rebuilding the slicing engine. This takes 15 to 30 minutes, once. Keep the Mac plugged in and awake."
  JOBS=$(sysctl -n hw.ncpu) caffeinate -i BambuEngine/Engine/rebuild.sh "$HOME/Library/Caches/BambuHelperEngine" || stop "the engine couldn't be rebuilt."
fi

echo "Checking that the app compiles"
log="$HOME/Library/Caches/BambuHelperEngine/app.log"; mkdir -p "$(dirname "$log")"
xcodebuild -project App/BambuHelper.xcodeproj -scheme BambuHelper -configuration Debug -destination 'generic/platform=iOS' \
  -derivedDataPath "$HOME/Library/Caches/BambuHelperEngine/app" CODE_SIGNING_ALLOWED=NO build > "$log" 2>&1 \
  || { grep "error:" "$log" | sort -u | head -20; stop "the app didn't compile."; }

open App/BambuHelper.xcodeproj
echo; echo "Ready. In Xcode, choose your iPhone at the top and press Run."
if [ -d .git ] && [ -n "$(git status --porcelain -- BambuEngine)" ]; then
  read -r -p "Save the rebuilt engine to GitHub too, so it's only built once? (y/n) " answer
  if [ "$answer" = y ]; then
    git add BambuEngine && git commit -qm "Rebuild the engine with slicing [skip ci]" && git push -q && echo "Saved."
  fi
fi
read -r -p "Press Return to close. " _
