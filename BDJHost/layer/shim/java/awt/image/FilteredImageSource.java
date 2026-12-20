package java.awt.image;
import java.util.Hashtable;
/** #823: an ImageProducer that runs another producer's pixels through one filter instance per consumer. */
public class FilteredImageSource implements ImageProducer {
    private final ImageProducer src;
    private final ImageFilter filter;
    private final Hashtable proxies = new Hashtable();
    public FilteredImageSource(ImageProducer orig, ImageFilter imgf) { src = orig; filter = imgf; }
    private synchronized ImageFilter proxy(ImageConsumer ic, boolean create) {
        ImageFilter f = (ImageFilter)proxies.get(ic);
        if (f == null && create) { f = filter.getFilterInstance(ic); proxies.put(ic, f); }
        return f;
    }
    public void addConsumer(ImageConsumer ic) {
        boolean known; synchronized (this) { known = proxies.containsKey(ic); }
        if (!known) src.addConsumer(proxy(ic, true));
    }
    public synchronized boolean isConsumer(ImageConsumer ic) { return proxies.containsKey(ic); }
    public void removeConsumer(ImageConsumer ic) {
        ImageFilter f; synchronized (this) { f = (ImageFilter)proxies.remove(ic); }
        if (f != null) src.removeConsumer(f);
    }
    public void startProduction(ImageConsumer ic) { src.startProduction(proxy(ic, true)); }
    public void requestTopDownLeftRightResend(ImageConsumer ic) {
        ImageFilter f = proxy(ic, false);
        if (f != null) f.resendTopDownLeftRight(src);
    }
}
