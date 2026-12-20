package java.awt;
import java.awt.event.ComponentEvent;
import java.awt.event.ComponentListener;
import java.awt.event.FocusEvent;
import java.awt.event.FocusListener;
import java.awt.event.InputEvent;
import java.awt.event.KeyEvent;
import java.awt.event.KeyListener;
import java.awt.event.MouseEvent;
import java.awt.event.MouseListener;
import java.awt.event.MouseMotionListener;
import java.awt.event.PaintEvent;
import java.awt.image.ColorModel;
import java.awt.image.ImageObserver;
import java.awt.image.ImageProducer;
import java.util.Locale;
import java.util.Vector;

/**
 * Lightweight component tree for the BD-J layer on ART. Only Window subclasses are "heavyweight": they
 * own a Graphics from Toolkit.getGraphics(Window) (BDWindowGraphics into BDRootWindow's int[] plane).
 * A lightweight repaint is forwarded to its window, which clears the dirty region and repaints the
 * children that intersect it, on the window's event dispatch thread (PaintEvent.UPDATE).
 */
public abstract class Component implements ImageObserver, java.io.Serializable {
    static final Object LOCK = new AWTTreeLock();
    static class AWTTreeLock {}
    public static final float TOP_ALIGNMENT = 0.0f, CENTER_ALIGNMENT = 0.5f, BOTTOM_ALIGNMENT = 1.0f, LEFT_ALIGNMENT = 0.0f, RIGHT_ALIGNMENT = 1.0f;

    transient Container parent;
    int x, y, width, height;
    Color foreground, background;
    Font font;
    Locale locale;
    boolean visible = true, enabled = true, valid = false, displayable = false;
    boolean focusable = true, focusTraversalKeysEnabled = true, ignoreRepaint = false;
    private String name;
    long eventMask;
    private Dimension prefSize, minSize, maxSize;
    private final Vector componentListeners = new Vector(), focusListeners = new Vector(), keyListeners = new Vector(),
        mouseListeners = new Vector(), mouseMotionListeners = new Vector();

    protected Component() {}

    public String getName() { return name; }
    public void setName(String name) { this.name = name; }
    public Container getParent() { return parent; }
    public final Object getTreeLock() { return LOCK; }
    public Toolkit getToolkit() { return Toolkit.getDefaultToolkit(); }

    Window getContainingWindow() {
        Component c = this;
        while (c != null && !(c instanceof Window)) c = c.parent;
        return (Window)c;
    }

    public GraphicsConfiguration getGraphicsConfiguration() {
        Window w = getContainingWindow();
        return w == null ? null : w.getGraphicsConfiguration();
    }

    public ColorModel getColorModel() { return getToolkit().getColorModel(); }

    /* visibility */
    public boolean isVisible() { return visible; }
    public void setVisible(boolean b) { if (b) show(); else hide(); }
    public void show() {
        if (visible) return;
        visible = true;
        invalidateParent();
        dispatchComponentEvent(ComponentEvent.COMPONENT_SHOWN);
        repaint();
    }
    public void show(boolean b) { setVisible(b); }
    public void hide() {
        if (!visible) return;
        visible = false;
        KeyboardFocusManager kfm = KeyboardFocusManager.getCurrentKeyboardFocusManager();
        if (kfm.getFocusOwner() != null && isAncestorOrSelf(kfm.getFocusOwner())) kfm.clearGlobalFocusOwner();
        invalidateParent();
        if (parent != null) parent.repaint(x, y, width, height);
        dispatchComponentEvent(ComponentEvent.COMPONENT_HIDDEN);
    }
    boolean isAncestorOrSelf(Component c) {
        for (; c != null; c = c.parent) if (c == this) return true;
        return false;
    }
    public boolean isShowing() {
        if (!visible || !displayable) return false;
        return parent == null ? (this instanceof Window) : parent.isShowing();
    }
    public boolean isDisplayable() { return displayable; }
    public void addNotify() { displayable = true; invalidate(); }
    public void removeNotify() {
        KeyboardFocusManager kfm = KeyboardFocusManager.getCurrentKeyboardFocusManager();
        if (kfm.getFocusOwner() != null && isAncestorOrSelf(kfm.getFocusOwner())) kfm.clearGlobalFocusOwner();
        displayable = false;
    }
    public boolean isEnabled() { return enabled; }
    public void setEnabled(boolean b) { enabled = b; }
    public void enable() { setEnabled(true); }
    public void enable(boolean b) { setEnabled(b); }
    public void disable() { setEnabled(false); }
    public boolean isLightweight() { return true; }
    public boolean isOpaque() { return !isLightweight(); }
    public boolean isDoubleBuffered() { return false; }
    public void setIgnoreRepaint(boolean b) { ignoreRepaint = b; }
    public boolean getIgnoreRepaint() { return ignoreRepaint; }

    /* colours, fonts */
    public Color getForeground() { Color c = foreground; return c != null ? c : (parent != null ? parent.getForeground() : null); }
    public void setForeground(Color c) { foreground = c; }
    public boolean isForegroundSet() { return foreground != null; }
    public Color getBackground() { Color c = background; return c != null ? c : (parent != null ? parent.getBackground() : null); }
    public void setBackground(Color c) { background = c; }
    public boolean isBackgroundSet() { return background != null; }
    public Font getFont() { Font f = font; return f != null ? f : (parent != null ? parent.getFont() : null); }
    public void setFont(Font f) { font = f; invalidate(); }
    public boolean isFontSet() { return font != null; }
    public FontMetrics getFontMetrics(Font f) { return getToolkit().getFontMetrics(f); }
    public Locale getLocale() { Locale l = locale; if (l != null) return l; if (parent != null) return parent.getLocale(); return Locale.getDefault(); }
    public void setLocale(Locale l) { locale = l; }
    public void setCursor(Object cursor) {}

    /* geometry: every setter funnels into setBounds(int,int,int,int) (BDRootWindow overrides it) */
    public int getX() { return x; }
    public int getY() { return y; }
    public int getWidth() { return width; }
    public int getHeight() { return height; }
    public Point getLocation() { return new Point(x, y); }
    public Point location() { return getLocation(); }
    public Point getLocation(Point p) { if (p == null) return getLocation(); p.x = x; p.y = y; return p; }
    public Point getLocationOnScreen() {
        if (!isShowing()) throw new IllegalComponentStateException("component must be showing on the screen to determine its location");
        int sx = 0, sy = 0;
        for (Component c = this; c != null; c = c.parent) { sx += c.x; sy += c.y; }
        return new Point(sx, sy);
    }
    public void setLocation(int x, int y) { setBounds(x, y, width, height); }
    public void setLocation(Point p) { setLocation(p.x, p.y); }
    public void move(int x, int y) { setLocation(x, y); }
    public Dimension getSize() { return new Dimension(width, height); }
    public Dimension size() { return getSize(); }
    public Dimension getSize(Dimension d) { if (d == null) return getSize(); d.width = width; d.height = height; return d; }
    public void setSize(int w, int h) { setBounds(x, y, w, h); }
    public void setSize(Dimension d) { setSize(d.width, d.height); }
    public void resize(int w, int h) { setSize(w, h); }
    public void resize(Dimension d) { setSize(d); }
    public Rectangle getBounds() { return new Rectangle(x, y, width, height); }
    public Rectangle bounds() { return getBounds(); }
    public Rectangle getBounds(Rectangle r) { if (r == null) return getBounds(); r.setBounds(x, y, width, height); return r; }
    public void setBounds(Rectangle r) { setBounds(r.x, r.y, r.width, r.height); }
    public void reshape(int x, int y, int w, int h) { setBounds(x, y, w, h); }
    public void setBounds(int nx, int ny, int nw, int nh) {
        boolean moved, resized;
        Rectangle old;
        synchronized (LOCK) {
            moved = nx != x || ny != y;
            resized = nw != width || nh != height;
            if (!moved && !resized) return;
            old = new Rectangle(x, y, width, height);
            x = nx; y = ny; width = nw; height = nh;
        }
        if (resized) invalidate();
        if (parent != null && visible) {
            parent.invalidate();
            parent.repaint(old.x, old.y, old.width, old.height);
            repaint();
        }
        if (moved) dispatchComponentEvent(ComponentEvent.COMPONENT_MOVED);
        if (resized) dispatchComponentEvent(ComponentEvent.COMPONENT_RESIZED);
    }
    public boolean contains(int px, int py) { return px >= 0 && py >= 0 && px < width && py < height; }
    public boolean contains(Point p) { return contains(p.x, p.y); }
    public boolean inside(int px, int py) { return contains(px, py); }
    public Component getComponentAt(int px, int py) { return contains(px, py) ? this : null; }
    public Component getComponentAt(Point p) { return getComponentAt(p.x, p.y); }
    public Component locate(int px, int py) { return getComponentAt(px, py); }
    public Dimension getPreferredSize() { return prefSize != null ? new Dimension(prefSize) : getMinimumSize(); }
    public void setPreferredSize(Dimension d) { prefSize = d; }
    public boolean isPreferredSizeSet() { return prefSize != null; }
    public Dimension preferredSize() { return getPreferredSize(); }
    public Dimension getMinimumSize() { return minSize != null ? new Dimension(minSize) : getSize(); }
    public void setMinimumSize(Dimension d) { minSize = d; }
    public boolean isMinimumSizeSet() { return minSize != null; }
    public Dimension minimumSize() { return getMinimumSize(); }
    public Dimension getMaximumSize() { return maxSize != null ? new Dimension(maxSize) : new Dimension(Short.MAX_VALUE, Short.MAX_VALUE); }
    public void setMaximumSize(Dimension d) { maxSize = d; }
    public boolean isMaximumSizeSet() { return maxSize != null; }
    public float getAlignmentX() { return CENTER_ALIGNMENT; }
    public float getAlignmentY() { return CENTER_ALIGNMENT; }

    /* layout */
    public void doLayout() { layout(); }
    public void layout() {}
    public boolean isValid() { return valid; }
    public void validate() { valid = true; }
    public void invalidate() { valid = false; if (parent != null && parent.valid) parent.invalidate(); }
    private void invalidateParent() { if (parent != null) parent.invalidate(); }

    /* painting */
    public Graphics getGraphics() {
        if (parent == null) return null;
        Graphics g = parent.getGraphics();
        if (g == null) return null;
        g.translate(x, y);
        g.clipRect(0, 0, width, height);
        Font f = getFont(); if (f != null) g.setFont(f);
        Color c = getForeground(); if (c != null) g.setColor(c);
        return g;
    }
    public void paint(Graphics g) {}
    public void update(Graphics g) { paint(g); }
    public void paintAll(Graphics g) { if (isShowing()) paint(g); }
    public void print(Graphics g) { paint(g); }
    public void printAll(Graphics g) { print(g); }
    public void repaint() { repaint(0, 0, 0, width, height); }
    public void repaint(long tm) { repaint(tm, 0, 0, width, height); }
    public void repaint(int x, int y, int w, int h) { repaint(0, x, y, w, h); }
    public void repaint(long tm, int rx, int ry, int rw, int rh) {
        if (ignoreRepaint || !isShowing()) return;
        if (parent != null) {
            Rectangle r = new Rectangle(rx, ry, rw, rh).intersection(new Rectangle(0, 0, width, height));
            if (r.width > 0 && r.height > 0) parent.repaint(tm, x + r.x, y + r.y, r.width, r.height);
        }
    }
    void paintNow(Rectangle r) {
        Graphics g = getGraphics();
        if (g == null) return;
        try {
            g.clipRect(r.x, r.y, r.width, r.height);
            update(g);
        } finally {
            g.dispose();
        }
    }

    /* images */
    public boolean imageUpdate(Image img, int flags, int ix, int iy, int w, int h) {
        if ((flags & (FRAMEBITS | ALLBITS)) != 0) repaint();
        else if ((flags & SOMEBITS) != 0) repaint(ix, iy, w, h);
        return (flags & (ALLBITS | ABORT)) == 0;
    }
    public Image createImage(ImageProducer producer) { return getToolkit().createImage(producer); }
    public Image createImage(int w, int h) {
        Toolkit tk = getToolkit();
        if (tk instanceof BDToolkitBase) return ((BDToolkitBase)tk).createImage(this, w, h);
        return null;
    }
    public boolean prepareImage(Image image, ImageObserver observer) { return prepareImage(image, -1, -1, observer); }
    public boolean prepareImage(Image image, int w, int h, ImageObserver observer) { return getToolkit().prepareImage(image, w, h, observer); }
    public int checkImage(Image image, ImageObserver observer) { return checkImage(image, -1, -1, observer); }
    public int checkImage(Image image, int w, int h, ImageObserver observer) { return getToolkit().checkImage(image, w, h, observer); }

    /* events */
    protected final void enableEvents(long mask) { eventMask |= mask; }
    protected final void disableEvents(long mask) { eventMask &= ~mask; }
    public synchronized void addComponentListener(ComponentListener l) { if (l != null) componentListeners.add(l); }
    public synchronized void removeComponentListener(ComponentListener l) { componentListeners.remove(l); }
    public synchronized void addFocusListener(FocusListener l) { if (l != null) focusListeners.add(l); }
    public synchronized void removeFocusListener(FocusListener l) { focusListeners.remove(l); }
    public synchronized void addKeyListener(KeyListener l) { if (l != null) keyListeners.add(l); }
    public synchronized void removeKeyListener(KeyListener l) { keyListeners.remove(l); }
    public synchronized void addMouseListener(MouseListener l) { if (l != null) mouseListeners.add(l); }
    public synchronized void removeMouseListener(MouseListener l) { mouseListeners.remove(l); }
    public synchronized void addMouseMotionListener(MouseMotionListener l) { if (l != null) mouseMotionListeners.add(l); }
    public synchronized void removeMouseMotionListener(MouseMotionListener l) { mouseMotionListeners.remove(l); }

    public final void dispatchEvent(AWTEvent e) { dispatchEventImpl(e); }
    void dispatchEventImpl(AWTEvent e) {
        if (e instanceof PaintEvent) {
            if (e.getID() == PaintEvent.UPDATE || e.getID() == PaintEvent.PAINT) paintNow(((PaintEvent)e).getUpdateRect());
            return;
        }
        if (e instanceof KeyEvent && !enabled) return;
        processEvent(e);
    }
    protected void processEvent(AWTEvent e) {
        if (e instanceof FocusEvent) processFocusEvent((FocusEvent)e);
        else if (e instanceof MouseEvent) {
            int id = e.getID();
            if (id == MouseEvent.MOUSE_MOVED || id == MouseEvent.MOUSE_DRAGGED) processMouseMotionEvent((MouseEvent)e);
            else processMouseEvent((MouseEvent)e);
        }
        else if (e instanceof KeyEvent) processKeyEvent((KeyEvent)e);
        else if (e instanceof ComponentEvent) processComponentEvent((ComponentEvent)e);
    }
    private Object[] snapshot(Vector v) { synchronized (this) { return v.toArray(); } }
    protected void processComponentEvent(ComponentEvent e) {
        Object[] ls = snapshot(componentListeners);
        for (int i = 0; i < ls.length; i++) {
            ComponentListener l = (ComponentListener)ls[i];
            switch (e.getID()) {
            case ComponentEvent.COMPONENT_RESIZED: l.componentResized(e); break;
            case ComponentEvent.COMPONENT_MOVED: l.componentMoved(e); break;
            case ComponentEvent.COMPONENT_SHOWN: l.componentShown(e); break;
            case ComponentEvent.COMPONENT_HIDDEN: l.componentHidden(e); break;
            }
        }
    }
    protected void processFocusEvent(FocusEvent e) {
        Object[] ls = snapshot(focusListeners);
        for (int i = 0; i < ls.length; i++) {
            if (e.getID() == FocusEvent.FOCUS_GAINED) ((FocusListener)ls[i]).focusGained(e);
            else if (e.getID() == FocusEvent.FOCUS_LOST) ((FocusListener)ls[i]).focusLost(e);
        }
    }
    protected void processKeyEvent(KeyEvent e) {
        Object[] ls = snapshot(keyListeners);
        for (int i = 0; i < ls.length && !e.isConsumed(); i++) {
            KeyListener l = (KeyListener)ls[i];
            switch (e.getID()) {
            case KeyEvent.KEY_PRESSED: l.keyPressed(e); break;
            case KeyEvent.KEY_RELEASED: l.keyReleased(e); break;
            case KeyEvent.KEY_TYPED: l.keyTyped(e); break;
            }
        }
    }
    protected void processMouseEvent(MouseEvent e) {
        Object[] ls = snapshot(mouseListeners);
        for (int i = 0; i < ls.length; i++) {
            MouseListener l = (MouseListener)ls[i];
            switch (e.getID()) {
            case MouseEvent.MOUSE_PRESSED: l.mousePressed(e); break;
            case MouseEvent.MOUSE_RELEASED: l.mouseReleased(e); break;
            case MouseEvent.MOUSE_CLICKED: l.mouseClicked(e); break;
            case MouseEvent.MOUSE_ENTERED: l.mouseEntered(e); break;
            case MouseEvent.MOUSE_EXITED: l.mouseExited(e); break;
            }
        }
    }
    protected void processMouseMotionEvent(MouseEvent e) {
        Object[] ls = snapshot(mouseMotionListeners);
        for (int i = 0; i < ls.length; i++) {
            if (e.getID() == MouseEvent.MOUSE_MOVED) ((MouseMotionListener)ls[i]).mouseMoved(e);
            else ((MouseMotionListener)ls[i]).mouseDragged(e);
        }
    }
    private void dispatchComponentEvent(int id) {
        if (componentListeners.isEmpty()) return;
        EventQueue q = queueFor(this);
        if (q != null) q.postEvent(new ComponentEvent(this, id));
    }
    static EventQueue queueFor(Component c) {
        EventQueue q = BDToolkitBase.getEventQueue(c);
        if (q == null) q = Toolkit.getDefaultToolkit().getSystemEventQueue();
        return q;
    }
    static void postFocusEvent(Component c, int id, boolean temporary, Component opposite) {
        FocusEvent e = new FocusEvent(c, id, temporary, opposite);
        EventQueue q = queueFor(c);
        if (q != null) q.postEvent(e); else c.dispatchEvent(e);
    }

    /* focus */
    public boolean isFocusable() { return focusable; }
    public void setFocusable(boolean b) { focusable = b; }
    public boolean isFocusTraversable() { return focusable; }
    public void setFocusTraversalKeysEnabled(boolean b) { focusTraversalKeysEnabled = b; }
    public boolean getFocusTraversalKeysEnabled() { return focusTraversalKeysEnabled; }
    public boolean hasFocus() { return KeyboardFocusManager.getCurrentKeyboardFocusManager().getFocusOwner() == this; }
    public boolean isFocusOwner() { return hasFocus(); }
    boolean canTakeFocus() { return focusable && enabled && isShowing(); }
    public void requestFocus() { requestFocusHelper(false); }
    protected boolean requestFocus(boolean temporary) { return requestFocusHelper(temporary); }
    public boolean requestFocusInWindow() { return requestFocusHelper(false); }
    protected boolean requestFocusInWindow(boolean temporary) { return requestFocusHelper(temporary); }
    boolean requestFocusHelper(boolean temporary) {
        if (!canTakeFocus()) return false;
        return KeyboardFocusManager.getCurrentKeyboardFocusManager().setFocusOwner(this, temporary);
    }
    public void transferFocus() { transfer(true); }
    public void transferFocusBackward() { transfer(false); }
    public void nextFocus() { transferFocus(); }
    private void transfer(boolean forward) {
        Window w = getContainingWindow();
        if (w == null) return;
        Vector order = new Vector();
        w.collectFocusable(order);
        int n = order.size(), i = order.indexOf(this);
        if (n == 0) return;
        for (int k = 1; k <= n; k++) {
            Component c = (Component)order.get(((i < 0 ? (forward ? -1 : 0) : i) + (forward ? k : -k) + n * 2) % n);
            if (c != this && c.requestFocusHelper(false)) return;
        }
    }

    protected String paramString() {
        String n = getName();
        return (n != null ? n + "," : "") + x + "," + y + "," + width + "x" + height + (valid ? "" : ",invalid") + (visible ? "" : ",hidden");
    }
    public String toString() { return getClass().getName() + "[" + paramString() + "]"; }
    public void list() { list(System.out, 0); }
    public void list(java.io.PrintStream out) { list(out, 0); }
    public void list(java.io.PrintStream out, int indent) { for (int i = 0; i < indent; i++) out.print(" "); out.println(this); }
}
