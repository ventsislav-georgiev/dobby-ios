package java.awt.event;
public interface ContainerListener extends java.util.EventListener {
    void componentAdded(ContainerEvent e);
    void componentRemoved(ContainerEvent e);
}
