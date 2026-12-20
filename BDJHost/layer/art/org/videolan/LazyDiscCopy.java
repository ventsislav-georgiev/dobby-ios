package org.videolan;

import java.util.ArrayList;
import java.util.Iterator;
import java.util.LinkedHashSet;
import java.util.List;

/**
 * #917: the disc files under BDMV/JAR/&lt;dir&gt;/ that patch 0007 (VFSCache) copied before a title's Xlets started
 * are copied on demand instead: a file an Xlet is about to read is copied first, on the Xlet's thread
 * ({@link #demandPath}), so it is complete before the read, and a file no Xlet reads is never copied. The read hooks:
 * the Xlet's own java.io allocations (XletFile, XletFileInputStream, XletFileReader, XletRandomAccessFile, which the
 * app's XletFileRemap puts in the disc's classes; a directory listing copies the files directly in it first), and the
 * layer's path and file: URL loaders (BDToolkitBase.createImage, HSound.load, FontFactory), patch 0014. Not a copy
 * behind the start: on the Mac harness one fought the first-play video for the single disc reader (its stream
 * restarted 12 times in 5 s, the menu came 19 s later). A file is never
 * copied twice. Pure Java, no layer dependencies: the app's tests compile it as is.
 * <p>#924: copies of different files run side by side ({@link DiscCopyGate}): a directory listing copies its files
 * {@link #COPIES} at a time, and {@link #prefetch} copies the small files in the background, so on a disc held as
 * separate files (one round trip per file) an Xlet's read waits for its own file only. A file is still copied once,
 * and a read of a file in flight waits until its copy is complete.
 */
public final class LazyDiscCopy {
    /** Copies the disc file {@code relPath} into the cache; false when it failed. */
    public interface Copier {
        boolean copy(String relPath);
    }

    /** #924: the copies run at once (a listing's files, the background prefetch). */
    public static final int COPIES = 6;

    private static volatile LazyDiscCopy active;

    private final String root;
    private final Copier copier;
    private final DiscCopyGate gate = new DiscCopyGate("dobby-disc-copy", COPIES);
    private final DiscCopyGate.Copy copyPending = new DiscCopyGate.Copy() {
        public boolean copy(String rel) {
            return copyIfPending(rel);
        }
    };
    private final LinkedHashSet<String> pending = new LinkedHashSet<String>();
    private volatile int left;
    private int copied, failed;

    /** {@code root}: the cache root, absolute, ending in "/"; {@code files}: the pending relative paths. */
    public LazyDiscCopy(String root, List<String> files, Copier copier) {
        this.root = root;
        this.copier = copier;
        pending.addAll(files);
        left = pending.size();
    }

    /** #924: copies {@code files} (pending relative paths, small ones) in the background, {@link #COPIES} at a time. */
    public void prefetch(List<String> files) {
        gate.prefetch(files, copyPending);
    }

    /** The copy the hooks serve (each session's VFSCache sets its own). */
    public static void activate(LazyDiscCopy c) {
        active = c;
    }

    /** Clears {@code c} when it is still the active one. */
    public static synchronized void deactivate(LazyDiscCopy c) {
        if (active == c)
            active = null;
    }

    static LazyDiscCopy active() {
        return active;
    }

    /** An Xlet is about to use {@code path}: a pending disc file there is copied first. */
    public static void demandPath(String path) {
        LazyDiscCopy c = active;
        if (c != null)
            c.demand(path, false);
    }

    /** A file: URL the layer is about to open for an Xlet (an image, a sound, a font): as {@link #demandPath}. */
    public static void demandUrl(java.net.URL url) {
        if (url != null && "file".equals(url.getProtocol()))
            demandPath(url.getPath());
    }

    /** An Xlet lists the directory {@code path}: the pending files directly in it are copied first. */
    public static void demandDir(String path) {
        LazyDiscCopy c = active;
        if (c != null)
            c.demand(path, true);
    }

    /** True when something was copied for {@code path}. */
    boolean demand(String path, boolean dir) {
        if (path == null || left == 0 || gate.stopped())
            return false;
        String rel = relative(path);
        if (rel == null)
            return false;
        if (!dir)
            return gate.run(rel, copyPending); // a copy of this file in flight (a prefetch) is waited for
        String prefix = rel.length() == 0 || rel.endsWith("/") ? rel : rel + "/";
        final List<String> mine = new ArrayList<String>();
        synchronized (this) {
            for (Iterator<String> it = pending.iterator(); it.hasNext();) {
                String f = it.next();
                if (f.startsWith(prefix) && f.indexOf('/', prefix.length()) < 0)
                    mine.add(f);
            }
        }
        final boolean[] any = new boolean[1];
        gate.runAll(mine, new DiscCopyGate.Copy() { // #924: COPIES at a time
            public boolean copy(String f) {
                boolean ok = copyIfPending(f);
                synchronized (any) {
                    any[0] |= ok;
                }
                return ok;
            }
        });
        return any[0];
    }

    /** Copies {@code rel} when it is still pending (the gate runs one copy per file at a time). */
    private boolean copyIfPending(String rel) {
        synchronized (this) {
            if (!pending.remove(rel))
                return false;
            left = pending.size();
        }
        boolean ok = false;
        try {
            ok = copier.copy(rel);
        } finally {
            synchronized (this) {
                if (ok)
                    copied++;
                else
                    failed++;
            }
        }
        return ok;
    }

    /** Ends the copy; returns once every copy in flight is done, so the disc can close under no reader. */
    public void stop() {
        gate.stop();
    }

    public int left() {
        return left;
    }

    public synchronized String summary() {
        return "copied " + copied + " on demand, failed " + failed + ", not read " + left;
    }

    /** {@code path} relative to the root ("" for the root itself), or null outside it or when not absolute. */
    String relative(String path) {
        String n = normalize(path);
        if (n == null)
            return null;
        if ((n + "/").equals(root))
            return "";
        return n.startsWith(root) ? n.substring(root.length()) : null;
    }

    /** An absolute path with ".", ".." and repeated separators resolved; null when not absolute. */
    static String normalize(String path) {
        if (!path.startsWith("/"))
            return null;
        String[] parts = path.split("/");
        List<String> out = new ArrayList<String>();
        for (int i = 0; i < parts.length; i++) {
            String p = parts[i];
            if (p.length() == 0 || ".".equals(p))
                continue;
            if ("..".equals(p)) {
                if (!out.isEmpty())
                    out.remove(out.size() - 1);
                continue;
            }
            out.add(p);
        }
        StringBuilder sb = new StringBuilder();
        for (int i = 0; i < out.size(); i++)
            sb.append('/').append(out.get(i));
        return sb.length() == 0 ? "/" : sb.toString();
    }
}
