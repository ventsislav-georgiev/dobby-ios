# Changes to libbluray 1.5.0 for the ART build

The libbluray tree is not copied here. `run.sh` copies `src/libbluray/bdj/java` and `java-j2me` from the
checksum-verified source tree into the work dir, then applies the changes below.

## Patches (`patch -p1`, relative to `src/libbluray/bdj`)

- `0001-j2me-BDToolkit-sync.patch`: `java-j2me/java/awt/BDToolkit.sync()` calls
  `BDGraphicsDevice.getWindow()`, which does not exist in 1.5.0, so the j2me variant fails to compile.
  The patch does what `java-j2se/java/awt/BDToolkit.java` does: `GUIManager.getInstance().sync()`.
- `0002-Libbluray-skip-SecurityManager-on-ART.patch`: `Libbluray.init()` throws
  `SecurityException("Failed initializing SecurityManager")` when `System.setSecurityManager` fails.
  Its Java >= 18 fallback reflects into `System.implSetSecurityManager`, a JDK internal. With the
  property `org.videolan.bdj.nosecuritymanager=true` the patch skips the call. On ART the sandbox is
  the separate `:bdj` process (phase 3).

## Exclusions and replacements

- `java/java/io/*` and `java-j2me/java/io/*` are excluded. They subclass the JDK/CDC-internal
  `java.io.FileSystem` and override `java.io.FileInputStream`, and `BDFileSystem.init` reflects into
  `java.io.File.fs`. On ART the boot class path owns `java.io`, so app-loaded overrides would never be
  used. `../art/java/io/BDFileSystem.java` keeps the static API that the rest of the layer calls
  (`nativeList`, `nativeFileExists`, `setBooted`, `isAbsolutePath`, `init`). It does no java.io.File
  hooking: relative-path redirection into the Xlet home moves to the loader/VFS in phase 2.
- Picked from `java-j2se` unchanged: `java/awt/image/BufferedImage.java` and
  `sun/awt/image/BufferedImagePeer.java`. In the j2me build these normally come from the PBP
  platform. BDGraphicsBase reads `BufferedImage.peer` by reflection, which is our own class, not a
  JDK internal.
- `0003-BDJClassLoader-ART-dex-definer-hook.patch` (#817): ART's `URLClassLoader.defineClass` throws, and the
  system class loader cannot see a layer loaded from an app dex. When `org.videolan.ArtXletHook.definer`
  (`../art/org/videolan/ArtXletHook.java`) is set, `BDJClassLoader.findClass` asks it for the class (the
  Android host dexes the Xlet jars with D8 and defines from dex) and the loader's parent is the layer's own
  loader. Unset, as in `run.sh`, the class loader behaves as upstream.
- `0004-Libbluray-no-process-globals-in-process.patch` (#817, Shield run 1): in process on ART nothing
  process-wide may be installed. Under the 0002 property `Libbluray.initOnce` skips `hookProperties()`
  (`System.setProperties` with a subclass chained to the old object: on ART `setProperties` copies the own
  entries only, so the defaults, the 0002 property among them, were dropped and the SecurityManager call ran
  anyway) and `BDJSocketFactory.init()` (`Socket.setSocketImplFactory` / `ServerSocket.setSocketFactory` are
  set once per process: the app could never open a server socket again and crashed in PhoneLink). Lost
  in process: the per-Xlet `user.dir` and libbluray's socket accounting. What the layer still changes
  (System.out/err from `Logger`, the system properties `Libbluray.init` and the Xlet set) the app saves before
  the layer loads and puts back on release (`app/.../player/bdj/BdjGlobals.java`, which `run.sh` compiles into
  the host harness; steps 6-8 check sockets, streams and properties after a passing and a failed start).

- `0005-BDFontMetrics-android-graphics-text.patch` (#823): libbluray draws text with freetype, which the Android
  build leaves out. When `org.videolan.ArtFonts.backend` is set (`../art/org/videolan/ArtFonts.java`; the app's
  `player/bdj/BdjFonts` sets it), `BDFontMetrics` loads faces, metrics and widths from it and `BDGraphicsBase`
  draws the alpha mask it renders (android.graphics Paint/Typeface/Canvas) through `drawPoint`, as the freetype
  path does. The natives stay declared, so libbluray's RegisterNatives still binds; unset, the natives run as upstream.
- `0006-Logger-survive-unregistered-natives.patch` (#823, Shield run 2): `bd_close` unregisters the layer's natives
  (`bdj.c` `bdj_unregister_native_methods`) while an Xlet thread may still be running; its next `Logger` call threw
  `UnsatisfiedLinkError` from `logN`, uncaught, and an uncaught throwable on any thread ends an Android app.
  `Logger` now writes such a line to the stderr in place before its own capture, and the app's
  `BdjDiscMenu.release` also gives every thread left in a layer-defined thread group a handler that logs and lets it end.
- `0007-VFSCache-cache-jar-dirs-on-ART.patch` (#823, Shield run 5): with the disc in UDF (an image read through the
  natives) `VFSCache` runs in cache-all mode: `bluray.vfs.root` is the cache dir and a disc file appears there only
  when `BDJSecurityManager.checkRead` calls `accessFile()`. On ART there is no SecurityManager (0002), and
  `java.io.File` / `FileInputStream` cannot be redirected (the boot class path owns `java.io`; `java.io.FileSystem` is
  package-private, `File.fs` a hidden JDK field), so an Xlet reading `<vfs root>/BDMV/JAR/<dir>/<file>` got ENOENT.
  Under the 0002 property `VFSCache.add` now also copies every file in the subdirectories of `BDMV/JAR` at each
  title start, after the title's jars (a file already cached is kept), bounded at 4096 files or 64 MiB (checked before each file, so one file can pass the
  byte bound). #880: the byte bound was 64 MiB; a disc keeps 74.0 MB (295 files, menu images up to 10.6 MB each) in
  those subdirectories, its listing put 69.8 MB of images first, the copy stopped before the `.txt` its menu Xlet
  reads in its constructor, and the menu never drew. The bound is now 256 MiB, and the copy runs in two passes, every
  file but a `.jar` first, then the `.jar` files (a jar a title runs from comes through its app cache entries,
  unbounded as upstream, so a jar here only serves a read by path). Each pass logs its count, bytes and ms. #873: the copy stays synchronous in disc order (a copy behind the title start broke a disc whose first title reads its images by path, and a data-only pass cost one range request per file). Progress goes to the system property `dobby.bdj.copy` (`<state> <files> <bytes> <ms>`; sync, done): the app's no-output fallback waits while it moves, and its preparing notice shows it (`BdjCopy`). When the app sets `dobby.bdj.copy.root` (`BdjCopyStore`, least recently used pruning), the cache root is `<root>/<disc key>/` and outlives the session, so a second open of the same disc copies nothing (the app cache jars included). The key (`c2-` + 24 hex) hashes content: the bytes of `index.bdmv`, `MovieObject.bdmv`, `CERTIFICATE/id.bdmv` and every BDJO file, and the name and size of every file under `BDMV/JAR` (sizes from the file entry through `Libbluray.bdRomFileSize`, native patch 0003; no size, no kept copy). Two discs from one authoring template share every name, so names alone would hand one the other's files; folders of the older names-only scheme are never reused. Every file then goes through `<root>/.part/` and a rename, so a killed session never leaves half a file. Directories exist, list and report lengths as real files then. Still lost: on-demand caching of
  disc files outside those subdirectories (top-level jars come from the app cache entries as upstream) and
  relative paths resolved against the Xlet home (ART resolves them against `user.dir`). `run.sh` step 9 runs the
  harness with the disc in UDF and checks the test Xlet reads and lists such a directory.
- `0008-BDOffScreenImageSource-static-image-done.patch` (#823, Shield run 5): an offscreen image's producer ended
  with `SINGLEFRAMEDONE`, so an image made from it (`createImage(new FilteredImageSource(offscreen.getSource(), f))`)
  only ever reached `FRAMEBITS`, and `BDGraphicsBase.drawImageN` draws a `BDImageConsumer` only once it has
  `ALLBITS`: the filtered copy never drew. It now ends with `STATICIMAGEDONE`, as the JDK's offscreen source does.
  `run.sh` step 3c (`../host/tools/ImageFilters.java`) checks the shim's image filters, PixelGrabber and this path.
- `0009-BDWindowGraphics-art-text-notifies-window.patch` (#823, Shield run 6): 0005 draws ART text with
  `BDGraphicsBase.drawStringArt`, which marks the dirty area but, unlike upstream's `drawStringN`, had no
  `BDWindowGraphics` override, so text drawn straight on the root window never called `notifyChanged()` and a
  text-only change never reached `sync()` (the overlay). The override locks the window and notifies, as `drawStringN`
  does. `run.sh` step 3d (`../host/tools/MenuPaint.java`) checks it, with the shim's `ArtImages` image decoding.
- `0010-Trace-layer-calls-Xlets-make.patch` (#823, Shield run 7): the menu Xlet of a disc was only initialised and
  never started, with every thread idle. One trace line per layer API call an Xlet makes, through
  `../art/org/videolan/ArtTrace.java`: `AppsDatabase` getAppProxy / getAppAttributes / addListener, `AppProxy`
  start / stop / pause / resume / addListener and each state change with its listener count, initXlet time and
  startXlet, `XletContext` resumeRequest / notifyPaused / notifyDestroyed, `TitleContext.select`, Xlet-thread GPR and
  PSR reads and writes with value, selectPlaylist, selectHdmvTitle, `Manager` createPlayer / createDataSource (scheme
  only), `HSceneFactory.getDefaultHScene`, `HScene` and `BDRootWindow` setVisible, `TVTimer` schedule, `EventManager`
  addUserEventListener, `UserEventRepository` adds, and IXC invoke results and exceptions. The shim adds
  `EventQueue` invokeLater / invokeAndWait and exceptions the dispatch thread drops. Every site first reads the
  volatile `ArtTrace.sink`: unset (upstream, `run.sh` steps 6-9) nothing is built. The app's
  `player/bdj/BdjTrace` sets it, capped at 400 lines per layer load.
- `0011-Ixc-lookup-waits-for-owner-initXlet-on-ART.patch` (#823, Shield run 7): under the 0002 property
  `IxcRegistry.lookup` of another Xlet's object waits, at most 5 s, while the owner's AppProxy is still LOADED (its
  initXlet has not returned). A menu Xlet that binds its messenger early in initXlet otherwise gets the helper Xlet's
  start message mid-init; upstream sleeps 200 ms for one known messenger path for the same reason. `run.sh` step 10
  (a PRESENT menu Xlet started over IXC by an AUTOSTART helper) checks both patches.
- `0012-PRESENT-Xlet-reads-NOT_LOADED-until-started-on-ART.patch` (#823, Shield run 8): `BDJLoader.loadN` initialises
  every PRESENT Xlet, so its `AppProxy` read PAUSED, where a real player leaves a PRESENT app that nobody started
  NOT_LOADED (`AppProxy` has no NOT_STARTED; NOT_LOADED is the MHP state for it). A helper Xlet that starts the menu
  Xlet only when it reads NOT_LOADED saw PAUSED, sent its IXC message to a menu that never got `startXlet`, and
  nothing followed. Under the 0002 property an Xlet that only the loader's PRESENT init (`initPresent`) has touched,
  and whose real state is PAUSED, reads NOT_LOADED through the public `getState()`; any later command (start,
  resume, pause, stop, load, an Xlet's own init) ends the view. The field stays PAUSED, so `start()` goes straight to
  `startXlet`; the layer reads the real state through `getRealState()` (0011's `awaitOwnerInit` and its trace now
  do; `BDJAppProxy`'s own `do*` methods and the stop and release paths read the field). The AppStateChangeEvent
  for that init (NOT_LOADED->PAUSED) is not sent, so a listener never sees a state `getState()` hides; a failed
  init (INVALID) is still sent, and the start event reads NOT_LOADED->STARTED. Each hidden read is traced
  (`AppProxy.getState ... reported=2`, at most 8 per Xlet). `run.sh` step 10b checks it with a helper Xlet that
  starts the menu only on NOT_LOADED (and reads it once with the property cleared: PAUSED, as upstream), then stops
  the menu and inits it through `DVBJProxy.init`, which is not hidden. Not chosen: leaving PRESENT Xlets
  uninitialised on ART (the real-player behaviour), because the helper's IXC lookup would then hit a menu that has
  not bound its messenger yet unless the helper starts it first, and a helper that looks the menu up without
  starting it (`run.sh` step 10) would fail.
- `0013-BDJClassLoader-Xlet-relative-paths-in-home.patch` (#922): upstream resolves an Xlet's relative java.io path
  in its home directory (BDFileSystem and a per-Xlet user.dir); in process both are gone (the java.io overrides are
  left out, 0004 skips hookProperties), so a UHD menu framework that finds its resources by
  `new File(".", "").getAbsolutePath()` read the process's working directory and never drew. The app's
  `XletFileRemap` rewrites each `new` of File, FileInputStream, FileReader and RandomAccessFile in a disc class to
  the layer's `XletFile`, `XletFileInputStream`, `XletFileReader` and `XletRandomAccessFile` (`art/`), whose
  constructors resolve a relative path against `BDJXletContext.getCurrentContext().getXletHome()`. On the JVM
  (no definer, no patcher) this patch passes each class through `ArtClassRewrite.rewrite`, which the host sets
  (HostBdj); unset, upstream. On ART the definer returns first; `DexCache` rewrites the jar before D8.
- `0014-VFSCache-copy-app-cache-jars-three-at-a-time.patch` (#917): before a title's Xlets start, `VFSCache.add`
  copies the app cache's jars from the disc one after another, each a round trip to the image (9 jars, 7.7 s on a
  remote image, latency bound). The JAR_FILE entries now copy on up to 3 threads (`copyJarFiles`); directories as
  before. `cacheFile`'s part file numbers come from a synchronized `nextPart()`. The disc reader serves the copies
  beside each other (BlurayBlockReader keeps up to 3 streams). The log line `cached N jars, 3 at a time, in M ms`
  shows it.
- `0015-VFSCache-copy-jar-dir-files-on-demand.patch` (#917): 0007 copies every file under `BDMV/JAR/<dir>/` before a
  title's Xlets start; one disc kept 308 files (74 MB, other languages' and 3D menu images) there and its menu read
  8 of them. The files are now copied on demand (`art/org/videolan/LazyDiscCopy.java`): the copy before the start
  only lists them and makes their directories, and a file an Xlet is about to read is copied first, on the Xlet's
  thread, one copy at a time, so it is complete before the read and never copied twice. The read hooks: the
  `XletFile*` classes 0013's rewrite puts in the disc classes (a `new File` or an open of a pending file, and a
  listing, which first copies the files directly in the directory), and the layer's own path and `file:` URL loaders
  (`BDToolkitBase.createImage`, `HSound.load`, `FontFactory`). `BDJLoader.shutdown` stops the copy (after the one in
  flight) before the disc closes. `-Ddobby.bdj.copy.lazy=false` restores the full copy. Not a copy behind the start:
  on the Mac harness one fought the first-play video for the disc reader and the menu came 19 s later.
- `0016-VFSCache-disc-listing-and-copy-on-access.patch` (#923): upstream lists a directory under `bluray.vfs.root`
  from the disc (`BDFileSystem.list`) and copies a disc file on access (`BDJSecurityManager.checkRead` ->
  `VFSCache.accessFile`). In process neither runs (`java/io` excluded, no SecurityManager), so with the disc in UDF or
  held as files every folder but `BDMV/JAR` looked empty to an Xlet: a menu framework that lists `BDMV/PLAYLIST` and
  reads each `.mpls` itself logged "no such playlist" and drew no menu. With `cacheAll`, `VFSCache.init` activates a
  `DiscVfs` (`art/org/videolan/DiscVfs.java`) for the session: an `XletFile` listing under the VFS root gives the
  disc's names, and its checks (`exists`, `isFile`, `isDirectory`, `length`, `canRead`) and the `XletFile*` opens copy
  the disc file first through `cacheFile` (a stream clip never, as upstream); a directory is made. `stopCopy` clears it.
- `0017-VFSCache-parallel-disc-file-copies.patch` (#924): on a disc held as separate files (a BDMV folder, one link
  per file) each small file is a round trip, and the Xlets read them one after the other (44 playlists and 21 data
  files cost ~3.8 s of a cold open on the Mac harness). The session's copies now run side by side, one copy per file
  (`art/org/videolan/DiscCopyGate.java`; a read of a file in flight waits until its copy is renamed into place):
  `DiscVfs` prefetches a listed directory's files up to 256 KiB (never `BDMV/STREAM`, not `BDMV/JAR`) and
  `LazyDiscCopy` the small `BDMV/JAR` data files, `DISC_COPIES` (6) at a time in the background; a listing's
  pending files are copied 6 at a time. The disc key reads its BDJO files side by side and digests them in order (the
  key is unchanged). `stopCopy` stops the `DiscVfs` prefetch too and waits for its copies in flight.
  `-Ddobby.bdj.copy.ahead=false` leaves the small `BDMV/JAR` files to their first read. The copy ahead runs only on
  a BDMV folder (the app's `BlurayNative` sets `dobby.bdj.disc.folder=true`): on a disc image those copies share the
  image's one stream with the jar copy and the first play, and delayed a menu by ~2 s and a feature by ~5 s.
