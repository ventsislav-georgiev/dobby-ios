package java.awt.event;
import java.awt.AWTEvent;
import java.awt.ActiveEvent;
public class InvocationEvent extends AWTEvent implements ActiveEvent {
    public static final int INVOCATION_FIRST = 1200, INVOCATION_DEFAULT = 1200, INVOCATION_LAST = 1200;
    protected Runnable runnable; protected Object notifier; protected boolean catchExceptions;
    private volatile boolean dispatched; private Exception exception; private Throwable throwable; private long when;
    public InvocationEvent(Object source, Runnable runnable) { this(source, runnable, null, false); }
    public InvocationEvent(Object source, Runnable runnable, Object notifier, boolean catchThrowables) { this(source, INVOCATION_DEFAULT, runnable, notifier, catchThrowables); }
    protected InvocationEvent(Object source, int id, Runnable runnable, Object notifier, boolean catchThrowables) {
        super(source, id); this.runnable = runnable; this.notifier = notifier; this.catchExceptions = catchThrowables; when = System.currentTimeMillis();
    }
    public void dispatch() {
        try {
            if (catchExceptions) {
                try { runnable.run(); } catch (Throwable t) { if (t instanceof Exception) exception = (Exception)t; throwable = t; }
            } else runnable.run();
        } finally {
            dispatched = true;
            if (notifier != null) synchronized (notifier) { notifier.notifyAll(); }
        }
    }
    public Exception getException() { return exception; }
    public Throwable getThrowable() { return throwable; }
    public long getWhen() { return when; }
    public boolean isDispatched() { return dispatched; }
}
