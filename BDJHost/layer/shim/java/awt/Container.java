package java.awt;
import java.awt.event.ContainerEvent;
import java.awt.event.ContainerListener;
import java.util.ArrayList;
import java.util.Vector;
/** Lightweight container: index 0 is the top of the z-order and is painted last. */
public class Container extends Component {
    final ArrayList component = new ArrayList();
    LayoutManager layoutMgr;
    private final Vector containerListeners = new Vector();
    private boolean focusCycleRoot = false;

    public Container() {}

    public int getComponentCount() { synchronized (LOCK) { return component.size(); } }
    public int countComponents() { return getComponentCount(); }
    public Component getComponent(int n) {
        synchronized (LOCK) {
            if (n < 0 || n >= component.size()) throw new ArrayIndexOutOfBoundsException("No such child: " + n);
            return (Component)component.get(n);
        }
    }
    public Component[] getComponents() { synchronized (LOCK) { return (Component[])component.toArray(new Component[component.size()]); } }

    public Component add(Component comp) { addImpl(comp, null, -1); return comp; }
    public Component add(String name, Component comp) { addImpl(comp, name, -1); return comp; }
    public Component add(Component comp, int index) { addImpl(comp, null, index); return comp; }
    public void add(Component comp, Object constraints) { addImpl(comp, constraints, -1); }
    public void add(Component comp, Object constraints, int index) { addImpl(comp, constraints, index); }
    protected void addImpl(Component comp, Object constraints, int index) {
        synchronized (LOCK) {
            if (index > component.size() || index < -1) throw new IllegalArgumentException("illegal component position");
            for (Container c = this; c != null; c = c.parent)
                if (c == comp) throw new IllegalArgumentException("adding container's parent to itself");
            if (comp instanceof Window) throw new IllegalArgumentException("adding a window to a container");
            if (comp.parent != null) {
                comp.parent.remove(comp);
                if (index > component.size()) throw new IllegalArgumentException("illegal component position");
            }
            if (index == -1) component.add(comp); else component.add(index, comp);
            comp.parent = this;
            if (layoutMgr != null) {
                if (layoutMgr instanceof LayoutManager2) ((LayoutManager2)layoutMgr).addLayoutComponent(comp, constraints);
                else if (constraints instanceof String) layoutMgr.addLayoutComponent((String)constraints, comp);
            }
            if (displayable) comp.addNotify();
            invalidate();
        }
        BDToolkitBase.addComponent(comp);
        fireContainerEvent(ContainerEvent.COMPONENT_ADDED, comp);
        if (comp.visible) comp.repaint();
    }
    public void remove(int index) {
        Component comp;
        synchronized (LOCK) {
            comp = getComponent(index);
            if (displayable) comp.removeNotify();
            if (layoutMgr != null) layoutMgr.removeLayoutComponent(comp);
            component.remove(index);
            comp.parent = null;
            invalidate();
        }
        fireContainerEvent(ContainerEvent.COMPONENT_REMOVED, comp);
        if (comp.visible) repaint(comp.x, comp.y, comp.width, comp.height);
    }
    public void remove(Component comp) {
        synchronized (LOCK) {
            if (comp.parent != this) return;
            int i = component.indexOf(comp);
            if (i >= 0) remove(i);
        }
    }
    public void removeAll() { synchronized (LOCK) { while (!component.isEmpty()) remove(component.size() - 1); } }
    public boolean isAncestorOf(Component c) {
        for (Container p = c == null ? null : c.parent; p != null; p = p.parent) if (p == this) return true;
        return false;
    }
    public void setComponentZOrder(Component comp, int index) {
        synchronized (LOCK) {
            if (comp.parent != this) { add(comp, index); return; }
            component.remove(comp);
            component.add(index, comp);
        }
        repaint(comp.x, comp.y, comp.width, comp.height);
    }
    public int getComponentZOrder(Component comp) { synchronized (LOCK) { return comp.parent == this ? component.indexOf(comp) : -1; } }

    public void addNotify() {
        synchronized (LOCK) {
            super.addNotify();
            for (int i = 0; i < component.size(); i++) ((Component)component.get(i)).addNotify();
        }
    }
    public void removeNotify() {
        synchronized (LOCK) {
            for (int i = component.size() - 1; i >= 0; i--) ((Component)component.get(i)).removeNotify();
            super.removeNotify();
        }
    }

    /* layout */
    public LayoutManager getLayout() { return layoutMgr; }
    public void setLayout(LayoutManager mgr) { layoutMgr = mgr; invalidate(); }
    public void doLayout() { layout(); }
    public void layout() { LayoutManager m = layoutMgr; if (m != null) m.layoutContainer(this); }
    public void validate() {
        synchronized (LOCK) {
            if (!valid) { validateTree(); }
        }
    }
    protected void validateTree() {
        if (!valid) {
            doLayout();
            Component[] cs = getComponents();
            for (int i = 0; i < cs.length; i++) {
                if (cs[i] instanceof Container) ((Container)cs[i]).validateTree(); else cs[i].validate();
            }
        }
        valid = true;
    }
    public void invalidate() { LayoutManager m = layoutMgr; if (m instanceof LayoutManager2) ((LayoutManager2)m).invalidateLayout(this); super.invalidate(); }
    public Insets getInsets() { return new Insets(0, 0, 0, 0); }
    public Insets insets() { return getInsets(); }
    public Dimension getPreferredSize() { LayoutManager m = layoutMgr; return (m != null && !isPreferredSizeSet()) ? m.preferredLayoutSize(this) : super.getPreferredSize(); }
    public Dimension getMinimumSize() { LayoutManager m = layoutMgr; return (m != null && !isMinimumSizeSet()) ? m.minimumLayoutSize(this) : super.getMinimumSize(); }
    public Dimension getMaximumSize() { LayoutManager m = layoutMgr; return (m instanceof LayoutManager2 && !isMaximumSizeSet()) ? ((LayoutManager2)m).maximumLayoutSize(this) : super.getMaximumSize(); }

    /* painting: children bottom-up (last index first), each clipped to its bounds */
    public void paint(Graphics g) {
        Component[] cs = getComponents();
        Rectangle clip = g.getClipBounds();
        for (int i = cs.length - 1; i >= 0; i--) {
            Component c = cs[i];
            if (!c.visible) continue;
            Rectangle b = c.getBounds();
            if (clip != null && !clip.intersects(b)) continue;
            Graphics cg = g.create(b.x, b.y, b.width, b.height);
            if (cg == null) continue;
            try {
                Font f = c.getFont(); if (f != null) cg.setFont(f);
                Color fg = c.getForeground(); if (fg != null) cg.setColor(fg);
                c.paint(cg);
            } finally {
                cg.dispose();
            }
        }
    }
    public void update(Graphics g) { paint(g); }
    public void paintComponents(Graphics g) { paint(g); }
    public void printComponents(Graphics g) { paint(g); }

    public Component getComponentAt(int px, int py) {
        if (!contains(px, py)) return null;
        Component[] cs = getComponents();
        for (int i = 0; i < cs.length; i++) {
            Component c = cs[i];
            if (c.visible && c.contains(px - c.x, py - c.y)) return c;
        }
        return this;
    }
    public Component findComponentAt(int px, int py) {
        if (!contains(px, py)) return null;
        Component[] cs = getComponents();
        for (int i = 0; i < cs.length; i++) {
            Component c = cs[i];
            if (!c.visible) continue;
            if (c instanceof Container) { Component d = ((Container)c).findComponentAt(px - c.x, py - c.y); if (d != null) return d; }
            else if (c.contains(px - c.x, py - c.y)) return c;
        }
        return this;
    }
    public Component findComponentAt(Point p) { return findComponentAt(p.x, p.y); }

    /* focus */
    void collectFocusable(Vector out) {
        Component[] cs = getComponents();
        for (int i = 0; i < cs.length; i++) {
            Component c = cs[i];
            if (c.canTakeFocus()) out.add(c);
            if (c instanceof Container) ((Container)c).collectFocusable(out);
        }
    }
    public boolean isFocusCycleRoot() { return focusCycleRoot; }
    public void setFocusCycleRoot(boolean b) { focusCycleRoot = b; }
    public boolean isFocusCycleRoot(Container c) { return c == this && focusCycleRoot; }
    public void transferFocusDownCycle() {
        Vector v = new Vector(); collectFocusable(v);
        if (!v.isEmpty()) ((Component)v.get(0)).requestFocus();
    }

    /* container events */
    public synchronized void addContainerListener(ContainerListener l) { if (l != null) containerListeners.add(l); }
    public synchronized void removeContainerListener(ContainerListener l) { containerListeners.remove(l); }
    private void fireContainerEvent(int id, Component child) {
        if (containerListeners.isEmpty()) return;
        EventQueue q = queueFor(this);
        ContainerEvent e = new ContainerEvent(this, id, child);
        if (q != null) q.postEvent(e); else dispatchEvent(e);
    }
    protected void processEvent(AWTEvent e) {
        if (e instanceof ContainerEvent) processContainerEvent((ContainerEvent)e); else super.processEvent(e);
    }
    protected void processContainerEvent(ContainerEvent e) {
        Object[] ls; synchronized (this) { ls = containerListeners.toArray(); }
        for (int i = 0; i < ls.length; i++) {
            if (e.getID() == ContainerEvent.COMPONENT_ADDED) ((ContainerListener)ls[i]).componentAdded(e);
            else ((ContainerListener)ls[i]).componentRemoved(e);
        }
    }
    public void list(java.io.PrintStream out, int indent) {
        super.list(out, indent);
        Component[] cs = getComponents();
        for (int i = 0; i < cs.length; i++) cs[i].list(out, indent + 1);
    }
}
