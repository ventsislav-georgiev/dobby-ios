package org.videolan;

import java.io.File;
import java.io.FileDescriptor;
import java.io.FileInputStream;
import java.io.FileNotFoundException;

/** #922: what an Xlet's {@code new java.io.FileInputStream(...)} allocates: a relative name opens in its home. */
public class XletFileInputStream extends FileInputStream {
    public XletFileInputStream(String name) throws FileNotFoundException {
        super(XletFile.opened(XletFile.resolve(XletFile.home(), name)));
    }

    public XletFileInputStream(File file) throws FileNotFoundException {
        super(XletFile.opened(XletFile.resolve(file)));
    }

    public XletFileInputStream(FileDescriptor fd) {
        super(fd);
    }
}
