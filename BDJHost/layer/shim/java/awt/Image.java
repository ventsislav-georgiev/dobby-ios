package java.awt;
import java.awt.image.ImageObserver;
import java.awt.image.ImageProducer;
public abstract class Image {
    public static final Object UndefinedProperty = new Object();
    public static final int SCALE_DEFAULT = 1, SCALE_FAST = 2, SCALE_SMOOTH = 4, SCALE_REPLICATE = 8, SCALE_AREA_AVERAGING = 16;
    protected Image() {}
    public abstract int getWidth(ImageObserver observer);
    public abstract int getHeight(ImageObserver observer);
    public abstract ImageProducer getSource();
    public abstract Graphics getGraphics();
    public abstract Object getProperty(String name, ImageObserver observer);
    public Image getScaledInstance(int width, int height, int hints) { return this; }
    public void flush() {}
}
