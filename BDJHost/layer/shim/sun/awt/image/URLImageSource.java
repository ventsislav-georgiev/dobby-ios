package sun.awt.image;
public class URLImageSource extends InputStreamImageSource {
    private final java.net.URL url;
    public URLImageSource(java.net.URL u) { url = u; }
    public URLImageSource(String href) throws java.net.MalformedURLException { this(new java.net.URL(href)); }
    protected java.io.InputStream openStream() throws java.io.IOException { return url.openStream(); }
}
