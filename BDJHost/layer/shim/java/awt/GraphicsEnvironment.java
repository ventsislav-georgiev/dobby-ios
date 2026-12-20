package java.awt;
import java.awt.image.BufferedImage;
import java.util.Locale;
public abstract class GraphicsEnvironment {
    protected GraphicsEnvironment() {}
    public static GraphicsEnvironment getLocalGraphicsEnvironment() { return Toolkit.getDefaultToolkit().getLocalGraphicsEnvironment(); }
    public static boolean isHeadless() { return false; }
    public boolean isHeadlessInstance() { return false; }
    public abstract GraphicsDevice[] getScreenDevices();
    public abstract GraphicsDevice getDefaultScreenDevice();
    public abstract Graphics2D createGraphics(BufferedImage img);
    public abstract Font[] getAllFonts();
    public abstract String[] getAvailableFontFamilyNames();
    public abstract String[] getAvailableFontFamilyNames(Locale l);
}
