#!/bin/bash
# #983: builds and runs the BD-J host self-test (Tests/bdj-host) over BDJHost/native.
#   scripts/bdj-selftest.sh sim <udid>   link against ZeroJDK.xcframework's simulator slice, lay the program out as the
#                                        app will be (<dir>/lib = the jdk-runtime image, the VM's java.home on iOS;
#                                        <dir>/bdj = the layer jar, jvm-ios.args, the host jars) and `simctl spawn` it
#   scripts/bdj-selftest.sh mac          the same C and jars on this Mac's JDK (JAVA_HOME's libjvm): the pure parts
#   scripts/bdj-selftest.sh disc <udid>  #984: a synthetic BD-J disc (the sibling dobby checkout's bd-menu-fixture.js, or
#                                        BD_FIXTURE) with Tests/bdj-host/xlet as its Xlet, played through libbluray
#                                        (Vendor/Bluray.xcframework) on the shared VM as the app does, in the simulator:
#                                        passes when the Xlet's rectangle reaches the ARGB overlay
# Needs scripts/build-bdj-layer-ios.sh's output (bdj-ios/out) and, for sim, scripts/build-jdk-ios.sh's ($JDK_IOS_WORK).
set -euo pipefail
cd "$(dirname "$0")/.."
MODE=${1:?usage: bdj-selftest.sh sim <udid> | mac | disc <udid>}
BDJ=${BDJ_OUT:-$PWD/bdj-ios/out}
RUN=${BDJ_SELFTEST_DIR:-$PWD/bdj-ios/selftest-$MODE}
SRC="BDJHost/native/bdj_host.c BDJHost/native/host_media.c BDJHost/native/bdj_sandbox.c Tests/bdj-host/selftest_main.c"
FW="-framework CoreFoundation -framework CoreGraphics -framework CoreText -framework ImageIO"
for f in layer-native.jar jvm-ios.args bdj-host.jar bdj-selftest.jar; do [ -f "$BDJ/$f" ] || { echo "no $BDJ/$f: run scripts/build-bdj-layer-ios.sh" >&2; exit 1; }; done
/bin/rm -rf "${RUN:?}"; mkdir -p "$RUN/bdj"; cp "$BDJ"/*.jar "$BDJ"/jvm-ios.args "$RUN/bdj/"
# the self-test only: BdjSelfTest makes an Xlet thread group (org.videolan.BDJThreadGroup) for the thread-group case
echo "--add-opens=java.base/org.videolan=ALL-UNNAMED" >> "$RUN/bdj/jvm-ios.args"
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
if [ "$MODE" = disc ]; then
  JDK="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}"
  FIX="${BD_FIXTURE:-$PWD/../dobby/linux/shell/test/fixtures/bd-menu-fixture.js}"
  BF="$PWD/Vendor/Bluray.xcframework/ios-arm64-simulator"
  [ -d "$BF/Bluray.framework" ] || { echo "no $BF/Bluray.framework: run scripts/build-bluray-ios.sh" >&2; exit 1; }
  [ -f "$FIX" ] || { echo "no $FIX (BD_FIXTURE)" >&2; exit 1; }
  mkdir -p "$RUN/xlet"
  "$JDK/bin/javac" --release 8 -nowarn -cp "$BDJ/layer-native.jar" -d "$RUN/xlet" Tests/bdj-host/xlet/DobbyTestXlet.java Tests/bdj-host/xlet/SandboxProbe.java
  "$JDK/bin/jar" cf "$RUN/xlet.jar" -C "$RUN/xlet" .
  node Tests/bdj-host/mkdisc.js "$FIX" "$RUN/xlet.jar" "$RUN/disc"
  xcrun --sdk iphonesimulator clang -std=c11 -O1 -Wall -Werror -arch arm64 -mios-simulator-version-min=16.0 -isysroot "$SDK" \
    -IBDJHost/native -I"$X/Headers" -F"$BF" BDJHost/native/bdj_host.c BDJHost/native/host_media.c BDJHost/native/bdj_sandbox.c Tests/bdj-host/disc_main.c \
    -framework Bluray -Wl,-rpath,"$BF" -Wl,-force_load,"$X/libzerojdk.a" -lc++ -lz $FW -framework Foundation -framework Security \
    -o "$RUN/bdj-disc"
  exec xcrun simctl spawn "$UDID" "$RUN/bdj-disc" "$RUN/bdj" "$RUN/disc" "$RUN/store"
fi
# force_load: HotSpot finds the JDK's own natives by dlsym (scripts/build-jdk-ios.sh)
xcrun --sdk iphonesimulator clang -std=c11 -O1 -Wall -Werror -arch arm64 -mios-simulator-version-min=16.0 -isysroot "$SDK" \
  -IBDJHost/native -I"$X/Headers" $SRC -Wl,-force_load,"$X/libzerojdk.a" -lc++ -lz $FW -framework Foundation -framework Security \
  -o "$RUN/bdj-selftest"
exec xcrun simctl spawn "$UDID" "$RUN/bdj-selftest" "$RUN/bdj"
