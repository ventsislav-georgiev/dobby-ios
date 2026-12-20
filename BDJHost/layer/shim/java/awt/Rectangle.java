package java.awt;
public class Rectangle implements Shape, Cloneable, java.io.Serializable {
    public int x, y, width, height;
    public Rectangle() {}
    public Rectangle(Rectangle r) { this(r.x, r.y, r.width, r.height); }
    public Rectangle(int x, int y, int w, int h) { this.x = x; this.y = y; width = w; height = h; }
    public Rectangle(int w, int h) { this(0, 0, w, h); }
    public Rectangle(Point p, Dimension d) { this(p.x, p.y, d.width, d.height); }
    public Rectangle(Point p) { this(p.x, p.y, 0, 0); }
    public Rectangle(Dimension d) { this(0, 0, d.width, d.height); }
    public double getX() { return x; }
    public double getY() { return y; }
    public double getWidth() { return width; }
    public double getHeight() { return height; }
    public Rectangle getBounds() { return new Rectangle(x, y, width, height); }
    public void setBounds(Rectangle r) { setBounds(r.x, r.y, r.width, r.height); }
    public void setBounds(int x, int y, int w, int h) { this.x = x; this.y = y; width = w; height = h; }
    public void setRect(double x, double y, double w, double h) { setBounds((int)x, (int)y, (int)w, (int)h); }
    public Point getLocation() { return new Point(x, y); }
    public void setLocation(Point p) { setLocation(p.x, p.y); }
    public void setLocation(int x, int y) { this.x = x; this.y = y; }
    public void translate(int dx, int dy) { x += dx; y += dy; }
    public Dimension getSize() { return new Dimension(width, height); }
    public void setSize(Dimension d) { setSize(d.width, d.height); }
    public void setSize(int w, int h) { width = w; height = h; }
    public boolean contains(Point p) { return contains(p.x, p.y); }
    public boolean contains(int px, int py) { return width > 0 && height > 0 && px >= x && py >= y && px < x + width && py < y + height; }
    public boolean contains(Rectangle r) { return contains(r.x, r.y, r.width, r.height); }
    public boolean contains(int X, int Y, int W, int H) {
        if ((width | height | W | H) < 0) return false;
        if (X < x || Y < y) return false;
        return X + W <= x + width && Y + H <= y + height;
    }
    public boolean inside(int px, int py) { return contains(px, py); }
    public boolean intersects(Rectangle r) {
        if (r.width <= 0 || r.height <= 0 || width <= 0 || height <= 0) return false;
        return r.x < x + width && r.y < y + height && r.x + r.width > x && r.y + r.height > y;
    }
    public Rectangle intersection(Rectangle r) {
        int x1 = Math.max(x, r.x), y1 = Math.max(y, r.y);
        int x2 = Math.min(x + width, r.x + r.width), y2 = Math.min(y + height, r.y + r.height);
        return new Rectangle(x1, y1, Math.max(0, x2 - x1), Math.max(0, y2 - y1));
    }
    public Rectangle union(Rectangle r) {
        if (isEmpty()) return new Rectangle(r);
        if (r.isEmpty()) return new Rectangle(this);
        int x1 = Math.min(x, r.x), y1 = Math.min(y, r.y);
        int x2 = Math.max(x + width, r.x + r.width), y2 = Math.max(y + height, r.y + r.height);
        return new Rectangle(x1, y1, x2 - x1, y2 - y1);
    }
    public void add(int px, int py) { int x1 = Math.min(x, px), y1 = Math.min(y, py); int x2 = Math.max(x + width, px), y2 = Math.max(y + height, py); setBounds(x1, y1, x2 - x1, y2 - y1); }
    public void add(Point p) { add(p.x, p.y); }
    public void add(Rectangle r) { setBounds(union(r)); }
    public void grow(int h, int v) { x -= h; y -= v; width += 2 * h; height += 2 * v; }
    public boolean isEmpty() { return width <= 0 || height <= 0; }
    public Object clone() { return new Rectangle(this); }
    public boolean equals(Object o) { if (!(o instanceof Rectangle)) return false; Rectangle r = (Rectangle)o; return r.x == x && r.y == y && r.width == width && r.height == height; }
    public int hashCode() { return ((x * 31 + y) * 31 + width) * 31 + height; }
    public String toString() { return getClass().getName() + "[x=" + x + ",y=" + y + ",width=" + width + ",height=" + height + "]"; }
}
