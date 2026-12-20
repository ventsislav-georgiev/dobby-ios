package java.io;
/**
 * ART replacement for libbluray's java/io/BDFileSystem.java + java-j2me/java/io/* (excluded from the
 * build, see patches/README.md). Those files subclass the JDK/CDC-internal java.io.FileSystem to hook
 * every java.io.File call. On ART the boot class path defines java.io.*, so an app-loaded override is
 * never used and package-private java.io.FileSystem is not accessible from another loader. This keeps
 * the static API the rest of the layer calls (CacheDir, VFSCache, Libbluray, BDJSecurityManager).
 * Disc files an Xlet reads by path under bluray.vfs.root are cached eagerly instead (patches/0007, VFSCache);
 * relative paths are not redirected into the Xlet home.
 */
public final class BDFileSystem {
    private static volatile boolean booted = false;
    private BDFileSystem() {}
    public static String[] nativeList(File f) { return f.list(); }
    public static boolean nativeFileExists(String path) { return new File(path).exists(); }
    public static void setBooted() { booted = true; }
    /** libbluray hooks java.io.File.fs by reflection here (BDJClassLoader); on ART that is a JDK-internal field, so only mark booted. */
    public static void init(Class c) { setBooted(); }
    public static boolean isBooted() { return booted; }
    public static boolean isAbsolutePath(String path) { return path != null && new File(path).isAbsolute(); }
}
