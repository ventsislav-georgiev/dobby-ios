package java.awt.color;
public abstract class ColorSpace implements java.io.Serializable {
    public static final int TYPE_RGB = 5, TYPE_GRAY = 6, CS_sRGB = 1000, CS_LINEAR_RGB = 1004, CS_CIEXYZ = 1001, CS_PYCC = 1002, CS_GRAY = 1003;
    private final int type, numComponents;
    private static ColorSpace sRGB;
    protected ColorSpace(int type, int numcomponents) { this.type = type; numComponents = numcomponents; }
    public static synchronized ColorSpace getInstance(int colorspace) {
        if (sRGB == null) sRGB = new ColorSpace(TYPE_RGB, 3) {};
        return sRGB;
    }
    public boolean isCS_sRGB() { return true; }
    public int getType() { return type; }
    public int getNumComponents() { return numComponents; }
}
