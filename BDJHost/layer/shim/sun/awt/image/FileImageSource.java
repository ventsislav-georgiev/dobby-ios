package sun.awt.image;
public class FileImageSource extends InputStreamImageSource {
    private final String path;
    public FileImageSource(String filename) { path = filename; }
    protected java.io.InputStream openStream() throws java.io.IOException { return new java.io.FileInputStream(path); }
}
