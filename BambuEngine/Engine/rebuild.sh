#!/bin/bash
# Rebuilds BambuEngineCore.xcframework and the profile files from Bambu Studio 02.09.02.62.
# usage: rebuild.sh <empty work folder>     Needs Xcode, about 4 GB of disk and some minutes. JOBS=4 is the default.
# Downloads sources and build tools into the work folder, checks their checksums, installs nothing on the Mac.
set -euo pipefail
E="$(cd "$(dirname "$0")" && pwd -P)"; PKG="$(dirname "$E")"
mkdir -p "$1"; W="$(cd "$1" && pwd -P)"; J=${JOBS:-4}
export DEVELOPER_DIR=${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}
unset CFLAGS CXXFLAGS CPPFLAGS LDFLAGS || true
mkdir -p "$W"/{dl,src,tools,logs}; cd "$W/dl"

get() { # file, url, sha256
  if [ ! -f "$1" ]; then curl -sSfL -o "$1.part" "$2"; mv "$1.part" "$1"; fi
  echo "$3  $1" | shasum -a 256 -c - ; }
GH=https://github.com
get cmake.tar.gz $GH/Kitware/CMake/releases/download/v4.5.2/cmake-4.5.2-macos-universal.tar.gz 55d0cc30ab949dfa074a84cce5b90b45554ed035e032cd6470bc8dae09e86778
get ninja.zip $GH/ninja-build/ninja/releases/download/v1.13.2/ninja-mac.zip c99048673aa765960a99cf10c6ddb9f1fad506099ff0a0e137ad8960a88f321b
get boost.tar.gz $GH/boostorg/boost/releases/download/boost-1.84.0/boost-1.84.0.tar.gz 4d27e9efed0f6f152dc28db6430b9d3dfb40c0345da7342eaa5a987dde57bd95
get tbb.zip $GH/oneapi-src/oneTBB/archive/refs/tags/v2021.5.0.zip 83ea786c964a384dd72534f9854b419716f412f9d43c0be88d41874763e7bb47
get cgal.zip $GH/CGAL/cgal/archive/refs/tags/v5.4.zip d7605e0a5a5ca17da7547592f6f6e4a59430a0bc861948974254d0de43eab4c0
get cereal.zip $GH/USCiLab/cereal/archive/refs/tags/v1.3.0.zip 71642cb54658e98c8f07a0f0d08bf9766f1c3771496936f6014169d3726d9657
get nlopt.tar.gz $GH/stevengj/nlopt/archive/v2.5.0.tar.gz c6dd7a5701fff8ad5ebb45a3dc8e757e61d52658de3918e38bab233e7fd3b4ae
get png.zip $GH/glennrp/libpng/archive/refs/tags/v1.6.35.zip 3d22d46c566b1761a0e15ea397589b3a5f36ac09b7c785382e6470156c04247f
get libnoise.zip $GH/bambulab/libnoise/archive/refs/tags/v1.0.0.zip 7aae3433e4c841a1b15ddf40dc995b3d32efb154b92b6796888002e275bff859

cd "$W/src"
COMMIT=23a33758933e712c6041e1f8f135f7d6b50004aa   # tag v02.09.02.62
if [ ! -f .ready ]; then
  rm -rf BambuStudio boost cgal cereal nlopt png tbb libnoise
  git clone -q --depth 1 --branch v02.09.02.62 $GH/bambulab/BambuStudio BambuStudio
  for z in tbb cgal cereal png libnoise; do mkdir $z; unzip -q "$W/dl/$z.zip" -d $z; done
  for z in boost nlopt; do mkdir $z; tar xzf "$W/dl/$z.tar.gz" -C $z; done
  tar xzf "$W/dl/cmake.tar.gz" -C "$W/tools" --strip-components 1; unzip -oq "$W/dl/ninja.zip" -d "$W/tools"
  PA="$E/patches"; pat() { patch -s -p1 -d "$1" < "$PA/$2"; }
  pat cgal/cgal-5.4 cgal-clang19.patch
  pat boost/boost-1.84.0 boost-process-mac.patch
  pat png/libpng-1.6.35 libpng-macos-arm64.patch
  pat png/libpng-1.6.35 libpng-clang19.patch
  "$W/tools/CMake.app/Contents/bin/cmake" -DSOURCE_DIR="$W/src/boost/boost-1.84.0" -P "$PA/boost-locale-cmake45.cmake"
  touch .ready
fi
[ "$(git -C BambuStudio rev-parse HEAD)" = $COMMIT ] || { echo "unexpected Bambu Studio commit"; exit 1; }
[ -z "$(git -C BambuStudio status --porcelain)" ] || { echo "the Bambu Studio sources were changed"; exit 1; }
export PATH="$W/tools/CMake.app/Contents/bin:$W/tools:$PATH"

slice() { # simulator|device
  local S=$1 K=iphoneos; [ $S = simulator ] && K=iphonesimulator
  local O="$W/build/$S" P="$W/build/$S/prefix" D="$W/src" M="-ffile-prefix-map=$W=. -ffile-prefix-map=$E=engine"
  mkdir -p "$P"
  local C=(-G Ninja -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=$K -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0
    -DCMAKE_BUILD_TYPE=Release "-DCMAKE_C_FLAGS=$M" "-DCMAKE_CXX_FLAGS=$M" "-DCMAKE_OBJCXX_FLAGS=$M" "-DCMAKE_PREFIX_PATH=$P" "-DCMAKE_FIND_ROOT_PATH=$P"
    -DCMAKE_FIND_ROOT_PATH_MODE_LIBRARY=BOTH -DCMAKE_FIND_ROOT_PATH_MODE_INCLUDE=BOTH -DCMAKE_FIND_ROOT_PATH_MODE_PACKAGE=BOTH
    "-DCMAKE_IGNORE_PREFIX_PATH=/opt/homebrew;/usr/local;/opt/local")
  dep() { local n=$1 s=$2 L="$W/logs/$S-$1.log"; shift 2
    { cmake -S "$s" -B "$O/$n" "${C[@]}" "-DCMAKE_INSTALL_PREFIX=$P" -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DCMAKE_MACOSX_BUNDLE=OFF -DBUILD_SHARED_LIBS=OFF \
        -DCMAKE_POLICY_VERSION_MINIMUM=3.5 -DBUILD_TESTING=OFF "$@" && nice cmake --build "$O/$n" -j$J && cmake --install "$O/$n"; } > "$L" 2>&1 || { tail -30 "$L"; return 1; }
    echo "$S: $n"; }
  dep expat "$D/BambuStudio/deps/EXPAT/expat"
  dep cereal "$D/cereal/cereal-1.3.0" -DJUST_INSTALL_CEREAL=ON -DSKIP_PERFORMANCE_COMPARISON=ON -DBUILD_TESTS=OFF
  dep png "$D/png/libpng-1.6.35" -DPNG_SHARED=OFF -DPNG_STATIC=ON -DPNG_PREFIX=prusaslicer_ -DPNG_TESTS=OFF -DPNG_ARM_NEON=off
  dep libnoise "$D/libnoise/libnoise-1.0.0"
  dep nlopt "$D/nlopt/nlopt-2.5.0" -DNLOPT_PYTHON=OFF -DNLOPT_OCTAVE=OFF -DNLOPT_MATLAB=OFF -DNLOPT_GUILE=OFF -DNLOPT_SWIG=OFF -DNLOPT_TESTS=OFF
  dep tbb "$D/tbb/oneTBB-2021.5.0" -DTBB_STRICT=OFF -DTBB_BUILD_SHARED=OFF -DTBB_TEST=OFF -DTBB_DISABLE_HWLOC_AUTOMATIC_SEARCH=ON -DTBB_ENABLE_IPO=OFF
  dep boost "$D/boost/boost-1.84.0" "-DBOOST_EXCLUDE_LIBRARIES=contract;fiber;numpy;python;stacktrace;wave;test" -DBOOST_LOCALE_ENABLE_ICU=OFF -DBOOST_IOSTREAMS_ENABLE_BZIP2=OFF \
    -DBOOST_IOSTREAMS_ENABLE_ZSTD=OFF -DBOOST_IOSTREAMS_ENABLE_LZMA=OFF -DBOOST_CONTEXT_ABI=aapcs -DBOOST_CONTEXT_ARCHITECTURE=arm64
  local L="$W/logs/$S-engine.log"
  { cmake -S "$E" -B "$O/engine" "${C[@]}" "-DBBS=$D/BambuStudio" "-DDEPSRC=$D" && nice ninja -C "$O/engine" -j$J BambuEngineCore; } > "$L" 2>&1 || { grep -A6 "error:" "$L" | head -40; tail -5 "$L"; return 1; }
  local F="$O/BambuEngineCore.framework"; rm -rf "$F"; mkdir -p "$F/Headers" "$F/Modules"
  cp "$O/engine/libBambuEngineCore.dylib" "$F/BambuEngineCore"; xcrun dsymutil "$F/BambuEngineCore" -o "$O/BambuEngineCore.framework.dSYM" # names the functions in crash reports
  xcrun strip -x "$F/BambuEngineCore"
  cp "$E/api/bambu_project.h" "$F/Headers/"
  cp "$E/PrivacyInfo.xcprivacy" "$F/" # Apple wants one in every framework of an App Store app
  printf 'framework module BambuEngineCore {\n  header "bambu_project.h"\n  export *\n}\n' > "$F/Modules/module.modulemap"
  local PF=iPhoneOS; [ $S = simulator ] && PF=iPhoneSimulator
  plutil -create xml1 "$F/Info.plist"
  set -- CFBundleIdentifier org.bambuhelper.BambuEngineCore CFBundleName BambuEngineCore CFBundleExecutable BambuEngineCore CFBundlePackageType FMWK \
    CFBundleInfoDictionaryVersion 6.0 CFBundleShortVersionString 2.9.2 CFBundleVersion 62 MinimumOSVersion 17.0
  while [ $# -gt 0 ]; do plutil -insert $1 -string "$2" "$F/Info.plist"; shift 2; done
  plutil -insert CFBundleSupportedPlatforms -json "[\"$PF\"]" "$F/Info.plist"; plutil -convert binary1 "$F/Info.plist"
  codesign -f -s - "$F" 2>/dev/null
  echo "$S: engine, $(stat -f %z "$F/BambuEngineCore") bytes"; }
slice simulator; slice device

X="$PKG/BambuEngineCore.xcframework"; rm -rf "$W/out"; mkdir "$W/out"
xcodebuild -create-xcframework -framework "$W/build/device/BambuEngineCore.framework" -framework "$W/build/simulator/BambuEngineCore.framework" -output "$W/out/BambuEngineCore.xcframework" > "$W/logs/xcframework.log"
python3 -I "$E/trim_profiles.py" "$W/src/BambuStudio/resources" "$W/out/engine"
rm -rf "$X" "$PKG/Sources/BambuEngine/Resources/engine"
cp -R "$W/out/BambuEngineCore.xcframework" "$X"; cp -R "$W/out/engine" "$PKG/Sources/BambuEngine/Resources/engine"
echo "done: $X"
