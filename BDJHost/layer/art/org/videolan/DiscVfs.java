package org.videolan;

import java.io.File;

/**
 * #923: the disc behind bluray.vfs.root for an Xlet's own java.io (XletFile and its siblings, which the app's
 * XletFileRemap puts in the disc's classes). Upstream, java.io.BDFileSystem lists a directory under the VFS root from
 * the disc (Libbluray.listBdFiles) and BDJSecurityManager.checkRead copies a disc file into the cache before Java
 * opens it (VFSCache.accessFile). In process neither runs (java.io excluded, no SecurityManager), so with the disc in
 * UDF or held as files (the VFS root is the copy folder) every disc folder but BDMV/JAR looked empty: a menu framework
 * that lists BDMV/PLAYLIST and reads each .mpls itself found no playlist and started no menu. VFSCache (patch 0016)
 * activates one per session; {@link #list} answers from the disc, {@link #access} copies a disc file (not a stream
 * clip, as upstream) before it is read. Pure Java: the app's tests compile it.
 */
public final class DiscVfs {
    /** The disc behind the VFS root. */
    public interface Disc {
        /** The disc's names in directory {@code relPath} ("" is the root), or null: no such directory on the disc. */
        String[] list(String relPath);

        /** Copies disc file {@code relPath} into the VFS root; false when it failed or there is no such file. */
        boolean copy(String relPath);

        /** #924: disc file {@code relPath}'s size in bytes, or -1 when unknown (asked only by the prefetch). */
        long size(String relPath);
    }

    /** #924: a listed directory's files up to this size are prefetched (one read window of the disc reader). */
    public static final long PREFETCH_MAX = 256 * 1024;

    private static volatile DiscVfs active;

    private final String root;
    private final Disc disc;
    private final DiscCopyGate gate;
    private final boolean prefetch;
    private final java.util.HashSet<String> prefetched = new java.util.HashSet<String>();
    private final DiscCopyGate.Copy copyOnAccess = new DiscCopyGate.Copy() {
        public boolean copy(String rel) {
            return copyMissing(rel, false);
        }
    };
    private final DiscCopyGate.Copy copyPrefetch = new DiscCopyGate.Copy() {
        public boolean copy(String rel) {
            return copyMissing(rel, true);
        }
    };

    /** {@code root}: the VFS root, absolute, ending in "/"; no prefetch. */
    public DiscVfs(String root, Disc disc) {
        this(root, disc, 0);
    }

    /**
     * #924: {@code prefetchCopies} &gt; 0: when an Xlet lists a disc directory (not BDMV/STREAM, not BDMV/JAR, which
     * LazyDiscCopy serves), its files up to {@link #PREFETCH_MAX} are copied in the background, that many at a time:
     * a framework lists BDMV/PLAYLIST and then reads each playlist, one round trip each on a disc held as files.
     */
    public DiscVfs(String root, Disc disc, int prefetchCopies) {
        this.root = root;
        this.disc = disc;
        this.prefetch = prefetchCopies > 0;
        this.gate = new DiscCopyGate("dobby-disc-vfs", prefetchCopies);
    }

    /** #924: ends the prefetch; returns once every copy in flight is done, so the disc can close under no reader. */
    public void stop() {
        gate.stop();
    }

    public static void activate(DiscVfs d) {
        active = d;
    }

    /** Clears {@code d} when it is still the active one. */
    public static synchronized void deactivate(DiscVfs d) {
        if (active == d)
            active = null;
    }

    /** The disc's names in directory {@code path} when it is under the VFS root; null: not the disc's, use the file system. */
    public static String[] list(String path) {
        DiscVfs d = active;
        String rel = d != null ? d.rel(path) : null;
        if (rel == null)
            return null;
        String[] names = d.disc.list(rel);
        if (names != null && d.prefetch)
            d.prefetch(rel, names);
        return names;
    }

    /** #924: the files of listed directory {@code rel} are copied in the background, once per directory. */
    private void prefetch(String rel, String[] names) {
        String up = rel.toUpperCase();
        if (stream(rel) || up.equals("BDMV/STREAM") || up.equals("BDMV/JAR") || up.startsWith("BDMV/JAR/"))
            return;
        synchronized (prefetched) {
            if (!prefetched.add(rel))
                return;
        }
        java.util.List<String> files = new java.util.ArrayList<String>();
        for (String n : names)
            files.add(rel.length() == 0 ? n : rel + "/" + n);
        gate.prefetch(files, copyPrefetch);
    }

    private static boolean stream(String rel) {
        return rel.toUpperCase().startsWith("BDMV/STREAM/");
    }

    /** An Xlet is about to use {@code path}: a disc file under the VFS root that is not there yet is copied first. */
    public static void access(String path) {
        DiscVfs d = active;
        String rel = d != null ? d.rel(path) : null;
        if (rel == null || stream(rel))
            return; // not the disc's, or a stream clip (never copied, as upstream)
        if (new File(path).exists())
            return; // copied (a copy lands by rename: there means complete)
        d.gate.run(rel, d.copyOnAccess); // #924: a copy of this file in flight (a prefetch) is waited for, others are not
    }

    /** {@code rel} copied when it is not there yet; a directory is made; a prefetch copies small files only. */
    private boolean copyMissing(String rel, boolean prefetching) {
        if (stream(rel))
            return false;
        File f = new File(root + rel);
        if (f.exists())
            return false;
        if (disc.list(rel) != null) { // a directory: made, so the file system shows it (upstream does the same)
            if (!prefetching)
                f.mkdirs();
            return false;
        }
        if (prefetching) {
            long size = disc.size(rel);
            if (size < 0 || size > PREFETCH_MAX)
                return false;
        }
        return disc.copy(rel);
    }

    /** {@code path} relative to the VFS root ("" for the root), normalised; null when it is outside it. */
    String rel(String path) {
        if (path == null)
            return null;
        String n = normalize(path);
        String r = normalize(root);
        if (n == null || r == null)
            return null;
        if (n.equals(r))
            return "";
        return n.startsWith(r + "/") ? n.substring(r.length() + 1) : null;
    }

    /** An absolute path without ".", ".." or repeated separators; null for a relative path or one that leaves "/". */
    static String normalize(String path) {
        if (!path.startsWith("/"))
            return null;
        java.util.ArrayList<String> out = new java.util.ArrayList<String>();
        for (String seg : path.split("/")) {
            if (seg.length() == 0 || seg.equals("."))
                continue;
            if (seg.equals("..")) {
                if (out.isEmpty())
                    return null;
                out.remove(out.size() - 1);
                continue;
            }
            out.add(seg);
        }
        StringBuilder b = new StringBuilder();
        for (String seg : out)
            b.append('/').append(seg);
        return b.toString();
    }
}
