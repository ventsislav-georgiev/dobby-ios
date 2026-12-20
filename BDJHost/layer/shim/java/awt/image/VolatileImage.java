package java.awt.image;
import java.awt.Image;
import java.awt.Transparency;
public abstract class VolatileImage extends Image implements Transparency {
    public static final int IMAGE_OK = 0, IMAGE_RESTORED = 1, IMAGE_INCOMPATIBLE = 2;
    public abstract BufferedImage getSnapshot();
    public abstract int getWidth();
    public abstract int getHeight();
    public abstract boolean contentsLost();
    public int getTransparency() { return TRANSLUCENT; }
}
