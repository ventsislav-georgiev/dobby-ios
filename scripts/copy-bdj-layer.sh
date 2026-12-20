#!/usr/bin/env bash
# #983: puts the BD-J layer into the iOS app bundle as resources, <Resources>/bdj/: layer-native.jar (patched into
# java.base), jvm-ios.args (the JNI_CreateJavaVM options) and bdj-host.jar (HostMedia, IosBdj). Built by
# scripts/build-bdj-layer-ios.sh into bdj-ios/out (gitignored); CI builds it before this phase runs.
# The JVM itself (ZeroJDK.xcframework, the runtime image at <App>.app/lib) is linked and bundled in P5 (#984): until
# then nothing loads these files. Without the build output a local build gets a WARNING and no layer (degrade, as
# scripts/copy-python.sh); on CI ($CI set) it fails, so a TestFlight build never ships without it.
set -euo pipefail
cd "${SRCROOT:-$(dirname "$0")/..}"
case "${PLATFORM_NAME:-}" in iphoneos|iphonesimulator) ;; *) exit 0 ;; esac
SRC=bdj-ios/out
FILES="layer-native.jar jvm-ios.args bdj-host.jar"
for f in $FILES; do
  if [ ! -f "$SRC/$f" ]; then
    [ -n "${CI:-}" ] && { echo "error: no $SRC/$f: run scripts/build-bdj-layer-ios.sh" >&2; exit 1; }
    echo "warning: no $SRC/$f (scripts/build-bdj-layer-ios.sh): the app is built without the BD-J layer"
    exit 0
  fi
done
DEST="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/bdj"
/bin/rm -rf "${DEST:?}"; mkdir -p "$DEST"
for f in $FILES; do cp "$SRC/$f" "$DEST/"; done
echo "copy-bdj-layer: $(du -sk "$DEST" | cut -f1) KB into $DEST"
