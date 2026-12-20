#!/bin/bash
# #983 (BD-J on iOS, part P4): the BD-J Java layer the in-process JVM runs, plus the host's Java side.
#
# The layer is the Android build's "layer-native" jar (dobby-android native/bdj/build-assets.sh layer-jar),
# not libbluray's j2se jar: iOS has no AWT toolkit (the jlinked runtime has no java.desktop), so, as on ART,
# libbluray's j2me layer plus a small java.awt shim is compiled *into java.base* (--patch-module) and the
# layer's image and font paths call the host (org.videolan.ArtImages / ArtFonts -> HostMedia, ImageIO and
# CoreText). The sources are vendored in BDJHost/layer (shim, art, patches; the source revision is in
# bdj-layer.lock) and applied to the libbluray release tarball pinned in bluray-ios.lock. BDJHost/layer/ios is
# iOS-only, not vendored (#985: org.videolan.XletSandbox, which BDJHost/native/bdj_sandbox.c binds the JDK natives to).
#
#   $OUT/layer-native.jar   the layer, natives left native (libbluray's C side binds them)
#   $OUT/jvm-ios.args       JNI_CreateJavaVM options, one per line: modules, reads and one --add-exports per
#                           layer package. The host adds --patch-module=java.base=<bundle path of the jar>.
#   $OUT/bdj-host.jar       BDJHost/java: HostMedia (natives registered by BDJHost/native/bdj_host.c), IosBdj
#   $OUT/bdj-selftest.jar   Tests/bdj-host: the self-test the simulator runs (scripts/bdj-selftest.sh)
#
# Usage: scripts/build-bdj-layer-ios.sh [out-dir]   (default bdj-ios/out, gitignored). Needs JAVA_HOME (or
# Homebrew openjdk@21): javac only, class files are Java 17 so the runtime (JDK 28, jdk-ios.lock) loads them.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
lockv() { sed -n "s/^$2=//p" "$1"; }
OUT="${1:-$ROOT/bdj-ios/out}"
W="$OUT.work"
JDK="${JAVA_HOME:-/opt/homebrew/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home}"
BLURAY_URL=$(lockv bluray-ios.lock bluray_url) BLURAY_SHA=$(lockv bluray-ios.lock bluray_sha256)
L=$ROOT/BDJHost/layer
die() { echo "build-bdj-layer-ios: $*" >&2; exit 1; }
[ -d "$JDK/libexec/openjdk.jdk" ] && JDK=$JDK/libexec/openjdk.jdk/Contents/Home  # a Homebrew prefix
[ -x "$JDK/bin/javac" ] || die "no javac under $JDK (set JAVA_HOME)"
[ "$(lockv bdj-layer.lock layer_patches)" = "$(ls "$L"/patches/*.patch | wc -l | tr -d ' ')" ] || die "layer patch count differs from bdj-layer.lock"

TAR="$ROOT/bdj-ios/dl/$(basename "$BLURAY_URL")"
if ! { [ -f "$TAR" ] && [ "$(/usr/bin/shasum -a 256 "$TAR" | cut -c1-64)" = "$BLURAY_SHA" ]; }; then
  mkdir -p "$(dirname "$TAR")"
  /usr/bin/curl -fsSL --retry 3 -o "$TAR.part" "$BLURAY_URL"
  [ "$(/usr/bin/shasum -a 256 "$TAR.part" | cut -c1-64)" = "$BLURAY_SHA" ] || die "libbluray tarball sha256 mismatch"
  mv "$TAR.part" "$TAR"
fi
/bin/rm -rf "${OUT:?}" "${W:?}"; mkdir -p "$OUT" "$W/src"
/usr/bin/tar -xf "$TAR" -C "$W/src" --strip-components 1
# the C patches the Android build applies first (0001-0003; 0003 adds a Java native the layer declares)
for p in scripts/bluray-ios-patches/000[123]-*.patch; do /usr/bin/patch -s -p1 -d "$W/src" < "$p"; done
BDJ=$W/src/src/libbluray/bdj
TGT="-source 17 -target 17 -Xlint:-options"

# compile against a runtime without java.desktop, as the device has (jdk-ios.lock modules)
"$JDK/bin/jlink" --add-modules java.base,java.logging,java.xml --output "$W/rt" --strip-debug --no-header-files --no-man-pages
mkdir -p "$W/lb/picked/java/awt/image" "$W/lb/picked/sun/awt/image" "$W/plat" "$W/host" "$W/selftest"
cp -R "$BDJ/java" "$BDJ/java-j2me" "$W/lb/"
/bin/rm -rf "${W:?}/lb/java/java/io" "${W:?}/lb/java-j2me/java/io"
cp "$BDJ/java-j2se/java/awt/image/BufferedImage.java" "$W/lb/picked/java/awt/image/"
cp "$BDJ/java-j2se/sun/awt/image/BufferedImagePeer.java" "$W/lb/picked/sun/awt/image/"
for p in "$L"/patches/*.patch; do /usr/bin/patch -s -p1 -d "$W/lb" < "$p"; done
# iOS-only patches after the vendored ones (#985: the Xlet sandbox at the layer APIs that take a path from disc code)
for p in "$L"/ios-patches/*.patch; do /usr/bin/patch -s -p1 -d "$W/lb" < "$p"; done

SRCS="$L/shim $L/art $L/ios $W/lb/java $W/lb/java-j2me $W/lb/picked $W/src/contrib/asm/src"
find $SRCS -name '*.java' > "$W/srcs.lst"
"$JDK/bin/javac" --system "$W/rt" --add-modules java.xml --add-reads java.base=java.xml -nowarn -encoding UTF-8 $TGT \
  -XDstringConcat=inline --patch-module java.base="$(echo $SRCS | tr ' ' ':')" -d "$W/plat" @"$W/srcs.lst" > "$W/javac.log" 2>&1 \
  || { grep ': error:' "$W/javac.log" | head -20 >&2; die "layer javac failed"; }
(cd "$W/plat" && "$JDK/bin/jar" cf "$OUT/layer-native.jar" .)

PKGS=$(cd "$W/plat" && find . -name '*.class' | sed 's|^\./||; s|/[^/]*$||' | sort -u | tr / .)
{ echo "--add-modules=java.xml"; echo "--add-reads=java.base=java.xml"
  for p in $PKGS; do echo "--add-exports=java.base/$p=ALL-UNNAMED"; done; } > "$OUT/jvm-ios.args"
EXP=$(for p in $PKGS; do printf -- '--add-exports java.base/%s=ALL-UNNAMED ' "$p"; done)

# the host's Java side and the self-test, compiled against the layer as the VM sees it
"$JDK/bin/javac" --system "$W/rt" --patch-module java.base="$W/plat" $EXP -nowarn $TGT -XDstringConcat=inline \
  -d "$W/host" $(find BDJHost/java -name '*.java')
(cd "$W/host" && "$JDK/bin/jar" cf "$OUT/bdj-host.jar" .)
"$JDK/bin/javac" --system "$W/rt" --patch-module java.base="$W/plat" $EXP -cp "$W/host" -nowarn $TGT -XDstringConcat=inline \
  -d "$W/selftest" $(find Tests/bdj-host -name '*.java')
(cd "$W/selftest" && "$JDK/bin/jar" cf "$OUT/bdj-selftest.jar" .)
/bin/rm -rf "${W:?}"
grep -q 'org.videolan=ALL-UNNAMED' "$OUT/jvm-ios.args" || die "jvm-ios.args lacks the org.videolan export"
LIST=$(/usr/bin/unzip -l "$OUT/layer-native.jar")  # not piped into grep -q: pipefail would see unzip's SIGPIPE
case $LIST in *org/videolan/ArtFonts.class*) ;; *) die "layer lacks ArtFonts" ;; esac
case $LIST in *java/awt/Component.class*) ;; *) die "layer lacks java.awt" ;; esac
echo "build-bdj-layer-ios: $(wc -l < "$OUT/jvm-ios.args" | tr -d ' ') options; $(ls -l "$OUT" | awk 'NR>1{printf "%s=%s ", $9, $5}')"
