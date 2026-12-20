# App Review notes

Text for the App Store Connect review notes (and the TestFlight "What to Test" field) of the iOS and iPadOS app.
Keep it short and keep any content-source names out of it.

## Blu-ray disc menus (BD-J)

Dobby plays Blu-ray menus, including BD-J, by interpreting the Java program on the user's own disc; nothing is
downloaded. The Java interpreter (OpenJDK, Zero, interpreter only, no JIT and no generated code) and the menu layer
(libbluray) are part of the app bundle. A disc's program runs only while its menu plays, with the player profile that
has no BD-Live (online) features.

The disc's program is sandboxed by the app:
- Network: off for the whole Java runtime. No socket (internet or local) can be opened and no host name resolved or
  reversed; the player profile has no BD-Live.
- Files: a disc's program can open, list, read and write files only in its own per-disc folder in the app's caches
  and in libbluray's cache of disc files (see the known limit), and read the disc itself, the bundled runtime and the
  system random-number devices. Paths are compared after resolving ".." and symbolic links.
- File changes: deleting, renaming, creating files and folders, and changing permissions, owners, times or extended
  attributes are allowed only inside those two folders, never on a folder itself. A disc's program cannot create hard
  or symbolic links anywhere, and a file in those folders that has a second name (a hard link) cannot be read.
- Images and fonts: a disc's program never gets an image from the layer's shared image cache; its images (by name or
  address) are read on its own behalf, and its fonts are checked, under the same file rules.
- Native code: a disc's program cannot load native code (only the bundled runtime's own libraries load).
- Start-time audit: the app refuses to start the Java runtime, so no BD-J menu runs, if any of these checks cannot be
  installed, or if the runtime has a file-changing native that is neither guarded nor known to be read-only.
- A build switch (BDJGate) turns BD-J off as a whole; off, a BD-J disc plays without its BD-J menu and HDMV menus are unaffected.

Known limit: libbluray keeps one cache folder for disc files per app session, shared by every disc played in that
session, so a disc's program can see files cached for an earlier disc of the same session.

Third-party notices (OpenJDK, libbluray and libudfread, libffi, ASM) and a pointer to the corresponding source of the
GPL and LGPL parts (ThirdPartyNotices/SOURCE.txt) ship in the app bundle, folder ThirdPartyNotices.

## App Store description sentence

For the owner to paste into the app description:

> Dobby plays Blu-ray menus, including BD-J, by interpreting the Java program on your own disc; nothing is downloaded.
