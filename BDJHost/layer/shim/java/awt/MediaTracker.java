package java.awt;
import java.awt.image.ImageObserver;
import java.util.ArrayList;
/** Waits for images through Toolkit.prepareImage/checkImage (BDToolkit decodes through BDImageConsumer). */
public class MediaTracker implements java.io.Serializable {
    public static final int LOADING = 1, ABORTED = 2, ERRORED = 4, COMPLETE = 8;
    private final Component target;
    private final ArrayList entries = new ArrayList();
    private static final class Entry { Image img; int id; int w, h; Entry(Image i, int id, int w, int h) { img = i; this.id = id; this.w = w; this.h = h; } }
    public MediaTracker(Component comp) { target = comp; }
    public void addImage(Image image, int id) { addImage(image, id, -1, -1); }
    public synchronized void addImage(Image image, int id, int w, int h) { entries.add(new Entry(image, id, w, h)); }
    public synchronized void removeImage(Image image) { for (int i = entries.size() - 1; i >= 0; i--) if (((Entry)entries.get(i)).img == image) entries.remove(i); }
    public synchronized void removeImage(Image image, int id) { for (int i = entries.size() - 1; i >= 0; i--) { Entry e = (Entry)entries.get(i); if (e.img == image && e.id == id) entries.remove(i); } }
    public synchronized void removeImage(Image image, int id, int w, int h) { removeImage(image, id); }
    private int status(Entry e, boolean load) {
        Toolkit tk = Toolkit.getDefaultToolkit();
        if (load) tk.prepareImage(e.img, e.w, e.h, null);
        int f = tk.checkImage(e.img, e.w, e.h, null);
        if ((f & ImageObserver.ERROR) != 0) return ERRORED;
        if ((f & ImageObserver.ABORT) != 0) return ABORTED;
        if ((f & (ImageObserver.ALLBITS | ImageObserver.FRAMEBITS)) != 0) return COMPLETE;
        return LOADING;
    }
    private synchronized int statusOf(int id, boolean all, boolean load) {
        int s = 0;
        for (int i = 0; i < entries.size(); i++) { Entry e = (Entry)entries.get(i); if (all || e.id == id) s |= status(e, load); }
        return s;
    }
    public boolean checkAll() { return checkAll(false); }
    public boolean checkAll(boolean load) { return (statusOf(0, true, load) & LOADING) == 0; }
    public boolean checkID(int id) { return checkID(id, false); }
    public boolean checkID(int id, boolean load) { return (statusOf(id, false, load) & LOADING) == 0; }
    public int statusAll(boolean load) { return statusOf(0, true, load); }
    public int statusID(int id, boolean load) { return statusOf(id, false, load); }
    public boolean isErrorAny() { return (statusOf(0, true, false) & ERRORED) != 0; }
    public boolean isErrorID(int id) { return (statusOf(id, false, false) & ERRORED) != 0; }
    public synchronized Object[] getErrorsAny() { ArrayList l = new ArrayList(); for (int i = 0; i < entries.size(); i++) { Entry e = (Entry)entries.get(i); if (status(e, false) == ERRORED) l.add(e.img); } return l.isEmpty() ? null : l.toArray(); }
    public synchronized Object[] getErrorsID(int id) { ArrayList l = new ArrayList(); for (int i = 0; i < entries.size(); i++) { Entry e = (Entry)entries.get(i); if (e.id == id && status(e, false) == ERRORED) l.add(e.img); } return l.isEmpty() ? null : l.toArray(); }
    public void waitForAll() throws InterruptedException { waitForAll(0); }
    public boolean waitForAll(long ms) throws InterruptedException { return waitFor(0, true, ms); }
    public void waitForID(int id) throws InterruptedException { waitForID(id, 0); }
    public boolean waitForID(int id, long ms) throws InterruptedException { return waitFor(id, false, ms); }
    private boolean waitFor(int id, boolean all, long ms) throws InterruptedException {
        long end = ms == 0 ? Long.MAX_VALUE : System.currentTimeMillis() + ms;
        while (true) {
            if ((statusOf(id, all, true) & LOADING) == 0) return true;
            if (System.currentTimeMillis() >= end) return false;
            Thread.sleep(5);
        }
    }
}
