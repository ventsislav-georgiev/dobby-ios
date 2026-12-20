#!/bin/bash
# #978 (Blu-ray HDMV menus on iOS): builds Vendor/Bluray.xcframework from the sources pinned in
# bluray-ios.lock (libbluray and libudfread, the same releases as the Linux build).
#
#   Bluray.xcframework   a DYNAMIC framework for iOS device (arm64) and iOS simulator (arm64):
#                        libbluray as a shared library with libudfread linked into it, plus the
#                        public headers (bluray.h, filesystem.h, keys.h, overlay.h) and a module map (`import Bluray`).
#
# Both libraries are LGPL-2.1-or-later. The app embeds Bluray.framework as its own dylib (the same
# route as FFmpeg, which the app gets as dynamic frameworks through KSPlayer's FFmpegKit), so a user
# can rebuild the framework from these sources, changed or not, and put it into the app bundle in
# place of ours. See ThirdPartyNotices/libbluray.txt.
#
# BD-J (#982): libbluray always compiles its BD-J C side; on iOS there is no libjvm to dlopen, so
# patch 0004 adds bd_set_bdj_jvm_api(): the app passes JNI_CreateJavaVM and JNI_GetCreatedJavaVMs of
# the JVM it links statically (OpenJDK Zero, scripts/build-jdk-ios.sh), and the framework keeps no
# link-time JVM symbol. Until the app calls it, the loader finds no JVM and reports a BD-J disc as
# not handled (HDMV menus and main-film play as before). Patches 0001-0003 are the Android build's
# (dobby-android native/libbluray/patches); bdj-java/ holds the Android Java-layer patches that are
# not ART-specific. The BD-J jars (libbluray-j2se-<v>.jar and libbluray-awt-j2se-<v>.jar, Java 8
# class files, platform-independent) are built once with Apache Ant (pinned in the lock) and the
# JDK of jdk_major into Vendor/BlurayBDJ/. They are not in the app bundle yet (the JVM host, #983).
#
# No libxml2 (metadata), no fontconfig and no freetype. freetype only draws TextST text subtitles into the overlay; PG
# (bitmap) subtitles reach the player in the TS and are drawn there, so TextST is not drawn in
# disc-menu playback. AACS and BD+ are not built or bundled (libbluray only dlopens them).
#
# Needs Xcode, meson (1.2 or later), ninja, pkg-config and a JDK $jdk_major (JAVA_HOME, else java_home -v). A second run with the same lock is a no-op (the stamp holds the
# lock's and this script's sha). Work folder: $BLURAY_IOS_WORK (default bluray-ios/, gitignored).
#
# Usage: scripts/build-bluray-ios.sh            build (or confirm the cache) and verify
#        scripts/build-bluray-ios.sh --verify   only verify an existing output
set -euo pipefail
cd "$(dirname "$0")/.."
lock() { sed -n "s/^$1=//p" bluray-ios.lock; }
UDF_URL=$(lock udfread_url) UDF_SHA=$(lock udfread_sha256)
BD_URL=$(lock bluray_url) BD_SHA=$(lock bluray_sha256) BD_VERSION=$(lock bluray_version)
ANT_URL=$(lock ant_url) ANT_SHA=$(lock ant_sha256) JDK_MAJOR=$(lock jdk_major)
IOS_MIN=$(lock ios_min)
WORK="${BLURAY_IOS_WORK:-$PWD/bluray-ios}"
OUT="$PWD/Vendor/Bluray.xcframework"
JAR_OUT="$PWD/Vendor/BlurayBDJ"
STAMP="$WORK/.stamp"
LOCK_SHA=$(cat bluray-ios.lock scripts/build-bluray-ios.sh scripts/bluray-ios-patches/*.patch scripts/bluray-ios-patches/bdj-java/*.patch | /usr/bin/shasum -a 256 | cut -c1-64)
die() { echo "build-bluray-ios: $*" >&2; exit 1; }
log() { echo "build-bluray-ios: $*"; }
fetch() {  # url sha256 dest
  [ -f "$3" ] && [ "$(/usr/bin/shasum -a 256 "$3" | cut -c1-64)" = "$2" ] && return 0
  mkdir -p "$(dirname "$3")"
  /usr/bin/curl -fsSL --retry 3 -o "$3.part" "$1"
  [ "$(/usr/bin/shasum -a 256 "$3.part" | cut -c1-64)" = "$2" ] || die "sha256 mismatch for $1"
  mv "$3.part" "$3"
}
unpack() {  # tarball dest-dir
  rm -rf "${2:?}" && mkdir -p "$2"
  /usr/bin/tar -xf "$1" -C "$2" --strip-components 1
}
sdk_of() { case $1 in ios) echo iphoneos ;; ios-sim) echo iphonesimulator ;; esac; }
min_flag() { case $1 in ios) echo "-mios-version-min=$IOS_MIN" ;; ios-sim) echo "-mios-simulator-version-min=$IOS_MIN" ;; esac; }
cross_file() {  # slice -> meson cross file path
  local slice=$1 sdk cc sub f="$WORK/cross-$1.ini"
  sdk=$(xcrun --sdk "$(sdk_of "$slice")" --show-sdk-path)
  cc=$(xcrun --sdk "$(sdk_of "$slice")" -f clang)
  sub=$( [ "$slice" = ios ] && echo ios || echo ios-simulator )
  cat > "$f" <<INI
[binaries]
c = ['$cc', '-arch', 'arm64', '-isysroot', '$sdk', '$(min_flag "$slice")']
ar = '$(xcrun -f ar)'
strip = '$(xcrun -f strip)'
pkg-config = 'pkg-config'
[built-in options]
c_link_args = ['-Wl,-headerpad_max_install_names']
[properties]
needs_exe_wrapper = true
[host_machine]
system = 'darwin'
subsystem = '$sub'
kernel = 'xnu'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
INI
  echo "$f"
}
build_slice() {  # slice: libudfread (static) into libbluray (shared), installed under $WORK/prefix/<slice>
  local slice=$1 prefix="${WORK:?}/prefix/$1" build="${WORK:?}/build/$1" cross
  cross=$(cross_file "$slice")
  rm -rf "${prefix:?}" "${build:?}" && mkdir -p "$build"
  ( meson setup "$build/udf" "$WORK/src/libudfread" --cross-file "$cross" --prefix "$prefix" \
      --libdir lib --buildtype release -Ddefault_library=static -Denable_examples=false \
    && ninja -C "$build/udf" install \
    && PKG_CONFIG_LIBDIR="$prefix/lib/pkgconfig" meson setup "$build/bd" "$WORK/src/libbluray" \
      --cross-file "$cross" --prefix "$prefix" --libdir lib --buildtype release -Ddefault_library=shared \
      -Denable_docs=false -Denable_tools=false -Denable_devtools=false -Denable_examples=false \
      -Dbdj_jar=disabled -Dembed_udfread=false -Dfontconfig=disabled -Dfreetype=disabled -Dlibxml2=disabled \
    && ninja -C "$build/bd" install ) > "$WORK/logs/$slice.log" 2>&1 \
    || die "$slice failed: $WORK/logs/$slice.log"
}
framework() {  # slice -> $WORK/fw/<slice>/Bluray.framework
  local slice=$1 prefix="$WORK/prefix/$1" fw="${WORK:?}/fw/$1/Bluray.framework" lib plat
  lib=$(ls "$prefix"/lib/libbluray.*.dylib | head -1)
  [ -f "$lib" ] || die "no libbluray dylib for $slice"
  rm -rf "${fw:?}" && mkdir -p "$fw/Headers" "$fw/Modules"
  cp "$lib" "$fw/Bluray"
  install_name_tool -id @rpath/Bluray.framework/Bluray "$fw/Bluray"
  # libudfread is linked in statically: the dylib must not load it from anywhere else.
  if otool -L "$fw/Bluray" | grep -q udfread; then die "$slice links libudfread dynamically"; fi
  cp "$prefix"/include/libbluray/{bluray.h,keys.h,overlay.h,filesystem.h,bluray-version.h} "$fw/Headers/"
  # Not Bluray.h: on a case-insensitive disk that is bluray.h itself.
  printf '%s\n' '#include "bluray-version.h"' '#include "bluray.h"' '#include "filesystem.h"' '#include "keys.h"' '#include "overlay.h"' > "$fw/Headers/BlurayModule.h"
  printf '%s\n' 'framework module Bluray {' '  umbrella header "BlurayModule.h"' '  export *' '}' > "$fw/Modules/module.modulemap"
  plat=$( [ "$slice" = ios ] && echo iPhoneOS || echo iPhoneSimulator )
  cat > "$fw/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleDevelopmentRegion</key><string>en</string>
<key>CFBundleExecutable</key><string>Bluray</string>
<key>CFBundleIdentifier</key><string>org.videolan.libbluray</string>
<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
<key>CFBundleName</key><string>Bluray</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleShortVersionString</key><string>$BD_VERSION</string>
<key>CFBundleVersion</key><string>$BD_VERSION</string>
<key>CFBundleSupportedPlatforms</key><array><string>$plat</string></array>
<key>MinimumOSVersion</key><string>$IOS_MIN</string>
</dict></plist>
PLIST
}
java_home() {  # the JDK that builds the jar
  local h="${JAVA_HOME:-}"
  [ -n "$h" ] && [ -x "$h/bin/javac" ] || h=$(/usr/libexec/java_home -v "$JDK_MAJOR" 2>/dev/null) || true
  [ -n "$h" ] && [ -x "$h/bin/javac" ] || die "needs a JDK $JDK_MAJOR (set JAVA_HOME)"
  echo "$h"
}
build_jar() {  # libbluray's BD-J layer (j2se), once: the class files do not depend on the slice
  local jdk src="$WORK/src/libbluray/src/libbluray/bdj" build="${WORK:?}/build/jar" ant="$WORK/ant/bin/ant"
  jdk=$(java_home)
  rm -rf "${build:?}" "${JAR_OUT:?}" && mkdir -p "$build/classes" "$JAR_OUT"
  JAVA_HOME="$jdk" "$ant" -f "$src/build.xml" -Dbuild="$build/classes" -Ddist="$JAR_OUT" -Dbootclasspath= \
    -Dsrc_awt=:java-j2se:java-build-support -Djavac_path="$jdk/bin/javac" -Djavac_arg=-Xlint:-removal \
    -Dversion="j2se-$BD_VERSION" -Djava_version_asm=1.8 -Djava_version_bdj=1.8 > "$WORK/logs/jar.log" 2>&1 \
    || die "BD-J jar failed: $WORK/logs/jar.log"
}
verify() {
  [ -f "$OUT/Info.plist" ] || die "no $OUT"
  local bin n=0 jar="$JAR_OUT/libbluray-j2se-$BD_VERSION.jar" awt="$JAR_OUT/libbluray-awt-j2se-$BD_VERSION.jar"
  for bin in "$OUT"/*/Bluray.framework/Bluray; do
    lipo -archs "$bin" | grep -qx arm64 || die "$bin is not arm64"
    nm -gU "$bin" | grep -q ' _bd_open_files$' || die "$bin has no bd_open_files"
    nm -gU "$bin" | grep -q ' _udfread_open_input$' || die "$bin has no libudfread"
    grep -q bd_open_files "$(dirname "$bin")/Headers/bluray.h" || die "$bin: Headers/bluray.h is not libbluray's"
    # BD-J glue: the setter is exported and declared, and no JVM symbol is left for the app to provide
    nm -gU "$bin" | grep -q ' _bd_set_bdj_jvm_api$' || die "$bin has no bd_set_bdj_jvm_api (patch 0004)"
    nm -gU "$bin" | grep -q ' _bd_set_bdj_host_vm$' || die "$bin has no bd_set_bdj_host_vm (patch 0002)"
    grep -q bd_set_bdj_jvm_api "$(dirname "$bin")/Headers/bluray.h" || die "$bin: bluray.h lacks bd_set_bdj_jvm_api"
    if nm -u "$bin" | grep -Eq '_(JNI|JVM)_'; then die "$bin needs JVM symbols at link time"; fi
    n=$((n + 1))
  done
  [ "$n" = 2 ] || die "want 2 slices in $OUT, found $n"
  [ -f "$jar" ] && [ -f "$awt" ] || die "no BD-J jars in $JAR_OUT"
  /usr/bin/unzip -l "$jar" org/videolan/Libbluray.class > /dev/null 2>&1 || die "$jar has no org.videolan.Libbluray"
  /usr/bin/unzip -l "$awt" java/awt/BDToolkit.class > /dev/null 2>&1 || die "$awt has no java.awt.BDToolkit"
  # the bdj-java patches are in the classes (0002 and 0004 log lines, 0006 logSafe)
  /usr/bin/unzip -p "$jar" org/videolan/Libbluray.class | grep -aq 'SecurityManager disabled (org.videolan' \
    || die "$jar lacks bdj-java 0002"
  /usr/bin/unzip -p "$jar" org/videolan/Libbluray.class | grep -aq 'socket factories not hooked' \
    || die "$jar lacks bdj-java 0004"
  /usr/bin/unzip -p "$jar" org/videolan/Logger.class | grep -aq logSafe || die "$jar lacks bdj-java 0006"
  log "ok: $OUT"
}
[ "${1:-}" = --verify ] && { verify; exit 0; }
if [ -f "$STAMP" ] && [ "$(cat "$STAMP")" = "$LOCK_SHA" ] && [ -d "$OUT" ]; then verify; exit 0; fi
command -v meson >/dev/null && command -v ninja >/dev/null && command -v pkg-config >/dev/null \
  || die "needs meson, ninja and pkg-config (brew install meson ninja pkgconf)"
mkdir -p "$WORK/dl" "$WORK/logs"
fetch "$UDF_URL" "$UDF_SHA" "$WORK/dl/libudfread.tar.xz"
fetch "$BD_URL" "$BD_SHA" "$WORK/dl/libbluray.tar.xz"
unpack "$WORK/dl/libudfread.tar.xz" "$WORK/src/libudfread"
unpack "$WORK/dl/libbluray.tar.xz" "$WORK/src/libbluray"
# scripts/bluray-ios-patches: what the pinned release gets wrong for an iOS target; each says why.
for p in scripts/bluray-ios-patches/*.patch; do
  /usr/bin/patch -p1 -N -s -d "$WORK/src/libbluray" < "$p" || die "patch $(basename "$p") does not apply"
done
for p in scripts/bluray-ios-patches/bdj-java/*.patch; do
  /usr/bin/patch -p1 -N -s -d "$WORK/src/libbluray/src/libbluray/bdj" < "$p" || die "patch bdj-java/$(basename "$p") does not apply"
done
fetch "$ANT_URL" "$ANT_SHA" "$WORK/dl/ant.tar.gz"
unpack "$WORK/dl/ant.tar.gz" "$WORK/ant"
log "building the BD-J jar"; build_jar
for s in ios ios-sim; do log "building $s"; build_slice "$s"; framework "$s"; done
rm -rf "${OUT:?}" && mkdir -p "$(dirname "$OUT")"
xcodebuild -create-xcframework -framework "$WORK/fw/ios/Bluray.framework" \
  -framework "$WORK/fw/ios-sim/Bluray.framework" -output "$OUT" > "$WORK/logs/xcframework.log" 2>&1 \
  || die "xcframework failed: $WORK/logs/xcframework.log"
echo "$LOCK_SHA" > "$STAMP"
verify
