package java.awt.event;
import java.awt.Component;
import java.awt.Container;
public class ContainerEvent extends ComponentEvent {
    public static final int CONTAINER_FIRST = 300, CONTAINER_LAST = 301, COMPONENT_ADDED = 300, COMPONENT_REMOVED = 301;
    Component child;
    public ContainerEvent(Component source, int id, Component child) { super(source, id); this.child = child; }
    public Container getContainer() { return (Container)source; }
    public Component getChild() { return child; }
}
