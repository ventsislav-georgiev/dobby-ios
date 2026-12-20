#!/usr/bin/env bash
# #983: puts the BD-J layer into the iOS app bundle as resources, <Resources>/bdj/: layer-native.jar (patched into
# java.base), jvm-ios.args (the JNI_CreateJavaVM options) and bdj-host.jar (HostMedia, IosBdj). Built by
# scripts/build-bdj-layer-ios.sh into bdj-ios/out (gitignored); CI builds it before this phase runs.
# #984: and the Java runtime image (scripts/build-jdk-ios.sh's jdk-runtime, $JDK_IOS_WORK/out) as <App>.app/lib: the
# linked VM's java.home on iOS is the executable's folder plus /lib. Dobby/Disc/DiscBDJ.swift offers BD-J only when
# both are in the bundle. Without the build output a local build gets a WARNING and no BD-J (degrade, as
# scripts/copy-python.sh); on CI ($CI set) it fails, so a TestFlight build never ships without it.
set -euo pipefail
cd "${SRCROOT:-$(dirname "$0")/..}"
case "${PLATFORM_NAME:-}" in iphoneos|iphonesimulator) ;; *) exit 0 ;; esac
SRC=bdj-ios/out
RT="${JDK_IOS_WORK:-$PWD/jdk-ios}/out/jdk-runtime"
FILES="layer-native.jar jvm-ios.args bdj-host.jar"
missing() {
  [ -n "${CI:-}" ] && { echo "error: no $1: run $2" >&2; exit 1; }
  echo "warning: no $1 ($2): the app is built without BD-J"
  exit 0
}
for f in $FILES; do [ -f "$SRC/$f" ] || missing "$SRC/$f" scripts/build-bdj-layer-ios.sh; done
[ -f "$RT/lib/modules" ] || missing "$RT/lib/modules" scripts/build-jdk-ios.sh
DEST="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/bdj"
/bin/rm -rf "${DEST:?}"; mkdir -p "$DEST"
for f in $FILES; do cp "$SRC/$f" "$DEST/"; done
HOME_DIR="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/lib"
/bin/rm -rf "${HOME_DIR:?}"; cp -R "$RT" "$HOME_DIR"
echo "copy-bdj-layer: $(du -sk "$DEST" | cut -f1) KB into $DEST, runtime $(du -sk "$HOME_DIR" | cut -f1) KB into $HOME_DIR"
