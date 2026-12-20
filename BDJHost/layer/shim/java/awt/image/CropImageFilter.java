package java.awt.image;
import java.util.Hashtable;
/** #823: passes on the pixels inside a rectangle of the source, moved to the origin. */
public class CropImageFilter extends ImageFilter {
    private final int cropX, cropY, cropW, cropH;
    public CropImageFilter(int x, int y, int w, int h) { cropX = x; cropY = y; cropW = w; cropH = h; }
    public void setProperties(Hashtable props) {
        Hashtable p = props == null ? new Hashtable() : (Hashtable)props.clone();
        p.put("croprect", new java.awt.Rectangle(cropX, cropY, cropW, cropH));
        super.setProperties(p);
    }
    public void setDimensions(int w, int h) { consumer.setDimensions(cropW, cropH); }
    public void setPixels(int x, int y, int w, int h, ColorModel model, byte[] pixels, int off, int scansize) {
        int x0 = Math.max(x, cropX), y0 = Math.max(y, cropY);
        int x1 = Math.min(x + w, cropX + cropW), y1 = Math.min(y + h, cropY + cropH);
        if (x0 >= x1 || y0 >= y1) return;
        consumer.setPixels(x0 - cropX, y0 - cropY, x1 - x0, y1 - y0, model, pixels, off + (y0 - y) * scansize + (x0 - x), scansize);
    }
    public void setPixels(int x, int y, int w, int h, ColorModel model, int[] pixels, int off, int scansize) {
        int x0 = Math.max(x, cropX), y0 = Math.max(y, cropY);
        int x1 = Math.min(x + w, cropX + cropW), y1 = Math.min(y + h, cropY + cropH);
        if (x0 >= x1 || y0 >= y1) return;
        consumer.setPixels(x0 - cropX, y0 - cropY, x1 - x0, y1 - y0, model, pixels, off + (y0 - y) * scansize + (x0 - x), scansize);
    }
}
