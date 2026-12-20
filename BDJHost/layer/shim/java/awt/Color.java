package java.awt;
public class Color implements java.io.Serializable {
    public static final Color white = new Color(255, 255, 255), WHITE = white;
    public static final Color lightGray = new Color(192, 192, 192), LIGHT_GRAY = lightGray;
    public static final Color gray = new Color(128, 128, 128), GRAY = gray;
    public static final Color darkGray = new Color(64, 64, 64), DARK_GRAY = darkGray;
    public static final Color black = new Color(0, 0, 0), BLACK = black;
    public static final Color red = new Color(255, 0, 0), RED = red;
    public static final Color pink = new Color(255, 175, 175), PINK = pink;
    public static final Color orange = new Color(255, 200, 0), ORANGE = orange;
    public static final Color yellow = new Color(255, 255, 0), YELLOW = yellow;
    public static final Color green = new Color(0, 255, 0), GREEN = green;
    public static final Color magenta = new Color(255, 0, 255), MAGENTA = magenta;
    public static final Color cyan = new Color(0, 255, 255), CYAN = cyan;
    public static final Color blue = new Color(0, 0, 255), BLUE = blue;
    int value;
    private static int clamp(int v) { return v < 0 ? 0 : (v > 255 ? 255 : v); }
    public Color(int r, int g, int b) { this(r, g, b, 255); }
    public Color(int r, int g, int b, int a) {
        if (((r | g | b | a) & ~0xff) != 0) throw new IllegalArgumentException("Color parameter outside of expected range");
        value = (a << 24) | (r << 16) | (g << 8) | b;
    }
    public Color(int rgb) { value = 0xff000000 | rgb; }
    public Color(int argb, boolean hasAlpha) { value = hasAlpha ? argb : (0xff000000 | argb); }
    public Color(float r, float g, float b) { this((int)(r * 255 + 0.5), (int)(g * 255 + 0.5), (int)(b * 255 + 0.5)); }
    public Color(float r, float g, float b, float a) { this((int)(r * 255 + 0.5), (int)(g * 255 + 0.5), (int)(b * 255 + 0.5), (int)(a * 255 + 0.5)); }
    public int getRed() { return (value >> 16) & 0xff; }
    public int getGreen() { return (value >> 8) & 0xff; }
    public int getBlue() { return value & 0xff; }
    public int getAlpha() { return (value >>> 24) & 0xff; }
    public int getRGB() { return value; }
    public Color brighter() {
        int r = getRed(), g = getGreen(), b = getBlue(), i = 3;
        if (r == 0 && g == 0 && b == 0) return new Color(i, i, i, getAlpha());
        if (r > 0 && r < i) r = i; if (g > 0 && g < i) g = i; if (b > 0 && b < i) b = i;
        return new Color(Math.min((int)(r / 0.7), 255), Math.min((int)(g / 0.7), 255), Math.min((int)(b / 0.7), 255), getAlpha());
    }
    public Color darker() { return new Color(Math.max((int)(getRed() * 0.7), 0), Math.max((int)(getGreen() * 0.7), 0), Math.max((int)(getBlue() * 0.7), 0), getAlpha()); }
    public static Color decode(String nm) throws NumberFormatException { int i = Integer.decode(nm).intValue(); return new Color((i >> 16) & 0xff, (i >> 8) & 0xff, i & 0xff); }
    public static Color getColor(String nm) { return getColor(nm, null); }
    public static Color getColor(String nm, Color v) { Integer i = Integer.getInteger(nm); return i == null ? v : new Color(i.intValue()); }
    public static Color getColor(String nm, int v) { return getColor(nm, new Color(v)); }
    // #823 (Shield run 9): a menu's startXlet calls RGBtoHSB. Java SE semantics, float for float.
    public static int HSBtoRGB(float hue, float saturation, float brightness) {
        int r = 0, g = 0, b = 0;
        if (saturation == 0) {
            r = g = b = (int)(brightness * 255.0f + 0.5f);
        } else {
            float h = (hue - (float)Math.floor(hue)) * 6.0f;
            float f = h - (float)Math.floor(h);
            float p = brightness * (1.0f - saturation);
            float q = brightness * (1.0f - saturation * f);
            float t = brightness * (1.0f - (saturation * (1.0f - f)));
            switch ((int)h) {
                case 0: r = to8(brightness); g = to8(t); b = to8(p); break;
                case 1: r = to8(q); g = to8(brightness); b = to8(p); break;
                case 2: r = to8(p); g = to8(brightness); b = to8(t); break;
                case 3: r = to8(p); g = to8(q); b = to8(brightness); break;
                case 4: r = to8(t); g = to8(p); b = to8(brightness); break;
                case 5: r = to8(brightness); g = to8(p); b = to8(q); break;
                default: break;
            }
        }
        return 0xff000000 | (r << 16) | (g << 8) | b;
    }
    private static int to8(float v) { return (int)(v * 255.0f + 0.5f); }
    public static float[] RGBtoHSB(int r, int g, int b, float[] hsbvals) {
        if (hsbvals == null) hsbvals = new float[3];
        int cmax = Math.max(r, Math.max(g, b)), cmin = Math.min(r, Math.min(g, b));
        float brightness = cmax / 255.0f;
        float saturation = cmax != 0 ? (cmax - cmin) / (float)cmax : 0;
        float hue;
        if (saturation == 0) {
            hue = 0;
        } else {
            float redc = (cmax - r) / (float)(cmax - cmin);
            float greenc = (cmax - g) / (float)(cmax - cmin);
            float bluec = (cmax - b) / (float)(cmax - cmin);
            if (r == cmax) hue = bluec - greenc;
            else if (g == cmax) hue = 2.0f + redc - bluec;
            else hue = 4.0f + greenc - redc;
            hue = hue / 6.0f;
            if (hue < 0) hue = hue + 1.0f;
        }
        hsbvals[0] = hue;
        hsbvals[1] = saturation;
        hsbvals[2] = brightness;
        return hsbvals;
    }
    public static Color getHSBColor(float h, float s, float b) { return new Color(HSBtoRGB(h, s, b)); }
    public boolean equals(Object o) { return (o instanceof Color) && ((Color)o).value == value; }
    public int hashCode() { return value; }
    public String toString() { return getClass().getName() + "[r=" + getRed() + ",g=" + getGreen() + ",b=" + getBlue() + ",a=" + getAlpha() + "]"; }
}
