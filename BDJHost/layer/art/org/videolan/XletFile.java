package org.videolan;

import java.io.File;
import java.io.FileFilter;
import java.io.FilenameFilter;

/**
 * #922: what an Xlet's {@code new java.io.File(...)} allocates (the app's XletFileRemap rewrites the disc class): a
 * relative path is made absolute against the calling Xlet's home directory, as upstream's BDFileSystem and per-Xlet
 * user.dir resolve it. Outside an Xlet, or for an absolute path, it is a plain File.
 * #917: a disc file still being copied behind the title start (LazyDiscCopy) is copied before the File exists, and a
 * listing first copies the files directly in the directory, so exists, length and the listing read as a full copy.
 * #923: under the VFS root a listing gives the disc's names and a check or an open copies the disc file first
 * (DiscVfs), as upstream's BDFileSystem and SecurityManager did: a menu framework lists and reads BDMV/PLAYLIST.
 */
public class XletFile extends File {
    public XletFile(String path) {
        super(resolve(home(), path));
        LazyDiscCopy.demandPath(getPath());
    }

    public XletFile(String parent, String child) {
        super(parent != null ? resolve(home(), parent) : null,
              parent != null ? child : resolve(home(), child));
        LazyDiscCopy.demandPath(getPath());
    }

    public XletFile(File parent, String child) {
        super(parent != null ? new File(resolve(home(), parent.getPath())) : null,
              parent != null ? child : resolve(home(), child));
        LazyDiscCopy.demandPath(getPath());
    }

    public XletFile(java.net.URI uri) {
        super(uri);
        LazyDiscCopy.demandPath(getPath());
    }

    public String[] list() {
        LazyDiscCopy.demandDir(getPath());
        String[] disc = DiscVfs.list(getPath()); // #923: a directory under the VFS root lists the disc's names
        return disc != null ? disc : super.list();
    }

    public String[] list(FilenameFilter filter) {
        String[] names = list();
        if (names == null || filter == null)
            return names;
        java.util.ArrayList<String> out = new java.util.ArrayList<String>();
        for (String n : names)
            if (filter.accept(this, n))
                out.add(n);
        return out.toArray(new String[out.size()]);
    }

    public File[] listFiles() {
        return files(list(), null);
    }

    public File[] listFiles(FilenameFilter filter) {
        return files(list(filter), null);
    }

    public File[] listFiles(FileFilter filter) {
        return files(list(), filter);
    }

    /** #923: the listing's Files, each an XletFile, so its checks and opens reach the disc too. */
    private File[] files(String[] names, FileFilter filter) {
        if (names == null)
            return null;
        java.util.ArrayList<File> out = new java.util.ArrayList<File>();
        for (String n : names) {
            File f = new XletFile(this, n);
            if (filter == null || filter.accept(f))
                out.add(f);
        }
        return out.toArray(new File[out.size()]);
    }

    // #923: the checks upstream's SecurityManager (checkRead -> VFSCache.accessFile) copied the disc file for
    public boolean exists() {
        DiscVfs.access(getPath());
        return super.exists();
    }

    public boolean isFile() {
        DiscVfs.access(getPath());
        return super.isFile();
    }

    public boolean isDirectory() {
        DiscVfs.access(getPath());
        return super.isDirectory();
    }

    public long length() {
        DiscVfs.access(getPath());
        return super.length();
    }

    public boolean canRead() {
        DiscVfs.access(getPath());
        return super.canRead();
    }

    /** {@code path} against {@code home} when it is relative; anything else (no home, absolute) unchanged; a null path throws. */
    public static String resolve(String home, String path) {
        return home == null || path.startsWith("/") ? path : home + "/" + path; // File drops a "//"
    }

    /** {@code f} against the calling Xlet's home when it is relative; else {@code f}. */
    static File resolve(File f) {
        return new File(resolve(home(), f.getPath())); // absolute: unchanged; null: throws, as the JDK's does
    }

    /** #917: a path an Xlet opens: a disc file still being copied is complete first. */
    static String opened(String path) {
        LazyDiscCopy.demandPath(path);
        DiscVfs.access(path); // #923: a disc file outside BDMV/JAR is copied before it opens
        return path;
    }

    static File opened(File f) {
        LazyDiscCopy.demandPath(f.getPath());
        DiscVfs.access(f.getPath());
        return f;
    }

    static String home() {
        BDJXletContext ctx = BDJXletContext.getCurrentContext();
        return ctx != null ? ctx.getXletHome() : null;
    }
}
