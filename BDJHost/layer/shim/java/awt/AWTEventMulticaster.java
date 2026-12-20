package java.awt;
import java.awt.event.*;
import java.util.EventListener;
/** #823: the listener chain components use to keep one field per listener type (the PBP listener types the shim has). */
public class AWTEventMulticaster implements ComponentListener, ContainerListener, FocusListener, KeyListener, MouseListener,
        MouseMotionListener, WindowListener, ActionListener {
    protected final EventListener a, b;
    protected AWTEventMulticaster(EventListener a, EventListener b) { this.a = a; this.b = b; }
    protected EventListener remove(EventListener old) {
        if (old == a) return b;
        if (old == b) return a;
        EventListener a2 = removeInternal(a, old), b2 = removeInternal(b, old);
        if (a2 == a && b2 == b) return this;
        return addInternal(a2, b2);
    }
    protected static EventListener addInternal(EventListener a, EventListener b) {
        if (a == null) return b;
        if (b == null) return a;
        return new AWTEventMulticaster(a, b);
    }
    protected static EventListener removeInternal(EventListener l, EventListener old) {
        if (l == old || l == null) return null;
        if (l instanceof AWTEventMulticaster) return ((AWTEventMulticaster)l).remove(old);
        return l;
    }
    public void componentResized(ComponentEvent e) { ((ComponentListener)a).componentResized(e); ((ComponentListener)b).componentResized(e); }
    public void componentMoved(ComponentEvent e) { ((ComponentListener)a).componentMoved(e); ((ComponentListener)b).componentMoved(e); }
    public void componentShown(ComponentEvent e) { ((ComponentListener)a).componentShown(e); ((ComponentListener)b).componentShown(e); }
    public void componentHidden(ComponentEvent e) { ((ComponentListener)a).componentHidden(e); ((ComponentListener)b).componentHidden(e); }
    public void componentAdded(ContainerEvent e) { ((ContainerListener)a).componentAdded(e); ((ContainerListener)b).componentAdded(e); }
    public void componentRemoved(ContainerEvent e) { ((ContainerListener)a).componentRemoved(e); ((ContainerListener)b).componentRemoved(e); }
    public void focusGained(FocusEvent e) { ((FocusListener)a).focusGained(e); ((FocusListener)b).focusGained(e); }
    public void focusLost(FocusEvent e) { ((FocusListener)a).focusLost(e); ((FocusListener)b).focusLost(e); }
    public void keyTyped(KeyEvent e) { ((KeyListener)a).keyTyped(e); ((KeyListener)b).keyTyped(e); }
    public void keyPressed(KeyEvent e) { ((KeyListener)a).keyPressed(e); ((KeyListener)b).keyPressed(e); }
    public void keyReleased(KeyEvent e) { ((KeyListener)a).keyReleased(e); ((KeyListener)b).keyReleased(e); }
    public void mouseClicked(MouseEvent e) { ((MouseListener)a).mouseClicked(e); ((MouseListener)b).mouseClicked(e); }
    public void mousePressed(MouseEvent e) { ((MouseListener)a).mousePressed(e); ((MouseListener)b).mousePressed(e); }
    public void mouseReleased(MouseEvent e) { ((MouseListener)a).mouseReleased(e); ((MouseListener)b).mouseReleased(e); }
    public void mouseEntered(MouseEvent e) { ((MouseListener)a).mouseEntered(e); ((MouseListener)b).mouseEntered(e); }
    public void mouseExited(MouseEvent e) { ((MouseListener)a).mouseExited(e); ((MouseListener)b).mouseExited(e); }
    public void mouseDragged(MouseEvent e) { ((MouseMotionListener)a).mouseDragged(e); ((MouseMotionListener)b).mouseDragged(e); }
    public void mouseMoved(MouseEvent e) { ((MouseMotionListener)a).mouseMoved(e); ((MouseMotionListener)b).mouseMoved(e); }
    public void windowOpened(WindowEvent e) { ((WindowListener)a).windowOpened(e); ((WindowListener)b).windowOpened(e); }
    public void windowClosing(WindowEvent e) { ((WindowListener)a).windowClosing(e); ((WindowListener)b).windowClosing(e); }
    public void windowClosed(WindowEvent e) { ((WindowListener)a).windowClosed(e); ((WindowListener)b).windowClosed(e); }
    public void windowIconified(WindowEvent e) { ((WindowListener)a).windowIconified(e); ((WindowListener)b).windowIconified(e); }
    public void windowDeiconified(WindowEvent e) { ((WindowListener)a).windowDeiconified(e); ((WindowListener)b).windowDeiconified(e); }
    public void windowActivated(WindowEvent e) { ((WindowListener)a).windowActivated(e); ((WindowListener)b).windowActivated(e); }
    public void windowDeactivated(WindowEvent e) { ((WindowListener)a).windowDeactivated(e); ((WindowListener)b).windowDeactivated(e); }
    public void actionPerformed(ActionEvent e) { ((ActionListener)a).actionPerformed(e); ((ActionListener)b).actionPerformed(e); }
    public static ComponentListener add(ComponentListener a, ComponentListener b) { return (ComponentListener)addInternal(a, b); }
    public static ContainerListener add(ContainerListener a, ContainerListener b) { return (ContainerListener)addInternal(a, b); }
    public static FocusListener add(FocusListener a, FocusListener b) { return (FocusListener)addInternal(a, b); }
    public static KeyListener add(KeyListener a, KeyListener b) { return (KeyListener)addInternal(a, b); }
    public static MouseListener add(MouseListener a, MouseListener b) { return (MouseListener)addInternal(a, b); }
    public static MouseMotionListener add(MouseMotionListener a, MouseMotionListener b) { return (MouseMotionListener)addInternal(a, b); }
    public static WindowListener add(WindowListener a, WindowListener b) { return (WindowListener)addInternal(a, b); }
    public static ActionListener add(ActionListener a, ActionListener b) { return (ActionListener)addInternal(a, b); }
    public static ComponentListener remove(ComponentListener l, ComponentListener old) { return (ComponentListener)removeInternal(l, old); }
    public static ContainerListener remove(ContainerListener l, ContainerListener old) { return (ContainerListener)removeInternal(l, old); }
    public static FocusListener remove(FocusListener l, FocusListener old) { return (FocusListener)removeInternal(l, old); }
    public static KeyListener remove(KeyListener l, KeyListener old) { return (KeyListener)removeInternal(l, old); }
    public static MouseListener remove(MouseListener l, MouseListener old) { return (MouseListener)removeInternal(l, old); }
    public static MouseMotionListener remove(MouseMotionListener l, MouseMotionListener old) { return (MouseMotionListener)removeInternal(l, old); }
    public static WindowListener remove(WindowListener l, WindowListener old) { return (WindowListener)removeInternal(l, old); }
    public static ActionListener remove(ActionListener l, ActionListener old) { return (ActionListener)removeInternal(l, old); }
}
