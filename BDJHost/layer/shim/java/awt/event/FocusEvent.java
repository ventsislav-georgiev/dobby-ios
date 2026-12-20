package java.awt.event;
import java.awt.Component;
public class FocusEvent extends ComponentEvent {
    public static final int FOCUS_FIRST = 1004, FOCUS_LAST = 1005, FOCUS_GAINED = 1004, FOCUS_LOST = 1005;
    boolean temporary; Component opposite;
    public FocusEvent(Component source, int id, boolean temporary, Component opposite) { super(source, id); this.temporary = temporary; this.opposite = opposite; }
    public FocusEvent(Component source, int id, boolean temporary) { this(source, id, temporary, null); }
    public FocusEvent(Component source, int id) { this(source, id, false); }
    public boolean isTemporary() { return temporary; }
    public Component getOppositeComponent() { return opposite; }
}
