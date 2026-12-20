package org.videolan;

import java.io.File;
import java.io.IOException;

/**
 * #985 (BD-J on iOS, P6): the Xlet sandbox. The layer runs without a SecurityManager (the JDK has none to install), so
 * the host (BDJHost/native/bdj_sandbox.c) rebinds the JDK natives every file open, directory listing and native-library
 * load goes through, and each asks this class first. Disc code may then read only under the roots the host gave
 * ({@link #confine}: the per-disc store and libbluray's own cache of disc files, read and write; the disc folder and the app's own runtime, read only) and may
 * not load native code. Canonical paths are compared, so ".." and symbolic links that lead out are refused. The network
 * is off for the whole VM (bdj_sandbox.c: no socket can be created, no host name resolved), so it needs no check here.
 *
 * Disc code is any frame on the stack, hidden frames included (lambdas), whose class was defined by a loader other than
 * the JDK's (boot, platform, application): BDJClassLoader and any loader an Xlet makes. A thread in an Xlet's thread
 * group (BDJThreadGroup) counts as disc code too, for work an Xlet hands to a JDK object on a thread of its own.
 */
public final class XletSandbox {
    private static final String[] NONE = new String[0];
    private static volatile String[] writable = NONE;
    private static volatile String[] readable = NONE;
    /** libbluray's own cache of the disc's files (CacheDir: java.io.tmpdir/libbluray-bdj-cache, fixed for the process),
     *  read and written; taken when the host installs the sandbox, before disc code could change java.io.tmpdir. */
    private static final String LAYER_CACHE = layerCache();

    private XletSandbox() {}

    /**
     * The host's roots for the disc about to play: {@code write} read and written (the per-disc store), {@code read}
     * read only (a disc folder, the layer's directory); the runtime image (java.home) and the random devices are always
     * readable. Refused from disc code, so an Xlet cannot widen its own roots.
     */
    public static void confine(String[] write, String[] read) {
        if (discCode()) throw new SecurityException("xlet-sandbox: the roots are the host's");
        String home = System.getProperty("java.home");
        String[] r = canonical(read, home);
        String[] w = canonical(write, null);
        readable = r;
        writable = w;
    }

    /** Before a file open or a listing (bdj_sandbox.c): refused for disc code outside the roots. */
    static void check(String path, boolean write) {
        if (path == null || !discCode()) return;
        if (!allowed(path, write))
            throw new SecurityException("xlet-sandbox: " + (write ? "write" : "read") + " outside the disc store: " + path);
    }

    static void checkList(File dir) {
        if (dir != null) check(dir.getPath(), false);
    }

    /** Before a native library load that is not linked into the app (bdj_sandbox.c). */
    static void checkNative(String name) {
        if (discCode()) throw new UnsatisfiedLinkError("xlet-sandbox: no native code from a disc: " + name);
    }

    /** {@code path} is under a root, after "..", "." and symbolic links are resolved. */
    public static boolean allowed(String path, boolean write) {
        String c;
        try {
            c = new File(path).getCanonicalPath();
        } catch (IOException e) {
            return false;
        }
        if (under(c, writable) || under(c, new String[] {LAYER_CACHE})) return true;
        if (write) return false;
        return under(c, readable) || c.equals("/dev/urandom") || c.equals("/dev/random");
    }

    private static String layerCache() {
        try {
            return new File(System.getProperty("java.io.tmpdir"), "libbluray-bdj-cache").getCanonicalPath();
        } catch (IOException e) {
            return "/nonexistent/libbluray-bdj-cache";
        }
    }

    private static boolean under(String c, String[] roots) {
        for (String r : roots)
            if (c.equals(r) || c.startsWith(r.endsWith("/") ? r : r + "/")) return true;
        return false;
    }

    private static String[] canonical(String[] dirs, String extra) {
        int n = (dirs != null ? dirs.length : 0) + (extra != null ? 1 : 0);
        String[] out = new String[n];
        int i = 0;
        if (dirs != null)
            for (String d : dirs) out[i++] = canonicalDir(d);
        if (extra != null) out[i++] = canonicalDir(extra);
        return out;
    }

    private static String canonicalDir(String d) {
        if (d == null || d.isEmpty()) throw new IllegalArgumentException("xlet-sandbox: empty root");
        try {
            return new File(d).getCanonicalPath();
        } catch (IOException e) {
            throw new IllegalArgumentException("xlet-sandbox: root " + d, e);
        }
    }

    /** Disc code is on this thread's stack, or the thread belongs to an Xlet. */
    static boolean discCode() {
        for (ThreadGroup g = Thread.currentThread().getThreadGroup(); g != null; g = g.getParent())
            if (g instanceof BDJThreadGroup) return true;
        return StackWalker.getInstance(java.util.EnumSet.of(StackWalker.Option.RETAIN_CLASS_REFERENCE,
                StackWalker.Option.SHOW_HIDDEN_FRAMES)).walk(s -> s.anyMatch(f -> foreign(f.getDeclaringClass())));
    }

    private static boolean foreign(Class<?> c) {
        ClassLoader l = c.getClassLoader();
        return l != null && l != ClassLoader.getPlatformClassLoader() && l != ClassLoader.getSystemClassLoader();
    }
}
