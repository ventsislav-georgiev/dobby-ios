package java.awt.image;
/** Box-filter scaler: buffers the source as ARGB, then emits the scaled image on imageComplete. */
public class AreaAveragingScaleFilter extends ReplicateScaleFilter {
    private int[] src;
    public AreaAveragingScaleFilter(int width, int height) { super(width, height); }
    public void setDimensions(int w, int h) {
        resolveDimensions(w, h);
        src = new int[w * h];
        consumer.setDimensions(destWidth, destHeight);
    }
    public void setColorModel(ColorModel model) { consumer.setColorModel(ColorModel.getRGBdefault()); }
    public void setHints(int hints) {}
    public void setPixels(int x, int y, int w, int h, ColorModel model, byte[] pixels, int off, int scansize) {
        for (int j = 0; j < h; j++) for (int i = 0; i < w; i++) src[(y + j) * srcWidth + x + i] = model.getRGB(pixels[off + j * scansize + i] & 0xff);
    }
    public void setPixels(int x, int y, int w, int h, ColorModel model, int[] pixels, int off, int scansize) {
        for (int j = 0; j < h; j++) for (int i = 0; i < w; i++) src[(y + j) * srcWidth + x + i] = model.getRGB(pixels[off + j * scansize + i]);
    }
    public void imageComplete(int status) {
        if ((status == IMAGEERROR || status == IMAGEABORTED) || src == null) { consumer.imageComplete(status); return; }
        int[] out = new int[destWidth * destHeight];
        for (int dy = 0; dy < destHeight; dy++) {
            int sy0 = dy * srcHeight / destHeight, sy1 = Math.max(sy0 + 1, (dy + 1) * srcHeight / destHeight);
            for (int dx = 0; dx < destWidth; dx++) {
                int sx0 = dx * srcWidth / destWidth, sx1 = Math.max(sx0 + 1, (dx + 1) * srcWidth / destWidth);
                long a = 0, r = 0, g = 0, b = 0; int n = 0;
                for (int sy = sy0; sy < sy1; sy++) for (int sx = sx0; sx < sx1; sx++) {
                    int p = src[sy * srcWidth + sx]; a += p >>> 24; r += (p >> 16) & 0xff; g += (p >> 8) & 0xff; b += p & 0xff; n++;
                }
                out[dy * destWidth + dx] = (int)((a / n) << 24 | (r / n) << 16 | (g / n) << 8 | (b / n));
            }
        }
        consumer.setHints(TOPDOWNLEFTRIGHT | COMPLETESCANLINES | SINGLEPASS | SINGLEFRAME);
        consumer.setPixels(0, 0, destWidth, destHeight, ColorModel.getRGBdefault(), out, 0, destWidth);
        consumer.imageComplete(status);
    }
}
