#!/bin/bash
# #1099 (music visuals drawn by the Mac for a TV): builds Vendor/ProjectM.framework from the source pinned in
# projectm.lock: projectM 4's library as a DYNAMIC framework for macOS (arm64 and x86_64), C interface only, with its
# public headers (Headers/projectM-4). macOS only: the iPhone app holds nothing of it.
#
# projectM is LGPL 2.1. The Mac app embeds the framework as its own dylib, so a user can rebuild it from the same
# source, changed or not, and put it into the app bundle in place of ours. See ThirdPartyNotices/projectM.txt.
#
# Needs Xcode, cmake and ninja. The source is taken from $PROJECTM_CACHE (default ~/.cache/dobby-native) or fetched
# once from the pinned commits; an archive whose sha256 differs is refused. A second run with the same lock is a no-op.
# JOBS bounds the compile jobs (default 4). Work folder: a temporary one, removed at the end.
#
# Usage: scripts/build-projectm-mac.sh            build (or confirm the cache) and verify
#        scripts/build-projectm-mac.sh --verify   only verify an existing output
set -euo pipefail
cd "$(dirname "$0")/.."
lock() { sed -n "s/^$1=//p" projectm.lock; }
COMMIT=$(lock projectm_commit) EVAL_COMMIT=$(lock eval_commit) SHA=$(lock tar_sha256) VERSION=$(lock version) MIN=$(lock macos_min)
NAME=projectm-${COMMIT:0:12}
CACHE="${PROJECTM_CACHE:-$HOME/.cache/dobby-native}"
OUT="$PWD/Vendor/ProjectM.framework"
STAMP="$PWD/Vendor/ProjectM.stamp"
LOCK_SHA=$(cat projectm.lock scripts/build-projectm-mac.sh | /usr/bin/shasum -a 256 | cut -c1-64)
die() { echo "build-projectm-mac: $*" >&2; exit 1; }
verify() {
  local bin="$OUT/Versions/A/ProjectM" symbols
  [ -f "$bin" ] || die "no $OUT"
  [ "$(lipo -archs "$bin" | tr ' ' '\n' | sort | xargs)" = "arm64 x86_64" ] || die "the framework is not universal"
  symbols=$(nm -gUj -arch arm64 "$bin")
  grep -qx _projectm_load_preset_data <<< "$symbols" || die "the framework has no projectm_load_preset_data"
  if otool -L "$bin" | tail -n +2 | grep -Ev '@rpath/ProjectM|/usr/lib/|/System/Library/|architecture'; then die "the framework needs a library of this machine"; fi
  [ -f "$OUT/Headers/projectM-4/projectM.h" ] || die "the framework has no headers"
  echo "build-projectm-mac: ok"
}
[ "${1:-}" = --verify ] && { verify; exit 0; }
if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$LOCK_SHA" ] && [ -d "$OUT" ]; then verify; exit 0; fi
command -v cmake >/dev/null && command -v ninja >/dev/null || die "needs cmake and ninja (brew install cmake ninja)"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/projectm-mac.XXXXXX")
trap 'rm -rf "${WORK:?}"' EXIT

ARCHIVE="$CACHE/$NAME.tar.gz"
if [ ! -f "$ARCHIVE" ]; then
  git init -q "$WORK/pm"; git init -q "$WORK/eval"
  git -C "$WORK/pm" fetch -q --depth 1 "$(lock projectm_repo)" "$COMMIT"
  git -C "$WORK/eval" fetch -q --depth 1 "$(lock eval_repo)" "$EVAL_COMMIT"
  git -C "$WORK/pm" archive --format=tar --prefix="$NAME/" -o "$WORK/a.tar" "$COMMIT"
  git -C "$WORK/eval" archive --format=tar --prefix="$NAME/vendor/projectm-eval/" -o "$WORK/b.tar" "$EVAL_COMMIT"
  /usr/bin/tar -cf "$WORK/$NAME.tar" --format ustar "@$WORK/a.tar" "@$WORK/b.tar"
  /usr/bin/gzip -n -9 "$WORK/$NAME.tar"
  mkdir -p "$CACHE"; ARCHIVE="$WORK/$NAME.tar.gz"
fi
[ "$(/usr/bin/gzip -dc "$ARCHIVE" | /usr/bin/shasum -a 256 | cut -c1-64)" = "$SHA" ] || die "sha256 mismatch for the projectM source"
[ "$ARCHIVE" = "$CACHE/$NAME.tar.gz" ] || { cp "$ARCHIVE" "$CACHE/$NAME.tar.gz"; }
mkdir -p "$WORK/src"; /usr/bin/tar -xzf "$ARCHIVE" -C "$WORK/src" --strip-components 1

# flex and bison off: the scanner and parser come generated in the source, a local flex would rewrite them there.
cmake -S "$WORK/src" -B "$WORK/build" -G Ninja -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_OSX_ARCHITECTURES="arm64;x86_64" -DCMAKE_OSX_DEPLOYMENT_TARGET="$MIN" \
  -DCMAKE_INSTALL_PREFIX="$WORK/prefix" -DCMAKE_INSTALL_LIBDIR=lib -DCMAKE_INSTALL_INCLUDEDIR=include \
  -DBUILD_SHARED_LIBS=ON -DENABLE_PLAYLIST=OFF -DENABLE_SDL_UI=OFF -DBUILD_TESTING=OFF \
  -DENABLE_SYSTEM_GLM=OFF -DENABLE_SYSTEM_PROJECTM_EVAL=OFF \
  -DCMAKE_DISABLE_FIND_PACKAGE_FLEX=ON -DCMAKE_DISABLE_FIND_PACKAGE_BISON=ON \
  -DCMAKE_C_FLAGS="-ffile-prefix-map=$WORK=." -DCMAKE_CXX_FLAGS="-ffile-prefix-map=$WORK=." \
  -DCMAKE_SHARED_LINKER_FLAGS="-Wl,-headerpad_max_install_names" > "$WORK/log" 2>&1 \
  && ninja -C "$WORK/build" -j "${JOBS:-4}" install >> "$WORK/log" 2>&1 || { tail -40 "$WORK/log" >&2; die "the build failed"; }

FW="$WORK/ProjectM.framework"; A="$FW/Versions/A"
mkdir -p "$A/Resources" "$A/Headers"
cp -L "$WORK/prefix/lib/libprojectM-4.dylib" "$A/ProjectM"
strip -x "$A/ProjectM"
install_name_tool -id @rpath/ProjectM.framework/Versions/A/ProjectM "$A/ProjectM"
cp -R "$WORK/prefix/include/projectM-4" "$A/Headers/"
cat > "$A/Resources/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleExecutable</key><string>ProjectM</string>
<key>CFBundleIdentifier</key><string>org.projectm.projectm4</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>ProjectM</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
<key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
<key>LSMinimumSystemVersion</key><string>$MIN</string>
</dict></plist>
PLIST
ln -s A "$FW/Versions/Current"
for f in ProjectM Resources Headers; do ln -s "Versions/Current/$f" "$FW/$f"; done
codesign --force --sign - "$FW"
rm -rf "${OUT:?}"; mkdir -p "$(dirname "$OUT")"; mv "$FW" "$OUT"
echo "$LOCK_SHA" > "$STAMP"
verify
