package sun.awt.image;
public class ByteArrayImageSource extends InputStreamImageSource {
    private final byte[] data; private final int off, len;
    public ByteArrayImageSource(byte[] data) { this(data, 0, data.length); }
    public ByteArrayImageSource(byte[] data, int off, int len) { this.data = data; this.off = off; this.len = len; }
    protected java.io.InputStream openStream() { return new java.io.ByteArrayInputStream(data, off, len); }
}
