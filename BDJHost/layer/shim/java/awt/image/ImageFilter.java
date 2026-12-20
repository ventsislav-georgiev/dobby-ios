package java.awt.image;
import java.util.Hashtable;
public class ImageFilter implements ImageConsumer, Cloneable {
    protected ImageConsumer consumer;
    public ImageFilter getFilterInstance(ImageConsumer ic) { ImageFilter f = (ImageFilter)clone(); f.consumer = ic; return f; }
    public void setDimensions(int w, int h) { consumer.setDimensions(w, h); }
    public void setProperties(Hashtable props) { consumer.setProperties(props); }
    public void setColorModel(ColorModel model) { consumer.setColorModel(model); }
    public void setHints(int hints) { consumer.setHints(hints); }
    public void setPixels(int x, int y, int w, int h, ColorModel model, byte[] pixels, int off, int scansize) { consumer.setPixels(x, y, w, h, model, pixels, off, scansize); }
    public void setPixels(int x, int y, int w, int h, ColorModel model, int[] pixels, int off, int scansize) { consumer.setPixels(x, y, w, h, model, pixels, off, scansize); }
    public void imageComplete(int status) { consumer.imageComplete(status); }
    public void resendTopDownLeftRight(ImageProducer ip) { ip.requestTopDownLeftRightResend(this); }
    public Object clone() { try { return super.clone(); } catch (CloneNotSupportedException e) { throw new InternalError(e.toString()); } }
}
