package org.videolan;

import java.util.function.BiFunction;

/**
 * #817 (patches/0003): the Android host's way into BDJClassLoader. ART's URLClassLoader cannot define classes
 * from class files, so the host sets {@link #definer} before Libbluray.init: it dexes the loader's Xlet jars
 * (D8 on device) and returns the class defined from that dex, or null. Unset (the host JVM run), BDJClassLoader
 * behaves exactly as upstream.
 */
public final class ArtXletHook {
    /** (BDJClassLoader, binary class name) -> the class defined from the Xlet's dex, or null for not found. */
    public static volatile BiFunction<ClassLoader, String, Class<?>> definer;

    private ArtXletHook() {}

    /** Parent of every BDJClassLoader: the loader that holds the layer on ART, upstream's system loader otherwise. */
    static ClassLoader parent() {
        return definer != null ? ArtXletHook.class.getClassLoader() : ClassLoader.getSystemClassLoader();
    }
}
