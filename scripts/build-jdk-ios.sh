#!/bin/bash
# #981 (BD-J on iOS, part P2): builds the Java runtime BD-J disc menus run on, from pinned source.
#
#   ZeroJDK.xcframework   static library for iOS device (arm64) and iOS simulator (arm64): the
#                         Zero interpreter libjvm.a plus the JDK's own native libraries (java, nio,
#                         net, zip, jimage) merged into libzerojdk.a, with jni.h. Zero is a pure
#                         interpreter (no generated code), so it runs where iOS forbids a JIT.
#   jdk-runtime/          the jlinked modules image (modules in jdk-ios.lock, zip-9 compressed),
#                         shipped as an app resource; its java.home for JNI_CreateJavaVM.
#
# Sources and their sha256 are pinned in jdk-ios.lock: OpenJDK's mobile port (openjdk/mobile, the
# `--openjdk-target=aarch64-macos-ios` / `static-libs-image` build its README documents) and the
# libffi release tarball. Everything is built under $JDK_IOS_WORK (default jdk-ios/, gitignored); a
# second run with the same lock is a no-op (the stamp holds the lock's sha). OpenJDK is GPLv2 with
# the Classpath Exception (HotSpot GPLv2): see ThirdPartyNotices/OpenJDK.txt.
#
# The app does not link or bundle any of this yet (part P4 adds both). It must link the archive
# with -Wl,-force_load (plus -lc++ -lz and CoreFoundation, Foundation, Security): HotSpot finds
# the JDK's natives (JIMAGE_*, JNI_OnLoad_*, Java_*) by dlsym, so a plain link that keeps only
# referenced members leaves them out and JNI_CreateJavaVM jumps to a null JImageOpen. The
# jdk-runtime folder goes into the bundle as <App>.app/lib: on iOS the VM's java.home is the
# executable's folder plus /lib. Needs: Xcode, autoconf,
# and a boot JDK the pinned source accepts (BOOT_JDK, default Homebrew openjdk@27). About 40 min
# on an M-series Mac for both slices.
#
# Usage: scripts/build-jdk-ios.sh            build (or confirm the cache) and verify
#        scripts/build-jdk-ios.sh --verify   only verify an existing output
set -euo pipefail
cd "$(dirname "$0")/.."

lock() { sed -n "s/^$1=//p" jdk-ios.lock; }
JDK_REPO=$(lock jdk_repo) JDK_REV=$(lock jdk_rev) JDK_SHA=$(lock jdk_sha256)
FFI_REPO=$(lock ffi_repo) FFI_TAG=$(lock ffi_tag) FFI_SHA=$(lock ffi_sha256)
IOS_MIN=$(lock ios_min) MODULES=$(lock modules)
WORK="${JDK_IOS_WORK:-$PWD/jdk-ios}"
OUT="$WORK/out"
STAMP="$OUT/.stamp"
# The stamp covers the lock and the source patches, so changing either rebuilds.
LOCK_SHA=$(cat jdk-ios.lock scripts/jdk-ios-patches/*.patch | /usr/bin/shasum -a 256 | cut -c1-64)
JOBS="${JOBS:-$(/usr/sbin/sysctl -n hw.ncpu)}"
die() { echo "build-jdk-ios: $*" >&2; exit 1; }
log() { echo "build-jdk-ios: $*"; }

fetch() {  # url sha256 dest
  [ -f "$3" ] && [ "$(/usr/bin/shasum -a 256 "$3" | cut -c1-64)" = "$2" ] && return 0
  mkdir -p "$(dirname "$3")"
  /usr/bin/curl -fsSL --retry 3 -o "$3.part" "$1"
  [ "$(/usr/bin/shasum -a 256 "$3.part" | cut -c1-64)" = "$2" ] || die "sha256 mismatch for $1"
  mv "$3.part" "$3"
}

unpack() {  # tarball dest-dir: extract once, into a fresh directory
  [ -f "$2/.unpacked" ] && return 0
  rm -rf "${2:?}" && mkdir -p "$2"
  /usr/bin/tar -xzf "$1" -C "$2" --strip-components 1
  touch "$2/.unpacked"
}

# Applies scripts/jdk-ios-patches/*.patch to the unpacked OpenJDK source, each once (a marker per
# patch). They fix what the pinned iOS port gets wrong at run time; each patch says why.
patch_jdk() {
  local p name
  for p in scripts/jdk-ios-patches/*.patch; do
    name=$(basename "$p" .patch)
    [ -f "$WORK/src/jdk/.patched-$name" ] && continue
    /usr/bin/patch -p1 -N -s -d "$WORK/src/jdk" < "$p" || die "patch $name does not apply"
    touch "$WORK/src/jdk/.patched-$name"
  done
}

sdk_of() { case $1 in ios) echo iphoneos ;; ios-sim) echo iphonesimulator ;; esac; }
min_flag() { case $1 in ios) echo "-mios-version-min=$IOS_MIN" ;; ios-sim) echo "-mios-simulator-version-min=$IOS_MIN" ;; esac; }

# libffi for one slice, static, installed under $WORK/ffi/<slice>.
build_ffi() {
  local slice=$1 prefix="$WORK/ffi/$1" sdk cc
  [ -f "$prefix/lib/libffi.a" ] && return 0
  sdk=$(xcrun --sdk "$(sdk_of "$slice")" --show-sdk-path)
  cc="$(xcrun --sdk "$(sdk_of "$slice")" -f clang) -arch arm64 -isysroot $sdk $(min_flag "$slice")"
  rm -rf "${WORK:?}/ffi-build/$slice" && mkdir -p "$WORK/ffi-build/$slice"
  ( cd "$WORK/ffi-build/$slice" && \
    CC="$cc" CXX="$cc" "$WORK/src/libffi/configure" --host=aarch64-apple-darwin --prefix="$prefix" \
      --disable-shared --enable-static --disable-docs --disable-multi-os-directory \
    && make -j"$JOBS" install ) > "$WORK/logs/ffi-$slice.log" 2>&1 || die "libffi $slice failed: $WORK/logs/ffi-$slice.log"
}

# The build-machine JDK, same source and version, built for macOS. The iOS configure needs one
# (openjdk/mobile's own cross "buildjdk" links libjvm with the iOS link flags and fails), and its
# jmod and jlink tools make the modules image.
build_host() {
  local dir="$WORK/build/host"
  [ -x "$dir/images/jdk/bin/jlink" ] && return 0
  mkdir -p "$dir"
  ( cd "$dir" && bash "$WORK/src/jdk/configure" \
      --with-jvm-variants=server --with-debug-level=release --with-native-debug-symbols=none \
      --disable-warnings-as-errors --with-boot-jdk="$BOOT_JDK" \
    && make LOG=warn JOBS="$JOBS" jdk-image ) > "$WORK/logs/jdk-host.log" 2>&1 \
    || die "OpenJDK host failed: $WORK/logs/jdk-host.log"
}

# OpenJDK (Zero) for one slice in $WORK/build/<slice>: configure once, then make (incremental, so a
# new patch rebuilds only what it touches). Only the static image: the iOS port has no shared
# libjvm (its link uses ELF -soname flags). static-libs-image builds no module data, so the
# targets also ask for java.base-gendata (security/java.security, tzdb.dat, cacerts) and each
# module's -copy (conf files such as logging.properties); package() reads them from support/.
build_jdk() {
  local slice=$1 dir="$WORK/build/$1" sdk min m targets="static-libs-image java.base-gendata"
  for m in ${MODULES//,/ }; do targets+=" $m-copy"; done
  sdk=$(xcrun --sdk "$(sdk_of "$slice")" --show-sdk-path)
  min=$(min_flag "$slice")
  mkdir -p "$dir"
  ( cd "$dir" && { [ -f spec.gmk ] || bash "$WORK/src/jdk/configure" \
      --openjdk-target=aarch64-macos-ios --with-sysroot="$sdk" \
      --with-jvm-variants=zero --with-debug-level=release --with-native-debug-symbols=none \
      --enable-headless-only --disable-warnings-as-errors \
      --with-libffi-include="$WORK/ffi/$slice/include" --with-libffi-lib="$WORK/ffi/$slice/lib" \
      --with-cups-include="$WORK/cups-include" \
      --with-boot-jdk="$BOOT_JDK" --with-build-jdk="$WORK/build/host/images/jdk" \
      --with-extra-cflags="$min" --with-extra-cxxflags="$min" --with-extra-ldflags="$min"; } \
    && make LOG=warn JOBS="$JOBS" $targets ) > "$WORK/logs/jdk-$slice.log" 2>&1 \
    || die "OpenJDK $slice failed: $WORK/logs/jdk-$slice.log"
}

# One static archive per slice: libjvm.a and the JDK native libraries java.base needs.
merge_slice() {
  local slice=$1 lib="$WORK/build/$1/images/static-libs/lib" libs=()
  for a in zero/libjvm.a libjava.a libjimage.a libnio.a libnet.a libzip.a libverify.a; do
    [ -f "$lib/$a" ] && libs+=("$lib/$a")
  done
  [ -f "$lib/zero/libjvm.a" ] || die "no libjvm.a for $slice"
  mkdir -p "$WORK/merged/$slice"
  # The pinned Zero build references HotSpot's DefaultWXWriteMode (shared runtime/os.hpp) but only
  # the JIT port (os_cpu/bsd_aarch64) defines it, so a link fails with one undefined symbol. Zero
  # never toggles W^X; a zero (WXWrite) definition completes the archive.
  # The same holds for os::_jit_exec_enabled (thread-local, never set on Zero, so always false)
  # and os::thread_wx_enable_write_impl() (only called when that flag is true): defined by their
  # C++ symbol names, as no-ops.
  printf '%s\n' 'int DefaultWXWriteMode = 0;' \
    '__thread _Bool os_jit_exec_enabled __asm__("__ZN2os17_jit_exec_enabledE");' \
    'void os_thread_wx_enable_write_impl(void) __asm__("__ZN2os27thread_wx_enable_write_implEv");' \
    'void os_thread_wx_enable_write_impl(void) {}' > "$WORK/merged/$slice/wx_shim.c"
  xcrun --sdk "$(sdk_of "$slice")" clang -arch arm64 $(min_flag "$slice") -c \
    "$WORK/merged/$slice/wx_shim.c" -o "$WORK/merged/$slice/wx_shim.o"
  libs+=("$WORK/merged/$slice/wx_shim.o")
  # libffi too (Zero calls native methods through it), so the app links one archive. No symbol
  # clash: nothing in the JDK archives defines ffi_*.
  libs+=("$WORK/ffi/$slice/lib/libffi.a")
  xcrun libtool -static -no_warning_for_no_symbols -o "$WORK/merged/$slice/libzerojdk.a" "${libs[@]}"
}

package() {
  local inc="$WORK/merged/include" b="$WORK/build/ios" legal
  rm -rf "${inc:?}" && mkdir -p "$inc"
  # jni.h and the platform jni_md.h, from the build's own include image.
  cp "$WORK/src/jdk/src/java.base/share/native/include/jni.h" "$inc/"
  cp "$WORK/src/jdk/src/java.base/unix/native/include/jni_md.h" "$inc/"
  rm -rf "${OUT:?}" && mkdir -p "$OUT"
  xcodebuild -create-xcframework \
    -library "$WORK/merged/ios/libzerojdk.a" -headers "$inc" \
    -library "$WORK/merged/ios-sim/libzerojdk.a" -headers "$inc" \
    -output "$OUT/ZeroJDK.xcframework" >/dev/null
  # The modules image is made from the iOS build's own compiled modules (classes, conf, and the
  # non-native lib files such as tzdb.dat), packed by the host jmod and linked by the host jlink.
  # It carries no native code (the app links libzerojdk.a): lib/modules, conf, legal, release.
  # The target platform says macos-aarch64 because jlink knows no "ios"; the iOS port compiles the
  # macosx class sources, and nothing in the image depends on the platform name.
  local h="$WORK/build/host/images/jdk/bin" jm="$WORK/jmods" m stage
  rm -rf "${jm:?}" && mkdir -p "$jm"
  for m in ${MODULES//,/ }; do
    stage="$WORK/jmod-stage/$m"
    rm -rf "${stage:?}" && mkdir -p "$stage/classes" "$stage/libs" "$stage/conf"
    rsync -a --exclude '_the.*' --exclude '*.batch*' "$b/jdk/modules/$m/" "$stage/classes/"
    [ -d "$b/support/modules_libs/$m" ] && rsync -a --exclude '*.dylib' --exclude '*.so' --exclude '*.a' "$b/support/modules_libs/$m/" "$stage/libs/"
    [ -d "$b/support/modules_conf/$m" ] && rsync -a "$b/support/modules_conf/$m/" "$stage/conf/"
    [ -d "$b/support/modules_legal/$m" ] && legal=(--legal-notices "$b/support/modules_legal/$m") || legal=()
    "$h/jmod" create --class-path "$stage/classes" --libs "$stage/libs" --config "$stage/conf" \
      ${legal[@]+"${legal[@]}"} --target-platform macos-aarch64 --module-version "$("$h/java" -version 2>&1 | sed -n 's/.*build \([^)]*\)).*/\1/p' | head -1)" \
      "$jm/$m.jmod"
  done
  "$h/jlink" --module-path "$jm" --add-modules "$MODULES" \
    --compress=zip-9 --strip-debug --no-header-files --no-man-pages \
    --output "$OUT/jdk-runtime"
  rm -rf "${OUT:?}/jdk-runtime/bin"
  echo "$JDK_REV" > "$OUT/jdk-runtime/SOURCE"
}
# Checks the output is what the app expects: right platforms, arm64 only, the JNI entry point,
# and a modules image. Exits non-zero on the first problem.
verify() {
  local x="$OUT/ZeroJDK.xcframework" d s
  [ -f "$x/Info.plist" ] || die "no $x"
  d=$(find "$x" -path '*ios-arm64/libzerojdk.a' | head -1)
  s=$(find "$x" -path '*ios-arm64-simulator/libzerojdk.a' | head -1)
  [ -n "$d" ] && [ -n "$s" ] || die "xcframework lacks the ios-arm64 or ios-arm64-simulator slice"
  for pair in "$d:2" "$s:7"; do  # LC_BUILD_VERSION platform: 2 = iOS, 7 = iOS simulator
    local a=${pair%:*} want=${pair#*:} plats
    [ "$(xcrun lipo -archs "$a")" = arm64 ] || die "$a is not arm64-only"
    plats=$(xcrun otool -l "$a" | awk '/LC_BUILD_VERSION/{f=1} f&&/platform/{print $2; f=0}' | sort -u | tr '\n' ' ')
    [ "$plats" = "$want " ] || die "$a has LC_BUILD_VERSION platforms '$plats', want $want"
    # grep -c, not -q: under pipefail an early grep exit kills nm with SIGPIPE and fails the check.
    [ "$(xcrun nm -gU "$a" 2>/dev/null | grep -c ' _JNI_CreateJavaVM$')" -ge 1 ] || die "$a does not define JNI_CreateJavaVM"
    [ "$(xcrun nm -gU "$a" 2>/dev/null | grep -c ' _ffi_call$')" -ge 1 ] || die "$a lacks libffi (ffi_call)"
  done
  [ -f "$OUT/jdk-runtime/lib/modules" ] || die "no jlinked modules image"
  # Module data the static build does not make by default (see build_jdk): without java.security
  # the security classes fail to initialise, without tzdb.dat any TimeZone or Date.toString does.
  for f in lib/tzdb.dat conf/security/java.security conf/logging.properties; do
    [ -f "$OUT/jdk-runtime/$f" ] || die "jdk-runtime lacks $f"
  done
  log "verified: $(du -sh "$d" | cut -f1) device, $(du -sh "$s" | cut -f1) simulator, modules $(du -sh "$OUT/jdk-runtime/lib/modules" | cut -f1)"
}

if [ "${1:-}" = --verify ]; then verify; exit 0; fi
if [ "$(cat "$STAMP" 2>/dev/null)" = "$LOCK_SHA" ]; then verify; log "cache matches jdk-ios.lock"; exit 0; fi

BOOT_JDK="${BOOT_JDK:-$(brew --prefix openjdk@27 2>/dev/null)/libexec/openjdk.jdk/Contents/Home}"
[ -x "$BOOT_JDK/bin/java" ] || die "no boot JDK at $BOOT_JDK (set BOOT_JDK, or brew install openjdk@27)"
command -v autoconf >/dev/null || die "autoconf missing (brew install autoconf)"

mkdir -p "$WORK/dl" "$WORK/logs"
fetch "$JDK_REPO/archive/$JDK_REV.tar.gz" "$JDK_SHA" "$WORK/dl/jdk-$JDK_REV.tar.gz"
fetch "$FFI_REPO/releases/download/$FFI_TAG/libffi-${FFI_TAG#v}.tar.gz" "$FFI_SHA" "$WORK/dl/libffi-${FFI_TAG#v}.tar.gz"
unpack "$WORK/dl/jdk-$JDK_REV.tar.gz" "$WORK/src/jdk"
unpack "$WORK/dl/libffi-${FFI_TAG#v}.tar.gz" "$WORK/src/libffi"
patch_jdk

# configure insists on CUPS headers even for a headless build; the iOS SDKs have none, so the
# macOS SDK's are used (headers only: nothing headless compiles against them, nothing links).
if [ ! -f "$WORK/cups-include/cups/cups.h" ]; then
  mkdir -p "$WORK/cups-include" && cp -R "$(xcrun --sdk macosx --show-sdk-path)/usr/include/cups" "$WORK/cups-include/"
fi

log "building the host JDK (log: $WORK/logs/jdk-host.log)"
build_host
for slice in ios ios-sim; do
  log "building $slice (log: $WORK/logs/jdk-$slice.log)"
  build_ffi "$slice"
  build_jdk "$slice"
  merge_slice "$slice"
done
package
verify
echo "$LOCK_SHA" > "$STAMP"
log "done: $OUT"
