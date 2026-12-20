package java.awt;
public final class AWTPermission extends java.security.BasicPermission {
    public AWTPermission(String name) { super(name); }
    public AWTPermission(String name, String actions) { super(name, actions); }
}
