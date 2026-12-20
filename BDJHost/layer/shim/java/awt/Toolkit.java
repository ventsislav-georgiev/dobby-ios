package java.awt;
import java.awt.image.ColorModel;
import java.awt.image.ImageObserver;
import java.awt.image.ImageProducer;
import java.net.URL;
/**
 * PBP-style Toolkit. The platform toolkit is libbluray's java.awt.BDToolkit (j2me variant), chosen by
 * the awt.toolkit property. Package-private hooks getGraphics(Window) and getLocalGraphicsEnvironment()
 * are the ones BDToolkitBase overrides.
 */
public abstract class Toolkit {
    private static Toolkit toolkit;
    protected Toolkit() {}
    public static synchronized Toolkit getDefaultToolkit() {
        if (toolkit == null) {
            String nm = System.getProperty("awt.toolkit", "java.awt.BDToolkit");
            try {
                toolkit = (Toolkit)Class.forName(nm).getDeclaredConstructor().newInstance();
            } catch (Exception e) {
                throw new AWTError("Toolkit not found: " + nm + ": " + e);
            }
        }
        return toolkit;
    }
    abstract Graphics getGraphics(Window window);
    abstract GraphicsEnvironment getLocalGraphicsEnvironment();
    public abstract Dimension getScreenSize();
    public abstract int getScreenResolution();
    public abstract ColorModel getColorModel();
    public abstract String[] getFontList();
    public abstract FontMetrics getFontMetrics(Font font);
    public void sync() {}
    public abstract Image getImage(String filename);
    public abstract Image getImage(URL url);
    public abstract Image createImage(String filename);
    public abstract Image createImage(URL url);
    public Image createImage(byte[] data) { return createImage(data, 0, data.length); }
    public abstract Image createImage(byte[] data, int offset, int length);
    public abstract Image createImage(ImageProducer producer);
    public abstract boolean prepareImage(Image image, int width, int height, ImageObserver observer);
    public abstract int checkImage(Image image, int width, int height, ImageObserver observer);
    public abstract void beep();
    public final EventQueue getSystemEventQueue() { return getSystemEventQueueImpl(); }
    protected abstract EventQueue getSystemEventQueueImpl();
    public Insets getScreenInsets(GraphicsConfiguration gc) { return new Insets(0, 0, 0, 0); }
    public String getProperty(String key, String defaultValue) { return System.getProperty(key, defaultValue); }
    public static String getProperty(String key, String defaultValue, boolean unused) { return System.getProperty(key, defaultValue); }
    public boolean isFrameStateSupported(int state) { return state == Frame.NORMAL; }
}
