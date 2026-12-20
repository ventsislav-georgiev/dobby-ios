package java.awt;
import java.awt.event.InvocationEvent;
import java.util.LinkedList;
/**
 * One FIFO per Xlet context (BDJAppProxy creates it inside the Xlet's thread group). The dispatch
 * thread starts lazily on the first post, in the thread group the queue was created in, which is what
 * BDJXletContext.numEventQueueThreads() and BDJHelper.stopEventQueue() expect.
 */
public class EventQueue {
    private final LinkedList queue = new LinkedList();
    private final ThreadGroup group;
    private final ClassLoader loader;
    private EventDispatchThread dispatchThread;
    private EventQueue next, previous;
    private AWTEvent currentEvent;
    private long mostRecentEventTime = System.currentTimeMillis();
    private static int threadNum = 0;

    public EventQueue() {
        group = Thread.currentThread().getThreadGroup();
        loader = Thread.currentThread().getContextClassLoader();
    }

    public void postEvent(AWTEvent event) {
        if (next != null) { next.postEvent(event); return; }
        synchronized (this) {
            queue.addLast(event);
            ensureDispatchThread();
            notifyAll();
        }
    }

    private void ensureDispatchThread() {
        if (dispatchThread == null || !dispatchThread.isAlive()) {
            dispatchThread = new EventDispatchThread(group, "AWT-EventQueue-" + (threadNum++), this);
            dispatchThread.setContextClassLoader(loader);
            dispatchThread.setDaemon(true);
            dispatchThread.start();
        }
    }

    public synchronized AWTEvent getNextEvent() throws InterruptedException {
        while (queue.isEmpty()) wait();
        return (AWTEvent)queue.removeFirst();
    }

    synchronized AWTEvent getNextEvent(long timeoutMs) throws InterruptedException {
        if (queue.isEmpty()) wait(timeoutMs);
        return queue.isEmpty() ? null : (AWTEvent)queue.removeFirst();
    }

    public synchronized AWTEvent peekEvent() { return queue.isEmpty() ? null : (AWTEvent)queue.getFirst(); }
    public synchronized AWTEvent peekEvent(int id) {
        for (int i = 0; i < queue.size(); i++) { AWTEvent e = (AWTEvent)queue.get(i); if (e.getID() == id) return e; }
        return null;
    }

    protected void dispatchEvent(AWTEvent event) {
        currentEvent = event;
        try {
            Object src = event.getSource();
            if (event instanceof ActiveEvent) {
                ((ActiveEvent)event).dispatch();
            } else if (src instanceof Component) {
                ((Component)src).dispatchEvent(event);
            }
        } finally {
            currentEvent = null;
        }
    }

    EventDispatchThread getDispatchThread() { return dispatchThread; }

    public synchronized void push(EventQueue newQueue) {
        newQueue.previous = this;
        while (!queue.isEmpty()) newQueue.postEvent((AWTEvent)queue.removeFirst());
        next = newQueue;
    }

    protected void pop() throws java.util.EmptyStackException {
        if (previous == null) throw new java.util.EmptyStackException();
        synchronized (this) {
            previous.next = null;
            while (!queue.isEmpty()) previous.postEvent((AWTEvent)queue.removeFirst());
            if (dispatchThread != null) dispatchThread.stopDispatching();
        }
    }

    public static boolean isDispatchThread() { return Thread.currentThread() instanceof EventDispatchThread; }

    public static AWTEvent getCurrentEvent() {
        Thread t = Thread.currentThread();
        return (t instanceof EventDispatchThread) ? ((EventDispatchThread)t).queue.currentEvent : null;
    }

    public static long getMostRecentEventTime() { return System.currentTimeMillis(); }

    public static void invokeLater(Runnable runnable) {
        if (org.videolan.ArtTrace.sink != null) org.videolan.ArtTrace.t("EventQueue.invokeLater " + org.videolan.ArtTrace.cls(runnable));
        Toolkit.getDefaultToolkit().getSystemEventQueue().postEvent(new InvocationEvent(Toolkit.getDefaultToolkit(), runnable));
    }

    public static void invokeAndWait(Runnable runnable) throws InterruptedException, java.lang.reflect.InvocationTargetException {
        if (org.videolan.ArtTrace.sink != null) org.videolan.ArtTrace.t("EventQueue.invokeAndWait " + org.videolan.ArtTrace.cls(runnable));
        if (isDispatchThread()) throw new Error("Cannot call invokeAndWait from the event dispatcher thread");
        Object lock = new Object();
        InvocationEvent event = new InvocationEvent(Toolkit.getDefaultToolkit(), runnable, lock, true);
        synchronized (lock) {
            Toolkit.getDefaultToolkit().getSystemEventQueue().postEvent(event);
            while (!event.isDispatched()) lock.wait();
        }
        Throwable t = event.getThrowable();
        if (t != null) throw new java.lang.reflect.InvocationTargetException(t);
    }
}
