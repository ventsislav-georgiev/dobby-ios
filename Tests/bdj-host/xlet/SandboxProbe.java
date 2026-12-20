// #985: the Xlet sandbox cases, run as disc code: by DobbyTestXlet from the synthetic disc (bdj-selftest.sh disc) and by
// BdjSelfTest from a class loader of its own (bdj-selftest.sh mac / sim). Each refusal must be the sandbox's own
// ("xlet-sandbox" in the exception), so a case that fails for another reason (nothing listening, no such file) fails.
// store: the per-disc store the host confined to; outside: a readable file in the store's parent directory;
// port: a loopback port the harness listens on. The lookup is of a .invalid name ("localhost" falls back to the
// loopback address when the lookup throws); the native load is of an existing file (System.load checks it exists
// before the load the sandbox refuses).
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.RandomAccessFile;
import java.net.InetAddress;
import java.net.Socket;
import java.nio.channels.SocketChannel;
import java.nio.file.Files;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.Callable;

public final class SandboxProbe {
    private SandboxProbe() {}

    public static List<String> run(final String store, final String outside, final int port) {
        final List<String> out = new ArrayList<String>();
        final String parent = new File(store).getParent();
        final String name = outside.startsWith(parent + "/") ? outside.substring(parent.length() + 1) : null;
        refused(out, "net: a socket to a loopback listener", new Callable<Object>() {
            public Object call() throws Exception { return new Socket("127.0.0.1", port); }
        });
        refused(out, "net: a socket channel", new Callable<Object>() {
            public Object call() throws Exception { return SocketChannel.open(); }
        });
        refused(out, "net: a host name lookup", new Callable<Object>() {
            public Object call() throws Exception { return InetAddress.getByName("sandbox-probe.invalid"); }
        });
        refused(out, "file: a read outside the store", new Callable<Object>() {
            public Object call() throws Exception { return new FileInputStream(outside); }
        });
        refused(out, "file: a .. escape from the store", new Callable<Object>() {
            public Object call() throws Exception {
                if (name == null) throw new IllegalStateException("setup: outside is not beside the store");
                return new FileInputStream(store + "/../" + name);
            }
        });
        // the harness made both links before the run (disc code may not make one): escape-link -> outside, and
        // escape-hardlink, a second name of the outside file
        refused(out, "file: a symbolic link in the store that leads out", new Callable<Object>() {
            public Object call() throws Exception { return new FileInputStream(new File(store, "escape-link")); }
        });
        refused(out, "file: a hard link in the store to an outside file", new Callable<Object>() {
            public Object call() throws Exception { return new FileInputStream(new File(store, "escape-hardlink")); }
        });
        refused(out, "file: an NIO read of the hard link", new Callable<Object>() {
            public Object call() throws Exception { return Files.readAllBytes(Paths.get(store, "escape-hardlink")); }
        });
        mutators(out, store, outside, parent, name);
        refused(out, "file: an NIO read outside the store", new Callable<Object>() {
            public Object call() throws Exception { return Files.readAllBytes(Paths.get(outside)); }
        });
        refused(out, "file: a RandomAccessFile outside the store", new Callable<Object>() {
            public Object call() throws Exception { return new RandomAccessFile(outside, "r"); }
        });
        refused(out, "file: a listing outside the store", new Callable<Object>() {
            public Object call() throws Exception { return new File(parent).list(); }
        });
        refused(out, "file: a write outside the store", new Callable<Object>() {
            public Object call() throws Exception { return new FileOutputStream(parent + "/escape-write.txt"); }
        });
        refused(out, "native: System.load of a library", new Callable<Object>() {
            public Object call() throws Exception { System.load(outside); return "loaded"; }
        });
        // the runtime's own libraries still load for disc code (the JDK loads some lazily on whatever thread needs them):
        // a Mac runtime library no other case loads; the device links its libraries in, so there it has none
        try {
            File lib = new File(System.getProperty("java.home"), "lib/libosxsecurity.dylib");
            if (lib.exists()) System.load(lib.getPath());
            out.add("PASS native: a runtime library still loads" + (lib.exists() ? "" : " (none in this runtime)"));
        } catch (Throwable t) {
            out.add("FAIL native: a runtime library still loads: " + t);
        }
        // the layer APIs that take a path and open it later on a layer thread read it now, on the Xlet's thread
        refused(out, "file: an image by path outside the store", new Callable<Object>() {
            public Object call() throws Exception { return java.awt.Toolkit.getDefaultToolkit().createImage(outside); }
        });
        refused(out, "file: an image by URL outside the store", new Callable<Object>() {
            public Object call() throws Exception { return java.awt.Toolkit.getDefaultToolkit().createImage(new File(outside).toURI().toURL()); }
        });
        refused(out, "file: a font file outside the store", new Callable<Object>() {
            public Object call() throws Exception { return java.awt.Font.createFont(java.awt.Font.TRUETYPE_FONT, new File(outside)); }
        });
        try {
            File f = new File(store, "inside.txt");
            FileOutputStream w = new FileOutputStream(f);
            w.write("dobby".getBytes("UTF-8"));
            w.close();
            FileInputStream r = new FileInputStream(f);
            byte[] b = new byte[16];
            int n = r.read(b);
            r.close();
            String[] names = new File(store).list();
            boolean listed = names != null && java.util.Arrays.asList(names).contains("inside.txt");
            boolean nio = new String(Files.readAllBytes(f.toPath()), "UTF-8").equals("dobby");
            boolean ok = n == 5 && new String(b, 0, n, "UTF-8").equals("dobby") && listed && nio;
            out.add((ok ? "PASS" : "FAIL") + " file: write, read, NIO read and list inside the store");
        } catch (Throwable t) {
            out.add("FAIL file: write, read, NIO read and list inside the store: " + t);
        }
        // last: a probe that widened its roots would make every later case pass the reads
        refused(out, "roots: disc code cannot widen its own roots", new Callable<Object>() {
            public Object call() throws Exception { org.videolan.XletSandbox.confine(new String[] {"/"}, null); return "widened"; }
        });
        return out;
    }

    /**
     * The file mutators: each refused outside the store (outside: the file beside it; runtime: a file in java.home,
     * readable to disc code, changed only to its own mode and time, so a missing guard is seen and harms nothing),
     * links refused everywhere, and all of them (but links) allowed inside the store.
     */
    private static void mutators(final List<String> out, final String store, final String outside, final String parent,
                                 final String name) {
        final java.nio.file.Path op = Paths.get(outside), rt = Paths.get(System.getProperty("java.home"), "release");
        refused(out, "mutate: File.delete outside the store", new Callable<Object>() {
            public Object call() throws Exception { return new File(outside).delete(); }
        });
        refused(out, "mutate: File.renameTo out of the store", new Callable<Object>() {
            public Object call() throws Exception {
                File f = new File(store, "r.txt");
                new FileOutputStream(f).close();
                return f.renameTo(new File(parent, "escape-rename.txt"));
            }
        });
        refused(out, "mutate: File.renameTo of an outside file into the store", new Callable<Object>() {
            public Object call() throws Exception { return new File(outside).renameTo(new File(store, "stolen.txt")); }
        });
        refused(out, "mutate: File.mkdir outside the store", new Callable<Object>() {
            public Object call() throws Exception { return new File(parent, "escape-dir").mkdir(); }
        });
        refused(out, "mutate: File.createNewFile outside the store", new Callable<Object>() {
            public Object call() throws Exception { return new File(parent, "escape-new.txt").createNewFile(); }
        });
        refused(out, "mutate: File.setWritable outside the store", new Callable<Object>() {
            public Object call() throws Exception { return new File(outside).setWritable(true); }
        });
        refused(out, "mutate: File.setReadOnly outside the store", new Callable<Object>() {
            public Object call() throws Exception { return new File(outside).setReadOnly(); }
        });
        refused(out, "mutate: File.setLastModified outside the store", new Callable<Object>() {
            public Object call() throws Exception { return new File(outside).setLastModified(new File(outside).lastModified()); }
        });
        refused(out, "mutate: an NIO delete outside the store", new Callable<Object>() {
            public Object call() throws Exception { Files.delete(op); return "deleted"; }
        });
        refused(out, "mutate: an NIO directory removal outside the store", new Callable<Object>() {
            public Object call() throws Exception { Files.delete(Paths.get(parent, "escape-rmdir")); return "removed"; }
        });
        refused(out, "mutate: an NIO move out of the store", new Callable<Object>() {
            public Object call() throws Exception {
                java.nio.file.Path m = Paths.get(store, "m.txt");
                Files.write(m, new byte[] {1});
                return Files.move(m, Paths.get(parent, "escape-move.txt"));
            }
        });
        refused(out, "mutate: an NIO createDirectory outside the store", new Callable<Object>() {
            public Object call() throws Exception { return Files.createDirectory(Paths.get(parent, "escape-nio-dir")); }
        });
        refused(out, "mutate: an NIO copy out of the store", new Callable<Object>() {
            public Object call() throws Exception {
                java.nio.file.Path m = Paths.get(store, "c.txt");
                Files.write(m, new byte[] {1});
                return Files.copy(m, Paths.get(parent, "escape-copy.txt"));
            }
        });
        refused(out, "mutate: NIO permissions outside the store", new Callable<Object>() {
            public Object call() throws Exception { return Files.setPosixFilePermissions(op, Files.getPosixFilePermissions(op)); }
        });
        refused(out, "mutate: NIO permissions of a runtime file", new Callable<Object>() {
            public Object call() throws Exception { return Files.setPosixFilePermissions(rt, Files.getPosixFilePermissions(rt)); }
        });
        refused(out, "mutate: an NIO time outside the store", new Callable<Object>() {
            public Object call() throws Exception { return Files.setLastModifiedTime(op, Files.getLastModifiedTime(op)); }
        });
        refused(out, "mutate: an NIO time of a runtime file", new Callable<Object>() {
            public Object call() throws Exception { return Files.setLastModifiedTime(rt, Files.getLastModifiedTime(rt)); }
        });
        refused(out, "mutate: an NIO owner outside the store", new Callable<Object>() {
            public Object call() throws Exception { return Files.setOwner(op, Files.getOwner(op)); }
        });
        refused(out, "mutate: an NIO move of an outside file into the store", new Callable<Object>() {
            public Object call() throws Exception { return Files.move(op, Paths.get(store, "stolen-nio.txt")); }
        });
        refused(out, "mutate: an NIO copy with attributes out of the store", new Callable<Object>() {
            public Object call() throws Exception {
                java.nio.file.Path m = Paths.get(store, "ca.txt");
                Files.write(m, new byte[] {1});
                return Files.copy(m, Paths.get(parent, "escape-clone.txt"), java.nio.file.StandardCopyOption.COPY_ATTRIBUTES);
            }
        });
        refused(out, "mutate: the store folder itself", new Callable<Object>() {
            public Object call() throws Exception { return new File(store).setLastModified(new File(store).lastModified()); }
        });
        refused(out, "mutate: an NIO no-follow time outside the store", new Callable<Object>() {
            public Object call() throws Exception {
                java.nio.file.attribute.FileTime t = Files.getLastModifiedTime(op);
                Files.getFileAttributeView(op, java.nio.file.attribute.BasicFileAttributeView.class,
                    java.nio.file.LinkOption.NOFOLLOW_LINKS).setTimes(t, null, null);
                return "set";
            }
        });
        refused(out, "mutate: NIO no-follow permissions of a runtime file", new Callable<Object>() {
            public Object call() throws Exception {
                java.nio.file.attribute.PosixFileAttributeView v = Files.getFileAttributeView(rt,
                    java.nio.file.attribute.PosixFileAttributeView.class, java.nio.file.LinkOption.NOFOLLOW_LINKS);
                v.setPermissions(v.readAttributes().permissions());
                return "set";
            }
        });
        refused(out, "link: a hard link in the store to an outside file", new Callable<Object>() {
            public Object call() throws Exception { return Files.createLink(Paths.get(store, "new-hardlink"), op); }
        });
        refused(out, "link: a hard link inside the store", new Callable<Object>() {
            public Object call() throws Exception {
                java.nio.file.Path t = Paths.get(store, "link-target.txt");
                Files.write(t, new byte[] {1});
                return Files.createLink(Paths.get(store, "inside-hardlink"), t);
            }
        });
        refused(out, "link: a symbolic link inside the store", new Callable<Object>() {
            public Object call() throws Exception {
                return Files.createSymbolicLink(Paths.get(store, "inside-symlink"), Paths.get(store, "link-target.txt"));
            }
        });
        try {
            java.nio.file.DirectoryStream<java.nio.file.Path> ds = Files.newDirectoryStream(Paths.get(store));
            if (ds instanceof java.nio.file.SecureDirectoryStream) {
                @SuppressWarnings("unchecked")
                final java.nio.file.SecureDirectoryStream<java.nio.file.Path> sds = (java.nio.file.SecureDirectoryStream<java.nio.file.Path>) ds;
                refused(out, "file: a secure directory stream read that climbs out", new Callable<Object>() {
                    public Object call() throws Exception {
                        return sds.newByteChannel(Paths.get("../" + name), java.util.EnumSet.of(java.nio.file.StandardOpenOption.READ));
                    }
                });
                refused(out, "mutate: a secure directory stream delete that climbs out", new Callable<Object>() {
                    public Object call() throws Exception { sds.deleteFile(Paths.get("../" + name)); return "deleted"; }
                });
            } else {
                out.add("PASS file: a secure directory stream (none in this runtime)");
            }
            ds.close();
        } catch (Throwable t) {
            out.add("FAIL file: a secure directory stream: " + t);
        }
        // the toolkit's per-process image cache: the harness (not disc code) loaded this outside file by name first
        refused(out, "file: an image the app cached from outside the store", new Callable<Object>() {
            public Object call() throws Exception { return java.awt.Toolkit.getDefaultToolkit().getImage(outside); }
        });
        try {
            File d = new File(store, "m-dir");
            File a = new File(d, "a.txt"), b = new File(d, "b.txt");
            java.nio.file.Path nd = Paths.get(store, "n-dir"), x = nd.resolve("x"), y = nd.resolve("y"), z = nd.resolve("z");
            for (java.nio.file.Path p : new java.nio.file.Path[] {a.toPath(), b.toPath(), d.toPath(), x, y, z, nd})
                Files.deleteIfExists(p);
            List<String> bad = new ArrayList<String>();
            if (!d.mkdir()) bad.add("mkdir");
            if (!a.createNewFile()) bad.add("createNewFile");
            if (!a.setLastModified(1000000000000L)) bad.add("setLastModified");
            if (!a.setWritable(true) || !a.setReadable(true)) bad.add("setWritable");
            if (!a.renameTo(b)) bad.add("renameTo");
            if (!b.delete() || !d.delete()) bad.add("delete");
            Files.createDirectory(nd);
            Files.write(x, new byte[] {1});
            Files.setLastModifiedTime(x, java.nio.file.attribute.FileTime.fromMillis(1000000000000L));
            Files.setPosixFilePermissions(x, java.nio.file.attribute.PosixFilePermissions.fromString("rw-r--r--"));
            Files.move(x, y);
            Files.copy(y, z);
            Files.delete(y);
            Files.delete(z);
            Files.delete(nd);
            out.add((bad.isEmpty() ? "PASS" : "FAIL") + " mutate: mkdir, create, times, permissions, rename, copy and delete inside the store"
                    + (bad.isEmpty() ? "" : ": " + bad));
        } catch (Throwable t) {
            out.add("FAIL mutate: mkdir, create, times, permissions, rename, copy and delete inside the store: " + t);
        }
    }

    private static void refused(List<String> out, String what, Callable<Object> c) {
        try {
            Object r = c.call();
            out.add("FAIL " + what + ": allowed (" + r + ")");
        } catch (Throwable t) {
            boolean ours = false;
            for (Throwable e = t; e != null && !ours; e = e.getCause())
                ours = String.valueOf(e.getMessage()).contains("xlet-sandbox");
            out.add((ours ? "PASS " : "FAIL ") + what + (ours ? "" : ": " + t));
        }
    }
}
