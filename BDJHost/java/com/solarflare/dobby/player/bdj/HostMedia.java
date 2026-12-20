package com.solarflare.dobby.player.bdj;

/**
 * #983: BDJHost/native/host_media.c (ImageIO, CoreText). The same natives and signatures as the Android build's desktop
 * harness (native/host/host_media.c); on iOS there is no library to load: bdj_host.c registers them right after
 * JNI_CreateJavaVM (RegisterNatives), so this class has no System.loadLibrary.
 */
public final class HostMedia {
    private HostMedia() {}

    /** (encoded bytes, int[2] wh out) -> non-premultiplied ARGB, or null. */
    public static native int[] decode(byte[] data, int[] wh);
    /** path: a disc font file or null; family: system font name; style: AWT bits (1 bold, 2 italic) -> a CTFontRef or 0. */
    public static native long fontLoad(String path, String family, int style, int size);
    /** {ascent, descent, leading, width of "W"}. */
    public static native int[] fontMetrics(long font);
    public static native int fontWidth(long font, String text);
    /** {w, h, originX, baselineY, alpha 0..255 * w*h}, or null when nothing is drawn. */
    public static native int[] fontRender(long font, String text);
}
