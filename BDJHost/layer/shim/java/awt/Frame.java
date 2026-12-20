package java.awt;
public class Frame extends Window {
    public static final int NORMAL = 0, ICONIFIED = 1, MAXIMIZED_HORIZ = 2, MAXIMIZED_VERT = 4, MAXIMIZED_BOTH = 6;
    private String title = "";
    private boolean undecorated = false, resizable = true;
    private int state = NORMAL;
    public Frame() { super(); }
    public Frame(String title) { this(); setTitle(title); }
    public Frame(GraphicsConfiguration gc) { super((Window)null, gc); }
    public Frame(String title, GraphicsConfiguration gc) { this(gc); setTitle(title); }
    public String getTitle() { return title; }
    public void setTitle(String t) { title = t == null ? "" : t; }
    public boolean isUndecorated() { return undecorated; }
    public void setUndecorated(boolean b) { if (displayable) throw new IllegalComponentStateException("The frame is displayable."); undecorated = b; }
    public boolean isResizable() { return resizable; }
    public void setResizable(boolean b) { resizable = b; }
    public int getState() { return state; }
    public void setState(int s) { state = s; }
    public int getExtendedState() { return state; }
    public void setExtendedState(int s) { state = s; }
    public static Frame[] getFrames() { return new Frame[0]; }
}
