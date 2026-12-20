package java.awt;
public abstract class FontMetrics implements java.io.Serializable {
    protected Font font;
    protected FontMetrics(Font font) { this.font = font; }
    public Font getFont() { return font; }
    public int getLeading() { return 0; }
    public int getAscent() { return font.getSize(); }
    public int getDescent() { return 0; }
    public int getHeight() { return getLeading() + getAscent() + getDescent(); }
    public int getMaxAscent() { return getAscent(); }
    public int getMaxDescent() { return getDescent(); }
    public int getMaxDecent() { return getMaxDescent(); }
    public int getMaxAdvance() { return -1; }
    public int charWidth(int ch) { return charWidth((char)ch); }
    public int charWidth(char ch) { return charsWidth(new char[] { ch }, 0, 1); }
    public int stringWidth(String str) { return charsWidth(str.toCharArray(), 0, str.length()); }
    public int charsWidth(char[] data, int off, int len) { int w = 0; for (int i = off; i < off + len; i++) w += charWidth(data[i]); return w; }
    public int bytesWidth(byte[] data, int off, int len) { return stringWidth(new String(data, 0, off, len)); }
    public int[] getWidths() { int[] w = new int[256]; for (char c = 0; c < 256; c++) w[c] = charWidth(c); return w; }
    public String toString() { return getClass().getName() + "[font=" + getFont() + "ascent=" + getAscent() + ", descent=" + getDescent() + ", height=" + getHeight() + "]"; }
}
