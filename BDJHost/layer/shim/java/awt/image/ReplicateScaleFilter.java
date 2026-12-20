package java.awt.image;
import java.util.Hashtable;
/** #823: nearest-neighbour scaler: each destination pixel copies the source pixel its centre falls on. */
public class ReplicateScaleFilter extends ImageFilter {
    protected int srcWidth, srcHeight, destWidth, destHeight;
    protected int[] srcrows, srccols;
    protected Object outpixbuf;
    public ReplicateScaleFilter(int width, int height) {
        if (width == 0 || height == 0) throw new IllegalArgumentException("Width (" + width + ") and height (" + height + ") must be non-zero");
        destWidth = width; destHeight = height;
    }
    public void setProperties(Hashtable props) {
        Hashtable p = props == null ? new Hashtable() : (Hashtable)props.clone();
        String key = "rescale", val = destWidth + "x" + destHeight;
        Object old = p.get(key);
        if (old instanceof String) val = old + ", " + val;
        p.put(key, val);
        super.setProperties(p);
    }
    /** The destination size from the source size (a negative side keeps the aspect ratio); no consumer call. */
    void resolveDimensions(int w, int h) {
        srcWidth = w; srcHeight = h;
        if (destWidth < 0) destWidth = destHeight < 0 ? w : (int)((long)w * destHeight / h);
        if (destHeight < 0) destHeight = (int)((long)h * destWidth / w);
    }
    public void setDimensions(int w, int h) {
        resolveDimensions(w, h);
        srcrows = srccols = null;
        consumer.setDimensions(destWidth, destHeight);
    }
    private void tables() {
        if (srcrows != null) return;
        srcrows = new int[destHeight + 1];
        for (int i = 0; i <= destHeight; i++) srcrows[i] = (int)(((long)2 * i * srcHeight + srcHeight) / (2L * destHeight));
        srccols = new int[destWidth + 1];
        for (int i = 0; i <= destWidth; i++) srccols[i] = (int)(((long)2 * i * srcWidth + srcWidth) / (2L * destWidth));
    }
    public void setPixels(int x, int y, int w, int h, ColorModel model, byte[] pixels, int off, int scansize) {
        tables();
        byte[] out = outpixbuf instanceof byte[] && ((byte[])outpixbuf).length >= destWidth ? (byte[])outpixbuf : new byte[destWidth];
        outpixbuf = out;
        for (int dy = 0; dy < destHeight; dy++) {
            int sy = srcrows[dy];
            if (sy < y || sy >= y + h) continue;
            int dx0 = -1, n = 0;
            for (int dx = 0; dx < destWidth; dx++) {
                int sx = srccols[dx];
                if (sx < x || sx >= x + w) continue;
                if (dx0 < 0) dx0 = dx;
                out[n++] = pixels[off + (sy - y) * scansize + (sx - x)];
            }
            if (n > 0) consumer.setPixels(dx0, dy, n, 1, model, out, 0, destWidth);
        }
    }
    public void setPixels(int x, int y, int w, int h, ColorModel model, int[] pixels, int off, int scansize) {
        tables();
        int[] out = outpixbuf instanceof int[] && ((int[])outpixbuf).length >= destWidth ? (int[])outpixbuf : new int[destWidth];
        outpixbuf = out;
        for (int dy = 0; dy < destHeight; dy++) {
            int sy = srcrows[dy];
            if (sy < y || sy >= y + h) continue;
            int dx0 = -1, n = 0;
            for (int dx = 0; dx < destWidth; dx++) {
                int sx = srccols[dx];
                if (sx < x || sx >= x + w) continue;
                if (dx0 < 0) dx0 = dx;
                out[n++] = pixels[off + (sy - y) * scansize + (sx - x)];
            }
            if (n > 0) consumer.setPixels(dx0, dy, n, 1, model, out, 0, destWidth);
        }
    }
}
