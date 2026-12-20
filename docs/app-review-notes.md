# App Review notes

Text for the App Store Connect review notes (and the TestFlight "What to Test" field) of the iOS and iPadOS app.
Keep it short and keep any content-source names out of it.

## Blu-ray disc menus (BD-J)

Dobby plays Blu-ray menus, including BD-J, by interpreting the Java program on the user's own disc; nothing is
downloaded. The Java interpreter (OpenJDK, Zero, interpreter only, no JIT and no generated code) and the menu layer
(libbluray) are part of the app bundle. A disc's program runs only while its menu plays, with the player profile that
has no BD-Live (online) features.

The disc's program is sandboxed by the app:
- Network: off. No socket can be opened and no host name resolved by the Java runtime.
- Files: a disc's program can open, list, read and write files only in its own per-disc folder in the app's caches,
  and read the disc itself and the bundled runtime. Paths are compared after resolving ".." and symbolic links.
- File changes: deleting, renaming, creating files and folders, and changing permissions, owners, times or extended
  attributes are allowed only inside that per-disc folder. A disc's program cannot create hard or symbolic links
  anywhere, and a file in its folder that has a second name (a hard link) cannot be read.
- Images: a disc's program never gets an image from the app's shared image cache; its images are read on its own
  behalf, under the same file rules.
- Native code: a disc's program cannot load native code.
- The app refuses to start the Java runtime if any of these checks cannot be installed.

Known limit: libbluray keeps one cache folder for disc files per app session, shared by every disc played in that
session, so a disc's program can see files cached for an earlier disc of the same session.

Third-party notices (OpenJDK, libbluray and libudfread, libffi) ship in the app bundle, folder ThirdPartyNotices.
