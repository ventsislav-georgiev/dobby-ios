package java.awt;
import java.awt.image.BufferedImage;
import java.awt.image.ColorModel;
import java.awt.image.VolatileImage;
public abstract class GraphicsConfiguration {
    protected GraphicsConfiguration() {}
    public abstract GraphicsDevice getDevice();
    public abstract Rectangle getBounds();
    public abstract ColorModel getColorModel();
    public abstract BufferedImage createCompatibleImage(int width, int height);
    public abstract BufferedImage createCompatibleImage(int width, int height, int transparency);
    public abstract VolatileImage createCompatibleVolatileImage(int width, int height);
}
