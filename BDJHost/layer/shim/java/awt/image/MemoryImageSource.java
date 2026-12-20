package java.awt.image;
import java.util.Vector;
public class MemoryImageSource implements ImageProducer {
    private final int width, height, offset, scan; private final int[] pixels; private final ColorModel model;
    private final Vector consumers = new Vector();
    public MemoryImageSource(int w, int h, int[] pix, int off, int scan) { this(w, h, ColorModel.getRGBdefault(), pix, off, scan); }
    public MemoryImageSource(int w, int h, ColorModel cm, int[] pix, int off, int scan) { width = w; height = h; model = cm; pixels = pix; offset = off; this.scan = scan; }
    public synchronized void addConsumer(ImageConsumer ic) { if (!consumers.contains(ic)) consumers.add(ic); }
    public synchronized boolean isConsumer(ImageConsumer ic) { return consumers.contains(ic); }
    public synchronized void removeConsumer(ImageConsumer ic) { consumers.remove(ic); }
    public void startProduction(ImageConsumer ic) {
        addConsumer(ic);
        ic.setDimensions(width, height);
        ic.setColorModel(model);
        ic.setHints(ImageConsumer.TOPDOWNLEFTRIGHT | ImageConsumer.COMPLETESCANLINES | ImageConsumer.SINGLEPASS | ImageConsumer.SINGLEFRAME);
        ic.setPixels(0, 0, width, height, model, pixels, offset, scan);
        ic.imageComplete(ImageConsumer.STATICIMAGEDONE);
        removeConsumer(ic);
    }
    public void requestTopDownLeftRightResend(ImageConsumer ic) { startProduction(ic); }
}
