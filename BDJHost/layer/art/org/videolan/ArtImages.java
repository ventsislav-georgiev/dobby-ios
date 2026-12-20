package org.videolan;

import java.util.function.BiFunction;

/**
 * #823 (Shield run 6): encoded images (PNG, JPEG, GIF) for the shim's sun.awt.image.InputStreamImageSource on ART.
 * The layer has no codec of its own (javax.imageio is not on ART), so without this every image a disc menu loads
 * through Toolkit.createImage ends in IMAGEERROR: drawImage draws nothing and the overlay never opens. The host
 * (player/bdj/BdjImages) sets {@link #decoder} before the layer starts and decodes with android.graphics.
 * Unset (the host JVM run, the #817 test layer), production reports IMAGEERROR as before.
 */
public final class ArtImages {
    /** (encoded bytes, int[2] out: width, height) -> ARGB pixels (non-premultiplied, row-major), or null. */
    public static volatile BiFunction<byte[], int[], int[]> decoder;

    private ArtImages() {}
}
