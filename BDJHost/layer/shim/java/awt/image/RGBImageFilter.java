package java.awt.image;
/**
 * #823: per-pixel ARGB filter. Pixels in the model last substituted ({@link #substituteColorModel}, done for an
 * IndexColorModel when {@link #canFilterIndexColorModel}) pass through with the filtered model; any other pixels
 * are converted to default RGB, filtered and sent in the default RGB model.
 */
public abstract class RGBImageFilter extends ImageFilter {
    protected ColorModel origmodel;
    protected ColorModel newmodel;
    protected boolean canFilterIndexColorModel;
    public void setColorModel(ColorModel model) {
        if (canFilterIndexColorModel && model instanceof IndexColorModel) {
            ColorModel cm = filterIndexColorModel((IndexColorModel)model);
            substituteColorModel(model, cm);
            consumer.setColorModel(cm);
        } else {
            consumer.setColorModel(ColorModel.getRGBdefault());
        }
    }
    public void substituteColorModel(ColorModel oldcm, ColorModel newcm) { origmodel = oldcm; newmodel = newcm; }
    public IndexColorModel filterIndexColorModel(IndexColorModel icm) {
        int n = icm.getMapSize();
        int[] rgbs = new int[n];
        icm.getRGBs(rgbs);
        for (int i = 0; i < n; i++) rgbs[i] = filterRGB(-1, -1, rgbs[i]);
        return new IndexColorModel(icm.getPixelSize(), n, rgbs, 0, true, -1, icm.getTransferType());
    }
    public void filterRGBPixels(int x, int y, int w, int h, int[] pixels, int off, int scansize) {
        for (int j = 0; j < h; j++) {
            int i0 = off + j * scansize;
            for (int i = 0; i < w; i++) pixels[i0 + i] = filterRGB(x + i, y + j, pixels[i0 + i]);
        }
        consumer.setPixels(x, y, w, h, ColorModel.getRGBdefault(), pixels, off, scansize);
    }
    public void setPixels(int x, int y, int w, int h, ColorModel model, byte[] pixels, int off, int scansize) {
        if (model == origmodel && origmodel != null) { consumer.setPixels(x, y, w, h, newmodel, pixels, off, scansize); return; }
        int[] row = new int[w];
        for (int j = 0; j < h; j++) {
            int i0 = off + j * scansize;
            for (int i = 0; i < w; i++) row[i] = model.getRGB(pixels[i0 + i] & 0xff);
            filterRGBPixels(x, y + j, w, 1, row, 0, w);
        }
    }
    public void setPixels(int x, int y, int w, int h, ColorModel model, int[] pixels, int off, int scansize) {
        if (model == origmodel && origmodel != null) { consumer.setPixels(x, y, w, h, newmodel, pixels, off, scansize); return; }
        int[] row = new int[w];
        for (int j = 0; j < h; j++) {
            int i0 = off + j * scansize;
            for (int i = 0; i < w; i++) row[i] = model.getRGB(pixels[i0 + i]);
            filterRGBPixels(x, y + j, w, 1, row, 0, w);
        }
    }
    public abstract int filterRGB(int x, int y, int rgb);
}
