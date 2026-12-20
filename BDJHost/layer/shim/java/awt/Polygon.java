package java.awt;
public class Polygon implements Shape, java.io.Serializable {
    public int npoints; public int[] xpoints = new int[4]; public int[] ypoints = new int[4];
    public Polygon() {}
    public Polygon(int[] xs, int[] ys, int n) { npoints = n; xpoints = new int[Math.max(n, 1)]; ypoints = new int[Math.max(n, 1)]; System.arraycopy(xs, 0, xpoints, 0, n); System.arraycopy(ys, 0, ypoints, 0, n); }
    public void reset() { npoints = 0; }
    public void addPoint(int x, int y) {
        if (npoints == xpoints.length) { int[] a = new int[npoints * 2]; System.arraycopy(xpoints, 0, a, 0, npoints); xpoints = a; a = new int[npoints * 2]; System.arraycopy(ypoints, 0, a, 0, npoints); ypoints = a; }
        xpoints[npoints] = x; ypoints[npoints] = y; npoints++;
    }
    public void translate(int dx, int dy) { for (int i = 0; i < npoints; i++) { xpoints[i] += dx; ypoints[i] += dy; } }
    public Rectangle getBounds() {
        if (npoints == 0) return new Rectangle();
        int x0 = Integer.MAX_VALUE, y0 = Integer.MAX_VALUE, x1 = Integer.MIN_VALUE, y1 = Integer.MIN_VALUE;
        for (int i = 0; i < npoints; i++) { x0 = Math.min(x0, xpoints[i]); x1 = Math.max(x1, xpoints[i]); y0 = Math.min(y0, ypoints[i]); y1 = Math.max(y1, ypoints[i]); }
        return new Rectangle(x0, y0, x1 - x0, y1 - y0);
    }
    public boolean contains(Point p) { return contains(p.x, p.y); }
    public boolean contains(int x, int y) {
        boolean in = false;
        for (int i = 0, j = npoints - 1; i < npoints; j = i++)
            if (((ypoints[i] > y) != (ypoints[j] > y)) && (x < (xpoints[j] - xpoints[i]) * (y - ypoints[i]) / (double)(ypoints[j] - ypoints[i]) + xpoints[i])) in = !in;
        return in;
    }
}
