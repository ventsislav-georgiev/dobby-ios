package sun.awt;
import java.awt.*;
import java.awt.image.ImageObserver;
import java.text.AttributedCharacterIterator;
/** Graphics that draws nothing (BDToolkit hands it to windows other than BDRootWindow). */
public class NullGraphics extends Graphics2D {
    private Color color = Color.black; private Font font; private Rectangle clip; private Composite composite = AlphaComposite.SrcOver; private Stroke stroke;
    private final Component component;
    public NullGraphics(Component c) { component = c; font = c == null ? null : c.getFont(); }
    public Graphics create() { NullGraphics g = new NullGraphics(component); g.color = color; g.font = font; g.clip = clip == null ? null : new Rectangle(clip); return g; }
    public void translate(int x, int y) { if (clip != null) clip.translate(-x, -y); }
    public Color getColor() { return color; }
    public void setColor(Color c) { if (c != null) color = c; }
    public void setPaintMode() {}
    public void setXORMode(Color c) {}
    public Font getFont() { return font; }
    public void setFont(Font f) { if (f != null) font = f; }
    public FontMetrics getFontMetrics(Font f) { return Toolkit.getDefaultToolkit().getFontMetrics(f); }
    public Rectangle getClipBounds() { return clip == null ? null : new Rectangle(clip); }
    public void clipRect(int x, int y, int w, int h) { Rectangle r = new Rectangle(x, y, w, h); clip = clip == null ? r : clip.intersection(r); }
    public void setClip(int x, int y, int w, int h) { clip = new Rectangle(x, y, w, h); }
    public Shape getClip() { return getClipBounds(); }
    public void setClip(Shape s) { clip = s == null ? null : s.getBounds(); }
    public void copyArea(int x, int y, int w, int h, int dx, int dy) {}
    public void drawLine(int x1, int y1, int x2, int y2) {}
    public void fillRect(int x, int y, int w, int h) {}
    public void clearRect(int x, int y, int w, int h) {}
    public void drawRoundRect(int x, int y, int w, int h, int aw, int ah) {}
    public void fillRoundRect(int x, int y, int w, int h, int aw, int ah) {}
    public void drawOval(int x, int y, int w, int h) {}
    public void fillOval(int x, int y, int w, int h) {}
    public void drawArc(int x, int y, int w, int h, int sa, int aa) {}
    public void fillArc(int x, int y, int w, int h, int sa, int aa) {}
    public void drawPolyline(int[] xs, int[] ys, int n) {}
    public void drawPolygon(int[] xs, int[] ys, int n) {}
    public void fillPolygon(int[] xs, int[] ys, int n) {}
    public void drawString(String s, int x, int y) {}
    public void drawString(AttributedCharacterIterator it, int x, int y) {}
    public boolean drawImage(Image i, int x, int y, ImageObserver o) { return true; }
    public boolean drawImage(Image i, int x, int y, int w, int h, ImageObserver o) { return true; }
    public boolean drawImage(Image i, int x, int y, Color bg, ImageObserver o) { return true; }
    public boolean drawImage(Image i, int x, int y, int w, int h, Color bg, ImageObserver o) { return true; }
    public boolean drawImage(Image i, int a, int b, int c, int d, int e, int f, int g, int h, ImageObserver o) { return true; }
    public boolean drawImage(Image i, int a, int b, int c, int d, int e, int f, int g, int h, Color bg, ImageObserver o) { return true; }
    public void dispose() {}
    public Composite getComposite() { return composite; }
    public void setComposite(Composite c) { composite = c; }
    public GraphicsConfiguration getDeviceConfiguration() { return component == null ? null : component.getGraphicsConfiguration(); }
    public Stroke getStroke() { return stroke; }
    public void setStroke(Stroke s) { stroke = s; }
}
