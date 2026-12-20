import com.solarflare.dobby.player.bdj.IosBdj;
import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.util.function.BiFunction;
import java.util.zip.CRC32;
import java.util.zip.Deflater;

/**
 * #983: the iOS equivalent of the Android build's disc harness self-test (scripts/disc-host.sh --self-test, its BD-J
 * part): the layer in java.base, the loader libbluray gets, the image and font hooks on ImageIO and CoreText, then one
 * frame drawn through the layer's own java.awt into an ARGB buffer. BDJHost/native/bdj_host.c's test main calls
 * {@link #run()} in a VM it created in-process; a non-zero result is the number of failed checks.
 */
public final class BdjSelfTest {
    private static int fails, passes;

    private static void check(boolean ok, String what) {
        System.out.println((ok ? "PASS " : "FAIL ") + what);
        if (ok) passes++; else fails++;
    }

    /** A 2x1 RGBA PNG: (255,127,0,128) then fully transparent. */
    static byte[] png() throws Exception {
        ByteArrayOutputStream o = new ByteArrayOutputStream();
        o.write(new byte[] {(byte) 0x89, 'P', 'N', 'G', 13, 10, 26, 10});
        chunk(o, "IHDR", ByteBuffer.allocate(13).putInt(2).putInt(1).put((byte) 8).put((byte) 6).put((byte) 0).put((byte) 0).put((byte) 0).array());
        Deflater d = new Deflater();
        d.setInput(new byte[] {0, (byte) 255, 127, 0, (byte) 128, 0, 0, 0, 0});
        d.finish();
        byte[] z = new byte[64];
        int n = d.deflate(z);
        chunk(o, "IDAT", java.util.Arrays.copyOf(z, n));
        chunk(o, "IEND", new byte[0]);
        return o.toByteArray();
    }

    private static void chunk(ByteArrayOutputStream o, String type, byte[] data) throws Exception {
        byte[] t = type.getBytes("US-ASCII");
        o.write(ByteBuffer.allocate(4).putInt(data.length).array());
        o.write(t);
        o.write(data);
        CRC32 c = new CRC32();
        c.update(t);
        c.update(data);
        o.write(ByteBuffer.allocate(4).putInt((int) c.getValue()).array());
    }

    /**
     * #985: the sandbox cases (xlet/SandboxProbe) as disc code: the probe is defined by a loader of its own, as an
     * Xlet's classes are. Scratch: <run dir>/sandbox/{store/, outside.txt}; selftest_main.c listens on dobby.test.port.
     */
    @SuppressWarnings("unchecked")
    static void sandbox() throws Exception {
        java.net.URL jar = BdjSelfTest.class.getProtectionDomain().getCodeSource().getLocation();
        java.io.File bdj = new java.io.File(jar.toURI()).getParentFile();
        java.io.File scratch = new java.io.File(bdj.getParentFile(), "sandbox"), store = new java.io.File(scratch, "store");
        store.mkdirs();
        java.io.File outside = new java.io.File(scratch, "outside.txt");
        java.nio.file.Files.write(outside.toPath(), "outside".getBytes("UTF-8"));
        // links made before the run, as disc code may not make one: a symbolic link and a hard link to the outside file
        java.nio.file.Path sl = new java.io.File(store, "escape-link").toPath(), hl = new java.io.File(store, "escape-hardlink").toPath();
        new java.io.File(scratch, "escape-rmdir").mkdirs(); // a directory beside the store, for the removal case
        java.nio.file.Files.deleteIfExists(sl);
        java.nio.file.Files.deleteIfExists(hl);
        java.nio.file.Files.createSymbolicLink(sl, outside.toPath());
        java.nio.file.Files.createLink(hl, outside.toPath());
        // the app loads the outside file into the toolkit's per-process image cache first: disc code must not get it
        check(java.awt.Toolkit.getDefaultToolkit().getImage(outside.getPath()) != null, "sandbox: the host caches an image");
        org.videolan.XletSandbox.confine(new String[] {store.getPath()}, new String[] {bdj.getPath()});
        int port = Integer.parseInt(System.getProperty("dobby.test.port", "0"));
        check(port > 0, "sandbox: the harness listens on a loopback port");
        try (java.net.URLClassLoader foreign = new java.net.URLClassLoader(new java.net.URL[] {jar}, null)) {
            Class<?> probe = Class.forName("SandboxProbe", true, foreign);
            check(probe.getClassLoader() == foreign, "sandbox: the probe is foreign code");
            java.util.List<String> lines = (java.util.List<String>) probe.getMethod("run", String.class, String.class, int.class)
                .invoke(null, store.getPath(), outside.getPath(), port);
            for (String s : lines) check(s.startsWith("PASS "), s.substring(5));
        }
        // the start-time audit (bdj_sandbox.c): with nothing hooked, the runtime's file mutators must fail it
        java.lang.reflect.Method audit = org.videolan.XletSandbox.class.getDeclaredMethod("audit", String[].class);
        audit.setAccessible(true);
        Throwable refusal = null;
        try { audit.invoke(null, (Object) new String[0]); } catch (java.lang.reflect.InvocationTargetException e) { refusal = e.getCause(); }
        check(refusal instanceof IllegalStateException && String.valueOf(refusal.getMessage()).contains("unhooked file native"),
              "sandbox: the audit refuses a runtime whose file mutators are not hooked" + (refusal == null ? "" : " (" + refusal + ")"));
        // the thread-group rule: JDK-only code (no disc frame on the stack) on a thread in an Xlet's group is disc code
        java.lang.reflect.Constructor<?> k = Class.forName("org.videolan.BDJThreadGroup")
            .getDeclaredConstructor(String.class, Class.forName("org.videolan.BDJXletContext"));
        k.setAccessible(true);
        final Throwable[] got = new Throwable[1];
        final java.io.File out = outside;
        Thread t = new Thread((ThreadGroup) k.newInstance("sandbox-probe", null), () -> {
            try { new java.io.FileInputStream(out).close(); } catch (Throwable e) { got[0] = e; }
        });
        t.start();
        t.join();
        check(got[0] != null && String.valueOf(got[0].getMessage()).contains("xlet-sandbox"),
              "sandbox: a read on a thread in an Xlet's thread group" + (got[0] == null ? "" : " (" + got[0] + ")"));
        check(new String(java.nio.file.Files.readAllBytes(outside.toPath()), "UTF-8").equals("outside"),
              "sandbox: the host itself still reads outside the store");
    }

    @SuppressWarnings("unchecked")
    public static int run() throws Exception {
        long t0 = System.nanoTime();
        ClassLoader l = IosBdj.prepare();
        check(Class.forName("java.awt.Component", false, l).getModule().getName().equals("java.base"), "bdj: the layer's java.awt is in java.base");
        boolean arrays;
        try {
            arrays = l.loadClass("[Ljava.lang.String;") == String[].class;
        } catch (ClassNotFoundException e) {
            arrays = false;
        }
        check(arrays, "bdj: the loader libbluray gets answers array names (bdjo.c String[])");

        BiFunction<byte[], int[], int[]> dec = (BiFunction<byte[], int[], int[]>) Class.forName("org.videolan.ArtImages", true, l).getField("decoder").get(null);
        int[] wh = new int[2];
        int[] argb = dec.apply(png(), wh);
        check(argb != null && wh[0] == 2 && wh[1] == 1 && (argb[0] & 0xffff00ff) == 0x80ff0000 && Math.abs(((argb[0] >> 8) & 0xff) - 127) <= 2 && argb[1] == 0,
                "bdj: ImageIO decodes the PNG to straight ARGB " + (argb == null ? "null" : Integer.toHexString(argb[0])));
        check(dec.apply(new byte[] {1, 2, 3, 4}, new int[2]) == null, "bdj: ImageIO refuses bytes that are no image");

        BiFunction<String, Object[], Object> fonts = (BiFunction<String, Object[], Object>) Class.forName("org.videolan.ArtFonts", true, l).getField("backend").get(null);
        Object face = fonts.apply("load", new Object[] {"Lucida Sans", 0, 32});
        int[] m = (int[]) fonts.apply("metrics", new Object[] {face});
        int[] mask = (int[]) fonts.apply("render", new Object[] {face, "Menu"});
        int w = (Integer) fonts.apply("width", new Object[] {face, "Menu"});
        check(face != null && m[0] > 0 && m[1] > 0 && m[3] > 0 && w > 0, "bdj: CoreText face, metrics and width");
        check(mask != null && mask[0] >= w && mask[3] > 0 && mask[3] < mask[1], "bdj: CoreText renders a text mask");
        Object bold = fonts.apply("load", new Object[] {"Lucida Sans", 1, 32});
        check(bold != null && (Integer) fonts.apply("width", new Object[] {bold, "Menu"}) >= w, "bdj: CoreText bold face");

        // one frame through the layer's own java.awt (DVB image, BDGraphics, ArtFonts text) into an ARGB buffer
        check(org.videolan.GUIManager.createInstance() != null, "frame: the layer's root window (GUIManager, as BDJLoader makes it for a title)");
        org.dvb.ui.DVBBufferedImage img = new org.dvb.ui.DVBBufferedImage(160, 48); // what disc Xlets draw into
        java.awt.Graphics g = img.getGraphics();
        g.setColor(new java.awt.Color(0, 0, 128));
        g.fillRect(0, 0, 160, 48);
        g.setColor(java.awt.Color.white);
        g.setFont(new java.awt.Font("SansSerif", java.awt.Font.PLAIN, 28));
        g.drawString("Menu", 8, 36);
        g.dispose();
        int[] frame = new int[160 * 48];
        img.getRGB(0, 0, 160, 48, frame, 0, 160);
        int text = 0;
        for (int p : frame) if ((p & 0xff) > 200 && ((p >> 16) & 0xff) > 200) text++;
        check((frame[0] & 0xffffffff) == 0xff000080, "frame: background fill in ARGB " + Integer.toHexString(frame[0]));
        check(text > 40 && text < 160 * 48 / 2, "frame: text pixels drawn through ArtFonts (" + text + ")");

        sandbox();
        System.out.println("bdj-selftest: " + passes + " passed, " + fails + " failed, " + (System.nanoTime() - t0) / 1_000_000 + " ms");
        return fails;
    }
}
