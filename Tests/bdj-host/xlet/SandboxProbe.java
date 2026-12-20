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
        refused(out, "file: a symbolic link in the store that leads out", new Callable<Object>() {
            public Object call() throws Exception {
                File link = new File(store, "escape-link");
                Files.deleteIfExists(link.toPath());
                Files.createSymbolicLink(link.toPath(), Paths.get(outside));
                return new FileInputStream(link);
            }
        });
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
