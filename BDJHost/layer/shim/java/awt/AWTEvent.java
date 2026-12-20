package java.awt;
import java.util.EventObject;
public abstract class AWTEvent extends EventObject {
    protected int id;
    protected boolean consumed = false;
    public static final long COMPONENT_EVENT_MASK = 0x01, CONTAINER_EVENT_MASK = 0x02, FOCUS_EVENT_MASK = 0x04, KEY_EVENT_MASK = 0x08,
        MOUSE_EVENT_MASK = 0x10, MOUSE_MOTION_EVENT_MASK = 0x20, WINDOW_EVENT_MASK = 0x40, ACTION_EVENT_MASK = 0x80,
        ADJUSTMENT_EVENT_MASK = 0x100, ITEM_EVENT_MASK = 0x200, TEXT_EVENT_MASK = 0x400, INPUT_METHOD_EVENT_MASK = 0x800,
        PAINT_EVENT_MASK = 0x2000, INVOCATION_EVENT_MASK = 0x4000, HIERARCHY_EVENT_MASK = 0x8000, MOUSE_WHEEL_EVENT_MASK = 0x20000,
        WINDOW_STATE_EVENT_MASK = 0x40000, WINDOW_FOCUS_EVENT_MASK = 0x80000;
    public static final int RESERVED_ID_MAX = 1999;
    public AWTEvent(Object source, int id) { super(source); this.id = id; }
    public void setSource(Object newSource) { source = newSource; }
    public int getID() { return id; }
    protected void consume() { consumed = true; }
    protected boolean isConsumed() { return consumed; }
    public String paramString() { return ""; }
    public String toString() { return getClass().getName() + "[" + paramString() + "] on " + source; }
}
