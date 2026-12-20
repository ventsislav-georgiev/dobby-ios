package org.videolan;

import java.util.function.UnaryOperator;

/**
 * #922 (patches/0013): the host's class-file rewrite for an Xlet class BDJClassLoader defines from bytes (the JVM
 * path: no ART definer, no patcher). The host sets it to the app's XletFileRemap.remapClass (relative java.io paths
 * in the Xlet home); returning its argument means unchanged. Unset, BDJClassLoader behaves as upstream. On ART the
 * definer's jars are rewritten before D8 (DexCache) instead.
 */
public final class ArtClassRewrite {
    public static volatile UnaryOperator<byte[]> rewrite;

    private ArtClassRewrite() {}
}
