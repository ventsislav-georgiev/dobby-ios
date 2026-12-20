package java.awt.image;
import java.awt.Image;
import java.util.Hashtable;
/**
 * #823: collects a rectangle of an image's pixels into an int array as default RGB (ARGB). A negative width or
 * height takes the rest of the source from (x, y); with no array given, one is allocated at the source size.
 */
public class PixelGrabber implements ImageConsumer {
    private final ImageProducer producer;
    private final int dstX, dstY, dstOff;
    private int dstW, dstH, dstScan;
    private int[] pixels;
    private int flags;
    private boolean grabbing;
    private int imageWidth = -1, imageHeight = -1;
    public PixelGrabber(Image img, int x, int y, int w, int h, int[] pix, int off, int scansize) { this(img.getSource(), x, y, w, h, pix, off, scansize); }
    public PixelGrabber(ImageProducer ip, int x, int y, int w, int h, int[] pix, int off, int scansize) {
        producer = ip; dstX = x; dstY = y; dstW = w; dstH = h; pixels = pix; dstOff = off; dstScan = scansize;
    }
    public PixelGrabber(Image img, int x, int y, int w, int h, boolean forceRGB) { this(img.getSource(), x, y, w, h, null, 0, 0); }
    public synchronized void startGrabbing() {
        if ((flags & DONE) != 0 || grabbing) return;
        grabbing = true;
        flags &= ~ImageObserver.ABORT;
        producer.startProduction(this);
    }
    public synchronized void abortGrabbing() { imageComplete(IMAGEABORTED); }
    public boolean grabPixels() throws InterruptedException { return grabPixels(0); }
    public synchronized boolean grabPixels(long ms) throws InterruptedException {
        if ((flags & DONE) != 0) return (flags & GRABBEDBITS) != 0;
        long end = ms + System.currentTimeMillis();
        if (!grabbing) { grabbing = true; flags &= ~ImageObserver.ABORT; producer.startProduction(this); }
        while (grabbing) {
            long wait;
            if (ms == 0) wait = 0;
            else { wait = end - System.currentTimeMillis(); if (wait <= 0) break; }
            wait(wait);
        }
        return (flags & GRABBEDBITS) != 0;
    }
    public synchronized int getStatus() { return flags; }
    public synchronized int status() { return flags; }
    public synchronized int getWidth() { return dstW < 0 ? -1 : dstW; }
    public synchronized int getHeight() { return dstH < 0 ? -1 : dstH; }
    public synchronized Object getPixels() { return pixels; }
    public synchronized ColorModel getColorModel() { return ColorModel.getRGBdefault(); }
    public void setDimensions(int width, int height) {
        synchronized (this) {
            imageWidth = width; imageHeight = height;
            if (dstW < 0) dstW = Math.max(0, width - dstX);
            if (dstH < 0) dstH = Math.max(0, height - dstY);
            if (pixels == null) { dstScan = dstW; pixels = new int[dstW * dstH]; }
            flags |= ImageObserver.WIDTH | ImageObserver.HEIGHT;
            if (dstW <= 0 || dstH <= 0) { flags |= ImageObserver.ALLBITS; done(); }
        }
    }
    public void setHints(int hints) {}
    public void setProperties(Hashtable props) {}
    public void setColorModel(ColorModel model) {}
    public void setPixels(int x, int y, int w, int h, ColorModel model, byte[] pix, int off, int scansize) {
        synchronized (this) {
            int[] r = clip(x, y, w, h);
            if (r == null) return;
            for (int j = r[1]; j < r[3]; j++) for (int i = r[0]; i < r[2]; i++)
                pixels[dstOff + (j - dstY) * dstScan + (i - dstX)] = model.getRGB(pix[off + (j - y) * scansize + (i - x)] & 0xff);
            flags |= ImageObserver.SOMEBITS;
        }
    }
    public void setPixels(int x, int y, int w, int h, ColorModel model, int[] pix, int off, int scansize) {
        synchronized (this) {
            int[] r = clip(x, y, w, h);
            if (r == null) return;
            for (int j = r[1]; j < r[3]; j++) for (int i = r[0]; i < r[2]; i++)
                pixels[dstOff + (j - dstY) * dstScan + (i - dstX)] = model.getRGB(pix[off + (j - y) * scansize + (i - x)]);
            flags |= ImageObserver.SOMEBITS;
        }
    }
    /** [x0, y0, x1, y1] of the delivered rectangle inside the grab rectangle, or null when they do not meet. */
    private int[] clip(int x, int y, int w, int h) {
        if (pixels == null || dstW < 0 || dstH < 0) return null;
        int x0 = Math.max(x, dstX), y0 = Math.max(y, dstY);
        int x1 = Math.min(x + w, dstX + dstW), y1 = Math.min(y + h, dstY + dstH);
        return x0 < x1 && y0 < y1 ? new int[] { x0, y0, x1, y1 } : null;
    }
    public synchronized void imageComplete(int status) {
        switch (status) {
            case IMAGEERROR: flags |= ImageObserver.ERROR | ImageObserver.ABORT; break;
            case IMAGEABORTED: flags |= ImageObserver.ABORT; break;
            case STATICIMAGEDONE: flags |= ImageObserver.ALLBITS; break;
            default: flags |= ImageObserver.FRAMEBITS; break;
        }
        done();
    }
    private void done() {
        grabbing = false;
        producer.removeConsumer(this);
        notifyAll();
    }
    private static final int DONE = ImageObserver.FRAMEBITS | ImageObserver.ALLBITS | ImageObserver.ERROR;
    private static final int GRABBEDBITS = ImageObserver.FRAMEBITS | ImageObserver.ALLBITS;
}
