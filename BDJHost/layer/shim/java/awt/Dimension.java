package java.awt;
public class Dimension implements Cloneable, java.io.Serializable {
    public Object clone() { return new Dimension(width, height); }
    public int width, height;
    public Dimension() {}
    public Dimension(Dimension d) { this(d.width, d.height); }
    public Dimension(int w, int h) { width = w; height = h; }
    public double getWidth() { return width; }
    public double getHeight() { return height; }
    public Dimension getSize() { return new Dimension(width, height); }
    public void setSize(Dimension d) { setSize(d.width, d.height); }
    public void setSize(int w, int h) { width = w; height = h; }
    public boolean equals(Object o) { return (o instanceof Dimension) && ((Dimension)o).width == width && ((Dimension)o).height == height; }
    public int hashCode() { return width * 31 + height; }
    public String toString() { return getClass().getName() + "[width=" + width + ",height=" + height + "]"; }
}
