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
    /** The runtime image (java.home), canonical; taken at install, as LAYER_CACHE. */
    private static final String RUNTIME = runtime();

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
        if (!discCode()) return;
        // the runtime's own libraries (java.home, read only to disc code) still load: the JDK loads some lazily on
        // whichever thread first needs them (libjimage on the Mac run), and refusing one breaks the JDK for the whole VM
        try {
            if (name != null && under(new File(name).getCanonicalPath(), new String[] {RUNTIME})) return;
        } catch (IOException e) {
            // refused below
        }
        throw new UnsatisfiedLinkError("xlet-sandbox: no native code from a disc: " + name);
    }

    /**
     * A file disc code hands to a layer API that would open it later, on a layer thread with no disc frame on the
     * stack (an image by name or URL: java.awt.BDToolkitBase, BDJHost/layer/ios-patches): read now, on the caller's
     * thread, where the file hooks see the disc code; null when the caller is not disc code (the layer opens it as
     * before). A refusal throws the sandbox's SecurityException; a read error gives no bytes (the image fails to
     * decode, as a missing file does). Reading at the call also leaves no window to swap the file after a check.
     */
    public static byte[] readNow(String path) {
        if (path == null || !discCode()) return null;
        try (java.io.FileInputStream in = new java.io.FileInputStream(path)) {
            return in.readAllBytes();
        } catch (IOException e) {
            return new byte[0];
        }
    }

    /** {@link #readNow(String)} for a URL: opened now, on the caller's thread. */
    public static byte[] readNow(java.net.URL url) {
        if (url == null || !discCode()) return null;
        try (java.io.InputStream in = url.openStream()) {
            return in.readAllBytes();
        } catch (IOException e) {
            return new byte[0];
        }
    }

    /** A file disc code names to a layer API that reads it natively (java.awt.Font.createFont): refused outside. */
    public static void checkRead(String path) {
        check(path, false);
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

    private static String runtime() {
        try {
            return new File(System.getProperty("java.home")).getCanonicalPath();
        } catch (IOException | NullPointerException e) {
            return "/nonexistent/java.home";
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
