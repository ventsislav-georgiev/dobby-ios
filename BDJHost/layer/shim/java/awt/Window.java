package java.awt;
import java.awt.event.PaintEvent;
import java.awt.event.WindowEvent;
import java.awt.event.WindowListener;
import java.util.Vector;
/** The only heavyweight: owns its Graphics (Toolkit.getGraphics) and its event queue dispatches paints. */
public class Window extends Container {
    private final Vector windowListeners = new Vector();
    private Window owner;
    private final Vector ownedWindows = new Vector();
    private Component mostRecentFocusOwner;
    private boolean opened = false, focusableWindowState = true;
    private GraphicsConfiguration gc;

    Window() { visible = false; }
    public Window(Frame owner) { this((Window)owner); }
    public Window(Window owner) { this(); this.owner = owner; if (owner != null) owner.ownedWindows.add(this); }
    public Window(Window owner, GraphicsConfiguration gc) { this(owner); this.gc = gc; }

    public boolean isLightweight() { return false; }
    public Window getOwner() { return owner; }
    public Window[] getOwnedWindows() { return (Window[])ownedWindows.toArray(new Window[ownedWindows.size()]); }
    public GraphicsConfiguration getGraphicsConfiguration() {
        if (gc == null) gc = GraphicsEnvironment.getLocalGraphicsEnvironment().getDefaultScreenDevice().getDefaultConfiguration();
        return gc;
    }
    public Toolkit getToolkit() { return Toolkit.getDefaultToolkit(); }
    public Graphics getGraphics() {
        if (!displayable) return null;
        Graphics g = Toolkit.getDefaultToolkit().getGraphics(this);
        if (g != null) {
            Font f = getFont(); if (f != null) g.setFont(f);
            Color c = getForeground(); if (c != null) g.setColor(c);
        }
        return g;
    }
    public boolean isShowing() { return visible && displayable; }
    public void pack() { if (!displayable) addNotify(); setSize(getPreferredSize()); validate(); }
    public void show() {
        if (!displayable) addNotify();
        validate();
        if (!visible) {
            visible = true;
            repaint();
        }
        if (!opened) { opened = true; postWindowEvent(WindowEvent.WINDOW_OPENED); }
    }
    public void hide() {
        if (!visible) return;
        super.hide();
    }
    public void dispose() {
        hide();
        Window[] owned = getOwnedWindows();
        for (int i = 0; i < owned.length; i++) owned[i].dispose();
        KeyboardFocusManager.getCurrentKeyboardFocusManager().windowDisposed(this);
        removeNotify();
        postWindowEvent(WindowEvent.WINDOW_CLOSED);
    }
    public void toFront() {}
    public void toBack() {}
    public String getWarningString() { return null; }
    public boolean isFocusableWindow() { return focusableWindowState; }
    public boolean getFocusableWindowState() { return focusableWindowState; }
    public void setFocusableWindowState(boolean b) { focusableWindowState = b; }
    public boolean isFocused() { return KeyboardFocusManager.getCurrentKeyboardFocusManager().getFocusedWindow() == this; }
    public boolean isActive() { return KeyboardFocusManager.getCurrentKeyboardFocusManager().getActiveWindow() == this; }
    public Component getFocusOwner() {
        Component c = KeyboardFocusManager.getCurrentKeyboardFocusManager().getFocusOwner();
        return (c != null && c.getContainingWindow() == this) ? c : null;
    }
    public Component getMostRecentFocusOwner() { return mostRecentFocusOwner; }
    void setMostRecentFocusOwner(Component c) { mostRecentFocusOwner = c; }
    public boolean isFocusCycleRoot() { return true; }
    boolean requestFocusHelper(boolean temporary) {
        Component c = mostRecentFocusOwner;
        if (c != null && c != this && c.canTakeFocus()) return c.requestFocusHelper(temporary);
        Vector v = new Vector(); collectFocusable(v);
        if (!v.isEmpty()) return ((Component)v.get(0)).requestFocusHelper(temporary);
        return false;
    }

    /* painting: repaint requests become one PaintEvent per request on this window's event queue */
    public void repaint(long tm, int rx, int ry, int rw, int rh) {
        if (ignoreRepaint || !isShowing()) return;
        Rectangle r = new Rectangle(rx, ry, rw, rh).intersection(new Rectangle(0, 0, width, height));
        if (r.width <= 0 || r.height <= 0) return;
        EventQueue q = queueFor(this);
        PaintEvent e = new PaintEvent(this, PaintEvent.UPDATE, r);
        if (q != null) q.postEvent(e); else dispatchEvent(e);
    }
    public void update(Graphics g) {
        Rectangle c = g.getClipBounds();
        if (c == null) c = new Rectangle(0, 0, width, height);
        g.clearRect(c.x, c.y, c.width, c.height);
        paint(g);
    }

    /* window events */
    public synchronized void addWindowListener(WindowListener l) { if (l != null) windowListeners.add(l); }
    public synchronized void removeWindowListener(WindowListener l) { windowListeners.remove(l); }
    public synchronized WindowListener[] getWindowListeners() { return (WindowListener[])windowListeners.toArray(new WindowListener[windowListeners.size()]); }
    void postWindowEvent(int id) {
        if (windowListeners.isEmpty()) return;
        WindowEvent e = new WindowEvent(this, id);
        EventQueue q = queueFor(this);
        if (q != null) q.postEvent(e); else dispatchEvent(e);
    }
    protected void processEvent(AWTEvent e) {
        if (e instanceof WindowEvent) processWindowEvent((WindowEvent)e); else super.processEvent(e);
    }
    protected void processWindowEvent(WindowEvent e) {
        WindowListener[] ls = getWindowListeners();
        for (int i = 0; i < ls.length; i++) {
            switch (e.getID()) {
            case WindowEvent.WINDOW_OPENED: ls[i].windowOpened(e); break;
            case WindowEvent.WINDOW_CLOSING: ls[i].windowClosing(e); break;
            case WindowEvent.WINDOW_CLOSED: ls[i].windowClosed(e); break;
            case WindowEvent.WINDOW_ICONIFIED: ls[i].windowIconified(e); break;
            case WindowEvent.WINDOW_DEICONIFIED: ls[i].windowDeiconified(e); break;
            case WindowEvent.WINDOW_ACTIVATED: ls[i].windowActivated(e); break;
            case WindowEvent.WINDOW_DEACTIVATED: ls[i].windowDeactivated(e); break;
            }
        }
    }
}
