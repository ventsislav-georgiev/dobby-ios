package java.awt;
/** Dispatch loop for one EventQueue; stopDispatching() is what BDJHelper.stopEventQueue() calls. */
public class EventDispatchThread extends Thread {
    final EventQueue queue;
    private volatile boolean doDispatch = true;
    EventDispatchThread(ThreadGroup group, String name, EventQueue queue) { super(group, name); this.queue = queue; }
    public void stopDispatching() { doDispatch = false; interrupt(); }
    public void run() {
        while (doDispatch) {
            AWTEvent e;
            try {
                e = queue.getNextEvent(250);
            } catch (InterruptedException ie) {
                if (!doDispatch) break;
                continue;
            }
            if (e == null) continue;
            try {
                queue.dispatchEvent(e);
            } catch (ThreadDeath td) {
                throw td;
            } catch (Throwable t) {
                if (org.videolan.ArtTrace.sink != null) org.videolan.ArtTrace.t("dropped on " + getName() + ": " + t);
                System.err.println("Exception in " + getName() + ": " + t);
                t.printStackTrace();
            }
        }
    }
}
