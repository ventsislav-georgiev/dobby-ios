package java.awt.event;
import java.awt.Component;
import java.awt.Rectangle;
public class PaintEvent extends ComponentEvent {
    public static final int PAINT_FIRST = 800, PAINT_LAST = 801, PAINT = 800, UPDATE = 801;
    Rectangle updateRect;
    public PaintEvent(Component source, int id, Rectangle updateRect) { super(source, id); this.updateRect = updateRect; }
    public Rectangle getUpdateRect() { return updateRect; }
    public void setUpdateRect(Rectangle r) { updateRect = r; }
}
