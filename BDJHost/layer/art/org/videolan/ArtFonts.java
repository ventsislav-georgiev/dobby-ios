package org.videolan;

import java.util.function.BiFunction;

/**
 * #823 (patches/0005): text for java.awt.BDFontMetrics / BDGraphicsBase on ART. libbluray draws text with
 * freetype, which the Android build leaves out; the host (player/bdj/BdjFonts) sets {@link #backend} before the
 * layer starts and answers on android.graphics (Paint, Typeface, Canvas). Unset (the host JVM run, the #817 test
 * layer), the font natives run as upstream.
 *
 * Operations, (name, args) -> result:
 *   "family" (fontFile)           -> String[] {family, style} for java.awt.Font.createFont, or null
 *   "load"   (name, style, size)  -> a face object, or null
 *   "metrics"(face)               -> int[] {ascent, descent, leading, maxAdvance}
 *   "width"  (face, text)         -> Integer advance in pixels
 *   "render" (face, text)         -> int[] {w, h, originX, baselineY, alpha 0..255 * w*h}, or null for nothing to draw
 */
public final class ArtFonts {
    public static volatile BiFunction<String, Object[], Object> backend;

    private ArtFonts() {}

    public static boolean active() {
        return backend != null;
    }

    public static String[] familyAndStyle(String fontFile) {
        return (String[])call("family", new Object[] { fontFile });
    }

    public static Object load(String name, int style, int size) {
        return call("load", new Object[] { name, Integer.valueOf(style), Integer.valueOf(size) });
    }

    public static int[] metrics(Object face) {
        int[] m = (int[])call("metrics", new Object[] { face });
        return m != null && m.length >= 4 ? m : new int[4];
    }

    public static int width(Object face, String text) {
        Object w = call("width", new Object[] { face, text });
        return w instanceof Integer ? ((Integer)w).intValue() : 0;
    }

    public static int[] render(Object face, String text) {
        return (int[])call("render", new Object[] { face, text });
    }

    private static Object call(String op, Object[] args) {
        BiFunction<String, Object[], Object> b = backend;
        return b == null ? null : b.apply(op, args);
    }
}
