package java.awt.image;
public class IndexColorModel extends ColorModel {
    private final int[] rgb;
    public IndexColorModel(int bits, int size, byte[] r, byte[] g, byte[] b) { this(bits, size, r, g, b, null); }
    public IndexColorModel(int bits, int size, byte[] r, byte[] g, byte[] b, byte[] a) {
        super(bits); rgb = new int[size];
        for (int i = 0; i < size; i++) rgb[i] = ((a == null ? 0xff : a[i] & 0xff) << 24) | ((r[i] & 0xff) << 16) | ((g[i] & 0xff) << 8) | (b[i] & 0xff);
    }
    public IndexColorModel(int bits, int size, int[] cmap, int start, boolean hasalpha, int trans, int transferType) {
        super(bits); rgb = new int[size];
        for (int i = 0; i < size; i++) rgb[i] = hasalpha ? cmap[start + i] : (0xff000000 | cmap[start + i]);
        if (trans >= 0 && trans < size) rgb[trans] &= 0x00ffffff;
    }
    public IndexColorModel(int bits, int size, byte[] r, byte[] g, byte[] b, int trans) {
        this(bits, size, r, g, b, null);
        if (trans >= 0 && trans < size) rgb[trans] &= 0x00ffffff;
    }
    public int getMapSize() { return rgb.length; }
    public void getRGBs(int[] out) { System.arraycopy(rgb, 0, out, 0, rgb.length); }
    public void getReds(byte[] out) { for (int i = 0; i < rgb.length; i++) out[i] = (byte)(rgb[i] >> 16); }
    public void getGreens(byte[] out) { for (int i = 0; i < rgb.length; i++) out[i] = (byte)(rgb[i] >> 8); }
    public void getBlues(byte[] out) { for (int i = 0; i < rgb.length; i++) out[i] = (byte)rgb[i]; }
    public void getAlphas(byte[] out) { for (int i = 0; i < rgb.length; i++) out[i] = (byte)(rgb[i] >>> 24); }
    public int getTransparentPixel() { for (int i = 0; i < rgb.length; i++) if ((rgb[i] >>> 24) == 0) return i; return -1; }
    public int getRed(int p) { return (rgb[p & 0xff] >> 16) & 0xff; }
    public int getGreen(int p) { return (rgb[p & 0xff] >> 8) & 0xff; }
    public int getBlue(int p) { return rgb[p & 0xff] & 0xff; }
    public int getAlpha(int p) { return rgb[p & 0xff] >>> 24; }
    public int getRGB(int p) { return rgb[p & 0xff]; }
}
