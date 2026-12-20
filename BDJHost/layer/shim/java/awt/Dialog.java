package java.awt;
public class Dialog extends Window {
    private String title = "";
    private boolean modal, resizable = true, undecorated;
    public Dialog(Frame owner) { this(owner, "", false); }
    public Dialog(Frame owner, boolean modal) { this(owner, "", modal); }
    public Dialog(Frame owner, String title) { this(owner, title, false); }
    public Dialog(Frame owner, String title, boolean modal) { super((Window)owner); this.title = title; this.modal = modal; }
    public String getTitle() { return title; }
    public void setTitle(String t) { title = t; }
    public boolean isModal() { return modal; }
    public void setModal(boolean b) { modal = b; }
    public boolean isResizable() { return resizable; }
    public void setResizable(boolean b) { resizable = b; }
    public boolean isUndecorated() { return undecorated; }
    public void setUndecorated(boolean b) { undecorated = b; }
}
