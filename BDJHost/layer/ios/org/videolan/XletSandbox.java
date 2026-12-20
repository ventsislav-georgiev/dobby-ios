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

    /**
     * Before a file mutator (bdj_sandbox.c: delete, rename (each end), mkdir, create, permission, owner, time and
     * xattr setters, java.io and NIO): disc code may change only what lies strictly under a writable root, never a
     * root itself nor anything outside, read-only roots included. A path whose last element is a symbolic link is
     * judged by its target, so a link that leads out cannot be renamed or removed either.
     */
    static void checkMutate(String path) {
        if (!discCode()) return;
        String c;
        try {
            c = path == null ? null : new File(path).getCanonicalPath();
        } catch (IOException e) {
            c = null;
        }
        if (c == null || !(below(c, writable) || below(c, new String[] {LAYER_CACHE})))
            throw new SecurityException("xlet-sandbox: a change outside the disc store: " + path);
    }

    static void checkMutateFile(File f) {
        checkMutate(f == null ? null : f.getPath());
    }

    /**
     * Before a hard or symbolic link is made (bdj_sandbox.c): refused to disc code everywhere, the store included. A
     * hard link to an outside file has a canonical path inside the store, and a symbolic link made after a check (a
     * font file swapped for one) could lead out; with neither, a path inside the store stays inside.
     */
    static void refuseLink(String what) {
        if (discCode()) throw new SecurityException("xlet-sandbox: no links from a disc: " + what);
    }

    /** The natives the classes holding file mutators declare and the host may leave as they are: reads and fd I/O. */
    private static final String[][] READ_ONLY = {
        {"java.io.UnixFileSystem", "canonicalize0", "getBooleanAttributes0", "checkAccess0", "getLastModifiedTime0",
         "getLength0", "getSpace0", "getNameMax0", "initIDs", "list0"},
        {"sun.nio.fs.UnixNativeDispatcher", "getcwd", "dup", "open0", "close0", "rewind", "getlinelen", "readlink0",
         "realpath0", "stat0", "lstat0", "fstat0", "fstatat0", "opendir0", "fdopendir", "closedir", "readdir0", "read0",
         "write0", "access0", "getpwuid", "getgrgid", "getpwnam0", "getgrnam0", "statvfs0", "strerror", "fgetxattr0",
         "flistxattr", "init"},
        {"sun.nio.fs.BsdNativeDispatcher", "getfsstat", "fsstatEntry", "endfsstat", "getmntonname0", "initIDs"},
        {"sun.nio.fs.UnixFileSystem", "bufferedCopy0"},
        {"sun.nio.fs.BsdFileSystem", "directCopy0"},
    };

    /**
     * After the host bound the mutators ({@code hooked}: "class.method"): every native these classes declare is hooked
     * or known read-only, else the VM start fails (bdj_sandbox.c), so a runtime with a new mutator never plays a disc.
     * open0, opendir0 and list0 are hooked by the host's first set, which fails the start by itself when one is missing.
     */
    static void audit(String[] hooked) {
        java.util.Set<String> ok = new java.util.HashSet<String>();
        for (String h : hooked) if (h != null) ok.add(h);
        for (String[] row : READ_ONLY) {
            for (int i = 1; i < row.length; i++) ok.add(row[0] + "." + row[i]);
            Class<?> c;
            try {
                c = Class.forName(row[0], false, null);
            } catch (ClassNotFoundException e) {
                continue; // a platform without it (the Bsd classes) has nothing there to hook
            }
            for (java.lang.reflect.Method m : c.getDeclaredMethods())
                if (java.lang.reflect.Modifier.isNative(m.getModifiers()) && !ok.contains(row[0] + "." + m.getName()))
                    throw new IllegalStateException("xlet-sandbox: unhooked file native " + row[0] + "." + m.getName());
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
        if (under(c, writable) || under(c, new String[] {LAYER_CACHE})) return !hardLinked(c);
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

    /**
     * A regular file in a writable root with more than one name: a hard link, maybe to a file outside, which a canonical
     * path cannot tell. Disc code cannot make one (refuseLink); this refuses one made before (by an older build, or a
     * host bug). Reads the link count without following links ({@code c} is canonical already).
     */
    private static boolean hardLinked(String c) {
        try {
            java.nio.file.Path p = java.nio.file.Paths.get(c);
            if (!java.nio.file.Files.isRegularFile(p, java.nio.file.LinkOption.NOFOLLOW_LINKS)) return false;
            Object n = java.nio.file.Files.getAttribute(p, "unix:nlink", java.nio.file.LinkOption.NOFOLLOW_LINKS);
            return !(n instanceof Integer) || (Integer) n > 1;
        } catch (IOException | RuntimeException e) {
            return true;
        }
    }

    /** strictly under a root: the root itself is not a path disc code may change */
    private static boolean below(String c, String[] roots) {
        for (String r : roots)
            if (c.startsWith(r.endsWith("/") ? r : r + "/")) return true;
        return false;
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

    /** Disc code is on this thread's stack, or the thread belongs to an Xlet (public: the layer's image cache asks). */
    public static boolean discCode() {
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
