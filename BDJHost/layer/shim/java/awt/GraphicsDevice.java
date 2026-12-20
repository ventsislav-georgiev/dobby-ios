package java.awt;
public abstract class GraphicsDevice {
    public static final int TYPE_RASTER_SCREEN = 0, TYPE_PRINTER = 1, TYPE_IMAGE_BUFFER = 2;
    protected GraphicsDevice() {}
    public abstract int getType();
    public abstract String getIDstring();
    public abstract GraphicsConfiguration[] getConfigurations();
    public abstract GraphicsConfiguration getDefaultConfiguration();
    public int getAvailableAcceleratedMemory() { return -1; }
    public boolean isFullScreenSupported() { return false; }
    public Window getFullScreenWindow() { return null; }
    public void setFullScreenWindow(Window w) {}
}
