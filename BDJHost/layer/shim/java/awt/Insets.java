package java.awt;
public class Insets implements Cloneable, java.io.Serializable {
    public int top, left, bottom, right;
    public Insets(int top, int left, int bottom, int right) { this.top = top; this.left = left; this.bottom = bottom; this.right = right; }
    public boolean equals(Object o) { if (!(o instanceof Insets)) return false; Insets i = (Insets)o; return i.top == top && i.left == left && i.bottom == bottom && i.right == right; }
    public int hashCode() { return ((top * 31 + left) * 31 + bottom) * 31 + right; }
    public Object clone() { return new Insets(top, left, bottom, right); }
    public String toString() { return getClass().getName() + "[top=" + top + ",left=" + left + ",bottom=" + bottom + ",right=" + right + "]"; }
}
