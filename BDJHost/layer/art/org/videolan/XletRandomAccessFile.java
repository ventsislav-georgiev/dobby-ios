package org.videolan;

import java.io.File;
import java.io.FileNotFoundException;
import java.io.RandomAccessFile;

/** #922: what an Xlet's {@code new java.io.RandomAccessFile(...)} allocates: a relative name opens in its home. */
public class XletRandomAccessFile extends RandomAccessFile {
    public XletRandomAccessFile(String name, String mode) throws FileNotFoundException {
        super(XletFile.opened(XletFile.resolve(XletFile.home(), name)), mode);
    }

    public XletRandomAccessFile(File file, String mode) throws FileNotFoundException {
        super(XletFile.opened(XletFile.resolve(file)), mode);
    }
}
