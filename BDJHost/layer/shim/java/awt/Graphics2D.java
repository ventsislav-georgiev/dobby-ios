package java.awt;
/** PBP 1.1 subset of Graphics2D (composite, stroke, device configuration). */
public abstract class Graphics2D extends Graphics {
    protected Graphics2D() {}
    public abstract Composite getComposite();
    public abstract void setComposite(Composite comp);
    public abstract GraphicsConfiguration getDeviceConfiguration();
    public abstract Stroke getStroke();
    public abstract void setStroke(Stroke s);
}
