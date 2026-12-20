package java.awt;
import java.awt.event.FocusEvent;
/**
 * Single focus manager (one disc, one root window). Focus changes post FOCUS_LOST / FOCUS_GAINED to the
 * component's event queue; BDJHelper.postKeyEvent() reads getGlobalFocusOwner() to target key events.
 */
public class KeyboardFocusManager {
    private static KeyboardFocusManager current;
    private Component focusOwner, permanentFocusOwner;
    private Window focusedWindow, activeWindow;
    public static final int FORWARD_TRAVERSAL_KEYS = 0, BACKWARD_TRAVERSAL_KEYS = 1, UP_CYCLE_TRAVERSAL_KEYS = 2, DOWN_CYCLE_TRAVERSAL_KEYS = 3;
    public KeyboardFocusManager() {}
    public static synchronized KeyboardFocusManager getCurrentKeyboardFocusManager() {
        if (current == null) current = new KeyboardFocusManager();
        return current;
    }
    public static synchronized void setCurrentKeyboardFocusManager(KeyboardFocusManager m) { current = m; }
    public synchronized Component getFocusOwner() { return focusOwner; }
    protected synchronized Component getGlobalFocusOwner() { return focusOwner; }
    public synchronized Component getPermanentFocusOwner() { return permanentFocusOwner; }
    public synchronized Window getFocusedWindow() { return focusedWindow; }
    public synchronized Window getActiveWindow() { return activeWindow; }
    public void clearGlobalFocusOwner() {
        Component old;
        synchronized (this) { old = focusOwner; focusOwner = null; permanentFocusOwner = null; }
        if (old != null) Component.postFocusEvent(old, FocusEvent.FOCUS_LOST, false, null);
    }
    boolean setFocusOwner(Component c, boolean temporary) {
        Component old;
        synchronized (this) {
            old = focusOwner;
            if (old == c) return true;
            focusOwner = c;
            if (!temporary) permanentFocusOwner = c;
            Window w = c == null ? null : c.getContainingWindow();
            if (w != null) { focusedWindow = w; activeWindow = w; w.setMostRecentFocusOwner(c); }
        }
        if (old != null) Component.postFocusEvent(old, FocusEvent.FOCUS_LOST, temporary, c);
        if (c != null) Component.postFocusEvent(c, FocusEvent.FOCUS_GAINED, temporary, old);
        return true;
    }
    synchronized void windowDisposed(Window w) {
        if (focusOwner != null && focusOwner.getContainingWindow() == w) { focusOwner = null; permanentFocusOwner = null; }
        if (focusedWindow == w) focusedWindow = null;
        if (activeWindow == w) activeWindow = null;
    }
    public void focusNextComponent(Component c) { if (c != null) c.transferFocus(); }
    public void focusPreviousComponent(Component c) { if (c != null) c.transferFocusBackward(); }
    public void focusNextComponent() { focusNextComponent(getFocusOwner()); }
    public void focusPreviousComponent() { focusPreviousComponent(getFocusOwner()); }
}
