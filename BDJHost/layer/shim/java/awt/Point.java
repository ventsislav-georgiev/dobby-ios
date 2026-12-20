package java.awt;
public class Point implements java.io.Serializable {
    public int x, y;
    public Point() {}
    public Point(Point p) { this(p.x, p.y); }
    public Point(int x, int y) { this.x = x; this.y = y; }
    public double getX() { return x; }
    public double getY() { return y; }
    public Point getLocation() { return new Point(x, y); }
    public void setLocation(Point p) { setLocation(p.x, p.y); }
    public void setLocation(int x, int y) { this.x = x; this.y = y; }
    public void move(int x, int y) { setLocation(x, y); }
    public void translate(int dx, int dy) { x += dx; y += dy; }
    public boolean equals(Object o) { return (o instanceof Point) && ((Point)o).x == x && ((Point)o).y == y; }
    public int hashCode() { return x * 31 + y; }
    public String toString() { return getClass().getName() + "[x=" + x + ",y=" + y + "]"; }
}
