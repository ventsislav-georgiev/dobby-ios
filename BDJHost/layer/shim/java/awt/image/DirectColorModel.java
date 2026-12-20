package java.awt.image;
import java.awt.color.ColorSpace;
public class DirectColorModel extends ColorModel {
    private final int rmask, gmask, bmask, amask;
    private final boolean premultiplied;
    public DirectColorModel(int bits, int rmask, int gmask, int bmask) { this(bits, rmask, gmask, bmask, 0); }
    public DirectColorModel(int bits, int rmask, int gmask, int bmask, int amask) { this(null, bits, rmask, gmask, bmask, amask, false, DataBuffer.TYPE_INT); }
    public DirectColorModel(ColorSpace space, int bits, int rmask, int gmask, int bmask, int amask, boolean premultiplied, int transferType) {
        super(bits); this.rmask = rmask; this.gmask = gmask; this.bmask = bmask; this.amask = amask; this.premultiplied = premultiplied; this.transferType = transferType;
    }
    private static int extract(int pixel, int mask) {
        if (mask == 0) return 0;
        int shift = Integer.numberOfTrailingZeros(mask), bits = Integer.bitCount(mask);
        int v = (pixel & mask) >>> shift;
        return bits == 8 ? v : (v * 255) / ((1 << bits) - 1);
    }
    public int getRedMask() { return rmask; }
    public int getGreenMask() { return gmask; }
    public int getBlueMask() { return bmask; }
    public int getAlphaMask() { return amask; }
    public boolean hasAlpha() { return amask != 0; }
    public boolean isAlphaPremultiplied() { return premultiplied; }
    public int getRed(int p) { return extract(p, rmask); }
    public int getGreen(int p) { return extract(p, gmask); }
    public int getBlue(int p) { return extract(p, bmask); }
    public int getAlpha(int p) { return amask == 0 ? 255 : extract(p, amask); }
}
