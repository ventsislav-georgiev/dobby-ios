package java.awt.image;
import java.util.Hashtable;
public interface ImageConsumer {
    int RANDOMPIXELORDER = 1, TOPDOWNLEFTRIGHT = 2, COMPLETESCANLINES = 4, SINGLEPASS = 8, SINGLEFRAME = 16;
    int IMAGEERROR = 1, SINGLEFRAMEDONE = 2, STATICIMAGEDONE = 3, IMAGEABORTED = 4;
    void setDimensions(int width, int height);
    void setProperties(Hashtable props);
    void setColorModel(ColorModel model);
    void setHints(int hintflags);
    void setPixels(int x, int y, int w, int h, ColorModel model, byte[] pixels, int off, int scansize);
    void setPixels(int x, int y, int w, int h, ColorModel model, int[] pixels, int off, int scansize);
    void imageComplete(int status);
}
