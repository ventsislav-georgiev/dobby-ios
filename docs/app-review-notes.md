# App Review notes

Text for the App Store Connect review notes (and the TestFlight "What to Test" field) of the iOS and iPadOS app.
Keep it short and keep any content-source names out of it.

## Blu-ray disc menus (BD-J)

Dobby plays Blu-ray menus, including BD-J, by interpreting the Java program on the user's own disc; nothing is
downloaded. The Java interpreter (OpenJDK, Zero, interpreter only, no JIT and no generated code) and the menu layer
(libbluray) are part of the app bundle. A disc's program runs only while its menu plays, with the player profile that has no BD-Live (online)
features, and it keeps its data in a per-disc folder in the app's caches.
