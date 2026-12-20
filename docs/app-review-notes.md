# App Review notes

Text for the App Store Connect review notes (and the TestFlight "What to Test" field) of the iOS and iPadOS app.
Keep it short and keep any content-source names out of it.

## Blu-ray disc menus (BD-J)

**Current build: BD-J is NOT enabled.** The Java runtime is in the bundle but is never started: a BD-J disc plays its
main film, as any disc without a menu does. HDMV (non-Java) Blu-ray menus play as before. For this build's notes, use
only this paragraph. The text below is for the build that enables BD-J, once the remaining file operations are
confined (see the known limit).

Dobby plays Blu-ray menus, including BD-J, by interpreting the Java program on the user's own disc; nothing is
downloaded. The Java interpreter (OpenJDK, Zero, interpreter only, no JIT and no generated code) and the menu layer
(libbluray) are part of the app bundle. A disc's program runs only while its menu plays, with the player profile that
has no BD-Live (online) features.

The disc's program is sandboxed by the app:
- Network: off. No socket can be opened and no host name resolved by the Java runtime.
- Files: a disc's program can open, list, read and write files only in its own per-disc folder in the app's caches,
  and read the disc itself and the bundled runtime. Paths are compared after resolving ".." and symbolic links.
- Native code: a disc's program cannot load native code.

Known limit: libbluray keeps one cache folder for disc files per app session, shared by every disc played in that
session, so a disc's program can see files cached for an earlier disc of the same session. File operations other than
open, list and native load (delete, rename, links, creating directories) are not yet confined.

Third-party notices (OpenJDK, libbluray and libudfread, libffi) ship in the app bundle, folder ThirdPartyNotices.
