package java.awt.image;
import java.awt.Transparency;
import java.awt.color.ColorSpace;
public abstract class ColorModel implements Transparency {
    protected int pixel_bits;
    protected int transferType;
    private static ColorModel RGBdefault;
    protected ColorModel(int bits) { pixel_bits = bits; transferType = DataBuffer.TYPE_INT; }
    public static synchronized ColorModel getRGBdefault() {
        if (RGBdefault == null) RGBdefault = new DirectColorModel(32, 0x00ff0000, 0x0000ff00, 0x000000ff, 0xff000000);
        return RGBdefault;
    }
    public int getPixelSize() { return pixel_bits; }
    public int getTransferType() { return transferType; }
    public ColorSpace getColorSpace() { return ColorSpace.getInstance(ColorSpace.CS_sRGB); }
    public boolean hasAlpha() { return true; }
    public boolean isAlphaPremultiplied() { return false; }
    public int getTransparency() { return TRANSLUCENT; }
    public abstract int getRed(int pixel);
    public abstract int getGreen(int pixel);
    public abstract int getBlue(int pixel);
    public abstract int getAlpha(int pixel);
    public int getRGB(int pixel) { return (getAlpha(pixel) << 24) | (getRed(pixel) << 16) | (getGreen(pixel) << 8) | getBlue(pixel); }
    public void finalize() {}
}
