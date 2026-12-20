package org.videolan;

import java.io.File;
import java.io.FileDescriptor;
import java.io.FileNotFoundException;
import java.io.FileReader;

/** #922: what an Xlet's {@code new java.io.FileReader(...)} allocates: a relative name opens in its home. */
public class XletFileReader extends FileReader {
    public XletFileReader(String name) throws FileNotFoundException {
        super(XletFile.opened(XletFile.resolve(XletFile.home(), name)));
    }

    public XletFileReader(File file) throws FileNotFoundException {
        super(XletFile.opened(XletFile.resolve(file)));
    }

    public XletFileReader(FileDescriptor fd) {
        super(fd);
    }
}
