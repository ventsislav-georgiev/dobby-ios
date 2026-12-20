package sun.awt.image;
import java.awt.image.ImageConsumer;
import java.awt.image.ImageProducer;
import java.io.InputStream;
import java.util.Vector;
import java.util.function.BiFunction;
/**
 * Encoded-image producer. The layer has no codec (javax.imageio lives in java.desktop, and is not on ART): production
 * decodes through org.videolan.ArtImages.decoder (#823: android.graphics BitmapFactory, set by the app) and reports
 * IMAGEERROR when none is set or the data does not decode.
 */
public abstract class InputStreamImageSource implements ImageProducer {
    private final Vector consumers = new Vector();
    protected abstract InputStream openStream() throws java.io.IOException;
    public synchronized void addConsumer(ImageConsumer ic) { if (!consumers.contains(ic)) consumers.add(ic); }
    public synchronized boolean isConsumer(ImageConsumer ic) { return consumers.contains(ic); }
    public synchronized void removeConsumer(ImageConsumer ic) { consumers.remove(ic); }
    public void requestTopDownLeftRightResend(ImageConsumer ic) { startProduction(ic); }
    public void startProduction(ImageConsumer ic) {
        addConsumer(ic);
        int[] wh = new int[2]; int[] argb = null;
        try {
            BiFunction<byte[], int[], int[]> d = org.videolan.ArtImages.decoder;
            if (d != null) {
                InputStream in = openStream();
                try {
                    java.io.ByteArrayOutputStream bo = new java.io.ByteArrayOutputStream();
                    byte[] buf = new byte[8192]; int n;
                    while ((n = in.read(buf)) > 0) bo.write(buf, 0, n);
                    argb = d.apply(bo.toByteArray(), wh);
                } finally { in.close(); }
            }
        } catch (Exception e) {
            argb = null;
        }
        if (argb == null || wh[0] <= 0 || wh[1] <= 0 || argb.length < wh[0] * wh[1]) {
            ic.imageComplete(ImageConsumer.IMAGEERROR);
        } else {
            ic.setDimensions(wh[0], wh[1]);
            ic.setColorModel(java.awt.image.ColorModel.getRGBdefault());
            ic.setHints(ImageConsumer.TOPDOWNLEFTRIGHT | ImageConsumer.COMPLETESCANLINES | ImageConsumer.SINGLEPASS | ImageConsumer.SINGLEFRAME);
            ic.setPixels(0, 0, wh[0], wh[1], java.awt.image.ColorModel.getRGBdefault(), argb, 0, wh[0]);
            ic.imageComplete(ImageConsumer.STATICIMAGEDONE);
        }
        removeConsumer(ic);
    }
}
