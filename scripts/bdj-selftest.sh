#!/bin/bash
# #983: builds and runs the BD-J host self-test (Tests/bdj-host) over BDJHost/native.
#   scripts/bdj-selftest.sh sim <udid>   link against ZeroJDK.xcframework's simulator slice, lay the program out as the
#                                        app will be (<dir>/lib = the jdk-runtime image, the VM's java.home on iOS;
#                                        <dir>/bdj = the layer jar, jvm-ios.args, the host jars) and `simctl spawn` it
#   scripts/bdj-selftest.sh mac          the same C and jars on this Mac's JDK (JAVA_HOME's libjvm): the pure parts
# Needs scripts/build-bdj-layer-ios.sh's output (bdj-ios/out) and, for sim, scripts/build-jdk-ios.sh's ($JDK_IOS_WORK).
set -euo pipefail
cd "$(dirname "$0")/.."
MODE=${1:?usage: bdj-selftest.sh sim <udid> | mac}
BDJ=${BDJ_OUT:-$PWD/bdj-ios/out}
RUN=${BDJ_SELFTEST_DIR:-$PWD/bdj-ios/selftest-$MODE}
SRC="BDJHost/native/bdj_host.c BDJHost/native/host_media.c Tests/bdj-host/selftest_main.c"
FW="-framework CoreFoundation -framework CoreGraphics -framework CoreText -framework ImageIO"
for f in layer-native.jar jvm-ios.args bdj-host.jar bdj-selftest.jar; do [ -f "$BDJ/$f" ] || { echo "no $BDJ/$f: run scripts/build-bdj-layer-ios.sh" >&2; exit 1; }; done
/bin/rm -rf "${RUN:?}"; mkdir -p "$RUN/bdj"; cp "$BDJ"/*.jar "$BDJ"/jvm-ios.args "$RUN/bdj/"
if [ "$MODE" = mac ]; then
  JDK="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}"
  [ -d "$JDK/libexec/openjdk.jdk" ] && JDK=$JDK/libexec/openjdk.jdk/Contents/Home  # a Homebrew prefix
  # the device's modules only (jdk-ios.lock): a full JDK's java.desktop / java.rmi clash with the layer's packages
  "$JDK/bin/jlink" --add-modules java.base,java.logging,java.xml --output "$RUN/rt" --strip-debug --no-header-files --no-man-pages
  /usr/bin/clang -std=c11 -O1 -Wall -Werror -IBDJHost/native -I"$JDK/include" -I"$JDK/include/darwin" $SRC \
    -L"$RUN/rt/lib/server" -ljvm -Wl,-rpath,"$RUN/rt/lib/server" $FW -o "$RUN/bdj-selftest"
  exec "$RUN/bdj-selftest" "$RUN/bdj"
fi
UDID=${2:?usage: bdj-selftest.sh sim <udid>}
WORK="${JDK_IOS_WORK:-$PWD/jdk-ios}"
X="$WORK/out/ZeroJDK.xcframework/ios-arm64-simulator"
[ -f "$X/libzerojdk.a" ] || { echo "no $X/libzerojdk.a: run scripts/build-jdk-ios.sh" >&2; exit 1; }
cp -R "$WORK/out/jdk-runtime" "$RUN/lib"
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
# force_load: HotSpot finds the JDK's own natives by dlsym (scripts/build-jdk-ios.sh)
xcrun --sdk iphonesimulator clang -std=c11 -O1 -Wall -Werror -arch arm64 -mios-simulator-version-min=16.0 -isysroot "$SDK" \
  -IBDJHost/native -I"$X/Headers" $SRC -Wl,-force_load,"$X/libzerojdk.a" -lc++ -lz $FW -framework Foundation -framework Security \
  -o "$RUN/bdj-selftest"
exec xcrun simctl spawn "$UDID" "$RUN/bdj-selftest" "$RUN/bdj"
