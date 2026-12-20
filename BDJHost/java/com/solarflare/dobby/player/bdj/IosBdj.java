package com.solarflare.dobby.player.bdj;

import java.io.File;
import java.util.Locale;
import java.util.function.BiFunction;

/**
 * #983: the BD-J layer's host hooks on iOS, what the Android build's HostBdj.prepare does on the desktop harness: the
 * layer is patched into java.base, so the loader libbluray gets is the system one (array-aware), and the layer's image
 * and font paths (org.videolan.ArtImages, ArtFonts) go to HostMedia (ImageIO, CoreText). P5 hands {@link #prepare()}'s
 * loader to libbluray (bd_set_bdj_host_vm) before a BD-J title starts.
 */
public final class IosBdj {
    static final String AWT_PROBE = "java.awt.Component";
    private static final String[] FAMILIES = {"Helvetica", "Times New Roman", "Courier"};

    private IosBdj() {}

    /** Installs the image and font hooks once and returns the loader for libbluray's FindClass. */
    public static synchronized ClassLoader prepare() throws Exception {
        ClassLoader l = ClassLoader.getSystemClassLoader();
        Class<?> awt = Class.forName(AWT_PROBE, false, l);
        if (!"java.base".equals(awt.getModule().getName())) throw new IllegalStateException("awt-not-in-layer");
        Class.forName("org.videolan.ArtFonts", true, l).getField("backend").set(null, new Fonts());
        BiFunction<byte[], int[], int[]> images = (data, wh) -> data == null || data.length == 0 ? null : HostMedia.decode(data, wh);
        Class.forName("org.videolan.ArtImages", true, l).getField("decoder").set(null, images);
        return new ArrayAwareLoader(l);
    }

    /** BdjFonts.family: the disc's font name to a system family index (0 sans, 1 serif, 2 mono). */
    static int family(String name) {
        String n = name == null ? "" : new File(name).getName().toLowerCase(Locale.ROOT);
        if (n.contains("typewriter") || n.contains("mono") || n.contains("courier") || n.contains("dialoginput")) return 2;
        if (n.contains("bright") || n.contains("times") || (n.contains("serif") && !n.contains("sans"))) return 1;
        return 0;
    }

    static boolean discFont(String path) {
        if (path == null) return false;
        String n = new File(path).getName().toLowerCase(Locale.ROOT);
        return !n.startsWith("lucida") && new File(path).isFile();
    }

    /** libbluray's bdj_find_class asks for array descriptors too ("[Ljava/lang/String;"); HotSpot's loadClass does not answer those. */
    static final class ArrayAwareLoader extends ClassLoader {
        ArrayAwareLoader(ClassLoader parent) {
            super(parent);
        }

        @Override
        protected Class<?> loadClass(String name, boolean resolve) throws ClassNotFoundException {
            if (name.startsWith("[")) return Class.forName(name, false, getParent());
            return super.loadClass(name, resolve);
        }
    }

    /** org.videolan.ArtFonts' backend: (op, args) -> result, on CoreText. */
    static final class Fonts implements BiFunction<String, Object[], Object> {
        @Override
        public Object apply(String op, Object[] a) {
            try {
                switch (op) {
                    case "family": {
                        String path = (String) a[0];
                        if (!discFont(path)) return null;
                        String n = new File(path).getName();
                        int dot = n.lastIndexOf('.');
                        return new String[] {dot > 0 ? n.substring(0, dot) : n, "PLAIN"};
                    }
                    case "load": {
                        String name = (String) a[0];
                        long f = HostMedia.fontLoad(discFont(name) ? name : null, FAMILIES[family(name)], (Integer) a[1], (Integer) a[2]);
                        return f != 0 ? Long.valueOf(f) : null;
                    }
                    case "metrics": return HostMedia.fontMetrics((Long) a[0]);
                    case "width": return HostMedia.fontWidth((Long) a[0], (String) a[1]);
                    case "render": return HostMedia.fontRender((Long) a[0], (String) a[1]);
                    default: return null;
                }
            } catch (RuntimeException e) {
                return null;
            }
        }
    }
}
