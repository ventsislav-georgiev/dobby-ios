/*
 * #823 (Shield run 7): a one-line trace of the layer API calls Xlet code makes (patches/0010 and the shim's EventQueue).
 * Off unless the host sets the sink: every call site reads the volatile field first, so no string is built when off.
 * The host's sink caps the line count (the app's player/bdj/BdjTrace).
 */
package org.videolan;

import java.util.function.Consumer;

public final class ArtTrace {
    public static volatile Consumer<String> sink;

    private ArtTrace() {}

    public static void t(String line) {
        Consumer<String> s = sink;
        if (s == null)
            return;
        try {
            s.accept(line);
        } catch (Throwable e) {
            /* a trace must never change what the Xlet sees */
        }
    }

    /* register access: only from Xlet threads, the layer's own polling would use up the cap */
    public static void reg(String op, int num, int value) {
        if (sink != null && BDJXletContext.getCurrentContext() != null)
            t(op + " " + num + " = " + value + " (0x" + Integer.toHexString(value) + ")");
    }

    /* a class's simple name only: never a disc's package */
    public static String cls(Object o) {
        if (o == null)
            return "null";
        String n = o.getClass().getName();
        return n.substring(n.lastIndexOf('.') + 1);
    }
}
