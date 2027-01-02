set -euo pipefail
cd "$(dirname "$0")/.."
# The Python blocks import Tests/swift_strip.py; keep them from writing Tests/__pycache__.
export PYTHONDONTWRITEBYTECODE=1

# #667: every player string has en and bg, and every L("...") key is in the catalog.
python3 -I Tests/xcstrings_check.py

OUT="$(mktemp -d)/api-scheme-check"
xcrun swiftc -o "$OUT" \
  Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Web/ApiSchemeHandler.swift Tests/ApiSchemeHandlerCheck.swift
"$OUT"

# #639: the core lane's host rules (refused vs absent store reads, scheme path, proxy Range forwarding).
OUTLANE="$(mktemp -d)/core-lane-check"
xcrun swiftc -o "$OUTLANE" \
  Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Web/ApiSchemeHandler.swift Dobby/Core/CoreStore.swift \
  Tests/CoreLaneCheck.swift
"$OUTLANE"

OUT0="$(mktemp -d)/app-config-check"
xcrun swiftc -o "$OUT0" Dobby/AppConfig.swift Tests/AppConfigCheck.swift
"$OUT0"

# #488: the Mac diagnostics recorder (redaction, caps, states, gzip, the PUT against a loopback server, the page shim).
OUTDIAG="$(mktemp -d)/diag-recorder-check"
xcrun swiftc -o "$OUTDIAG" -framework WebKit -framework JavaScriptCore \
  Dobby/AppConfig.swift Dobby/Diagnostics/DiagReport.swift Dobby/Diagnostics/DiagRecorder.swift Dobby/Web/BridgeInjection.swift \
  Tests/DiagRecorderCheck.swift
"$OUTDIAG"

# #914: the hidden-WKWebView browser fetch (page verdicts, refusals, timeout, the one-at-a-time queue, and a
# check page that moves on by itself), against loopback servers only.
OUTBF="$(mktemp -d)/browser-fetch-check"
xcrun swiftc -o "$OUTBF" Dobby/Python/BrowserFetch.swift Tests/BrowserFetchCheck.swift
"$OUTBF"

OUT2="$(mktemp -d)/server-addresses-check"
xcrun swiftc -o "$OUT2" \
  Dobby/ServerAddresses.swift Dobby/AppConfig.swift Tests/ServerAddressesCheck.swift
"$OUT2"

# #637: the core package (scripts/fetch-core-package.sh fails with how to get it when absent)
# links and starts an isolate on macOS. Its module map does not autolink Foundation.
scripts/fetch-core-package.sh
CORE_SLICE=Vendor/YtCore.xcframework/macos-arm64
OUTCORE="$(mktemp -d)/core-link-check"
xcrun swiftc -o "$OUTCORE" -I "$CORE_SLICE/Headers" -L "$CORE_SLICE" -lytcore -framework Foundation \
  Tests/CoreLinkCheck.swift
"$OUTCORE"

# #190: every block that strips Swift comments imports Tests/swift_strip.py, one lexer for
# // and nested /* */ comments over "...", """...""" and #"..."# literals, whose probe runs on
# every import. Its standalone run below is the suite's PASS line for the stripper itself.
# #194: the JS the Swift literals carry is stripped by Tests/js_strip.py, the #158 strip_js
# moved out of BRIDGENAMESPY so PIGATEPY shares it; its standalone run is its PASS line.
python3 Tests/swift_strip.py
python3 Tests/js_strip.py
# The wiring: each Swift-stripping block imports the helper and strips through it at its read,
# reads nothing raw beside it, and no block grows its own stripper again (a // -only copy passes
# every pin).
python3 - <<'SWIFTSTRIPWIRINGPY'
import re
import sys

def fail(msg):
    sys.stderr.write("FAIL: %s (#190, #194)\n" % msg)
    sys.exit(1)

text = open("Tests/run-checks.sh").read()
blocks = {}
for name, body in re.findall(r"<<'(\w+)'\n(.*?)\n\1\n", text, re.S):
    blocks.setdefault(name, []).append(body)
SW, SWL, JS = "from swift_strip import strip_swift", "from swift_strip import strip_swift_lines", "from js_strip import strip_js"
# name: (import lines, strip-call lines, raw reads allowed beside them). Every line of the
# block that reads a file (open(, .read(, readlines(, or BRIDGENAMESPY's raw read( helper) must
# be one of the two lists, so a raw re-read after the strip is a named FAIL (#194).
reads = {
    "ASSERTGATEDPY": (["from swift_strip import strip_swift, strip_swift_lines"],
                      ["        lines = strip_swift_lines(open(path).read(), path)",
                       'selftest = strip_swift(open("Dobby/Web/SettingsSelfTest.swift").read(), "SettingsSelfTest.swift").splitlines()'], []),
    "SECURESCHEMEPY": ([SWL], ["lines = strip_swift_lines(open(path).read(), path)"], []),
    "WEBVIEWBLACKPY": ([SWL], ["lines = strip_swift_lines(open(path).read(), path)"], []),
    "PRESENCEPY": ([SW], ['src = strip_swift(open("Dobby/Web/ApiSchemeHandler.swift").read(), "ApiSchemeHandler.swift")',
                          "    server_src = strip_swift(open(routes).read(), routes)",
                          "    text = strip_swift(open(path).read(), path)"], []),
    "KEYCHAINSTATUSPY": ([SW], ['src = strip_swift(open("Dobby/Web/ApiSchemeHandler.swift").read(), "ApiSchemeHandler.swift")'],
                         ['check_src = open("Tests/ApiSchemeHandlerCheck.swift").read()',
                          r'    pm = re.findall(r"var retryStatuses = options\.retryStatuses \|\| \[([\d, ]+)\];", open(page).read())']),
    "TIMELABELWIDTHPY": ([SW], ["src = strip_swift(open(path).read(), path)"], []),
    "ISDEFAULTKEYPY": ([SW], ['    return strip_swift(open(path).read(), path).split("\\n")'], []),
    "SHELLIMAGESPY": ([SW], ['rewrite = strip_swift(open("Dobby/Offline/BundledShell.swift").read(), "BundledShell.swift")',
                             'handler = strip_swift(open("Dobby/Offline/OfflineSchemeHandler.swift").read(), "OfflineSchemeHandler.swift")'],
                      ['with open(os.path.join(shell, "index.html"), encoding="utf-8") as f:',
                       "    html = f.read()",
                       'with open(os.path.join(shell, "styles.css"), encoding="utf-8") as f:',
                       "    css = f.read()"]),
    "BRIDGENAMESPY": ([SW, JS], ['inject = strip_swift(read("Dobby/Web/BridgeInjection.swift"), "BridgeInjection.swift")',
                                 'webbridge = strip_swift(read("Dobby/Web/WebBridge.swift"), "WebBridge.swift")',
                                 "literal = strip_js(inject[start:end])",
                                 "    src = strip_swift(read(path), path)",
                                 "    text = strip_js(read(path))"],
                      ["def read(path):", '    with open(path, encoding="utf-8") as f:', "        return f.read()"]),
    "SCHEMEMAINPY": ([SWL], ["    lines = strip_swift_lines(open(path).read(), path)"], []),
    "EDGEBACKPY": ([SW, JS], ['        return strip_swift(f.read(), path).split("\\n")', '    js = strip_js(f.read()).split("\\n")'],
                   ['    with open(path, encoding="utf-8") as f:', 'with open(pwa, encoding="utf-8") as f:']),
    "NATIVECALLBACKSPY": ([SW, JS], ["        src = strip_swift(f.read(), path)", "        text = strip_js(f.read())"],
                          ['    with open(path, encoding="utf-8") as f:']),
    "PIGATEPY": ([SW, JS], ["        return strip_swift(f.read(), path)", "literal = strip_js(literal)"],
                 ['    with open(path, encoding="utf-8") as f:', '    with open(gate_file, encoding="utf-8") as f:',
                  "        js = f.read()"]),
    "PLAYSVIDEOGATEPY": ([SW, JS], ["    src = strip_swift(f.read(), path)",
                                    "        texts[os.path.basename(p)] = strip_js(f.read())"],
                         ['with open(path, encoding="utf-8") as f:', '    with open(p, encoding="utf-8") as f:']),
    "OFFLINEBOOKMETAPY": ([SW, JS], ["        src = strip_swift(f.read(), path)",
                                     '        js[n] = strip_js(f.read()).split("\\n")'],
                          ['    with open(path, encoding="utf-8") as f:',
                           '    with open(os.path.join(pub, "js", n), encoding="utf-8") as f:']),
    "PIOFFBOOKDOWNLOADPY": ([SW, JS], ['        files[path] = strip_swift(f.read(), path).split("\\n")',
                                       '    off = strip_js(f.read()).split("\\n")'],
                            ['    with open(path, encoding="utf-8") as f:',
                             'with open(os.path.join(pub, "js", "12-service-worker-offline.js"), encoding="utf-8") as f:']),
    "SETOFFLINEREFRESHPY": ([SW, JS], ['        src[path] = strip_swift(f.read(), path).split("\\n")',
                                       '        js = strip_js(f.read()).split("\\n")'],
                            ['    with open(path, encoding="utf-8") as f:']),
    "OFFLINEINDEXATOMICPY": ([SW], ['    lines = strip_swift(f.read(), path).split("\\n")'],
                             ['with open(path, encoding="utf-8") as f:']),
    "PIOFFVIDEODOWNLOADPY": ([SW, JS], ['        files[path] = strip_swift(f.read(), path).split("\\n")',
                                        '        js[n] = strip_js(f.read()).split("\\n")'],
                             ['    with open(path, encoding="utf-8") as f:',
                              '    with open(os.path.join(pub, "js", n), encoding="utf-8") as f:']),
    "TVLINKGUARDPY": ([SW], ["    src[path] = strip_swift(open(path).read(), path)"],
                      ['with open("Dobby/Info.plist", "rb") as f:', 'with open("Dobby/DobbyMac.entitlements", "rb") as f:',
                       'yml = open("project.yml").read()',
                       'if ".liveList(drawn: !launching)" not in open("Dobby/ContentView.swift").read():']),
    "TVLINKMACSIZEPY": ([SW], ['src = strip_swift(open(path).read(), path)'], []),
    "MACSHAREGUARDPY": ([SW], ["    src[path] = strip_swift(open(path).read(), path)"],
                        ['with open("Dobby/Info.plist", "rb") as f:', 'with open("Dobby/Dobby.entitlements", "rb") as f:',
                         'drawer = open("Dobby/MacShare/VisualsDrawer.mm").read()', 'yml = open("project.yml").read()',
                         'ring = open("Dobby/MacShare/SoundRing.h").read()',
                         'drawn = drawer + "".join(open("Dobby/MacShare/Visuals%s.h" % n).read() for n in ("Drawer", "Limiter", "Hear", "Words"))']),
    "DECODERESETPY": ([SW], ["    src[path] = strip_swift(open(path).read(), path)"], []),
    "RENDERPROBEGATEPY": ([SW], ["    src[path] = strip_swift(open(path).read(), path)"], []),
    "DISPLAYLINKRATEPY": ([SW], ["    src[path] = strip_swift(open(path).read(), path)"],
                          ['with open("Dobby/Info.plist", "rb") as f:']),
    "REMOTEWIRINGPY": ([SW], ["    src[path] = strip_swift(open(path).read(), path)"], []),
    "SPONSORWIRINGPY": ([SW], ["    src[path] = strip_swift(open(path).read(), path)"], []),
    "SUBTITLEMODEWIRINGPY": ([SW], ['src = strip_swift(open("Dobby/Playback/PlaybackCoordinator.swift").read(), "PlaybackCoordinator.swift")'], []),
    "SHOWCHOICEWIRINGPY": ([SW], ["    src[path] = strip_swift(open(path).read(), path)"], []),
    "PLAYWATCHWIRINGPY": ([SW], ["    src[path] = strip_swift(open(path).read(), path)"], []),
    "BACKGROUNDVIDEOWIRINGPY": ([SW], ['src = strip_swift(open("Dobby/Playback/PlaybackCoordinator.swift").read(), "PlaybackCoordinator.swift")'], []),
    "FULLSCREENTITLEBARPY": ([SW], ["    src[path] = strip_swift(open(path).read(), path)"], []),
    "SHARELINKPY": ([SW], ['link = strip_swift(open("Shared/YouTubeLink.swift").read(), "YouTubeLink.swift")',
                           'share = strip_swift(open("DobbyShare/ShareViewController.swift").read(), "ShareViewController.swift")',
                           'app = strip_swift(open("Dobby/DobbyApp.swift").read(), "DobbyApp.swift")'],
                    ['proj = open("project.yml").read()', 'with open("Dobby/Info.plist", "rb") as f:']),
}
# #196: SHELLIMAGESPY reads the packed copy, so its opener must be live, inside the branch that
# ran copy-app-shell.sh, and after it; a disabled or hoisted opener still parses as a block.
lines = text.split("\n")
opener = [i for i, l in enumerate(lines) if l == "  python3 - <<'SHELLIMAGESPY'"]
copier = [i for i, l in enumerate(lines) if l == '  DOBBY_PUBLIC_DIR="$DOBBY_PUBLIC_DIR" ./scripts/copy-app-shell.sh']
before = [i for i in copier if opener and i < opener[0]]
if len(opener) != 1 or not before or any(re.match(r"(else|fi)\b", l) for l in lines[before[-1]:opener[0]]):
    fail("SHELLIMAGESPY must run as a live python3 heredoc after copy-app-shell.sh, in the same branch (#196)")
raw = re.compile(r"\bopen\(|\.read\(|readlines\(")
for name, (imports, needles, allowed) in reads.items():
    if len(blocks.get(name, [])) != 1:
        fail("expected exactly one %s block in run-checks.sh" % name)
    body = blocks[name][0].split("\n")
    for imp in ['sys.path.insert(0, "Tests")'] + imports:
        if imp not in body:
            fail("%s no longer imports its stripper at top level: missing %r" % (name, imp))
    for n in needles:
        if body.count(n) != 1:
            fail("%s no longer strips its read through the shared helper exactly once: %r found %d time(s)"
                 % (name, n, body.count(n)))
    rx = re.compile(raw.pattern + r"|\bread\(") if "def read(path):" in allowed else raw
    for l in body:
        if not l.lstrip().startswith("#") and rx.search(l) and l not in needles and l not in allowed:
            fail("%s reads a file outside its pinned stripped reads: %r" % (name, l))
# ORDER: the JS strip sits between the literal's extraction and the member regex that reads it,
# the reader line itself is pinned (its argument is the stripped literal, #194 review), and
# nothing re-assigns the literal after it. Every line after the strip that carries the block's
# member-regex signature must be that pinned reader, and no line after the strip may hand the
# raw inject to a member regex. Ceiling: textual; a member regex spelled without the signature
# (a new variable, re.compile(...).findall(...) on another name) is not seen.
for name, extract, strip, reader, sigs in [
        ("PIGATEPY", "literal = inject[locate(inject, anchor", "literal = strip_js(literal)",
         ["    n = len(re.findall(pattern, literal, re.M))"], [r"\bpattern\b"]),
        ("BRIDGENAMESPY", "end = inject.index(", "literal = strip_js(inject[start:end])",
         ["for line in literal.splitlines():",
          r'    m = re.match(r"\s{12}([A-Za-z_][A-Za-z0-9_]*)\s*:", line)'],
         [r"\.splitlines\(\)", r're\.\w+\(r"\\s\{12\}']),
]:
    body = blocks[name][0].split("\n")
    ex = next((i for i, l in enumerate(body) if l.startswith(extract)), -1)
    st = next((i for i, l in enumerate(body) if l == strip), -1)
    if not 0 <= ex < st:
        fail("%s no longer strips the window.Dobby literal's JS comments right after extracting it" % name)
    at = []
    for r in reader:
        hits = [i for i, l in enumerate(body) if l == r]
        if len(hits) != 1 or hits[0] < st:
            fail("%s: the member reader %r must appear exactly once, after the JS strip (found at %s)"
                 % (name, r, hits))
        at.append(hits[0])
    if at != sorted(at) or at[-1] - at[0] != len(at) - 1:
        fail("%s: the member reader lines %r must stay consecutive and in order" % (name, reader))
    for i, l in enumerate(body[st + 1:], st + 1):
        if l.lstrip().startswith("#") or i in at:
            continue
        if any(re.search(s, l) for s in sigs) and ("literal" in l or "inject" in l):
            fail("%s: a member regex after the JS strip reads something other than the pinned reader: %r"
                 % (name, l))
        if "inject" in l and any(re.search(s, l) for s in sigs + [r"\bmembers\b"]):
            fail("%s hands the raw inject to a member regex after the JS strip: %r" % (name, l))
    if [i for i, l in enumerate(body) if re.match(r"literal\s*=", l) and i > st]:
        fail("%s re-assigns the window.Dobby literal after its JS comments were stripped" % name)
for name, bodies in blocks.items():
    for body in bodies:
        if ".swift" in body and re.search(r"^\s*(def strip\w*\(|strip_\w+ = )", body, re.M):
            fail("%s reads Swift and defines its own stripper; import Tests/swift_strip.py or "
                 "Tests/js_strip.py instead" % name)
for mod in ("swift_strip", "js_strip"):
    first_use = text.find("from %s import" % mod)
    if not 0 <= text.find("\npython3 Tests/%s.py\n" % mod) < first_use:
        fail("the standalone probe run of Tests/%s.py is gone or no longer precedes its first import" % mod)
print("PASS: %s strip through the probed Tests/swift_strip.py and Tests/js_strip.py at their pinned "
      "reads and read nothing raw beside them, PIGATEPY and BRIDGENAMESPY strip the window.Dobby "
      "literal's JS before reading its members, and no Swift-reading block defines its own stripper "
      "(#190, #194)" % ", ".join(sorted(reads)))
SWIFTSTRIPWIRINGPY

# #1078: the record of slow starts and buffering (PlayRecord), its files and its report (PlayLog), and the player's calls to it.
OUTPR="$(mktemp -d)/play-record-check"
xcrun swiftc -o "$OUTPR" Dobby/AppConfig.swift Dobby/Diagnostics/DiagReport.swift Dobby/Diagnostics/PlayRecord.swift \
  Dobby/Diagnostics/PlayLog.swift Dobby/Diagnostics/SpeedDay.swift Dobby/Diagnostics/SpeedLog.swift \
  Dobby/Playback/PlayNativePayload.swift Dobby/Playback/SkipSegments.swift Tests/PlayRecordCheck.swift
"$OUTPR"
python3 - <<'PLAYWATCHWIRINGPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
src = {}
for path in ["Dobby/Playback/PlaybackCoordinator.swift", "Dobby/Playback/PlayWatch.swift", "Dobby/Web/WebBridge.swift"]:
    src[path] = strip_swift(open(path).read(), path)
player, watch, bridge = src.values()
for text, where, why in [
    ("        plays.start(req, disc: req.disc.isDisc) { [weak self] in self?.player.playerLayer }\n        if req.disc.isDisc {\n", player, "every play has a record"),
    ("        mark(\"disc open menu\")\n        plays.drop()\n", player, "but a disc's menu"),
    ("        mark(\"state=\\(state)\")\n        plays.sample(state)\n", player, "each change of the player"),
    ("        wakeLoadedPlayer()\n        plays.sample()\n", player, "and ten times a second"),
    ("        plays.reopened()\n        adaptiveManifestURL = mpd\n", player, "another quality is the viewer's wait"),
    ("    private func clear() {\n        watchDub(false)\n        plays.end(.closed)", player, "no end without its record"),
    ("        case \"playUnresolved\":\n            if mainFrame, let json = payload as? String { playback.plays.unresolved(json) }\n", bridge, "from the app page only"),
    ("        #if DEBUG || targetEnvironment(simulator)\n        return nil\n        #else\n        guard ProcessInfo.processInfo.environment[\"DOBBY_SELFTEST_URL\"] == nil else { return nil }\n",
     watch, "a debug build, the simulator and a headless run send nothing"),
    ("UIApplication.didEnterBackgroundNotification) { $0.save(.killed, wait: true) }\n", watch, "on disk before the app is suspended"),
    ("            $0.log.send()\n", watch, "sent when it comes back"),
    ("            r.reached(at, engine: ffmpeg ? .ffmpeg : .system, step: ffmpeg ? Self.step(layer.options) : nil)\n        }\n        guard opened else {",
     watch, "how far a start came, also before the player is ready (#1106)"),
]:
    if where.count(text) != 1:
        sys.stderr.write("FAIL: %s: expected exactly one %r (#1078)\n" % (why, text))
        sys.exit(1)
if watch.count("NSLog(") != 1 or "NSLog(\"%@\", DiagReport.redact(PlayLog.line + json))" not in watch:
    sys.stderr.write("FAIL: PlayWatch logs the redacted record and nothing else (#1078)\n")
    sys.exit(1)
print("PASS: the player feeds the record of each play, and a debug build sends none (#1078)")
PLAYWATCHWIRINGPY

# #1172: the speed numbers: the day's counts and names (against the page's own), their file and their way out after the plays,
# and the presses the app handles itself. Then the page's part in a real WKWebView (macOS only).
SPEED_JS="${DOBBY_PUBLIC_DIR:-$PWD/../dobby/Sources/DobbyServer/Public}/js"
OUTSP="$(mktemp -d)/speed-check"
xcrun swiftc -o "$OUTSP" Dobby/AppConfig.swift Dobby/Diagnostics/DiagReport.swift Dobby/Diagnostics/PlayLog.swift \
  Dobby/Diagnostics/SpeedDay.swift Dobby/Diagnostics/SpeedLog.swift Dobby/Diagnostics/SpeedWatch.swift Tests/SpeedCheck.swift
if [ -f "$SPEED_JS/00-speed.js" ]; then "$OUTSP" "$SPEED_JS"; else "$OUTSP"; fi
if [ "$(uname -s)" = "Darwin" ] && [ -f "$SPEED_JS/00-speed.js" ]; then
  OUTSPW="$(mktemp -d)/speed-webview-check"
  xcrun swiftc -o "$OUTSPW" -framework WebKit -framework AppKit Dobby/AppConfig.swift Dobby/ServerAddresses.swift \
    Dobby/Web/BridgeInjection.swift Tests/SpeedWebViewCheck.swift
  "$OUTSPW" "$SPEED_JS"
fi
python3 - <<'SPEEDWIRINGPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
def swift(path): return strip_swift(open("Dobby/" + path).read(), path)
controls, view, player, watch = (swift("Playback/" + p) for p in ["PlayerControls.swift", "PlayerView.swift", "PlaybackCoordinator.swift", "PlayWatch.swift"])
bridge, inject, web, content = swift("Web/WebBridge.swift"), swift("Web/BridgeInjection.swift"), swift("Web/WebContainer.swift"), swift("ContentView.swift")
display = swift("Diagnostics/SpeedDisplay.swift")
for text, where, why in [
    ("    func openSheet(_ s: Sheet) {\n        speed?.act(\"sheet:\\(s.rawValue)\")\n", controls, "a sheet"),
    ("        speed?.act(\"sheet:keys\")\n        hide()\n        shortcutsOpen = true\n", controls, "the shortcuts, when they open"),
    ("    func okPress() {\n        speed?.act(\"bar\")\n", controls, "the bar"),
    ("    func openSubsDelay() { speed?.act(\"sheet:delay\");", swift("Playback/SubsDelayPill.swift"), "the subtitle delay"),
    ("    func openMoreMenu() {\n        speed?.act(\"sheet:more\")\n", swift("Playback/MoreMenu.swift"), "More"),
    ("    func skipNext() {\n        speed?.act(\"next\")", swift("Playback/SkipOverlay.swift"), "Next episode"),
    ("    func togglePlay() {\n        speed?.act(\"pause\")\n", swift("Playback/PlayerControls+Transport.swift"), "pause"),
    ("        guard activeRef != nil else { return }\n        plays.speed.act(\"close\")\n        emit(", player, "close, before the page is told"),
    ("        let press = plays.speed.seek(), old = shownBuffer\n", player, "every seek of a press"),
    ("self?.plays.speed.landed(press, finished)", player, "and its end"),
    ("handled = speed.key(key.speedName, at: at, held: isRepeat, changes: controls.objectWillChange) { controls.keyDown(key, isRepeat: isRepeat) }", view, "each key through the router, once"),
    ("isRepeat: e.isARepeat, at: e.timestamp * 1000)", view, "a Mac key's own time"),
    ("            playback.plays.speed.tapped(at: event.timestamp * 1000)", view, "a click's own time"),
    ("onTouch: { playback.plays.speed.tapped(at: $0) })", view, "a finger's own time"),
    ("        defer { if !pictured, r.hasPicture { speed.opened(sincePress: r.pressToPictureMs) } }\n", watch, "the first picture of a play"),
    ("UIApplication.didEnterBackgroundNotification) { $0.leave() }\n", watch, "on disk before the app is suspended"),
    ("NSApplication.willTerminateNotification) { $0.leave() }\n", watch, "and before the Mac app quits"),
    ("uploader: Self.uploader, speed: Self.speedEnv(", watch, "sent by the plays' own uploader, which a debug build has not"),
    ("        case \"speed\":\n            if mainFrame { playback.plays.speedPage(payload) }", bridge, "from the app page only"),
    ("        playback.plays.speed.pageDrawn = { [weak self] done in self?.pageDrawn(done) }\n", bridge, "the page answers"),
    ("          window.dobbySpeed = function (json) {\n            post('speed', { items: String(json),", inject, "the page's way in"),
    ("        playback.plays.speed.started(process: SpeedDisplay.processStart())", web, "the start"),
    ("launching = false; playback.plays.speed.startShown() }", content, "its end: the first screen with content"),
]:
    if where.count(text) != 1:
        sys.stderr.write("FAIL: %s: expected exactly one %r (#1172)\n" % (why, text))
        sys.exit(1)
touch = display[display.index("final class SpeedTouch"):]
if "state = .began" in touch or "state = .recognized" in touch or "state = .ended" in touch or "cancelsTouchesInView = false" not in touch:
    sys.stderr.write("FAIL: SpeedTouch must never recognize, or it takes touches from the player (#1172)\n")
    sys.exit(1)
if "            return event\n        }\n    " not in view:
    sys.stderr.write("FAIL: the click monitor passes every click on (#1172)\n")
    sys.exit(1)
print("PASS: every act of the player tells the speed numbers where it is done, and no input is held (#1172)")
SPEEDWIRINGPY

# Compile-time property with no runtime observable: a debug seam's call site behaves the same
# whether it is #if DEBUG-gated or unconditional until someone sets the variable on a shipped
# build. A textual check over the source is the only tool that can catch the call site losing
# its DEBUG gate (or a second, ungated call being added elsewhere).
python3 - <<'ASSERTGATEDPY'
import glob
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift, strip_swift_lines

def assert_gated(call_regex, label, expected_calls=1):
    hits = []
    files = {}
    for path in sorted(glob.glob("Dobby/**/*.swift", recursive=True)):
        # One entry per source line, comments gone: the hits report line numbers (#194).
        lines = strip_swift_lines(open(path).read(), path)
        files[path] = lines
        for i, l in enumerate(lines):
            stripped = l.strip()
            if stripped.startswith("//"):
                continue
            if re.search(rf"func\s+{label}\b", l):
                continue
            if re.search(call_regex, l):
                hits.append((path, i))

    if len(hits) != expected_calls:
        where = ", ".join(f"{p}:{i + 1}" for p, i in hits)
        sys.stderr.write(f"FAIL: expected {expected_calls} call(s) to {label}() in Dobby/, "
                         f"found {len(hits)} ({where})\n")
        sys.exit(1)

    for path, call_idx in hits:
        lines = files[path]

        def nearest_nonblank_noncomment(idx, step):
            i = idx + step
            while 0 <= i < len(lines):
                stripped = lines[i].strip()
                if stripped and not stripped.startswith("//"):
                    return stripped
                i += step
            return None

        above = nearest_nonblank_noncomment(call_idx, -1)
        if above != "#if DEBUG":
            sys.stderr.write(f"FAIL: {label}() call site is not #if DEBUG-gated ({path}:{call_idx + 1})\n")
            sys.exit(1)

        # Walk to the end of the call line's statement/block (brace-balance), so a
        # call sitting inside a multi-line guarded block (e.g. an `if ... { }`)
        # checks for #endif after the block closes, not right after the call line.
        balance = lines[call_idx].count("{") - lines[call_idx].count("}")
        end_idx = call_idx
        while balance > 0 and end_idx + 1 < len(lines):
            end_idx += 1
            balance += lines[end_idx].count("{") - lines[end_idx].count("}")

        below = nearest_nonblank_noncomment(end_idx, 1)
        if below != "#endif":
            sys.stderr.write(f"FAIL: {label}() call site is not #if DEBUG-gated ({path}:{call_idx + 1})\n")
            sys.exit(1)

        print(f"PASS: {label}() call site is #if DEBUG-gated ({path}:{call_idx + 1})")

assert_gated(r"AppConfig\.startURL\(origin:", "startURL")
assert_gated(r"self\.logApi\(", "logApi", expected_calls=2)
# #149 device round: the settings self-test seam. Its call site is gated here, and the
# file that defines it must be DEBUG from its first line to its last, so no part of it
# (the page script included) can reach a Release build.
assert_gated(r"SettingsSelfTest\.run\(", "run")
selftest = strip_swift(open("Dobby/Web/SettingsSelfTest.swift").read(), "SettingsSelfTest.swift").splitlines()
if selftest[0] != "#if DEBUG" or selftest[-1] != "#endif":
    sys.stderr.write("FAIL: Dobby/Web/SettingsSelfTest.swift is not #if DEBUG end to end (#149)\n")
    sys.exit(1)
print("PASS: SettingsSelfTest.swift is #if DEBUG end to end (#149)")
ASSERTGATEDPY

# #115: the progress-bar scrub state (Dobby/Playback/ScrubState.swift) as a pure value
# type - the Slider knob binds to it the instant a drag starts, and seeding it with the
# live position is the whole fix.
OUT5="$(mktemp -d)/scrub-state-check"
xcrun swiftc -o "$OUT5" \
  Dobby/Playback/ScrubState.swift Tests/ScrubStateCheck.swift
"$OUT5"

# #977: the Blu-ray disc reader (UDF image, BDMV folder map, MPLS/CLPI, the main-title rule) against the
# fixture the Linux shell's builder made and the answers its disc.js gives for it.
OUTDISC="$(mktemp -d)/disc-reader-check"
xcrun swiftc -o "$OUTDISC" \
  Dobby/Disc/DiscSource.swift Dobby/Disc/UDFImage.swift Dobby/Disc/BDMV.swift Tests/DiscReaderCheck.swift
"$OUTDISC"

# #977 P2: the disc's loopback range server (range math, 404 for an unknown or earlier path, methods, loopback-only
# peers), a file read across its runs, the ffconcat script text, the payload's pick, and the fixture image served
# end to end on a real listener.
OUTDSRV="$(mktemp -d)/disc-server-check"
xcrun swiftc -o "$OUTDSRV" \
  Dobby/Disc/DiscSource.swift Dobby/Disc/UDFImage.swift Dobby/Disc/BDMV.swift Dobby/Disc/DiscRangeServer.swift \
  Dobby/Disc/DiscPlay.swift Dobby/Disc/DiscMenu.swift Tests/DiscServerCheck.swift
"$OUTDSRV"

# #984: the per-disc BD-J store (Caches/bdj/<disc id>: ids, folders, the LRU prune to the cap, host presence).
OUTBDJS="$(mktemp -d)/disc-bdj-store-check"
xcrun swiftc -o "$OUTBDJS" Dobby/Disc/DiscBDJStore.swift Tests/DiscBDJStoreCheck.swift
"$OUTBDJS"

# #978: the HDMV disc menu's pure parts (the hdmvMenu/bdj rule over index and movie object bytes, the titles answer's
# flags, the menu-or-main-film fallback, the overlay canvas, key/pad/Back/tap mapping). libbluray itself is iOS only
# (Vendor/Bluray.xcframework), so its open and play over a disc are not run here.
OUTDMENU="$(mktemp -d)/disc-menu-check"
xcrun swiftc -o "$OUTDMENU" \
  Dobby/Disc/DiscSource.swift Dobby/Disc/UDFImage.swift Dobby/Disc/BDMV.swift Dobby/Disc/DiscRangeServer.swift \
  Dobby/Disc/DiscMenu.swift Tests/DiscMenuCheck.swift
"$OUTDMENU"

# #978: pin the wiring of those rules: the coordinator's menu open, the titles answer's flags, the key and tap routes.
python3 - <<'DISCMENUWIRINGPY'
import sys
def fail(m):
    print("FAIL: " + m)
    sys.exit(1)
coord = open("Dobby/Playback/PlaybackCoordinator.swift").read()
play = open("Dobby/Disc/DiscPlay.swift").read()
ctl = open("Dobby/Playback/PlayerControls.swift").read()
bar = open("Dobby/Playback/ControlBar.swift").read()
if "DiscMenuRule.playsMenu(isoMode: r.isoMode, engine: DiscMenuRule.engine, opened: s.info,\n                                      bdjHost: DiscMenuRule.bdjHost)," not in coord:
    fail("the coordinator must open the menu only by DiscMenuRule.playsMenu, with the BD-J host (#985: else a BD-J disc plays the main film)")
if 'if req.disc.isoMode == "menu" {' not in coord or "self.startDiscMenu(menu.session, url: menu.url, req: req)" not in coord:
    fail("a menu payload must try the menu before the main film")
if "DiscMenuRule.answerFlags(await menuInfo(disc), engine: DiscMenuRule.engine, bdjHost: DiscMenuRule.bdjHost)" not in play:
    fail("the titles answer's menu flags must come from DiscMenuRule.answerFlags, bdj from the BD-J host (#984)")
if "        if discMenuKey(key) { return true }" not in ctl or "DiscMenuInput.keyGoesToMenu(nav, live: pb.discMenu != nil," not in ctl:
    fail("the key router must send keys to a live menu by DiscMenuInput.keyGoesToMenu")
if "DiscMenuInput.tapGoesToMenu(live: playback.discMenu != nil, overlayShown: playback.discMenuOverlay != nil," not in bar:
    fail("a tap must reach a live menu by DiscMenuInput.tapGoesToMenu")
bdj = open("Dobby/Disc/DiscBDJ.swift").read()
session = open("Dobby/Disc/DiscMenuSession.swift").read()
if "        return dobby_bdj_confine(disc.folder.path, nil) == JNI_OK\n" not in bdj:
    fail("DiscBDJ.prepare must end by confining the disc's code to its store, and fail when it cannot (#985)")
if "if info.bdj { guard DiscBDJ.prepare(bd) else { return nil } }" not in session:
    fail("a BD-J disc must not play when DiscBDJ.prepare fails (#985: no store confinement, no BD-J)")
print("PASS: the disc menu's rules are wired into the player, the titles answer, keys and taps (#978)")
menu = open("Dobby/Disc/DiscMenu.swift").read()
# #985: BD-J is ON now the sandbox hooks the file mutators too (delete, rename, mkdir, setters; links refused).
if "enum BDJGate {\n    static let enabled = true\n}" not in menu:
    fail("the shipped BDJGate must be on (#985: the Xlet sandbox confines opens, mutators, network and native loads)")
if "        guard BDJGate.enabled, available else { attached = false; return false }\n" not in bdj:
    fail("DiscBDJ.attach must refuse BD-J (no JVM) when BDJGate is off")
if "static var bdjHost: Bool { BDJGate.enabled && DiscBDJ.available }" not in menu:
    fail("DiscMenuRule.bdjHost must be false when BDJGate is off")
if "engine && gate && bdjHost && (info?.bdj ?? false)" not in menu or "return opened.bdj ? gate && bdjHost : opened.hdmvMenu" not in menu:
    fail("the titles answer and the menu rule must say no BD-J when BDJGate is off")
print("PASS: a BD-J disc plays only after its code is confined to the disc's store (#985)")
print("PASS: BD-J is on in this build, behind the gate that would turn it off whole (#985), and the player passes the host")
DISCMENUWIRINGPY

# #977 P3: the pure checks above guard only if the app calls them. Pin the wiring: each disc titles arm of
# WebBridge.dispatch checks the main frame and DiscTitlesBridge.callbackOK before it answers, and the More menu's
# rows come from MoreMenuState.rows with the player's chapters.
python3 - <<'DISCWIRINGPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
bridge = strip_swift(open("Dobby/Web/WebBridge.swift").read(), "WebBridge.swift")
menu = strip_swift(open("Dobby/Playback/MoreMenu.swift").read(), "MoreMenu.swift")
def fail(msg):
    sys.stderr.write("FAIL: %s (#977)\n" % msg)
    sys.exit(1)
guard = '            guard mainFrame, let p = payload as? [String: Any], DiscTitlesBridge.callbackOK(p["cb"]) else { return }\n'
for case, call in (('discTitles', 'imageRequest'), ('discFolderTitles', 'folderRequest')):
    arm = '        case "%s":\n' % case
    if bridge.count(arm) != 1:
        fail("WebBridge.dispatch needs exactly one %r arm" % case)
    body = bridge.split(arm, 1)[1].split("\n        case ", 1)[0]
    answer = "answerDiscTitles(DiscTitlesBridge.%s(" % call
    if answer not in body:
        fail("the %s arm must answer with DiscTitlesBridge.%s" % (case, call))
    if body.count(guard) != 1 or body.index(guard) > body.index(answer):
        fail("the %s arm must check the main frame and the callback name before it answers" % case)
if bridge.count("answerDiscTitles(") != 3:
    fail("answerDiscTitles is called from the two guarded arms only")
if menu.count("    var moreRows: [MoreMenuRow] { MoreMenuState.rows(hasChapters: !chapters.isEmpty, discMenu: playback?.discMenu != nil) }\n") != 1:
    fail("the More menu's rows must be MoreMenuState.rows(hasChapters: !chapters.isEmpty, discMenu: playback?.discMenu != nil)")
if menu.count("        case .popupMenu: playback?.discMenuPopupPress(); moreOpen = false\n") != 1:
    fail("#978: the Pop-up menu row must call the disc menu's pop-up")
print("PASS: the disc titles arms check the main frame and callback name before answering, and the Chapters row follows the chapters (#977)")
DISCWIRINGPY

# #466: the Mac OSD's pure-logic files (no SwiftUI / KSPlayer import), one check each. The
# entries that own them (E3 #468, E6 #471, E7 #472) fill the files and their checks.
for PURE in SubtitleOrdering SubsDelayModel AspectModel AudioTrackLabel StyleSheet MoreMenuModel PauseInfoModel TrackPreference OnDeviceRouting; do
  OUTP="$(mktemp -d)/$PURE-check"
  xcrun swiftc -o "$OUTP" Dobby/Playback/LanguageCodes.swift "Dobby/Playback/$PURE.swift" "Tests/${PURE}Check.swift"
  "$OUTP"
done

# #1064, #1065: the lane itself, with stand-ins for Python and the dub lookup, its settings (dub.conf) beside the program,
# and a scratch home for its cache.
OUTL="$(mktemp -d)"
printf 502 > "$OUTL/dub.conf"
xcrun swiftc -o "$OUTL/lane-check" Dobby/Playback/OnDeviceRouting.swift Dobby/Web/OnDeviceLane.swift Tests/OnDeviceLaneCheck.swift
CFFIXED_USER_HOME="$OUTL" "$OUTL/lane-check"

# #1065: a dub play: its rules, then their call sites in the coordinator.
xcrun swiftc -o "$OUTL/dub-check" Dobby/Playback/DubPlayback.swift Dobby/Playback/PlayNativePayload.swift \
  Dobby/Playback/SkipSegments.swift Tests/DubPlaybackCheck.swift
"$OUTL/dub-check"
python3 - <<'DUBWIRINGPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
src = strip_swift(open("Dobby/Playback/PlaybackCoordinator.swift").read(), "PlaybackCoordinator.swift")
for text, why in [
    ("url=\\(req.dub == true ? \"<dub>\" : ", "the play line has no address"),
    ("        options.referer = req.dub == true ? nil : ", "no referer goes along"),
    ("        options.userAgent = req.dub == true ? \"KSPlayer\" : ", "the player goes by its own name"),
    ("        KSOptions.logger = AddressFreeLog(KSOptions.logger)\n", "the player's own log is filtered"),
    ("        if req.dub == true { AddressFreeLog.hides = true }\n", "from the first dub on"),
    ("message: Self.hides ? DubPlayback.safeLog(message.description) : message", "by the checked rule"),
    ("        if req.dub == true { captionsOff(p) }", "no caption track of the stream by itself"),
    ("        let current = dub ? remotePosition : current\n", "the player's own clock, not the length reported at the end"),
    ("        if dub { options.startPlayTime = current }\n", "the second engine goes on at the same place"),
    ("            if failed {\n                emit(\"dobbyNativePlaybackEnded\", completed: false, extra: [\"errorCode\": DubPlayback.errorCode])\n"
     "                clear()\n                return\n", "a failed end is told to the page, once"),
    ("    func play(_ req: PlayNativePayload) {\n        watchDub(false)\n", "another play stops the watch"),
    ("    private func clear() {\n        watchDub(false)\n", "the end stops the watch"),
    ("        watchDub(req.dub == true)\n", "only a dub is watched"),
]:
    if src.count(text) != 1:
        sys.stderr.write("FAIL: %s: expected exactly one %r (#1065)\n" % (why, text))
        sys.exit(1)
if "payload: \\(" in open("Dobby/Web/WebBridge.swift").read():
    sys.stderr.write("FAIL: a payload the bridge cannot read must not be logged (#1065)\n")
    sys.exit(1)
print("PASS: the player follows the dub rules, and logs no address of one (#1065)")
# #1073: every play, before any early return of the time report: KSPlayerLayer's 0.1 s timer runs while it is buffering too.
for text, why in [
    ("total: TimeInterval) {\n        wakeLoadedPlayer()\n", "a seek within a full buffer plays on, in every film"),
    ("    private func wakeLoadedPlayer() {\n        guard let layer = player.playerLayer, layer.state == .buffering, "
     "layer.player.playbackState == .playing,\n              let engine = (layer.player as? KSAVPlayer)?.player,\n"
     "              engine.rate == 0, let item = engine.currentItem, item.isPlaybackLikelyToKeepUp else { return }\n"
     "        item.willChangeValue(for: \\.loadedTimeRanges)\n        item.didChangeValue(for: \\.loadedTimeRanges)\n",
     "only a player that should play and has the data: not a paused one, nor a seek that is loading"),
]:
    if src.count(text) != 1:
        sys.stderr.write("FAIL: %s: expected exactly one %r (#1073)\n" % (why, text))
        sys.exit(1)
print("PASS: a seek within a full buffer plays on, in every film (#1073)")
DUBWIRINGPY

# #1065: the two build scripts on scratch folders: the four sources as one file, a stand-in the lane compiles with when
# there is no checkout, no rewrite without a change; the settings from the environment, then the local file, then none
# (and no old ones left), with no value printed.
SCR="$PWD/scripts" W="$(mktemp -d)"
mkdir -p "$W/app" "$W/src"
dubfail() { echo "FAIL: $1 (#1065)"; exit 1; }
env -u DUB_SOURCE_DIR SRCROOT="$W/app" bash "$SCR/copy-dub-source.sh" > "$W/log" 2>&1 || dubfail "copy-dub-source.sh must not fail without a checkout"
grep -q "^warning: copy-dub-source" "$W/log" || dubfail "a build without a checkout must say so"
sed "/^struct DubAnswers/,/^}/d" Tests/OnDeviceLaneCheck.swift > "$W/LaneCheck.swift"
sed "/#1065: the dub paths/,/#1065: no search was started/d" "$W/LaneCheck.swift" > "$W/Lane.swift"
xcrun swiftc -typecheck Dobby/Playback/OnDeviceRouting.swift Dobby/Web/OnDeviceLane.swift "$W/app/Generated/DubAnswers.swift" "$W/Lane.swift" \
  || dubfail "the lane must compile with the stand-in"
for f in HTTPHop DubLane DubFilms DubAnswers; do echo "// $f" > "$W/src/$f.swift"; done
SRCROOT="$W/app" DUB_SOURCE_DIR="$W/src" bash "$SCR/copy-dub-source.sh" > /dev/null
[ "$(grep -c "^// " "$W/app/Generated/DubAnswers.swift")" = 4 ] || dubfail "the four sources must be in the one file"
touch -t 200001010000 "$W/app/Generated/DubAnswers.swift"
SRCROOT="$W/app" DUB_SOURCE_DIR="$W/src" bash "$SCR/copy-dub-source.sh" > /dev/null
[ "$(date -r "$W/app/Generated/DubAnswers.swift" +%Y)" = 2000 ] || dubfail "an unchanged file must not be written again"
conf() { SRCROOT="$W/app" TARGET_BUILD_DIR="$W/out" UNLOCALIZED_RESOURCES_FOLDER_PATH=res bash "$SCR/copy-dub-conf.sh" >> "$W/log" 2>&1; }
mkdir -p "$W/dobby/linux"; echo "token=invented-local" > "$W/dobby/linux/dub-apple.local.conf"
DOBBY_DUB_CONF="$(printf "url=a=b c\ntoken=invented-env")" conf
[ "$(cat "$W/out/res/dub.conf")" = "$(printf "url=a=b c\ntoken=invented-env")" ] || dubfail "the environment's settings must be written as they are"
DOBBY_DUB_CONF="" conf
[ "$(cat "$W/out/res/dub.conf")" = "token=invented-local" ] || dubfail "without them the local file is taken"
rm "$W/dobby/linux/dub-apple.local.conf"
DOBBY_DUB_CONF="" conf
[ ! -e "$W/out/res/dub.conf" ] || dubfail "a build without settings must not keep old ones"
! grep -q "invented" "$W/log" || dubfail "a build script printed a value"
[ "$(grep -c "DOBBY_DUB_CONF" .github/workflows/testflight.yml)" = 1 ] && sed -n "/name: Archive/,/run: |/p" .github/workflows/testflight.yml \
  | grep -q "DOBBY_DUB_CONF: \${{ secrets.DOBBY_DUB_CONF }}" || dubfail "the secret goes to the Archive step only"
echo "PASS: the dub lookup and its settings are built in when they are there, and no value is printed (#1065)"

# #586: the subtitle mode: the payload field read with its default (missing or unknown is on) and
# the auto-pick it gates (TrackPreference.pickSubtitle), off picks nothing, forced only a forced track.
OUTM="$(mktemp -d)/subtitle-mode-check"
xcrun swiftc -o "$OUTM" Dobby/Playback/LanguageCodes.swift Dobby/Playback/TrackPreference.swift \
  Dobby/Playback/PlayNativePayload.swift Dobby/Playback/SkipSegments.swift Tests/SubtitleModeCheck.swift
"$OUTM"

# #586: the pure pick is only a guard if the coordinator calls it. Pin the three auto-pick gates:
# the preferred-language pick goes through pickSubtitle with the payload's mode, the page default
# flag selects only in on mode, and KSPlayer's own first-track fallback is on only in on mode.
python3 - <<'SUBTITLEMODEWIRINGPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
src = strip_swift(open("Dobby/Playback/PlaybackCoordinator.swift").read(), "PlaybackCoordinator.swift")
def fail(msg):
    sys.stderr.write("FAIL: %s (#586)\n" % msg)
    sys.exit(1)
pins = [
    ("        subtitleMode = SubtitleMode(req.subtitleMode)\n", "every open reads the payload's mode"),
    ("        let mode = subtitleMode\n", "applyPreferredTracks uses the play's mode"),
    ("        let pageFlagged = mode == .on && (req.subs?.contains { $0.isDefault == true } ?? false)\n",
     "the page default flag stands only in on mode"),
    ("        options.autoSelectEmbedSubtitle = subtitleMode == .on\n",
     "KSPlayer's own embedded fallback runs only in on mode, set on every open"),
    ("        if let selected, subtitleMode == .on { player.subtitleModel.selectedSubtitleInfo = selected }\n",
     "applyInitialSubtitles selects the flagged track only in on mode"),
]
for line, what in pins:
    if src.count(line) != 1:
        fail(what + ": expected exactly one %r" % line.strip())
if src.count("TrackPreference.pickSubtitle(") != 1 or "priority: subPriority, mode: mode)" not in src \
        or "TrackPreference.pick(pickable" in src or src.count("autoSelectEmbedSubtitle") != 2:
    fail("the subtitle auto-pick must go through pickSubtitle with the payload's mode, once, and only the open and startAudio (#1052) may set autoSelectEmbedSubtitle")
print("PASS: the subtitle auto-pick, the page default flag and KSPlayer's embedded fallback are gated on subtitleMode (#586)")
SUBTITLEMODEWIRINGPY

# #1052: no subtitle by itself over Bulgarian audio, when the page asks: decided once, from the audio that starts,
# before any subtitle is picked; then the play's mode is off in every place that starts one, and the page is told.
python3 - <<'BGAUDIOWIRINGPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
src = strip_swift(open("Dobby/Playback/PlaybackCoordinator.swift").read(), "PlaybackCoordinator.swift")
for text, why in [
    ("            if resumeSeconds == nil { startAudio() }\n            if resumeSeconds == nil { applyInitialSubtitles() }\n"
     "            if resumeSeconds == nil { applyPreferredTracks() }\n", "the audio is settled before any subtitle, on the first open only"),
    ("            on = audio[i]\n            if !audio[i].isEnabled { p.select(track: audio[i]) }\n", "the audio that starts is the preferred one"),
    ("        guard let ask = req.bgAudioQuiet else { return }\n", "an older page changes nothing"),
    ("audioTracks: audio.count, named: ask == \"named\")\n        bgAudio = quiet\n        guard quiet else { return }\n"
     "        subtitleMode = .off\n        options.autoSelectEmbedSubtitle = false\n", "Bulgarian audio plays as with subtitles Off"),
    ("                item.select(nil, in: group)\n", "AVPlayer's own caption pick is taken back"),
    ("        subtitleMode = SubtitleMode(req.subtitleMode)\n        bgAudio = nil\n", "the next play decides again"),
    ("        if let bgAudio { report[\"bgAudio\"] = bgAudio }\n", "the page is told in the subtitle tracks report"),
    ("        if req.bgAudioQuiet != nil || req.bgAudioCheck == true,", "#1070: only a page that asked is told that the file has none"),
    ("TrackPreference.noBulgarianAudio(p.tracks(mediaType: .audio).map { ($0.languageCode, $0.name) }) { report[\"bgAudioNone\"] = true }\n", "#1070: from every audio track"),
]:
    if src.count(text) != 1:
        sys.stderr.write("FAIL: %s: expected exactly one %r (#1052)\n" % (why, text))
        sys.exit(1)
if src.count("startAudio()") != 2 or src.count("subtitleMode = .off") != 1:
    sys.stderr.write("FAIL: the starting audio is judged in one place, once per play (#1052)\n")
    sys.exit(1)
print("PASS: Bulgarian audio starts without a subtitle when the page asks, and the page is told (#1052)")
BGAUDIOWIRINGPY

# #1034: a show keeps its subtitles and stretching: the pure rules (TrackPreferenceCheck, SubtitleModeCheck,
# AspectModelCheck) only hold if the player calls them. A hand pick, and nothing else, goes through pickSubtitle.
python3 - <<'SHOWCHOICEWIRINGPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
src = {}
for path in ("Dobby/Playback/PlaybackCoordinator.swift", "Dobby/Playback/SubtitleSheet.swift", "Dobby/Playback/AspectSheet.swift"):
    src[path] = strip_swift(open(path).read(), path)
pc, sheet, aspect = src.values()
for text, needle, count, why in [
    (pc, "        if let i = like ?? auto {\n", 1, "the show's own pick comes before the automatic rule"),
    (pc, "        let like = pageFlagged && req.subtitlePick?.online == true ? nil : TrackPreference.pickLike(\n", 1,
     "the show's own pick is read in every mode"),
    (pc, "pickSubtitle(nil)", 1, "a remote's Off is a hand pick"),
    (pc, "pickSubtitle(infos[i])", 1, "a remote's track is a hand pick"),
    (pc, "window.dobbyNativeSubtitlePicked(", 1, "one place tells the page"),
    (sheet, "p.pickSubtitle(info)\n", 1, "the sheet's track rows are hand picks"),
    (sheet, "p.pickSubtitle(nil)\n", 1, "the sheet's Off is a hand pick"),
    (sheet, "selectedSubtitleInfo = ", 0, "the sheet selects through pickSubtitle only"),
    (aspect, "            if req.allowBookmarks == true, req.videoId == nil, req.isoUrl == nil, req.isoFiles == nil {\n", 1,
     "no show key for a trailer, YouTube or a disc"),
    (aspect, "aspect.showKey = StretchMemory.showKey(imdbId: req.video?.imdbId, type: req.video?.type)\n", 1, "the session gets its show key"),
    (aspect, "aspect.restore(from: &memory, ", 1, "the session starts from the show's row"),
    (aspect, "?? (aspect.showKey.isEmpty ? nil : \"stretchV\")\n", 1, "width and position are kept for a show"),
]:
    if text.count(needle) != count:
        sys.stderr.write("FAIL: %s: expected %d of %r, found %d (#1034)\n" % (why, count, needle, text.count(needle)))
        sys.exit(1)
print("PASS: a hand pick is told to the page, the show's subtitle pick and stretching are read at the start of a play (#1034)")
SHOWCHOICEWIRINGPY

# #613: the lifecycle policy (keep audio in the background, park the FFmpeg engine's video, resync
# on return with a seek to a keyframe), then its wiring in the coordinator: background play on, both
# notifications routed to the policy, the parked track discarded and re-enabled, the seek kept.
OUTBG="$(mktemp -d)/background-video-check"
xcrun swiftc -o "$OUTBG" Dobby/Playback/BackgroundVideo.swift Tests/BackgroundVideoCheck.swift
"$OUTBG"
python3 - <<'BACKGROUNDVIDEOWIRINGPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
src = strip_swift(open("Dobby/Playback/PlaybackCoordinator.swift").read(), "PlaybackCoordinator.swift")
def fail(msg):
    sys.stderr.write("FAIL: %s (#613)\n" % msg)
    sys.exit(1)
pins = [
    ("        KSOptions.canBackgroundPlay = true\n", "KSPlayer must not pause on didEnterBackground"),
    ("UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in\n"
     "            MainActor.assumeIsolated { self?.parkVideo() }\n", "didEnterBackground parks the video"),
    ("UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in\n"
     "            MainActor.assumeIsolated { self?.resumeVideo() }\n", "willEnterForeground resumes the video"),
    ("        guard backgroundVideo.enterBackground(ffmpegEngine: p is KSMEPlayer, videoTrack: video), let video else { return }\n"
     "        video.isEnabled = false\n", "the policy decides and the parked track is discarded"),
    ("        guard let video = backgroundVideo.enterForeground(currentTracks: tracks) as? MediaPlayerTrack,\n", "the policy hands back the parked track"),
    ("        video.isEnabled = true\n", "the parked track is re-enabled"),
    ("            layer.seek(time: t, autoPlay: layer.state.isPlaying) { _ in }\n", "the return seeks to the current time, keeping pause"),
]
for line, what in pins:
    if src.count(line) != 1:
        fail(what + ": expected exactly one %r" % line.strip())
if src.index("        video.isEnabled = true\n") > src.index("            layer.seek(time: t, autoPlay:"):
    fail("the track must be re-enabled before the resync seek, or the seek restarts without video packets")
if src.count("canBackgroundPlay") != 1:
    fail("nothing else may set KSOptions.canBackgroundPlay")
print("PASS: background play on, the FFmpeg engine's video parked in the background and resynced on return (#613)")
BACKGROUNDVIDEOWIRINGPY

# #560: the intro / recap skip and next-episode model (SkipSegments.swift, pure), with the play
# payload it decodes from (PlayNativePayload.swift), so an absent or malformed skip is pinned too.
OUTS="$(mktemp -d)/skip-segments-check"
xcrun swiftc -o "$OUTS" Dobby/Playback/SkipSegments.swift Dobby/Playback/PlayNativePayload.swift Tests/SkipSegmentsCheck.swift
"$OUTS"

# #645: SponsorBlock on the native YouTube player (SponsorBlock.swift, pure): the payload's sponsorBlock settings,
# the segments request and its category filter, the skip at the [start, end) boundary, one toast per entry.
# SPONSORWIRINGPY pins the tick to it.
OUTSB="$(mktemp -d)/sponsor-block-check"
xcrun swiftc -o "$OUTSB" Dobby/Playback/SkipSegments.swift Dobby/Playback/PlayNativePayload.swift \
  Dobby/Playback/SponsorBlock.swift Tests/SponsorBlockCheck.swift
"$OUTSB"
python3 - <<'SPONSORWIRINGPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

def fail(msg):
    sys.stderr.write("FAIL: %s (#645)\n" % msg)
    sys.exit(1)

src = {}
for path in ("Dobby/Playback/SkipOverlay.swift", "Dobby/Playback/PlayerControls.swift"):
    src[path] = strip_swift(open(path).read(), path)
overlay, controls = src["Dobby/Playback/SkipOverlay.swift"], src["Dobby/Playback/PlayerControls.swift"]
pins = [
    (controls, "skipTick(current: current) }", "the playback tick runs skipTick"),
    (overlay, "        sponsorTick(current: current)\n    }\n", "skipTick runs sponsorTick on every tick"),
    (overlay, "SponsorBlock.segmentsURL(videoId: req.videoId, config: req.sponsorBlock)",
     "a new playback asks for its own video's segments with the payload's settings"),
    (overlay, "SponsorBlock.segments(from: data, categories: categories)", "the response keeps the enabled categories"),
    (overlay, "guard let self, self.sponsor.ref == ref else { return }", "a late response for an older playback is dropped"),
    (overlay, "        p.seek(to: skip.seek)\n        if let toast = skip.toast { flash(toast) }\n",
     "a skip seeks and toasts"),
]
for text, needle, why in pins:
    if text.count(needle) != 1:
        fail("%s: expected 1 of %r, found %d" % (why, needle, text.count(needle)))
print("PASS: the playback tick drives the SponsorBlock fetch and skip (#645)")
SPONSORWIRINGPY

# #541: the remote control's pure half (RemoteControl.swift): remoteCommand parsing and clamping, the track label
# re-check, a tick after every command, the sender's view, ended dismissing the remote player, each control's
# window.dobbyRemoteControl call. REMOTEWIRINGPY pins the app to it.
OUTR="$(mktemp -d)/remote-control-check"
xcrun swiftc -o "$OUTR" Dobby/Playback/RemoteControl.swift Tests/RemoteControlCheck.swift
"$OUTR"

python3 - <<'REMOTEWIRINGPY'
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

def fail(msg):
    sys.stderr.write("FAIL: %s (#541)\n" % msg)
    sys.exit(1)

def need(text, needle, count, why):
    if text.count(needle) != count:
        fail("%s: expected %d of %r, found %d" % (why, count, needle, text.count(needle)))

src = {}
for path in ("Dobby/Web/WebBridge.swift", "Dobby/Playback/PlaybackCoordinator.swift", "Dobby/ContentView.swift",
             "Dobby/Playback/RemotePlayerView.swift"):
    src[path] = strip_swift(open(path).read(), path)
bridge, pc = src["Dobby/Web/WebBridge.swift"], src["Dobby/Playback/PlaybackCoordinator.swift"]
content, view = src["Dobby/ContentView.swift"], src["Dobby/Playback/RemotePlayerView.swift"]

# The three bridge actions reach the receiver and the sender's model.
for action, member in (("remoteCommand", "remoteCommand"), ("openRemotePlayer", "remote.open"),
                       ("remotePlayerState", "remote.update")):
    need(bridge, '        case "%s":\n            if let json = payload as? String { playback.%s(json) }\n' % (action, member), 1,
         "WebBridge.dispatch must hand %s to playback.%s" % (action, member))
# Receiver: every command runs through RemoteControl.run, which ticks after it (RemoteControlCheck). Every
# progress tick goes through remoteTick, so the 5 s one carries paused and tracks too, and a pause or resume
# from any source ticks at once.
need(pc, "        let result = RemoteControl.run(json, on: self)\n", 1, "remoteCommand must run RemoteControl.run")
need(pc, 'emit("dobbyNativePlaybackProgress"', 1, "the progress tick must have one emitter, remoteTick")
need(pc, '        emit("dobbyNativePlaybackProgress", completed: false,\n'
         '             extra: ["paused": paused, "tracks": RemoteControl.tracksPayload(audio: audio, subtitle: subtitle)])\n',
     1, "remoteTick must send paused and tracks")
need(pc, "        if abs(current - lastReportSec) >= 5 {\n            lastReportSec = current\n            remoteTick()\n        }\n",
     1, "onProgress must tick through remoteTick every 5 s, a seek back included")
need(pc, "        if didSeekToStart, (state == .paused) != lastPaused { remoteTick(paused: state == .paused) }\n", 1,
     "onStateChanged must tick on a pause or a resume")
# Sender: each control's own call reaches the page; the player is presented on iOS; the view's controls all go
# through RemotePlayerModel.press (the path RemoteControlCheck covers), never around it.
need(bridge, "            self?.webView?.evaluateJavaScript(button.js) { result, _ in\n", 1,
     "the remote player's send must evaluate the control's dobbyRemoteControl call")
need(content, "            #if os(iOS)\n", 1, "ContentView's one iOS block")
i = content.index("            #if os(iOS)\n")
if "            RemotePlayerView(model: playback.remote)\n            #endif\n" not in content[i:i + 300]:
    fail("ContentView must present RemotePlayerView(model: playback.remote) in its iOS block")
if re.search(r"\.send\b|callJS|evaluateJavaScript", view):
    fail("RemotePlayerView must reach the page only through model.press")
print("PASS: remoteCommand runs through RemoteControl.run and every progress tick, the 5 s one and a pause or "
      "resume, carries paused and tracks; openRemotePlayer and remotePlayerState reach the native remote player, "
      "which ContentView presents on iOS and whose controls go through RemotePlayerModel.press (#541)")
REMOTEWIRINGPY

OUT6="$(mktemp -d)/offline-store-path-check"
xcrun swiftc -o "$OUT6" \
  Dobby/Offline/OfflinePathAnchor.swift Tests/OfflineStorePathCheck.swift
"$OUT6"

# #125 review: anchorOfflinePath is correct only because OfflineStore.root ends in
# /Offline and the anchor splits on that same literal. Pin both ends so a reshaped
# root or a changed split marker goes red instead of silently doubling a segment.
python3 - <<'OFFLINEROOTPY'
import sys

store = open("Dobby/Offline/OfflineStore.swift").read()
anchor = open("Dobby/Offline/OfflinePathAnchor.swift").read()

if 'root = docs.appendingPathComponent("Offline", isDirectory: true)' not in store:
    sys.stderr.write("FAIL: OfflineStore.root no longer ends in /Offline, the path anchor contract is broken (#125)\n")
    sys.exit(1)
if 'stored.range(of: "/Offline/")' not in anchor:
    sys.stderr.write("FAIL: anchorOfflinePath no longer splits on the /Offline/ literal that OfflineStore.root ends in (#125)\n")
    sys.exit(1)

print("PASS: OfflineStore.root ends in /Offline and anchorOfflinePath splits on that literal (#125)")
OFFLINEROOTPY

# #243: OfflineStore's latent defects (#242), against the real class. D1 a book start gets a
# book error event (#508: every one, books came from the retired Pi), D2 a transfer landing after its cancel leaves no bytes behind
# while an owned file stays, D3 a failed index.json write gets an error event. The store writes
# under Documents/Offline, so the check runs in a scratch CFFIXED_USER_HOME and refuses to start
# without one. D4: the injected _setOffline push re-renders the Offline Books section when the
# finished set changes, run in JavaScriptCore against a stub page with and without the PWA's
# refreshOfflineBooksSection. Round 2 review: every id-built path stays inside Offline (".", "..",
# "../x" refused at start, late transfer and cancel), a nested author/title id still works, and a
# failed save still pushes the index and, on a book cancel, carries the book kind.
OUT9="$(mktemp -d)/offline-store-check"
xcrun swiftc -o "$OUT9" \
  Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Playback/PlayNativePayload.swift Dobby/Playback/SkipSegments.swift \
  Dobby/Offline/OfflinePathAnchor.swift Dobby/Offline/OfflineStore.swift Tests/OfflineStoreCheck.swift
CFFIXED_USER_HOME="$(mktemp -d)" "$OUT9"

OUT10="$(mktemp -d)/bridge-injection-check"
xcrun swiftc -o "$OUT10" -framework WebKit -framework JavaScriptCore \
  Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Web/BridgeInjection.swift Tests/BridgeInjectionCheck.swift
"$OUT10"

# #646: the core package is arm64 only, and the Mac release is universal. The x86_64 half must compile
# the core lane with no core import or symbol (CoreBridge's stub) and its bridge must say ytCore false.
# The x86_64 check binary runs under Rosetta.
OUT10X="$(mktemp -d)"
xcrun swiftc -target x86_64-apple-macos14 -o "$OUT10X/bridge-injection-check" -framework WebKit -framework JavaScriptCore \
  Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Web/BridgeInjection.swift Tests/BridgeInjectionCheck.swift
[ "$(lipo -archs "$OUT10X/bridge-injection-check")" = x86_64 ] || { echo "FAIL: #646 bridge check is not x86_64" >&2; exit 1; }
arch -x86_64 "$OUT10X/bridge-injection-check" youTubeFetchesGoToTheCoreOnlyPiLess
xcrun swiftc -target x86_64-apple-macos14 -emit-library -o "$OUT10X/core-lane.dylib" \
  Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Web/ApiSchemeHandler.swift Dobby/Core/CoreStore.swift \
  Dobby/Core/CoreBridge.swift
if nm -u "$OUT10X/core-lane.dylib" | grep -E '_(ytcore|graal)_'; then
  echo "FAIL: #646 the x86_64 core lane references core symbols" >&2; exit 1
fi
echo "PASS: #646 x86_64 bridge says ytCore false and its core lane links without the core"

# #243 D4, the construct itself (the behaviour is BridgeInjectionCheck above): _setOffline keys the
# finished set (complete entries by id, cover and meta, sorted), assigns the cache, then calls
# window.refreshOfflineBooksSection only when that key changed, behind a typeof guard, inside the
# window.Dobby literal, and nothing else in the Swift sources reaches that name. PWA end: the one
# top-level function refreshOfflineBooksSection() in 12-service-worker-offline.js, defined
# nowhere else under js/. Ceiling: textual; the PWA half SKIPs without a dobby checkout.
SETOFFLINE_PUB="${DOBBY_PUBLIC_DIR:-$PWD/../dobby/Sources/DobbyServer/Public}" \
python3 - <<'SETOFFLINEREFRESHPY'
import glob
import os
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
from js_strip import strip_js

def fail(msg):
    sys.stderr.write("FAIL: %s (#243)\n" % msg)
    sys.exit(1)

src = {}
for path in sorted(glob.glob("Dobby/**/*.swift", recursive=True)):
    with open(path, encoding="utf-8") as f:
        src[path] = strip_swift(f.read(), path).split("\n")
inject = src["Dobby/Web/BridgeInjection.swift"]
MEMBER = [
    "            _setOffline: function (arr) {",
    "              var done = function (a) { return a.filter(function (e) { return e && e.status === 'complete'; })"
    ".map(function (e) { return [e.id, e.cover || '', e.meta || ''].join('\\\\t'); }).sort().join('\\\\n'); };",
    "              var before = done(this._offline);",
    "              this._offline = Array.isArray(arr) ? arr : [];",
    "              if (done(this._offline) !== before && typeof window.refreshOfflineBooksSection === 'function') "
    "window.refreshOfflineBooksSection();",
    "            },"]
lit = [i for i, l in enumerate(inject) if l == "          window.Dobby = {"]
end = [i for i, l in enumerate(inject) if l == "          };" and lit and i > lit[0]]
at = [i for i, l in enumerate(inject) if re.match(r"\s*_setOffline\s*:", l)]
if len(lit) != 1 or not end or len(at) != 1 or not lit[0] < at[0] < end[0] \
        or inject[at[0]:at[0] + len(MEMBER)] != MEMBER:
    fail("_setOffline must key the finished set, assign the cache, then call "
         "window.refreshOfflineBooksSection only when that set changed and behind its typeof guard, "
         "inside the window.Dobby literal: %r" % (inject[at[0]:at[0] + len(MEMBER)] if at else None))
reach = [(p, i) for p, ls in src.items() for i, l in enumerate(ls) if "refreshOfflineBooksSection" in l]
if reach != [("Dobby/Web/BridgeInjection.swift", at[0] + 4)]:
    fail("refreshOfflineBooksSection must be reached from _setOffline only: %s" % reach)

pub = os.environ.get("SETOFFLINE_PUB", "")
if not os.path.isfile(os.path.join(pub, "js", "12-service-worker-offline.js")):
    print("PASS: _setOffline refreshes the Offline Books section when the finished set changes, behind a typeof guard (#243)")
    print("SKIP: no dobby checkout at %r; the PWA half of the #243 D4 check needs it" % pub)
    sys.exit(0)
defs = []
for path in sorted(glob.glob(os.path.join(pub, "js", "*.js"))):
    with open(path, encoding="utf-8") as f:
        js = strip_js(f.read()).split("\n")
    defs += [(os.path.basename(path), l) for l in js if re.search(r"\bfunction\s+refreshOfflineBooksSection\b|\brefreshOfflineBooksSection\s*=", l)]
if defs != [("12-service-worker-offline.js", "function refreshOfflineBooksSection() {")]:
    fail("the PWA must define refreshOfflineBooksSection once, as a top-level function in "
         "12-service-worker-offline.js (a window property the wrapper can reach): %s" % defs)
print("PASS: _setOffline refreshes the Offline Books section when the finished set changes, behind "
      "a typeof guard, and the PWA "
      "defines that function once at the top level (#243)")
SETOFFLINEREFRESHPY

# #243 review: saveIndex writes index.json with options: .atomic, its first line, and nothing else
# writes that file. The atomic write is the truncation guard: a partial plain write on a full disk
# leaves an index.json that no longer decodes, and the next launch starts with no entries at all.
# A real ENOSPC cannot be staged cheaply, so this one is textual.
python3 - <<'OFFLINEINDEXATOMICPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

path = "Dobby/Offline/OfflineStore.swift"
with open(path, encoding="utf-8") as f:
    lines = strip_swift(f.read(), path).split("\n")
WRITE = "        let saved = Result { try JSONEncoder().encode(index).write(to: indexURL, options: .atomic) }"
head = [i for i, l in enumerate(lines) if l == "    private func saveIndex(_ id: String, kind: String? = nil) {"]
if len(head) != 1 or lines[head[0] + 1] != WRITE or [l for l in lines if "indexURL" in l and "write(" in l] != [WRITE]:
    sys.stderr.write("FAIL: saveIndex must write index.json with options: .atomic on its first line, "
                     "the one write of that file (#243)\n")
    sys.exit(1)
print("PASS: saveIndex writes index.json with options: .atomic, the only write of that file (#243)")
OFFLINEINDEXATOMICPY

# #228: the page marks the offline sidecar to select with the JSON key "default"
# (dobbyTvNative.playOfflineNative), the key Android reads too. iOS selects only a track whose
# SubtitleTrack.isDefault decoded true, so the payload must map isDefault to "default" and
# applyInitialSubtitles must select on it. A bare `case isDefault` decodes nothing and the
# sidecar sits unselected with every other check green.
python3 - <<'ISDEFAULTKEYPY'
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

def fail(msg):
    sys.stderr.write("FAIL: %s (#228)\n" % msg)
    sys.exit(1)

def swift_lines(path):
    return strip_swift(open(path).read(), path).split("\n")

def block(lines, head, what):
    starts = [i for i, l in enumerate(lines) if l == head]
    if len(starts) != 1:
        fail("expected exactly one %r for %s, found %d" % (head, what, len(starts)))
    depth = 0
    for i in range(starts[0], len(lines)):
        depth += lines[i].count("{") - lines[i].count("}")
        if depth == 0:
            return lines[starts[0] + 1:i]
    fail("%s never closes" % what)

track = block(swift_lines("Dobby/Playback/PlayNativePayload.swift"), "struct SubtitleTrack: Decodable {", "SubtitleTrack")
keys = block(track, "    enum CodingKeys: String, CodingKey {", "SubtitleTrack.CodingKeys")
if track.count("    let isDefault: Bool?") != 1:
    fail("SubtitleTrack no longer declares isDefault: Bool? once")
if keys.count('        case isDefault = "default"') != 1 or len([l for l in keys if "isDefault" in l]) != 1:
    fail('SubtitleTrack.CodingKeys must map isDefault to the page\'s "default" key, once: %r' % keys)
coordinator = swift_lines("Dobby/Playback/PlaybackCoordinator.swift")
apply = block(coordinator, "    private func applyInitialSubtitles() {", "applyInitialSubtitles")
if apply.count("            if t.isDefault == true { selected = info }") != 1 \
        or apply.count("        if let selected, subtitleMode == .on { player.subtitleModel.selectedSubtitleInfo = selected }") != 1:
    fail("applyInitialSubtitles no longer selects the track the page flagged default")
# The body alone is a guard on a function nobody calls: pin its one live call, on first open.
call = "            if resumeSeconds == nil { applyInitialSubtitles() }"
ready = block(coordinator, "        if state == .readyToPlay, !didSeekToStart {", "the first-open readyToPlay branch")
if ready.count(call) != 1 or len([l for l in coordinator if "applyInitialSubtitles()" in l and "func " not in l]) != 1:
    fail("applyInitialSubtitles must be called exactly once, live, from the first-open readyToPlay branch")
if [l for l in ready[:ready.index(call)] if re.search(r"\breturn\b", l)]:
    fail("the first-open readyToPlay branch returns before it reaches applyInitialSubtitles()")
before = ready[:ready.index(call)]
if sum(l.count("{") - l.count("}") for l in before) != 0 \
        or sum(l.lstrip().startswith("#if") for l in before) != sum(l.lstrip().startswith("#endif") for l in before):
    fail("applyInitialSubtitles() sits in a nested scope or #if of the first-open readyToPlay branch, not at its top level")
if ready.count("            resumeSeconds = nil") != 1 or ready.index(call) > ready.index("            resumeSeconds = nil"):
    fail("resumeSeconds is cleared before the first-open check, so a quality switch re-adds every track")
if apply[-2:] != ["        }", "        if let selected, subtitleMode == .on { player.subtitleModel.selectedSubtitleInfo = selected }"]:
    fail("applyInitialSubtitles must hand the flagged track over right after its loop")
print('PASS: SubtitleTrack.CodingKeys maps isDefault to the page\'s "default" key and '
      "applyInitialSubtitles, called once on first open, selects the flagged track (#228)")
ISDEFAULTKEYPY

# The seed only exists if PlayerView actually calls it. Deleting `scrub.begin(at:)` from
# the Slider onEditingChanged leaves ScrubStateCheck green while the app is broken again -
# the same mutant shape as the two textual checks below, and the only tool that catches it.
python3 - <<'SCRUBPY'
import sys

path = "Dobby/Playback/ControlBar.swift"   # #466: the Slider moved here from PlayerView.swift
with open(path) as f:
    src = f.read()

if "scrub.begin(at: current)" not in src:
    sys.stderr.write("FAIL: PlayerView Slider does not seed the scrub from the displayed position (#115)\n")
    sys.exit(1)
if "scrub.end()" not in src:
    sys.stderr.write("FAIL: PlayerView Slider does not seek to the scrub end value (#115)\n")
    sys.exit(1)
if "scrubValue" in src or "@State private var scrubbing" in src:
    sys.stderr.write("FAIL: PlayerView still carries the pre-#115 loose scrub state\n")
    sys.exit(1)
# #467: the Slider became Android's thin band; the band and its label draw `current`.
if "scrubber(current: current, total: total)" not in src or "let current = scrub.displayed(live:" not in src:
    sys.stderr.write("FAIL: PlayerView Slider does not read the scrub for its displayed value (#115)\n")
    sys.exit(1)
# #131 changed the release branch from `else {` to `else if scrub.isScrubbing {`: the
# recovery path in sliderTouchEnded() commits the same drag when SwiftUI never delivers
# onEditingChanged(false), and `isScrubbing` (cleared by end()) is the interlock that
# stops whichever path runs second from seeking twice. The old needle described a branch
# that can no longer be correct unguarded, so it is replaced rather than dropped — and
# the replacement is strictly stronger: one literal now pins the release branch, the
# exactly-once guard AND the seek together, so a mutant deleting the guard goes red here
# instead of silently double-seeking.
# #467: the band's drag seeds once, on its first change, and commits in onEnded.
seed = "if !scrub.isScrubbing {\n                    controls.scrubbing = true; scrub.begin(at: current)"
if seed not in src or "if scrub.isScrubbing { playback.seek(to: scrub.end()) }" not in src:
    sys.stderr.write("FAIL: PlayerView Slider seeds/seeks in the wrong branch (#115)\n")
    sys.exit(1)

# #117 review: a mutant moved the seek out of the release branch (both this
# and the seed check still passed, since both needles just had to appear
# somewhere in the file). Pin the seek to actually sit in the else of the
# editing-toggle, after the seed.
i = src.index(seed)
j = src.index("playback.seek(to: scrub.end())")
if not (i < j and "}.onEnded {" in src[i:j]):
    sys.stderr.write("FAIL: PlayerView Slider seeks outside the release branch (#115)\n")
    sys.exit(1)

print("PASS: PlayerView Slider seeds the scrub from the displayed position and seeks to its end value")
SCRUBPY

# #117: PlaybackCoordinator.seek(to:) used to call the completion-discarding
# KSPlayerLayer convenience seek(time:) (KSPlayerLayer.swift:540-543), so a
# dropped seek (KSPlayerLayer.swift:344-347, player ready but not seekable —
# or the shouldSeekTo>0-never-replayed target-0 exception at :383) was never
# noticed and never logged. Review HOLD on the first pass: surfacing it to
# the UI risked restoring a knob a deferred (CASE A) seek was about to
# correct anyway, so this only logs the genuine drop — nothing reads a
# completion Bool. Pin every load-bearing line: the non-finite guard (a
# non-returning completion(false) at KSPlayerLayer.swift:333-334 can double-
# fire if we ever pass it a NaN/inf), the exact autoPlay argument (a mutant
# swapping it back to layer.state.isPlaying breaks CASE A's replay silently,
# since KSPlayerLayer.readyToPlay only replays/autoplays when isAutoPlay —
# set from this argument — is true), the completion-taking call, the A/B
# classification, and the log line.
python3 - <<'SEEKPY'
import sys

path = "Dobby/Playback/PlaybackCoordinator.swift"
with open(path) as f:
    coordinator_src = f.read()

if "guard seconds.isFinite, let layer = player.playerLayer else {" not in coordinator_src:
    sys.stderr.write("FAIL: PlaybackCoordinator.seek(to:) does not guard a non-finite target (#117)\n")
    sys.exit(1)
# One needle, not two: pinning the whole call line (not just the autoPlay
# argument as a separate substring) proves both that autoPlay is the right
# property AND that it's still the completion-taking overload being called —
# a mutant could otherwise keep the standalone "autoPlay: ..." substring
# alive elsewhere (e.g. in a comment) while breaking the real call.
if "layer.seek(time: seconds, autoPlay: layer.options.isSeekedAutoPlay) { [weak self] finished in" not in coordinator_src:
    sys.stderr.write("FAIL: PlaybackCoordinator.seek(to:) does not call the completion-taking KSPlayerLayer.seek with layer.options.isSeekedAutoPlay (#117)\n")
    sys.exit(1)
if "let dropped = (wasReadyToPlay && !wasSeekable) || (!wasReadyToPlay && seconds == 0)" not in coordinator_src:
    sys.stderr.write("FAIL: PlaybackCoordinator.seek(to:) does not tell a deferred seek apart from a dropped one (#117)\n")
    sys.exit(1)
# A bare "Self.log.info(" substring is not enough on its own: this file now
# carries TWO log calls (the non-finite-target rejection above, and this
# one), so it survives deleting either one. Pin the case-B message text so
# only that specific log call keeps the check green.
if "Self.log.info(\"seek dropped" not in coordinator_src:
    sys.stderr.write("FAIL: PlaybackCoordinator.seek(to:) does not log the dropped seek (#117)\n")
    sys.exit(1)

print("PASS: PlaybackCoordinator guards non-finite targets, preserves autoplay semantics, and logs a dropped seek (#117)")
SEEKPY

# #112: a clean macOS build is the only thing that catches deepen-macos-frameworks.sh
# losing one of its three passes (SPM checkout, staged products dir, or the app
# bundle's own Contents/Frameworks) - every incremental build stays green regardless,
# since the earlier pass's mutation persists on disk from a prior build. This is a
# textual proxy standing in for that clean build.
python3 - <<'PY'
import sys
src = open("scripts/deepen-macos-frameworks.sh").read()
for needle, what in [('for dir in "${TARGET_BUILD_DIR:-}"', "the app bundle's Frameworks directory"),
                     ('for dir in "${BUILT_PRODUCTS_DIR:-}" "${CONFIGURATION_BUILD_DIR:-}"', "the built products directory"),
                     ('for xc in "$SRC"/*.xcframework', "the SPM checkout")]:
    if needle not in src:
        sys.stderr.write(f"FAIL: deepen-macos-frameworks.sh no longer deepens {what} (#112)\n")
        sys.exit(1)
print("PASS: deepen-macos-frameworks.sh deepens the checkout, the products dir and the app bundle")
PY

# #067: the only check that puts the handler behind a real WKWebView on the real
# server origin, which is where the Mac bug lived — `dobby-api:` refused as mixed
# content from the https page, before any of the logic above ran. macOS only:
# it needs AppKit and a host that can start a web content process.
if [ "$(uname -s)" = "Darwin" ]; then
  OUT4="$(mktemp -d)/api-scheme-webview-check"
  # Embed a minimal Info.plist carrying the origin host the way the app ships it
  # (Dobby/Info.plist, injected at build time, #491; a placeholder here), and no
  # WKAppBoundDomains, as in the app (#1254): that key changes what WebKit permits.
  PLIST4="$(mktemp -d)/webview-check-info.plist"
  cat > "$PLIST4" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>DobbyOriginHost</key>
	<string>pi.example.ts.net</string>
</dict>
</plist>
PLIST
  xcrun swiftc -o "$OUT4" -framework WebKit -framework AppKit \
    -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$PLIST4" \
    Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Web/ApiSchemeHandler.swift Dobby/Web/BridgeInjection.swift \
    Tests/ApiSchemeWebViewCheck.swift
  "$OUT4"
fi

# #067 follow-up: ApiSchemeWebViewCheck proves the primitive works, but it builds its
# own WKWebViewConfiguration — nothing above observes whether the app itself ever
# calls registerAsSecureScheme. Deleting the call from WebContainer.makeWebView left
# the whole suite green (reviewer's Mutant B). Same shape as the #if DEBUG check
# above: a textual check over the source is the only tool that can catch the call
# site being dropped.
#
# #151 added the SECOND call, for OfflineSchemeHandler.scheme, with exactly the same
# property: BundledShellWebViewCheck builds its own configuration and marks the scheme
# secure itself, so deleting the app's call leaves that check green while every
# `<script src="dobby-offline://shell/...">` on the phone is refused as mixed content
# and the Pi-less cold start is a blank page. Both calls are pinned, by scheme, and
# both before the WKWebView.
python3 - <<'SECURESCHEMEPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift_lines

path = "Dobby/Web/WebContainer.swift"
# One entry per source line, comments gone: order is compared by line index (#194).
lines = strip_swift_lines(open(path).read(), path)

calls = [i for i, l in enumerate(lines) if "registerAsSecureScheme(in:" in l]
webviews = [i for i, l in enumerate(lines) if "WKWebView(frame:" in l]

if len(calls) != 2:
    sys.stderr.write(f"FAIL: expected exactly two non-comment calls to registerAsSecureScheme(in:), found {len(calls)}\n")
    sys.exit(1)
if len(webviews) != 1:
    sys.stderr.write(f"FAIL: expected exactly one WKWebView(frame: construction, found {len(webviews)}\n")
    sys.exit(1)
for i in calls:
    if i >= webviews[0]:
        sys.stderr.write("FAIL: every registerAsSecureScheme(in:) call must come before WKWebView(frame:\n")
        sys.exit(1)

# The exact single-line constructs, argument order included. The default-argument call
# is the dobby-api: one (#067); the scheme-carrying call is #151's. A mutant that keeps
# two calls but points both at the same scheme loses one lane silently.
api = "ApiSchemeHandler.registerAsSecureScheme(in: config)"
offline = "ApiSchemeHandler.registerAsSecureScheme(in: config, scheme: OfflineSchemeHandler.scheme)"
stripped = [lines[i].strip() for i in calls]
if stripped != [api, offline]:
    sys.stderr.write("FAIL: expected exactly these two calls, in this order:\n  " + api + "\n  " + offline
                     + "\ngot:\n  " + "\n  ".join(stripped) + "\n")
    sys.exit(1)

print("PASS: WebContainer marks both dobby-api: and dobby-offline: secure before constructing its WKWebView (#067, #151)")
SECURESCHEMEPY

# #625: a cold start flashed white. An opaque WKWebView paints white (light mode) until WebKit's
# first frame, about 350 ms on the simulator; with the launch cover removed a light-mode launch
# recording shows the black launch screen cross-fade into white. The cover hides it only while
# it is fully opaque. The web view is non-opaque and black instead, set in makeWebView's iOS
# block, after the construction and before the load (which runs in the Task) so its first paint
# finds them; nothing else in the file may set isOpaque again.
python3 - <<'WEBVIEWBLACKPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift_lines

path = "Dobby/Web/WebContainer.swift"
lines = strip_swift_lines(open(path).read(), path)
def fail(msg):
    sys.stderr.write("FAIL: %s (#625)\n" % msg)
    sys.exit(1)
def one(text):
    hits = [i for i, l in enumerate(lines) if l.strip() == text]
    if len(hits) != 1:
        fail("expected exactly one line %r in %s, found %d" % (text, path, len(hits)))
    return hits[0]
made = one("let webView = WKWebView(frame: .zero, configuration: config)")
ios = next((i for i in range(made, len(lines)) if lines[i].strip() == "#if os(iOS)"), None)
end = next((i for i in range(ios or made, len(lines)) if lines[i].strip() == "#endif"), None) if ios else None
load = one("Task { @MainActor in")
if ios is None or end is None or not made < ios < end < load:
    fail("makeWebView's #if os(iOS) block must follow the WKWebView construction and precede the load Task")
for text in ("webView.isOpaque = false", "webView.backgroundColor = .black",
             "webView.scrollView.backgroundColor = .black", "webView.underPageBackgroundColor = .black"):
    if not ios < one(text) < end:
        fail("%r must sit in makeWebView's #if os(iOS) block, before the load" % text)
if sum("isOpaque" in l for l in lines) != 1:
    fail("nothing else in %s may set isOpaque" % path)
print("PASS: the WKWebView is non-opaque on black before its first load, so no white shows at launch (#625)")
WEBVIEWBLACKPY

# #129: scheduleHide() re-armed the auto-hide timer on every isPlaying state change,
# including a rebuffer mid-drag, so a scrub longer than the 3s idle window lost the
# Slider under the finger. Pin both ends: the scrubbing guard in scheduleHide(), and
# the PlayerView Slider closure setting scrubbing true before it seeds the drag and
# false after it seeks, so a mutant dropping either write goes red.
python3 - <<'SCRUBBINGPY'
import sys

controls_path = "Dobby/Playback/PlayerControls.swift"
with open(controls_path) as f:
    controls_src = f.read()

if "guard !anyLayerOpen, !showInfo, playing ?? isPlaying, !scrubbing else { return }" not in controls_src:
    sys.stderr.write("FAIL: PlayerControls.scheduleHide() no longer guards on scrubbing (#129)\n")
    sys.exit(1)

view_path = "Dobby/Playback/ControlBar.swift"   # #466: the Slider moved here from PlayerView.swift
with open(view_path) as f:
    view_src = f.read()

if "controls.scrubbing = true" not in view_src:
    sys.stderr.write("FAIL: PlayerView Slider never sets controls.scrubbing = true on drag start (#129)\n")
    sys.exit(1)
if "controls.scrubbing = false" not in view_src:
    sys.stderr.write("FAIL: PlayerView Slider never sets controls.scrubbing = false on release (#129)\n")
    sys.exit(1)

begin_idx = view_src.index("scrub.begin(at: current)")
true_idx = view_src.index("controls.scrubbing = true")
if not (true_idx < begin_idx):
    sys.stderr.write("FAIL: controls.scrubbing = true is not set before the drag seeds scrub.begin (#129)\n")
    sys.exit(1)

seek_idx = view_src.index("playback.seek(to: scrub.end())")
false_idx = view_src.index("controls.scrubbing = false")
if not (false_idx > seek_idx):
    sys.stderr.write("FAIL: controls.scrubbing = false is not set after the release seek (#129)\n")
    sys.exit(1)

if "controls.scheduleHide()" not in view_src:
    sys.stderr.write("FAIL: PlayerView Slider does not re-arm the idle timer after the scrub ends (#129)\n")
    sys.exit(1)
hide_idx = view_src.index("controls.scheduleHide()")
if not (hide_idx > false_idx):
    sys.stderr.write("FAIL: PlayerView Slider does not re-arm the idle timer after the scrub ends (#129)\n")
    sys.exit(1)

if "func hide() { guard !scrubbing else { return };" not in controls_src:
    sys.stderr.write("FAIL: PlayerControls.hide() does not guard against scrubbing (#129)\n")
    sys.exit(1)

print("PASS: PlayerControls.scheduleHide() and the PlayerView Slider guard the OSD for the whole scrub (#129)")
SCRUBBINGPY

# #131: on device SwiftUI did not deliver one drag's onEditingChanged(false) at all
# (.claude-work/115-evidence/diag4-owner-drag.log, drag 3) — no seek ran and #129's
# scrubbing flag stayed set, freezing the OSD. The recovery hangs off a @GestureState,
# which SwiftUI resets when the gesture ends OR is cancelled, so it does not share the
# failure mode of the callback it backs up. Nothing runtime-observable distinguishes a
# shipped recovery from a deleted one (the healthy path never needs it), so pin every
# load-bearing line: the gesture state, the simultaneous gesture that drives it, the
# root-level onChange, and each statement in the handler — including that the flag clear
# and the re-arm sit at function-body level, not inside the recovery branch.
python3 - <<'RELEASEPY'
import sys

view_path = "Dobby/Playback/PlayerView.swift"
with open(view_path) as f:
    view_src = f.read()
# #466: the control bar (Slider, sliderTouchEnded) moved to ControlBar.swift; the gesture state
# and the root-level onChange stay on PlayerView, which is the point of this check.
bar_path = "Dobby/Playback/ControlBar.swift"
with open(bar_path) as f:
    bar_src = f.read()

def need(needle, message, src=None):
    if needle not in (view_src if src is None else src):
        sys.stderr.write(f"FAIL: {message} (#131)\n")
        sys.exit(1)

need("@GestureState var sliderTouch = false",
     "PlayerView no longer carries the @GestureState that SwiftUI resets on a cancelled drag")
need(".simultaneousGesture(DragGesture(minimumDistance: 0).updating($sliderTouch) { _, down, _ in down = true })",
     "the Slider no longer rides a simultaneous DragGesture that drives sliderTouch", bar_src)
need(".onChange(of: sliderTouch) { down in if !down { sliderTouchEnded() } }",
     "PlayerView no longer recovers the lost Slider release from the gesture-state reset")

# Supervisor review addition: the needle above pins the line but not WHERE it hangs, and
# where is the whole point. On the Slider, the handler dies with the control bar the
# instant a hide tears it out mid-drag — exactly the case this recovers. On the root it
# outlives the bar. Pin the placement by position: the root modifier chain (anchored on
# .onDisappear) comes before the control bar's Slider in this file.
# Reviewer follow-up: the window between .onDisappear and Slider(value:) is not tight
# enough. `private var osd` opens inside that window, and osd is built only under
# `if controls.visible`, so an onChange re-attached there dies exactly when the OSD
# hides — the case the root placement exists to survive. Anchor it instead: nothing
# may DECLARE a new property or function between the root chain and this modifier,
# which pins it to the root body rather than merely to a range of the file.
anchor_idx = view_src.index(".onDisappear {")
change_idx = view_src.index(".onChange(of: sliderTouch)")
if not anchor_idx < change_idx or "Slider(value:" in view_src or ".onChange(of: sliderTouch)" in bar_src:
    sys.stderr.write("FAIL: the sliderTouch onChange moved off the root view onto the control bar, where it dies with the Slider it backs up (#131)\n")
    sys.exit(1)
between = view_src[anchor_idx:change_idx]
if "private var " in between or "private func " in between:
    sys.stderr.write("FAIL: the sliderTouch onChange moved into a nested view body (a declaration opens between it and the root chain); it must hang off the root so it outlives the OSD and the control bar (#131)\n")
    sys.exit(1)

if view_src.count("sliderTouchEnded()") + bar_src.count("sliderTouchEnded()") != 2:   # the declaration and its single call site
    sys.stderr.write("FAIL: sliderTouchEnded() must have exactly one call site (#131)\n")
    sys.exit(1)

start = bar_src.index("    func sliderTouchEnded() {")
body = bar_src[start:bar_src.index("\n    }\n", start)]

for needle, message in [
    ("if scrub.isScrubbing {", "the recovery does not gate on a live scrub, so a bare tap can seek to a stale value"),
    ("let target = scrub.end()", "the recovery does not clear the scrub through end(), losing the exactly-once interlock"),
    ("playback.seek(to: target)", "the recovery does not seek"),
    ("slider release recovered", "the recovery does not log a line of its own for the device round"),
    ("\n        controls.scrubbing = false", "the recovery clears controls.scrubbing conditionally instead of on every touch-up"),
    ("\n        controls.scheduleHide()", "the recovery re-arms the idle timer conditionally instead of on every touch-up"),
]:
    if needle not in body:
        sys.stderr.write(f"FAIL: sliderTouchEnded() — {message} (#131)\n")
        sys.exit(1)

if not (body.index("if scrub.isScrubbing {")
        < body.index("playback.seek(to: target)")
        < body.index("\n        controls.scrubbing = false")
        < body.index("\n        controls.scheduleHide()")):
    sys.stderr.write("FAIL: sliderTouchEnded() runs its steps out of order (#131)\n")
    sys.exit(1)

print("PASS: PlayerView recovers a Slider release SwiftUI never delivers and always clears the scrub hold (#131)")
RELEASEPY

# #525: PlayerControls.playback was set in PlayerView's onAppear, after the first body and not
# published, so the preparing screen drew an empty title (nothing to breathe) and the default
# tint until something else re-rendered. The controls get the coordinator in PlayerView.init.
python3 - <<'PREPARINGTITLEPY'
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

src = {}
for path in ["Dobby/Playback/PlayerView.swift", "Dobby/Playback/PlayerLoaders.swift", "Dobby/ContentView.swift"]:
    src[path] = strip_swift(open(path).read(), path)
view, loaders = src["Dobby/Playback/PlayerView.swift"], src["Dobby/Playback/PlayerLoaders.swift"]

def fail(msg):
    sys.stderr.write("FAIL: %s (#525)\n" % msg)
    sys.exit(1)

init = view[view.index("    init(url: URL,"):]
init = init[:init.index("\n    }\n")]
if "@StateObject var controls: PlayerControls\n" not in view or \
        "_controls = StateObject(wrappedValue: PlayerControls(playback: playback))" not in init:
    fail("PlayerView no longer hands the coordinator to PlayerControls in init, before the first body")
if any(re.search(r"\.playback\s*=[^=]", s) for s in src.values()):
    fail("PlayerControls.playback is assigned after init again (the onAppear-set reference)")
if "PreparingScreen(title: controls.playback?.request?.title" not in loaders:
    fail("the preparing screen no longer reads its title from the request")
screen = loaders[loaders.index("struct PreparingScreen"):loaders.index("struct TraceLoader")]
if screen.count("TraceLoader(color: accent)") != 1:
    fail("the preparing screen no longer runs the launch trace")
print("PASS: PlayerControls holds the coordinator from PlayerView.init, so the preparing screen's title "
      "and tint are there on the first frame, and it runs the launch trace (#525)")
PREPARINGTITLEPY

# #538: every player layer sat in one ZStack with the picture, so every layer took part in sizing
# the root. With the bar up, the hidden pause cards over the bar's twin pushed it, and on a
# landscape iPhone the picture shrank and rode up with a black band below it. The picture is the
# layout base now and the OSD an overlay of it. Pin both ends: the picture is the video over black,
# full window, reading no OSD state; the body hangs every OSD layer over it and nothing else.
python3 - <<'PICTUREBASEPY'
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

path = "Dobby/Playback/PlayerView.swift"
view = strip_swift(open(path).read(), path)

def fail(msg):
    sys.stderr.write("FAIL: %s (#538)\n" % msg)
    sys.exit(1)

def member(head):
    if view.count(head) != 1:
        fail("PlayerView has no single %r" % head.strip())
    start = view.index(head)
    return view[start:view.index("\n    }\n", start)]

def block(src, opener):
    start = src.index(opener) + len(opener)
    depth = 1
    for i in range(start, len(src)):
        depth += {"{": 1, "}": -1}.get(src[i], 0)
        if depth == 0:
            return src[start:i]
    fail("unbalanced braces after %r" % opener)

body = member("    var body: some View {\n")
picture = member("    private var picture: some View {\n")
layers = ["touchRegions", "pictureClicks", "subtitleOverlay", "playerLoaders", "infoOverlay", "pauseInfoCards",
          "controlBarLayer", "closeButton", "moreMenu", "shortcutsOverlay", "OSDSheetView(", "subsDelayPill",
          "OSDToast(", "WindowAccessor", "HardwareKeys"]

if view.count("KSVideoPlayer(") != 1 or "KSVideoPlayer(" not in picture:
    fail("the video is no longer made once, inside PlayerView.picture")
if not re.match(r"\s*var picture: some View \{\s*ZStack \{\s*Color\.black\.ignoresSafeArea\(\)\s*KSVideoPlayer\(",
                picture.split("private", 1)[1]):
    fail("PlayerView.picture is no longer a ZStack of Color.black.ignoresSafeArea() and the video")
if not re.search(r"\.aspectTransform\(controls\)\s*\.ignoresSafeArea\(\)\s*\.clipped\(\)\s*\}\s*$", picture):
    fail("the video chain no longer ends .aspectTransform(controls).ignoresSafeArea().clipped() and closes the picture")
if re.search(r"controls\.(visible|loaded|sheet)|\.padding\(|\.frame\(|safeAreaInset|\.offset\(", picture):
    fail("PlayerView.picture reads OSD state or sizes or moves itself")
if any(l in picture for l in layers):
    fail("an OSD layer is inside PlayerView.picture, where it sizes the picture again")

if not re.match(r"\s*var body: some View \{\s*picture\.overlay \{", body):
    fail("PlayerView.body no longer starts with picture.overlay {, so the OSD can size the picture again")
osd = block(body, "picture.overlay {")
if "ZStack" in body or re.search(r"\bpicture\b", osd):
    fail("PlayerView.body stacks the picture with the OSD again instead of overlaying it")
missing = [l for l in layers if osd.count(l) != 1]
if missing:
    fail("these OSD layers are not exactly once in the picture's overlay: %s" % ", ".join(missing))
if len(re.findall(r"\bpicture\b", body)) != 1:
    fail("PlayerView.body uses the picture more than once")
print("PASS: PlayerView's picture is the video over black, full window, reading no OSD state, and the body "
      "hangs all %d OSD layers over it as one overlay, so showing the bar never resizes the picture (#538)" % len(layers))
PICTUREBASEPY

# #130: project.yml pinned KSPlayer to a revision instead of `branch: main` so every
# checkout/CI run resolves the same commit (Dobby.xcodeproj and its Package.resolved
# are gitignored, so nothing else pins it). Catch a regression back to a branch ref.
python3 - <<'KSPLAYERPINPY'
import sys

path = "project.yml"
with open(path) as f:
    lines = f.readlines()

start = None
for i, l in enumerate(lines):
    if l.strip() == "KSPlayer:":
        start = i
        break
if start is None:
    sys.stderr.write("FAIL: project.yml has no KSPlayer: package entry (#130)\n")
    sys.exit(1)

indent = len(lines[start]) - len(lines[start].lstrip(" "))
end = len(lines)
for i in range(start + 1, len(lines)):
    line_indent = len(lines[i]) - len(lines[i].lstrip(" "))
    if lines[i].strip() and line_indent <= indent:
        end = i
        break

stanza = lines[start:end]
code_lines = [l for l in stanza if not l.strip().startswith("#")]
code_text = "".join(code_lines)

if "revision: 75e590e770f7f01d088ced2546deed9817b660ae" not in code_text:
    sys.stderr.write("FAIL: project.yml pins KSPlayer to revision 75e590e, never a branch (#130)\n")
    sys.exit(1)
if "branch:" in code_text:
    sys.stderr.write("FAIL: project.yml pins KSPlayer to revision 75e590e, never a branch (#130)\n")
    sys.exit(1)

print("PASS: project.yml pins KSPlayer to revision 75e590e, never a branch (#130)")
KSPLAYERPINPY

# #132: the KSPlayer pin only moves on the strength of a device round, and that round's
# gate is one log line. KSOptions.firstPlayerType is a REQUEST — KSPlayerLayer silently
# swaps to secondPlayerType (KSMEPlayer) when the first player cannot open the stream,
# so a direct-file MKV runs KSMEPlayer while isAdaptivePair is false. Every source change
# in the 6dda7cc..75e590e range except the M3U scanner is under MEPlayer/ or Subtitle/,
# which means a round that cannot READ the engine proves nothing about the move. Delete
# this line and the next round comes back green having tested the wrong player; nothing
# else in this file notices, which is why it is pinned here.
python3 - <<'ENGINELOGPY'
import re, sys

with open("Dobby/Playback/PlaybackCoordinator.swift") as f:
    src = f.read()

try:
    body_start = src.index("func onStateChanged(")
except ValueError:
    sys.stderr.write("FAIL: PlaybackCoordinator has no onStateChanged — the #132 engine-log check needs updating\n")
    sys.exit(1)
body = src[body_start:]

if 'mark("engine=' not in body:
    sys.stderr.write("FAIL: PlaybackCoordinator.onStateChanged no longer logs engine=, so a device round cannot tell which player opened the stream and the #132 gate is gone\n")
    sys.exit(1)

# It has to report the player that actually opened, not the lane that was requested:
# reading isAdaptivePair alone would print "KSMEPlayer" for a swap it never saw.
engine_idx = body.index('mark("engine=')
preceding = body[:engine_idx]
if "type(of:" not in preceding:
    sys.stderr.write("FAIL: the #132 engine= line no longer derives the engine from type(of:) on the live player, so it reports the requested lane rather than the player that opened\n")
    sys.exit(1)
if ".readyToPlay" not in preceding:
    sys.stderr.write("FAIL: the #132 engine= line is no longer under a .readyToPlay branch, so it can fire before a fallback swap has happened\n")
    sys.exit(1)

print("PASS: PlaybackCoordinator logs the engine that actually opened the stream, so a #132 device round can be gated on it")
ENGINELOGPY

# #537: KSPlayer writes per-track decisions into the KSOptions it is handed (KSOptions.process:
# an interlaced track turns hardwareDecode off and appends yadif; MEPlayerItem: a rotated one turns
# it off and appends transpose), and PlaybackCoordinator hands every open the same object. Without
# the reset in play(), one interlaced title leaves every later title of the session decoding in
# software behind a stale deinterlacer (measured in a simulator: hwOpt=false and the yadif filter
# carried into the next, progressive 1080p open). The perf line is how a device round reads it.
python3 - <<'DECODERESETPY'
import glob, re, sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

def fail(msg):
    sys.stderr.write("FAIL: %s (#537)\n" % msg)
    sys.exit(1)

src = {}
for path in sorted(glob.glob("Dobby/**/*.swift", recursive=True)):
    src[path] = strip_swift(open(path).read(), path)
pc = src["Dobby/Playback/PlaybackCoordinator.swift"]

def body_of(name):
    m = re.search(r"\n    (?:private )?func %s\(" % name, pc)
    if not m:
        fail("PlaybackCoordinator has no %s(" % name)
    end = re.search(r"\n    (?:private |static |@\w+ )*func ", pc[m.end():])
    return pc[m.start():m.end() + (end.start() if end else len(pc))]

resets = ["options.hardwareDecode = KSOptions.hardwareDecode",
          "options.asynchronousDecompression = KSOptions.asynchronousDecompression",
          "options.videoFilters = []"]
# #977: play() hands a disc payload to open() after resolving it; the resets live in open().
play = body_of("open")
for line in resets:
    if play.count("\n        %s\n" % line) != 1:
        fail("PlaybackCoordinator.play() no longer resets %r once at its top level before each open" % line)
# Any other writer would undo or pre-empt the reset; count them across the app, not just this file.
for field in ("hardwareDecode", "asynchronousDecompression", "videoFilters"):
    writers = [(p, l.strip()) for p, t in src.items() for l in t.split("\n")
               if re.search(r"\b%s\s*(=(?!=)|\+=|\.append\b|\.removeAll\b)" % field, l)]
    if len(writers) != 1:
        fail("expected exactly one app-side writer of options.%s (the play() reset), found %r" % (field, writers))

ready = pc[pc.index("func onStateChanged("):]
ready = ready[:ready.index("\n    func ")]
if not re.search(r'mark\("engine=.*\n\s*perfLogged = false\b', ready):
    fail("onStateChanged no longer re-arms the perf line right after the engine= line at readyToPlay")
prog = body_of("onProgress")
if "if !perfLogged, let line = perfLine() { perfLogged = true; mark(line) }" not in prog:
    fail("onProgress no longer emits the perf line once per open through mark()")
perf = body_of("perfLine")
for key in ("perf codec=", " size=", " fps=", " decode=", " hwOpt=", " thermal=", " lowPower="):
    if key not in perf:
        fail("the perf line lost its %r field" % key.strip())
if re.search(r"\b(request|url|URL|host|title|ref)\b", perf):
    fail("the perf line reads the request, a URL or a title; it ships in a public repo's logs")
print("PASS: play() resets KSPlayer's per-track decode edits before every open and nothing else writes them, "
      "and the perf line (codec, size, fps, decode hw/sw, hwOpt, thermal, lowPower) logs once per open with no URL (#537)")
DECODERESETPY

# #537: the render probe and its experiment switches run on device rounds only. Every entry point
# returns unless DOBBY_SELFTEST_URL or DOBBY_PROBE=1 is in the launch environment, so a normal launch
# starts no timer, no main-queue ping and no loopback server, reads no display link, writes no
# KSOptions.preferredFrame, hides no web view and logs nothing.
python3 - <<'RENDERPROBEGATEPY'
import glob, re, sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

def fail(msg):
    sys.stderr.write("FAIL: %s (#537)\n" % msg)
    sys.exit(1)

src = {}
for path in sorted(glob.glob("Dobby/**/*.swift", recursive=True)):
    src[path] = strip_swift(open(path).read(), path)
probe_path = "Dobby/Playback/RenderProbe.swift"
probe = src[probe_path]
pc = src["Dobby/Playback/PlaybackCoordinator.swift"]

body = probe.strip().split("\n")
if body[0] != "#if os(iOS)" or body[-1] != "#endif" or probe.count("#if ") != 1:
    fail("RenderProbe.swift must be one #if os(iOS) ... #endif with no other conditional")
if probe.count('static let enabled = env["DOBBY_SELFTEST_URL"] != nil || env["DOBBY_PROBE"] == "1"\n') != 1 or len(re.findall(r"\benabled\s*=", probe)) != 1:
    fail("RenderProbe.enabled must be exactly DOBBY_SELFTEST_URL set or DOBBY_PROBE=1, written once")
# The gate: every non-private function of the class is static and its first statement is the enabled guard.
cls_at = probe.index("\nfinal class RenderProbe {\n")
cls = probe[cls_at:probe.index("\n}\n", cls_at) + 3]
entries = re.findall(r"\n    ((?:static )?func (\w+)\([^\n]*\n?([^\n]*))", cls)
public = [(n, first.strip()) for whole, n, first in entries if not whole.startswith("private")]
want = {"beforeOpen": "guard enabled else { return }", "start": "guard enabled, shared == nil else { return }",
        "stop": "guard enabled, let probe = shared else { return }"}
if dict(public) != want:
    fail("RenderProbe entry points must be exactly beforeOpen/start/stop, each opening with its enabled guard, got %r" % public)
if any(not w.startswith("static func") for w, n, f in entries if n in want):
    fail("RenderProbe entry points must be static")
if re.search(r"\n    (?:static )?(?:var|let) \w+[^\n]*=\s*(?:Timer|DispatchSource|CADisplayLink)", probe) or "init(" in probe:
    fail("RenderProbe must create nothing at load or init; timers are made only in run() after start's guard")
if probe.count("RenderProbe()") != 1 or probe.index("RenderProbe()") < probe.index("guard enabled, shared == nil"):
    fail("RenderProbe is instantiated once, inside start() after its guard")
for token in ("DispatchSource.makeTimerSource", "Timer(timeInterval"):
    if probe.count(token) != 1 or not probe.index(token) > probe.index("private func run("):
        fail("%s must appear once, inside the private run() reached only from start()" % token)
# DOBBY_EXP_SERVE's loopback server: private, started once from beforeOpen behind its guard, and bound
# to the loopback address only (never any interface, nothing reachable from the network).
before = probe[probe.index("static func beforeOpen()"):probe.index("static func start(")]
if probe.count("LoopServer.start(") != 1 or 'if let s = env["DOBBY_EXP_SERVE"], !serving { serving = true; LoopServer.start(s) }' not in before \
        or before.index("LoopServer.start(") < before.index("guard enabled else { return }"):
    fail("the loopback server must start only from beforeOpen(), after its guard, behind DOBBY_EXP_SERVE")
if "\nprivate enum LoopServer {\n" not in probe or probe.count("bind(") != 1 or probe.count("addr.sin_addr.s_addr = UInt32(INADDR_LOOPBACK).bigEndian") != 1 \
        or re.search(r"INADDR_ANY|0\.0\.0\.0|AF_INET6|\bin6addr", probe):
    fail("the probe's server must be a private enum binding once, to the loopback address only")
# Nothing else in the app reads the switches, writes preferredFrame or calls the probe.
for path, text in src.items():
    writes = [l.strip() for l in text.split("\n") if re.search(r"(?:KSOptions\.|Self\.|^\s*)preferredFrame\s*=(?!=)", l)]
    if path != probe_path and ("DOBBY_EXP_" in text or [w for w in writes if w != "KSOptions.preferredFrame = false"]):
        fail("%s reads a DOBBY_EXP_ switch or writes KSOptions.preferredFrame outside RenderProbe" % path)
    if path not in (probe_path, "Dobby/Playback/PlaybackCoordinator.swift") and "RenderProbe" in text:
        fail("%s calls RenderProbe; only PlaybackCoordinator may" % path)
sw = 'if let v = env["DOBBY_EXP_PREFERREDFRAME"] { KSOptions.preferredFrame = v == "1" }'
if probe.count(sw) != 1 or len(re.findall(r"(?:KSOptions\.|Self\.|^\s*)preferredFrame\s*=(?!=)", probe)) != 1 or probe.index(sw) > probe.index("static func start("):
    fail("the probe must write KSOptions.preferredFrame once, the DOBBY_EXP_PREFERREDFRAME switch in beforeOpen() behind its guard")
calls = re.findall(r"RenderProbe\.(\w+)\(", pc)
if sorted(calls) != ["beforeOpen", "start", "stop"]:
    fail("PlaybackCoordinator must call RenderProbe.beforeOpen, start and stop once each, found %r" % calls)
if not re.search(r"options\.videoFilters = \[\]\n        #if os\(iOS\)\n        KSOptions\.preferredFrame = false\n        RenderProbe\.beforeOpen\(\)", pc):
    fail("RenderProbe.beforeOpen() must run in play() right after the per-track option reset, before KSPlayer opens")
if not re.search(r"perfLogged = false[^\n]*\n            #if os\(iOS\)\n            RenderProbe\.start\(", pc):
    fail("RenderProbe.start must run at readyToPlay, next to the perf line re-arm")
if not re.search(r"RenderProbe\.stop\([^\n]*\n        #endif\n        request = nil", pc):
    fail("RenderProbe.stop must run in clear() before the request is dropped")
if "self?.mark($0)" not in pc[pc.index("RenderProbe.start("):].split("\n")[0]:
    fail("the probe's tick line must go through mark(), which also writes the selftest log file")
print("PASS: the render probe and its DOBBY_EXP_ switches are inert unless DOBBY_SELFTEST_URL or DOBBY_PROBE=1 is set: three "
      "guarded entry points, timers only after start's guard, a loopback-only server only behind beforeOpen's guard, "
      "preferredFrame written only there, ticks through mark() (#537)")
RENDERPROBEGATEPY

# #537 fix: KSPlayer asks its display link for fps..2*fps; at 23.976 fps on the owner's 120 Hz iPhone
# that link fired about 14 times a second (probe: calls 13.8/s, display 13.9 fps, 10 drops/s, a/v
# down to -1.1 s, main thread idle). With KSOptions.preferredFrame = false the link runs at 60 Hz and
# the same file plays at 24.0 fps with 0 drops (720p, 25 and 29.97 too). Pin the one write, iOS only,
# in play() before the open and before the probe switch that may restore the old range for a run.
python3 - <<'DISPLAYLINKRATEPY'
import glob, plistlib, re, sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

def fail(msg):
    sys.stderr.write("FAIL: %s (#537)\n" % msg)
    sys.exit(1)

src = {}
for path in sorted(glob.glob("Dobby/**/*.swift", recursive=True)):
    src[path] = strip_swift(open(path).read(), path)
pc = src["Dobby/Playback/PlaybackCoordinator.swift"]
m = re.search(r"\n    private func open\(", pc)
end = re.search(r"\n    (?:private |static |@\w+ )*func ", pc[m.end():])
play = pc[m.start():m.end() + end.start()]
fix = "\n        KSOptions.preferredFrame = false\n"
if play.count(fix) != 1:
    fail("play() no longer sets KSOptions.preferredFrame = false once at its top level")
at = play.index(fix)
if play[:at].rstrip().split("\n")[-1].strip() != "#if os(iOS)" or play.count("#if os(iOS)\n        KSOptions.preferredFrame = false\n        RenderProbe.beforeOpen()\n        #endif") != 1:
    fail("the preferredFrame fix must sit alone with RenderProbe.beforeOpen() in one #if os(iOS) block, the fix first")
if not at < play.index("KSOptions.firstPlayerType ="):
    fail("the preferredFrame fix must run before the player is chosen and opened")
writers = [(p, l.strip()) for p, t in src.items() for l in t.split("\n") if re.search(r"(?:KSOptions\.|Self\.|^\s*)preferredFrame\s*=(?!=)", l)]
if sorted(writers) != [("Dobby/Playback/PlaybackCoordinator.swift", "KSOptions.preferredFrame = false"),
                       ("Dobby/Playback/RenderProbe.swift", 'if let v = env["DOBBY_EXP_PREFERREDFRAME"] { KSOptions.preferredFrame = v == "1" }')]:
    fail("KSOptions.preferredFrame must have exactly two writers, the play() fix and the selftest switch, found %r" % writers)
# Round 4: at 60 Hz a 23.976 fps film is 3:2 judder, frames held 33 and 50 ms in turn (probe present
# intervals 50/50 in every arm, file and paced HTTP). The fix lets the link run at 120 Hz, five refreshes a
# frame (42 ms, 92-95 %). Both halves are needed and pinned: the Info.plist key (without it the range is
# clamped to 60) and the 80-120/120 range, set at every readyToPlay (a new KSMEPlayer has a new link), on
# the link found by Mirror, and written nowhere else in the app except the selftest DOBBY_EXP_RANGE switch.
with open("Dobby/Info.plist", "rb") as f:
    info = plistlib.load(f)
if info.get("CADisableMinimumFrameDurationOnPhone") is not True:
    fail("Info.plist must set CADisableMinimumFrameDurationOnPhone to true, or iOS clamps the player's link to 60 Hz")
m = re.search(r"\n    static func fastDisplayLink\(_ p: MediaPlayerProtocol\?\) -> String \{\n(.*?)\n    \}\n", pc, re.S)
want = ['guard p is KSMEPlayer else { return "link=none" }',
        'guard let l = playerDisplayLink(p) else { return "link=missing" }',
        "l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, __preferred: 120)",
        'return "link=120 screenMax=\\(UIScreen.main.maximumFramesPerSecond)"']
if not m or [l.strip() for l in m.group(1).split("\n")] != want:
    fail("fastDisplayLink must set the KSMEPlayer link to CAFrameRateRange(80, 120, preferred 120) and report it, got %r" % (m and m.group(1)))
m = re.search(r"\n    nonisolated static func playerDisplayLink\(_ p: MediaPlayerProtocol\?\) -> CADisplayLink\? \{\n(.*?)\n    \}\n", pc, re.S)
if not m or [l.strip() for l in m.group(1).split("\n")] != [
        "guard let v = (p as? KSMEPlayer)?.videoOutput else { return nil }",
        'return Mirror(reflecting: v).children.first { $0.label == "displayLink" }?.value as? CADisplayLink']:
    fail("playerDisplayLink must read KSMEPlayer's videoOutput stored displayLink through Mirror")
ready = pc[pc.index("\n        if state == .readyToPlay {\n"):]
ready = ready[:ready.index("\n        }\n")]
call = "\n            mark(Self.fastDisplayLink(player.playerLayer?.player))\n            #endif"
if pc.count("fastDisplayLink(") != 2 or ready.count(call) != 1 or "#if os(iOS)" not in ready:
    fail("fastDisplayLink must run once per readyToPlay (not only the first open), iOS only, its line through mark()")
ranges = [(p, l.strip()) for p, t in src.items() for l in t.split("\n") if re.search(r"preferredFrameRateRange\s*=(?!=)|preferredFramesPerSecond\s*=(?!=)", l)]
if sorted(ranges) != [("Dobby/Playback/PlaybackCoordinator.swift", "l.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, __preferred: 120)"),
                      ("Dobby/Playback/RenderProbe.swift", "l.preferredFrameRateRange = CAFrameRateRange(minimum: v[0], maximum: v[1], __preferred: v[2])")]:
    fail("the display link's rate must have exactly two writers, the fix and the selftest DOBBY_EXP_RANGE switch, found %r" % ranges)
print("PASS: play() turns KSPlayer's fps..2*fps display-link range off on iOS before every open, and only the "
      "selftest switch writes it otherwise; every readyToPlay sets the link to 120 Hz and Info.plist lifts the 60 Hz cap (#537)")
DISPLAYLINKRATEPY

# #128: the elapsed label used to format itself alone (d:dd under an hour, d:dd:dd at
# or above), so scrubbing across the 1:00:00 mark grew it by three characters mid-drag,
# reflowing the controlBar HStack and sliding the Slider under the tracking finger.
# Pin both ends: the call site passing `matching: total` (the label construct) and the
# `total >= 3600` term inside timeLabel (what actually gives it a stable width — a
# mutant that keeps the parameter but drops this term regresses silently).
python3 - <<'SETTINGSWRITEPY'
import sys

# #149 (M5-F) — the wiring around the settings write. The merge rule itself is
# pinned as values in ApiSchemeHandlerCheck.swift; what cannot be reached from a
# pure function is which methods serveSettings takes, that the write is actually
# stored before it is acknowledged, and that a stored write cannot then be pulled
# back over by a background refresh. Exact single-line constructs, and position
# where position is the meaning.

path = "Dobby/Web/ApiSchemeHandler.swift"
with open(path) as f:
    src = f.read()

def need(needle, message):
    if needle not in src:
        sys.stderr.write(f"FAIL: {message} (#149)\n")
        sys.exit(1)

# Without this the body never reaches serveSettings and every POST 400s — the
# write lane would be dead in a way no pure-function check can see.
need("        let body = task.request.httpBody",
     "webView(_:start:) no longer reads the POST body off the task request")

# ...and hands it on. Reading the body and then passing `nil` (or dropping the
# argument) leaves every check above green — the merge is pure and the 400 branch
# is textual — while every settings POST on the phone 400s and the write lane is
# dead. A helper is only as wired as its call site.
need('            case "settings": self.serveSettings(task, id, url, method, origin, body)',
     "webView(_:start:) no longer passes the POST body it read through to serveSettings, so every settings write would be refused with a 400")

# Both halves of the method gate: POST is taken, and everything else is still
# refused. Dropping either literal from this one line is a separate bug.
need('        guard method == "GET" || method == "POST" else {',
     "serveSettings no longer takes exactly GET and POST")
need('            fail(task, id, 405, "Settings mirror takes GET and POST", origin, secret: true); return',
     "serveSettings no longer 405s a method that is neither GET nor POST")

# An unmergeable body is refused, not stored: a partial or corrupt document read
# back later is indistinguishable from a complete one.
need('                fail(task, id, 400, "Settings write needs a JSON object body", origin, secret: true); return',
     "a settings POST with no body, or a body that is not a JSON object, is no longer refused with a 400")

need("            if stored == errSecSuccess || stored == errSecItemNotFound { stored = SettingsMirrorStore.save(merged) }",
     "the settings POST no longer stores the merged document")
need("                SettingsMirrorStore.markAheadOfServer()",
     "the settings POST no longer marks the mirror as ahead of the Pi, so the next background refresh can pull the pre-write body back over it")

# Order is the meaning: the write must be stored and marked before the page is
# told it succeeded, or a 200 can outlive a failed save.
save_idx = src.index("            if stored == errSecSuccess || stored == errSecItemNotFound { stored = SettingsMirrorStore.save(merged) }")
mark_idx = src.index("                SettingsMirrorStore.markAheadOfServer()")
# #185: the acknowledgement is now the one built from the Keychain status.
need("            respond(task, id, status: answer.status, contentType: \"application/json\",",
     "the settings POST no longer answers with the status settingsWriteAnswer built from the Keychain, so a refused save can read as done")
ack_idx = src.index("            respond(task, id, status: answer.status, contentType: \"application/json\",")
refuse_idx = src.index('fail(task, id, 400, "Settings write needs a JSON object body"')
if not (refuse_idx < save_idx < mark_idx < ack_idx):
    sys.stderr.write("FAIL: the settings POST acknowledges the write before storing and marking it, or refuses after storing (#149)\n")
    sys.exit(1)

print("PASS: dobby-api://settings takes a POST and stores the merge before acknowledging it (#149)")
SETTINGSWRITEPY

# #184: the has* flags the Configured badge reads. The rule itself is pinned as values in
# ApiSchemeHandlerCheck.presenceFlags; these pin where it runs (every 200 settings answer,
# inside the one function that builds it, before the page is handed the body) and that
# its key list is the server's. Comments are stripped first by the shared, probed stripper.
#
python3 - <<'PRESENCEPY'
import os
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

def fail(msg):
    sys.stderr.write("FAIL: %s (#184)\n" % msg)
    sys.exit(1)

def locate(scope, needle, what, start=0):
    # A missing anchor is a named FAIL, never a ValueError traceback (#190).
    try:
        return scope.index(needle, start)
    except ValueError:
        fail("%s: anchor %r is missing" % (what, needle))

src = strip_swift(open("Dobby/Web/ApiSchemeHandler.swift").read(), "ApiSchemeHandler.swift")

def body(start, what):
    if src.count(start) != 1:
        fail("%s: expected exactly one %r" % (what, start))
    a = locate(src, start, what)
    return src[a:locate(src, "\n    }\n", what + " end", a)]

outcome = body("static func settingsOutcome(mirror: Data?)", "settingsOutcome")
answers = [l.strip() for l in outcome.split("\n") if "return (200" in l]
want = ["if let mirror, !mirror.isEmpty { return (200, withPresenceFlags(mirror)) }"]
if answers != want:
    fail("settingsOutcome must answer its one 200 body, the mirror (#508: no Pi fetch), through "
         "withPresenceFlags; got %r" % answers)

serve = body("private func serveSettings(", "serveSettings")
responds = [m.start() for m in re.finditer(r"\brespond\(", serve)]
if len(responds) != 2:
    fail("serveSettings must answer through exactly two respond( calls (POST ack, GET), found %d" % len(responds))
ack = serve[responds[0]:locate(serve, "\n", "the POST ack", locate(serve, "\n", "the POST ack", responds[0]) + 1)]
# #185: the POST answer is settingsWriteAnswer's, whose only 200 body is {} (pinned as values
# in ApiSchemeHandlerCheck.settingsWriteAnswerRule and as a line in the #185 block below).
if "body: answer.body, origin: origin, secret: true," not in ack:
    fail("the POST leg now answers something other than settingsWriteAnswer's body; a settings document there needs withPresenceFlags too")
get_answer = 'respond(task, id, status: outcome.status, contentType: "application/json",\n                body: outcome.body, origin: origin, secret: true,'
if serve.count(get_answer) != 1 or serve.index(get_answer) != responds[1]:
    fail("the GET leg must answer outcome.body, as settingsOutcome built it, in its only respond(")
built = "let outcome = Self.settingsOutcome(mirror: mirror)\n"
if serve.count(built) != 1 or serve.count("outcome =") != 1:
    fail("serveSettings must build its GET answer with exactly one settingsOutcome call")
if not serve.index(built) < responds[1]:
    fail("the GET answer is handed to the task before settingsOutcome derives its flags")
if "withPresenceFlags(" in serve:
    fail("serveSettings derives flags itself; the one derivation belongs inside settingsOutcome")
if src.count("static func withPresenceFlags(") != 1 or src.count("withPresenceFlags(") != 2:
    fail("withPresenceFlags must be defined once and called only from settingsOutcome's answer")

# #503: the secrets are a suffix rule (isPresenceFlagged), not a list: this repo names no
# service. The rule must pick out of the server's GET exactly its has* family.
m = re.search(r"static let secretSuffixes = \[(.*?)\]", src, re.S)
if not m or "static func isPresenceFlagged(" not in src:
    fail("secretSuffixes or isPresenceFlagged is gone")
suffixes = tuple(re.findall(r'"(\w+)"', m.group(1)))
withflags = body("static func withPresenceFlags(", "withPresenceFlags")
if "where isPresenceFlagged(key)" not in withflags:
    fail("withPresenceFlags no longer derives flags for exactly the keys isPresenceFlagged picks")

def flagged(k):
    # isPresenceFlagged, transcribed: a has* flag never; else a key ending in a suffix, longer than it.
    if re.match(r"has[A-Z]", k):
        return False
    return any(k.endswith(x) and len(k) > len(x) for x in suffixes)

routes = "../dobby/Sources/DobbyServer/SettingsRoutes.swift"
if not os.path.isfile(routes):
    print("SKIP: no sibling dobby checkout, the secret rule is not compared with the server (#184)")
else:
    server_src = strip_swift(open(routes).read(), routes)
    get = server_src[locate(server_src, 'router.get("api/settings")', "SettingsRoutes"):locate(server_src, 'router.post("api/settings")', "SettingsRoutes")]
    server = dict(re.findall(r"(has\w+):\s*settings\.(\w+)\?\.isEmpty == false", get))
    if not server:
        fail("found no has* in the server's GET route; the pattern no longer matches the source")
    if len(server) != len(re.findall(r"\bhas[A-Z]\w*:", get)):
        fail("a has* line in the server's GET route is not one this guard understands")
    fields = set(re.findall(r"\b(\w+):\s*settings\.\w+", get))
    ours = {k for k in fields if flagged(k)}
    # The rule re-derives each flag from the raw field, so it is only right while the GET
    # sends that field unmasked: a server that masked a secret but kept computing its flag
    # from the real value would flip every Configured badge on the mirror path.
    for k in ours:
        if get.count("%s: settings.%s," % (k, k)) != 1:
            fail("the server's GET no longer passes one secret verbatim; re-deriving has* from a masked field would read Not configured")
    if {"has" + k[0].upper() + k[1:]: k for k in ours} != server:
        fail("isPresenceFlagged picks %d of the server's GET fields, which are not its %d has* secrets; adjust secretSuffixes"
             % (len(ours), len(server)))
    print("PASS: isPresenceFlagged picks exactly the %d has* secrets the server's GET computes (#184)" % len(server))

# The simulator seam's byte-exact Keychain backup copies secrets into sibling items, so it
# must never exist in a Release build: both definitions sit inside one #if DEBUG block,
# and nothing outside a #if DEBUG block calls them.
def in_debug(text):
    """Per line: inside the #if DEBUG branch itself (not its #else/#elseif), at any depth."""
    stack, flags = [], []
    for line in text.split("\n"):
        t = line.strip()
        if t.startswith("#if "):
            stack.append(t == "#if DEBUG")
        elif t.startswith("#elseif") or t == "#else":
            if stack:
                stack[-1] = False
        elif t == "#endif":
            if stack:
                stack.pop()
        flags.append(any(stack))
    return flags

def line_of(text, offset):
    return text.count("\n", 0, offset)

src_debug = in_debug(src)
for name in ("static func selfTestBackup()", "static func selfTestRestore()"):
    if src.count(name) != 1:
        fail("expected exactly one %r in ApiSchemeHandler.swift" % name)
    if not src_debug[line_of(src, src.index(name))]:
        fail("%s is outside #if DEBUG; the seam's Keychain backup would ship in Release" % name)
for path in ("Dobby/Web/ApiSchemeHandler.swift", "Dobby/Web/SettingsSelfTest.swift"):
    text = strip_swift(open(path).read(), path)
    flags = in_debug(text)
    for m in re.finditer(r"\bselfTest(Backup|Restore)\(\)", text):
        if not flags[line_of(text, m.start())]:
            fail("%s reaches selfTest%s() outside #if DEBUG" % (path, m.group(1)))

print("PASS: every 200 dobby-api://settings answer (the mirror) has its has* flags derived inside settingsOutcome before serveSettings hands it to the task, and the seam's Keychain backup is DEBUG only (#184)")
PRESENCEPY

# #185: a settings save the Keychain refuses is not answered 200. The decision is pinned as
# values in ApiSchemeHandlerCheck.settingsWriteAnswerRule; these pin that every Keychain status
# reaches it (containment) and that it is decided before the page is answered (order), with
# comments stripped first and the stripper itself tested.
python3 - <<'KEYCHAINSTATUSPY'
import os
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

def fail(msg):
    sys.stderr.write("FAIL: %s (#185)\n" % msg)
    sys.exit(1)

def locate(scope, needle, what, start=0):
    # A missing anchor is a named FAIL, never a ValueError traceback (#190).
    try:
        return scope.index(needle, start)
    except ValueError:
        fail("%s: anchor %r is missing" % (what, needle))

src = strip_swift(open("Dobby/Web/ApiSchemeHandler.swift").read(), "ApiSchemeHandler.swift")

def body(scope, start, what):
    if scope.count(start) != 1:
        fail("%s: expected exactly one %r" % (what, start))
    a = locate(scope, start, what)
    return scope[a:locate(scope, "\n    }\n", what + " end", a)]

def lines(text):
    return [l.strip() for l in text.split("\n")]

store = src[locate(src, "enum SettingsMirrorStore {", "SettingsMirrorStore"):]

# 1. The one Keychain write: both calls captured, and the function answers with them.
for call in ("SecItemUpdate(", "SecItemAdd("):
    if src.count(call) != 1 or store.count(call) != 1:
        fail("expected exactly one %s, inside SettingsMirrorStore.write" % call)
write = body(store, "private static func write(_ base: [String: Any], _ body: Data) -> OSStatus {", "write")
wl = lines(write)
for need in ["let updated = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)",
             "if updated == errSecSuccess { return updated }",
             "let added = SecItemAdd(insert as CFDictionary, nil)"]:
    if need not in wl:
        fail("SettingsMirrorStore.write no longer captures its Keychain status: missing %r" % need)
returns = [l for l in wl if re.search(r"\breturn\b", l)]
if returns != ["guard !body.isEmpty else { return errSecParam }",
               "if updated == errSecSuccess { return updated }",
               "return updated",
               "return added"]:
    fail("SettingsMirrorStore.write must return errSecParam for an empty body, the update's status "
         "on success or on any refusal but not-found, and otherwise the add's, nothing else; got %r" % returns)
if locate(wl, "let updated = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)", "write") > locate(wl, "if updated == errSecSuccess { return updated }", "write") \
        or locate(wl, "let added = SecItemAdd(insert as CFDictionary, nil)", "write") > locate(wl, "return added", "write"):
    fail("SettingsMirrorStore.write returns a status before the call that produces it")
# Round 2: the add is reached only when the update found no item, and nothing is deleted first.
# Any other refusal leaves the item as it was: delete-then-add on, say, a locked device lost the
# whole mirror (or a queued patch answered 200 earlier) when the add was refused too.
if "SecItemDelete(" in write:
    fail("SettingsMirrorStore.write deletes the item: a refused add after it destroys the only good copy")
gate = ["let updated = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)",
        "if updated == errSecSuccess { return updated }",
        "guard updated == errSecItemNotFound else {",
        'log.error("keychain write failed: OSStatus \\(updated, privacy: .public)")',
        "return updated",
        "}",
        "var insert = base",
        "insert.merge(attributes) { _, new in new }",
        "let added = SecItemAdd(insert as CFDictionary, nil)",
        'if added != errSecSuccess { log.error("keychain write failed: OSStatus \\(added, privacy: .public)") }',
        "return added"]
at = locate(wl, gate[0], "write")
if wl[at:] != gate:
    fail("SettingsMirrorStore.write must be, from the update on, exactly: update, success return, "
         "the errSecItemNotFound guard returning (and logging) any other status, then the add; got %r" % wl[at:])

# 2. Every write's status is used. Only the two keep-going mirror saves may discard it, only the
#    DEBUG restore (verified by read-back) may discard write's, and the POST keeps both.
if re.search(r"^\s*write\(", store, re.M) or re.search(r"^\s*SettingsMirrorStore\.(save|queuePatch)\(", src, re.M):
    fail("a Keychain write is called as a bare statement, its status dropped")
if "static func save(_ body: Data) -> OSStatus { write(baseQuery, body) }" not in lines(store):
    fail("SettingsMirrorStore.save no longer returns write's status")
queue = body(store, "static func queuePatch(_ patch: Data) -> OSStatus {", "queuePatch")
ql = lines(queue)
if "let queued = write(pendingQuery, accumulated)" not in ql or ql[-1] != "return queued" \
        or [l for l in ql if re.search(r"\breturn\b", l)][-1] != "return queued":
    fail("queuePatch no longer returns the queue write's status")
discards = [l for l in lines(src) if l.startswith("_ = ") and ("write(" in l or "save(" in l or "queuePatch(" in l)]
if sorted(discards) != ["_ = write(baseQuery, previous)", "_ = write(live, held)"]:
    fail("only the DEBUG restore and the mirror put-back may discard write's status as a statement; got %r" % discards)
put_back = body(store, "static func restoreMirror(_ previous: Data?) {", "restoreMirror")
if lines(put_back)[1:] != [
        "guard let previous else {",
        "let removed = SecItemDelete(baseQuery as CFDictionary)",
        'if removed != errSecSuccess { log.error("keychain mirror put-back failed: OSStatus \\(removed, privacy: .public)") }',
        "return",
        "}",
        "_ = write(baseQuery, previous)"]:
    fail("restoreMirror must remove the mirror item when there was none, else write the previous bytes "
         "back to the mirror item, logging a refused delete; got %r" % lines(put_back)[1:])
if "_ = write(live, held)" not in lines(body(store, "static func selfTestRestore() -> String {", "selfTestRestore")):
    fail("the DEBUG restore's discarded write moved")
if "guard write(item, held) == errSecSuccess, read(item) == held else { return false }" not in lines(store):
    fail("the DEBUG backup no longer refuses the round on a refused write")
# #508: the GET seed and the background refresh were the two keep-going saves; both went with the Pi.
saves = [l for l in lines(src) if "SettingsMirrorStore.save(" in l]
if saves != ["if stored == errSecSuccess || stored == errSecItemNotFound { stored = SettingsMirrorStore.save(merged) }"]:
    fail("the mirror saves are not exactly the POST's checked one: %r" % saves)
if [l for l in lines(src) if "SettingsMirrorStore.queuePatch(" in l] != ["stored = SettingsMirrorStore.queuePatch(patch)"]:
    fail("the queued patch's status no longer reaches the POST answer")

# 3. The POST leg: every status reaches settingsWriteAnswer, which decides before the respond.
serve = body(src, "private func serveSettings(", "serveSettings")
post = serve[locate(serve, '        if method == "POST" {', "the settings POST"):locate(serve, "        let mirror = SettingsMirrorStore.loadWithStatus().data", "the settings GET")]
seq = ["            var stored = mirrorRead",
       "            if stored == errSecSuccess || stored == errSecItemNotFound { stored = SettingsMirrorStore.save(merged) }",
       "            if stored == errSecSuccess {",
       "                SettingsMirrorStore.markAheadOfServer()",
       "                stored = SettingsMirrorStore.queuePatch(patch)",
       "                if stored != errSecSuccess { SettingsMirrorStore.restoreMirror(previous) }",
       "            }",
       "            let answer = Self.settingsWriteAnswer(stored)",
       "            status = answer.status",
       "            length = answer.body.count",
       '            respond(task, id, status: answer.status, contentType: "application/json",',
       "                    body: answer.body, origin: origin, secret: true,"]
at = post.find("\n".join(seq))
if at < 0:
    fail("the settings POST no longer starts from the mirror read's status, saves only when that read "
         "succeeded or found no item (#189), then (only on success) marks, queues and (only on a "
         "refused queue) puts the mirror back, then builds its answer from the status, then responds "
         "with that answer, as consecutive lines")
# Round 2: the put-back's bytes are read before the save overwrites them, once, and are the
# merge base too; the put-back runs once, only inside the refused-queue branch pinned above.
# #189: that one read carries its status, and the status is read before the merge and the save.
pl = post.split("\n")
loads = [i for i, l in enumerate(pl) if re.search(r"SettingsMirrorStore\.load(WithStatus)?\(\)", l)]
merge_at = [i for i, l in enumerate(pl) if l.strip() == "let merged = Self.mergedSettings(base: previous, patch: patch) else {"]
if [pl[i] for i in loads] != ["            let (previous, mirrorRead) = SettingsMirrorStore.loadWithStatus()"] \
        or len(merge_at) != 1 or not loads[0] < merge_at[0] < locate(pl, seq[0], "the settings POST"):
    fail("the settings POST must read the mirror exactly once, with its status, as let (previous, mirrorRead), "
         "before the merge onto those bytes and before save(merged)")
if post.count("mirrorRead") != 2:
    fail("the mirror read's status is used on the settings POST other than as the start of stored (#189)")
if src.count("restoreMirror(") != 2 or post.count("restoreMirror(") != 1 or post.count("previous") != 3:
    fail("the mirror put-back is reached other than once, from the settings POST's refused-queue branch")
if len(re.findall(r"\brespond\(", post)) != 1 or post.count("settingsWriteAnswer(") != 1 \
        or post.count("stored") != 8:
    fail("the settings POST answers other than once from settingsWriteAnswer(stored), or reads a "
         "status the answer never sees")
if re.search(r"status:\s*200|status = 200", post):
    fail("the settings POST answers a literal 200 again, so a refused save still reads as done")

# #189: the one Keychain read reports its status, read() is derived from it, and only the POST
# and (#193) the GET take the status-returning mirror read (imdbAuthToken keeps load()).
if src.count("SecItemCopyMatching(") != 1:
    fail("expected exactly one SecItemCopyMatching, inside SettingsMirrorStore.readWithStatus (#189)")
rws = body(store, "private static func readWithStatus(_ base: [String: Any]) -> (data: Data?, status: OSStatus) {", "readWithStatus")
if lines(rws)[-2:] != ["let status = SecItemCopyMatching(q as CFDictionary, &item)",
                       "return (status == errSecSuccess ? item as? Data : nil, status)"]:
    fail("readWithStatus no longer returns the bytes only on errSecSuccess, with the read's own status (#189): %r" % lines(rws)[-2:])
for need in ["private static func read(_ base: [String: Any]) -> Data? { readWithStatus(base).data }",
             "static func load() -> Data? { read(baseQuery) }"]:
    if need not in lines(store):
        fail("missing %r (#189)" % need)
lws = body(store, "static func loadWithStatus() -> (data: Data?, status: OSStatus) {", "loadWithStatus")
if lines(lws)[1:] != ["let (data, status) = readWithStatus(baseQuery)",
                      "if status != errSecSuccess && status != errSecItemNotFound {",
                      'log.error("keychain mirror read refused: OSStatus \\(status, privacy: .public)")',
                      "}",
                      "return (data, status)"]:
    fail("loadWithStatus must return the mirror read's bytes and status, logging a refusal as the number only (#189): %r" % lines(lws)[1:])
if src.count("loadWithStatus()") != 3:
    fail("loadWithStatus is reached other than from the settings POST and GET (#189, #193)")

# 4. The rule itself: only errSecSuccess is a 200, and its body is {}.
rule = body(src, "static func settingsWriteAnswer(_ stored: OSStatus) -> (status: Int, body: Data) {", "settingsWriteAnswer")
rl = lines(rule)
if 'if stored == errSecSuccess { return (200, Data("{}".utf8)) }' not in rl or rule.count("200") != 1:
    fail("settingsWriteAnswer no longer answers 200 {} for errSecSuccess and only for it")

# 5. Logs: the OSStatus number and nothing else, on every write path the store has.
logs = re.findall(r"\blog\.\w+\(.*\)", store)
want = ['log.error("keychain write failed: OSStatus \\(added, privacy: .public)")',
        'log.error("keychain queue clear failed: OSStatus \\(deleted, privacy: .public)")',
        'log.error("keychain write failed: OSStatus \\(updated, privacy: .public)")',
        'log.error("keychain mirror put-back failed: OSStatus \\(removed, privacy: .public)")',
        'log.error("keychain mirror read refused: OSStatus \\(status, privacy: .public)")',
        'log.error("keychain queue read refused: OSStatus \\(status, privacy: .public)")']
for l in logs:
    if [m for m in re.findall(r"\\\((.*?)\)", l)
            if m not in ("%s, privacy: .public" % v for v in ("added", "deleted", "updated", "removed", "status"))]:
        fail("a SettingsMirrorStore log line interpolates more than the OSStatus: %s" % l)
if sorted(logs) != sorted(want):
    fail("the store's log lines are not exactly the six OSStatus lines: %r" % logs)
if "if added != errSecSuccess { " + want[0] + " }" not in lines(write):
    fail("write no longer logs a refused add")
clear = body(store, "static func clearPending(ifStill pushed: Data) {", "clearPending")
if "let deleted = SecItemDelete(pendingQuery as CFDictionary)" not in lines(clear) \
        or "if deleted != errSecSuccess { " + want[1] + " }" not in lines(clear):
    fail("clearPending no longer captures and logs its delete status")

# #193: a refused read of the queue or the mirror is never "no item". The queue: queuePatch reads
# with status and returns a refusal before any merge or write (merging over that nil replaced
# every older queued field); the drain and releaseHold release the hold only on errSecItemNotFound.
# The GET: a refused mirror read is answered with the Pi body as before but does not seed.
if lines(queue)[1:] != ["pendingLock.lock(); defer { pendingLock.unlock() }",
                        "let (pending, pendingRead) = readPending()",
                        "guard pendingRead == errSecSuccess || pendingRead == errSecItemNotFound else { return pendingRead }",
                        "guard let accumulated = ApiSchemeHandler.mergedPatch(pending: pending, patch: patch) else { return errSecParam }",
                        "let queued = write(pendingQuery, accumulated)",
                        "UserDefaults.standard.set(true, forKey: aheadKey)",
                        "return queued"]:
    fail("queuePatch must read the queue with its status and return a refusal (anything but success "
         "or no item) before the merge and the write, merging only the bytes that read returned (#193): %r" % lines(queue)[1:])
rp = body(store, "private static func readPending() -> (data: Data?, status: OSStatus) {", "readPending")
if lines(rp)[1:] != ["let (data, status) = readWithStatus(pendingQuery)",
                     "if status != errSecSuccess && status != errSecItemNotFound {",
                     'log.error("keychain queue read refused: OSStatus \\(status, privacy: .public)")',
                     "}",
                     "return (data, status)"]:
    fail("readPending must return the queue read's bytes and status, logging a refusal as the number only (#193): %r" % lines(rp)[1:])
if src.count("readWithStatus(pendingQuery)") != 1 or src.count("readPending()") != 4:
    fail("the queue's status read is not exactly readPending, reached from its declaration, queuePatch, "
         "pendingPatch and releaseHold (#193)")
plain = sorted(l for l in lines(src) if re.search(r"(?<![\w.])read\(pendingQuery\)", l))
if plain != ["guard read(pendingQuery) == pushed else { return }",
             "let mirror = read(baseQuery), pending = read(pendingQuery)"]:
    fail("the queue is read through the nil-on-refusal read() outside clearPending's compare and the "
         "DEBUG backup (#193): %r" % plain)
if lines(body(store, "static func pendingPatch() -> (data: Data?, status: OSStatus) {", "pendingPatch"))[1:] != [
        "pendingLock.lock(); defer { pendingLock.unlock() }", "return readPending()"]:
    fail("pendingPatch must answer readPending's bytes and status under the queue lock (#193)")
rh = lines(body(store, "static func releaseHold() {", "releaseHold"))
if rh[1:] != ["pendingLock.lock(); defer { pendingLock.unlock() }",
              "guard readPending().status == errSecItemNotFound else { return }",
              "UserDefaults.standard.set(false, forKey: aheadKey)"]:
    fail("releaseHold must release the hold only when the queue read, under the lock, found no item (#193): %r" % rh[1:])
get = serve[locate(serve, "        let mirror = SettingsMirrorStore.loadWithStatus().data", "the settings GET"):]
gseq = ["        let mirror = SettingsMirrorStore.loadWithStatus().data",
        '        source = "mirror"',
        "        let outcome = Self.settingsOutcome(mirror: mirror)",
        "        status = outcome.status",
        "        length = outcome.body.count",
        '        respond(task, id, status: outcome.status, contentType: "application/json",',
        "                body: outcome.body, origin: origin, secret: true,"]
if not get.startswith("\n".join(gseq)) or len(re.findall(r"\brespond\(", get)) != 1:
    fail("the settings GET must read the mirror (a refusal logged by loadWithStatus), answer from "
         "settingsOutcome alone and store nothing (#193, #508)")

# 6. The consumer end: the page's retry list, transcribed in ApiSchemeHandlerCheck, is the page's.
check_src = open("Tests/ApiSchemeHandlerCheck.swift").read()
m = re.search(r"static let pageRetryStatuses = \[([\d, ]+)\]", check_src)
if not m:
    fail("ApiSchemeHandlerCheck.pageRetryStatuses is gone")
ours = [int(x) for x in m.group(1).split(",")]
page = "../dobby/Sources/DobbyServer/Public/js/03-storage-net.js"
if not os.path.isfile(page):
    print("SKIP: no sibling dobby checkout, the page's retry list is not compared (#185)")
else:
    pm = re.findall(r"var retryStatuses = options\.retryStatuses \|\| \[([\d, ]+)\];", open(page).read())
    if len(pm) != 1:
        fail("found %d fetchWithRetry retry lists in the page, expected one" % len(pm))
    if [int(x) for x in pm[0].split(",")] != ours:
        fail("pageRetryStatuses %r is not the page's fetchWithRetry list %r" % (ours, pm[0]))
    print("PASS: the transcribed retry list equals the page's fetchWithRetry list (#185)")

print("PASS: every SettingsMirrorStore Keychain write reports its OSStatus, the settings POST answers "
      "from it before responding (a refused save is a 507, never 200), a refused queue write puts the mirror "
      "back, a refused update is never followed by a delete, a refused mirror read answers 507 before any save "
      "(no-item still merges over nil) (#189), a refused queue or mirror read is never no item: it queues, releases "
      "and seeds nothing (#193), and the logs carry the number only (#185)")
KEYCHAINSTATUSPY

python3 - <<'TIMELABELWIDTHPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

path = "Dobby/Playback/ControlBar.swift"   # #466: the bar moved here from PlayerView.swift
src = strip_swift(open(path).read(), path)

if "Text(timeLabel(current, matching: total))" not in src:
    sys.stderr.write("FAIL: PlayerView's elapsed-time label no longer formats at the total's field width (#128)\n")
    sys.exit(1)
if "let showHours = h > 0 || total >= 3600" not in src:
    sys.stderr.write("FAIL: timeLabel(_:matching:) no longer pins the hours field to the total's own duration (#128)\n")
    sys.exit(1)
if 'String(format: totalMinutes >= 10 ? "%02d:%02d" : "%d:%02d", m, sec)' not in src:
    sys.stderr.write("FAIL: timeLabel(_:matching:) no longer pins the minutes field, so the elapsed label still grows crossing 10:00 (#128)\n")
    sys.exit(1)
if "Text(timeLabel(total, matching: total))" not in src:
    sys.stderr.write("FAIL: PlayerView's duration label no longer passes its own total, so the two labels can disagree on field width (#128)\n")
    sys.exit(1)

print("PASS: PlayerView's elapsed-time label shares the total's field width so scrubbing past 1:00:00 cannot reflow the Slider (#128)")
TIMELABELWIDTHPY

# ---------------------------------------------------------------------------
# #151 (M5-H) — the iOS Pi-less cold start: a bundled app shell, served under the
# Pi's origin by loadSimulatedRequest, with its sub-resources on dobby-offline://shell.
#
# scripts/copy-app-shell.sh is run first, for two reasons: it is itself under test
# (it parses sw.js's APP_SHELL literal, and a parser that silently produced a
# half-empty shell would ship a blank page), and BundledShellCheck holds the rewrite
# rule against the REAL index.html it copies rather than a fixture that can drift.
# ---------------------------------------------------------------------------
DOBBY_PUBLIC_DIR="${DOBBY_PUBLIC_DIR:-$PWD/../dobby/Sources/DobbyServer/Public}"
if [ -d "$DOBBY_PUBLIC_DIR" ]; then
  DOBBY_PUBLIC_DIR="$DOBBY_PUBLIC_DIR" ./scripts/copy-app-shell.sh

  # #326: the copied shell carries no font file at all. App Store Connect rejects an
  # embedded Apple font (ITMS-91182) from 2027-10-01; copy-app-shell.sh skips them by
  # name. This backstop fails on ANY font, not just Apple's, so locally a new font in the
  # PWA's APP_SHELL goes red and someone decides whether iOS carries it. TestFlight does
  # not run this file: it builds from PWA main, so there the name skip is the only thing
  # that keeps an Apple font out of the upload, and its "Verify the app shell was
  # bundled" step only WARNS, naming each font, through the same scripts/list-font-files.sh.
  #
  # Fonts iOS is allowed to carry, relative to Dobby/Shell. Empty by decision (#326): add
  # one only after checking it is not Apple-provided and iOS really needs it.
  SHELL_FONTS_ALLOWED=()
  if [ ! -s Dobby/Shell/index.html ]; then
    echo "FAIL: no copied shell to inspect for fonts (#326)" >&2; exit 1
  fi
  # The fonts under $1 that SHELL_FONTS_ALLOWED does not list, each after one space. Run on
  # the copied shell below and on the fixture shell after it, so the decision is pinned too.
  shell_fonts_extra() {
    local f fonts extra=""
    fonts="$(./scripts/list-font-files.sh "$1")" || return 1
    while IFS= read -r f; do
      [ -n "$f" ] || continue
      case " ${SHELL_FONTS_ALLOWED[*]-} " in *" $f "*) ;; *) extra="$extra $f" ;; esac
    done <<< "$fonts"
    printf '%s' "$extra"
  }
  SHELL_FONTS_EXTRA="$(shell_fonts_extra Dobby/Shell)"
  if [ -n "$SHELL_FONTS_EXTRA" ]; then
    echo "FAIL: Dobby/Shell carries font file(s)$SHELL_FONTS_EXTRA; an Apple font is ITMS-91182, any other needs a decision and a SHELL_FONTS_ALLOWED entry (#326)" >&2
    exit 1
  fi
  echo "PASS: the copied Dobby/Shell holds no font file, so the upload embeds no Apple font (ITMS-91182, #326)"

  # The scan itself, on a fixture shell: one font of every extension, an upper-case one
  # and a nested one, beside non-fonts. It must list exactly those six, or the backstop
  # above (and the TestFlight warning) would be quiet on a shell that is not clean.
  FONTFIX="$(mktemp -d)"
  mkdir -p "$FONTFIX/static/fonts/deep" "$FONTFIX/js"
  : > "$FONTFIX/index.html"; : > "$FONTFIX/js/woff.js"; : > "$FONTFIX/static/fonts/README.txt"
  FONTFIX_WANT="static/fonts/G.WOFF static/fonts/H.WOFF2 static/fonts/I.TTC static/fonts/a.woff static/fonts/b.woff2 static/fonts/c.ttf static/fonts/d.otf static/fonts/deep/F.OTF static/fonts/e.ttc"
  for f in $FONTFIX_WANT; do : > "$FONTFIX/$f"; done
  FONTFIX_GOT="$(shell_fonts_extra "$FONTFIX")"
  FONTFIX_GOT="${FONTFIX_GOT# }"
  if [ "$FONTFIX_GOT" != "$FONTFIX_WANT" ]; then
    echo "FAIL: the backstop (scripts/list-font-files.sh and SHELL_FONTS_ALLOWED) flagged '$FONTFIX_GOT' on a fixture shell holding '$FONTFIX_WANT' (#326)" >&2
    exit 1
  fi
  echo "PASS: the backstop (scripts/list-font-files.sh and SHELL_FONTS_ALLOWED) flags every .woff/.woff2/.ttf/.otf/.ttc, upper-case and nested included, and nothing else (#326)"

  OUT7="$(mktemp -d)/bundled-shell-check"
  xcrun swiftc -o "$OUT7" \
    Dobby/Offline/BundledShell.swift Dobby/Offline/OfflineSchemeHandler.swift Tests/BundledShellCheck.swift
  "$OUT7" Dobby/Shell

  # #196: every image the packed markup names must be answered by the shell handler. #151
  # rewrote only /js/ and /styles.css, so <img src="/icon-smarttube.png?v=3"> stayed on the
  # Pi origin, which #181 blocks with the Pi off: an empty box on the home screen. This is
  # the handler's own normalisation replayed in Python (url.path drops the query, the
  # extension picks the MIME type) over the REAL copy, plus the Swift constructs it rests on.
  python3 - <<'SHELLIMAGESPY'
import os
import re
import sys
from urllib.parse import unquote, urlsplit
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

def fail(msg):
    sys.stderr.write("FAIL: %s (#196)\n" % msg)
    sys.exit(1)

shell = "Dobby/Shell"
rewrite = strip_swift(open("Dobby/Offline/BundledShell.swift").read(), "BundledShell.swift")
handler = strip_swift(open("Dobby/Offline/OfflineSchemeHandler.swift").read(), "OfflineSchemeHandler.swift")
with open(os.path.join(shell, "index.html"), encoding="utf-8") as f:
    html = f.read()
with open(os.path.join(shell, "styles.css"), encoding="utf-8") as f:
    css = f.read()

# The rule is "the shell ships that file", applied to every src/href, not a prefix list.
for needle, why in [
        ("        return rewritingSubresources(html, root: root)", "indexHTML must rewrite against the shell it read"),
        (r'pattern: #"\b(src|href)="(/[^/"?#][^"?#]*)[^"]*""#)', "the rewrite must match every src/href path, query excluded"),
        ("guard FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path,",
         "the rewrite must key on the file being in the shell"),
        ("            out.insert(base, at: match.range(at: 2).location)", "the rewrite must prefix the matched path with the scheme"),
        ("        let parts = url.path.split(separator: \"/\").map(String.init)",
         "the handler must look up url.path, which carries no ?query"),
        ('        case "png": return "image/png"', "the handler must serve png as image/png"),
        ('        case "svg": return "image/svg+xml"', "the handler must serve svg as image/svg+xml")]:
    if (rewrite + handler).count(needle) != 1:
        fail("%s: %r" % (why, needle))
if 'replacingOccurrences(of: "src=' in rewrite:
    fail("BundledShell went back to a prefix list; an asset outside it stays on the blocked Pi origin")

mimes = dict(re.findall(r'case "(\w+)"(?:, "\w+")*: return "([^"]+)"', handler))
for ext, typ in re.findall(r'case "\w+", "(\w+)": return "([^"]+)"', handler):
    mimes[ext] = typ

def answered(path):
    """The handler's own normalisation: url.path (no query or fragment), decoded once."""
    rel = unquote(urlsplit(path).path).lstrip("/")
    return rel and os.path.isfile(os.path.join(shell, rel)), mimes.get(os.path.splitext(rel)[1][1:].lower())

imgs = re.findall(r'<img\b[^>]*\bsrc="(/[^"]*)"', html)
if "/icon-smarttube.png?v=3" not in imgs:
    fail("the packed index.html no longer names /icon-smarttube.png?v=3; re-read what this guard should hold")
versioned = re.findall(r'(?:src|href)="(/[^"]*\?v=[^"]*)"', html) + re.findall(r'url\(["\']?(/[^"\')]*\?v=[^"\')]*)', css)
for src in sorted(set(imgs + versioned)):
    found, mime = answered(src)
    if not found:
        fail("%s is named by the markup but is not a file in the packed shell" % src)
    if src in imgs and not (mime or "").startswith("image/"):
        fail("%s is an <img> the handler would answer as %s, not an image type" % (src, mime or "application/octet-stream"))
print("PASS: every <img src> and ?v= asset the packed shell names is a shell file the handler answers, query "
      "dropped, with an image MIME type, and BundledShell rewrites by file presence, not by prefix (#196)")
SHELLIMAGESPY

  # The measurement, not a proxy: a real WKWebView, a real dead origin, the
  # shipped rewrite and the shipped handler. macOS only, same as ApiSchemeWebViewCheck —
  # it needs AppKit and a host that can start a web content process.
  if [ "$(uname -s)" = "Darwin" ]; then
    OUT8="$(mktemp -d)/bundled-shell-webview-check"
    xcrun swiftc -o "$OUT8" -framework WebKit -framework AppKit \
      -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$PLIST4" \
      Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Web/ApiSchemeHandler.swift \
      Dobby/Offline/BundledShell.swift Dobby/Offline/OfflineSchemeHandler.swift \
      Tests/BundledShellWebViewCheck.swift
    "$OUT8"
  fi
else
  echo "SKIP: no dobby checkout at $DOBBY_PUBLIC_DIR — BundledShellCheck and BundledShellWebViewCheck need the PWA's Public dir (#151)"
fi

# #540: iOS kills the WebContent process (memory pressure beside the native player, or a crash)
# and the page stays white unless the navigation delegate loads the shell again. A real WKWebView
# on a fixture shell, the shipped ShellNavigation, the WebContent process SIGKILLed: the page has
# to come back live, on its route, with the user script and message handler, and stop reloading
# past the limit. Needs no PWA checkout. macOS only, like the other WebView checks.
if [ "$(uname -s)" = "Darwin" ]; then
  OUT12="$(mktemp -d)/webcontent-termination-check"
  xcrun swiftc -o "$OUT12" -framework WebKit -framework AppKit \
    Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Web/ApiSchemeHandler.swift \
    Dobby/Offline/BundledShell.swift Dobby/Offline/OfflineSchemeHandler.swift Dobby/Web/ShellNavigation.swift \
    Tests/WebContentTerminationWebViewCheck.swift
  "$OUT12"
fi

# #614: the launch cover over the page lifts on ShellNavigation.onPainted: held while the page's
# window.dobbyPainted reads false (the PWA's boot restore and first screen), bounded, as Android TV.
# A real WKWebView on fixture shells. macOS only, like the other WebView checks.
if [ "$(uname -s)" = "Darwin" ]; then
  OUT614="$(mktemp -d)/launch-hold-check"
  xcrun swiftc -o "$OUT614" -framework WebKit -framework AppKit \
    Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Web/ApiSchemeHandler.swift \
    Dobby/Offline/BundledShell.swift Dobby/Offline/OfflineSchemeHandler.swift Dobby/Web/ShellNavigation.swift \
    Tests/LaunchHoldWebViewCheck.swift
  "$OUT614"
fi

# #1250: live channels. The search, the refusals and the page's answers as pure Swift; the hidden page and the player's own requests
# in WebKit and AVPlayer on a loopback site; the build script with and without the private checkout; and nothing of it in here.
LIVE="$(mktemp -d)"
livefail() { echo "FAIL: $1 (#1250)"; exit 1; }
mkdir -p "$LIVE/app" "$LIVE/src/Tv"
env -u DUB_SOURCE_DIR SRCROOT="$LIVE/app" bash scripts/copy-tv-source.sh > "$LIVE/log" 2>&1 || livefail "copy-tv-source.sh must not fail without a checkout"
grep -q "^warning: copy-tv-source" "$LIVE/log" || livefail "a build without a checkout must say so"
LIVESRC="Dobby/LiveTv/LiveStream.swift Dobby/LiveTv/LiveFind.swift Dobby/LiveTv/LiveProgramme.swift"
xcrun swiftc -parse-as-library -o "$LIVE/a" $LIVESRC "$LIVE/app/Generated/TvLane.swift" Tests/LiveTvCheck.swift
"$LIVE/a"
xcrun swiftc -parse-as-library -o "$LIVE/b" $LIVESRC Dobby/LiveTv/LivePage.swift Dobby/LiveTv/LivePlayer.swift Dobby/Web/DubPages.swift \
  Dobby/Playback/OSDStyle.swift "$LIVE/app/Generated/TvLane.swift" Tests/LiveTvWebViewCheck.swift
"$LIVE/b"
echo "// the private one" > "$LIVE/src/Tv/TvLane.swift"
SRCROOT="$LIVE/app" DUB_SOURCE_DIR="$LIVE/src" bash scripts/copy-tv-source.sh > /dev/null
cmp -s "$LIVE/src/Tv/TvLane.swift" "$LIVE/app/Generated/TvLane.swift" || livefail "with a checkout its file is built"
touch -t 200001010000 "$LIVE/app/Generated/TvLane.swift"
SRCROOT="$LIVE/app" DUB_SOURCE_DIR="$LIVE/src" bash scripts/copy-tv-source.sh > /dev/null
[ "$(date -r "$LIVE/app/Generated/TvLane.swift" +%Y)" = 2000 ] || livefail "an unchanged file must not be written again"
git check-ignore -q Generated/TvLane.swift || livefail "Generated/TvLane.swift must be ignored: this repo is public"
PRIVATE="${DUB_SOURCE_DIR:-$PWD/../dobby/Sources/DobbyServer}/Tv/TvLane.swift"
if [ -f "$PRIVATE" ]; then
  # The real file answers the same callers as the stand-in, and none of its names or hosts is in a file of this repo.
  xcrun swiftc -parse-as-library -typecheck $LIVESRC "$PRIVATE" Dobby/LiveTv/LivePage.swift Dobby/LiveTv/LivePlayer.swift Dobby/Web/DubPages.swift Dobby/Playback/OSDStyle.swift \
    || livefail "the private file must fit the app"
  { sed '/static let adverts/,/\]$/d' "$PRIVATE" | grep -oE 'https://[A-Za-z0-9.-]+' | sed -E 's#https://(www\.)?##'
    grep -oE 'title: "[^"\\]{3,}"' "$PRIVATE" | sed -E 's/title: "(.*)"/\1/'; } | sort -u > "$LIVE/names"
  [ "$(wc -l < "$LIVE/names")" -gt 9 ] || livefail "the private names were not read"
  # -l and no line: the log of this check is public too.
  if git ls-files -co --exclude-standard -z | xargs -0 grep -lwF -f "$LIVE/names" -- 2>/dev/null; then livefail "the files above name a channel of the private list"; fi
fi
python3 -I - <<'LIVEPY'
import sys
def fail(m): print("FAIL: " + m + " (#1250)"); sys.exit(1)
play = open("Dobby/Playback/PlaybackCoordinator.swift").read()
if "        dubPages.close()\n        liveTv.close()\n" not in play: fail("a play of the film player must close a live channel: the two would play at once")
bridge = open("Dobby/Web/WebBridge.swift").read()
case = bridge[bridge.index('case "tvPlay":'):bridge.index('case "tvNow":')]
if "guard mainFrame," not in case or "guard playback.activeRef == nil," not in case or "pauseAllMediaPlayback" not in case:
    fail("tvPlay must be the app page's own, refused beside a film, and stop the page's sound")
if "guard mainFrame else" not in bridge[bridge.index('case "tvNow":'):bridge.index('case "attachSubtitle":')]: fail("tvNow must be the app page's own")
if "LivePlayerView(model: playback.liveTv)" not in open("Dobby/ContentView.swift").read(): fail("ContentView must show LivePlayerView")
if "BridgeInjection.liveChannels = TvLane.channels.map(\\.id)" not in open("Dobby/Web/WebContainer.swift").read(): fail("every channel is offered on every Apple device")
import plistlib
if "WKAppBoundDomains" in plistlib.load(open("Dobby/Info.plist", "rb")): fail("WKAppBoundDomains is back: iOS then runs no script of ours in a broadcaster's page (#1254)")
nav = open("Dobby/Web/ShellNavigation.swift").read()
if "Self.stays(action.request.url, mainFrame: action.targetFrame?.isMainFrame == true, shell: shellURL)\n        decisionHandler(ok ? .allow : .cancel)" not in nav:
    fail("on iOS the page with the bridge must stay on the shell's origin (#1254)")
print("PASS: live channels are wired, built in when they are there, and named nowhere in here (#1250)")
LIVEPY

# #1066: a dub's web player page (DubPages): the page's request, the blocked addresses, and a real WKWebView on a loopback
# site: no bridge, no window, no other host, nothing on the home network. macOS only, like the other WebView checks.
if [ "$(uname -s)" = "Darwin" ]; then
  OUT1066="$(mktemp -d)/dub-pages-check"
  xcrun swiftc -o "$OUT1066" -framework WebKit -framework AppKit Dobby/Web/DubPages.swift Tests/DubPagesWebViewCheck.swift
  "$OUT1066"
fi

# Its wiring: a play of the native player closes it, it does not open beside one, and only the app page's main frame opens it.
python3 -I - <<'DUBPAGESPY'
import sys
def fail(m):
    print("FAIL: " + m); sys.exit(1)
if "    func play(_ req: PlayNativePayload) {\n        watchDub(false)\n        dubPages.close()\n" not in open("Dobby/Playback/PlaybackCoordinator.swift").read():
    fail("PlaybackCoordinator.play must close the dub's web player first: the two would play at once")
bridge = open("Dobby/Web/WebBridge.swift").read()
case = bridge[bridge.index('case "playDubPages":'):bridge.index('case "attachSubtitle":')]
if "guard mainFrame, playback.activeRef == nil," not in case or "pauseAllMediaPlayback" not in case:
    fail("playDubPages must be the main frame's, refused while the native player has a play, and stop the page's own sound")
if "DubPagesView(model: playback.dubPages)" not in open("Dobby/ContentView.swift").read():
    fail("ContentView must show DubPagesView")
print("PASS: the dub's web player and the native player are never up together (#1066)")
DUBPAGESPY

# #151 wiring. Everything above runs the shell's pieces in isolation: the rewrite as a
# pure function, the handler behind a WKWebView the CHECK configures. None of it observes
# whether the app ever takes the offline branch — the exact "helper pinned, call site
# not" shape this ledger keeps getting bitten by. Four things, each an exact single-line
# construct, and position where position is the meaning.
python3 - <<'SHELLWIRINGPY'
import sys

def read(path):
    with open(path) as f:
        return f.read()
web = read("Dobby/Web/WebContainer.swift")
nav = read("Dobby/Web/ShellNavigation.swift")
bridge = read("Dobby/Web/WebBridge.swift")
content = read("Dobby/ContentView.swift")
project = read("project.yml")

def need(haystack, needle, why):
    if needle not in haystack:
        sys.stderr.write("FAIL: " + why + "\nexpected to find, verbatim:\n  " + needle + "\n")
        sys.exit(1)

# 1. makeWebView hands the load to the helper. Without this line the helper is dead code
#    and every offline start is the pre-#151 plain load — green everywhere else. #540 moved the
#    helper to ShellNavigation, which is also the navigation delegate whose termination handler
#    reloads the shell; both wirings are pinned, with the bundle's shell as its root.
need(web, "            coordinator.navigation.load(loadURL, in: webView)",
     "WebContainer.makeWebView must route its load through ShellNavigation.load(_:in:)")
need(web, "        webView.navigationDelegate = coordinator.navigation",
     "the web view's navigation delegate must be the ShellNavigation that reloads a killed page (#540)")
need(bridge, "    let navigation = ShellNavigation()",
     "WebBridge must own the ShellNavigation (WKWebView holds its delegate weakly), on the bundle's shell (#540)")
need(nav, "    init(shellRoot: URL? = BundledShell.root) {",
     "ShellNavigation's shell root must default to the bundle's shell (#540)")

# 2. #508: the helper synthesizes the shell and nothing else. The Pi is retired, so there is no
#    network load of the origin left to fall back to: a plain webView.load of it is a request to
#    the retired Pi and a blank app, and it is refused anywhere in either file.
need(nav, "        guard let html = BundledShell.indexHTML(root: shellRoot) else { return }",
     "the simulated load must be guarded by the shell being present, and do nothing without one")
need(nav, "        webView.loadSimulatedRequest(URLRequest(url: loadURL), responseHTML: html)",
     "the load must synthesize the shell under loadURL, not load a file: or data: URL")
for path, src in [("WebContainer", web), ("ShellNavigation", nav)]:
    if "webView.load(" in src or "webView.reload(" in src:
        sys.stderr.write("FAIL: %s loads or reloads a URL over the network again; the origin is the retired Pi (#508, #540)\n" % path)
        sys.exit(1)

# 3. Position: the guard comes first, then the simulated load.
if not nav.index("guard let html = BundledShell.indexHTML(") < nav.index("webView.loadSimulatedRequest("):
    sys.stderr.write("FAIL: in ShellNavigation.load, the guard must come before the simulated load\n")
    sys.exit(1)

# 4. ContentView: start is the shell, under the stored origin, with no probe and no wait (#508).
need(content, "    private let origin = ServerAddresses.origin()",
     "ContentView must take its origin from ServerAddresses.origin(), the one earlier builds stored")
need(content, "            if let origin, BundledShell.root != nil {\n                WebContainer(url: origin)",
     "ContentView must show WebContainer at once whenever there is an origin and a shell")
for gone in ["ServerAddresses.resolve", "ServerUnreachableView", "ProgressView"]:
    if gone in content:
        sys.stderr.write("FAIL: ContentView has %s again; start goes straight to the bundled shell (#508)\n" % gone)
        sys.exit(1)

# 5. project.yml: a folder REFERENCE. As a plain group Xcode's resource copy flattens
#    the tree, every file lands at the bundle root, and `dobby-offline://shell/js/...`
#    404s its own scripts — a blank page that builds clean.
need(project, "      - path: Dobby/Shell\n        type: folder",
     "Dobby/Shell must be a folder reference in project.yml, or the shell's paths are flattened")
need(project, "      - path: scripts/copy-app-shell.sh",
     "copy-app-shell.sh must run as a preBuildScript, or the bundled shell goes stale")
if project.index("- path: scripts/copy-app-shell.sh") < project.index("preBuildScripts:"):
    sys.stderr.write("FAIL: copy-app-shell.sh must be listed under preBuildScripts\n")
    sys.exit(1)
if "excludes:\n          - Shell" not in project:
    sys.stderr.write("FAIL: Dobby/Shell must be excluded from the Dobby source glob, or it is added twice\n")
    sys.exit(1)

# 5. #614: the launch cover is wired end to end: makeWebView hands ContentView's release to the delegate
#    before the load, and ContentView lifts its cover there (LaunchHoldWebViewCheck drives the delegate).
need(web, "        coordinator.navigation.onPainted = painted",
     "makeWebView must hand ContentView's release to ShellNavigation.onPainted (#614)")
if web.index("coordinator.navigation.onPainted = painted") > web.index("coordinator.navigation.load(loadURL, in: webView)"):
    sys.stderr.write("FAIL: onPainted must be set before the shell load (#614)\n")
    sys.exit(1)
need(content, "                WebContainer(url: origin) { launching = false; playback.plays.speed.startShown() }",
     "ContentView must lift its launch cover on the page's painted signal (#614)")
need(content, "                    LaunchCover().transition(.opacity)",
     "ContentView must show the launch cover over the page until then (#614)")

print("PASS: the launch cover is wired: ContentView's release reaches ShellNavigation.onPainted before the load (#614)")
print("PASS: the cold start is wired — makeWebView calls ShellNavigation.load(_:in:), which only synthesizes the shell, ShellNavigation is the navigation delegate, ContentView shows it under the stored origin with no probe, and Dobby/Shell ships as a folder reference (#151, #508, #540)")
SHELLWIRINGPY

# ---------------------------------------------------------------------------
# #155 — the TestFlight release actually carries the #151 shell, and a build that
# doesn't gets said out loud somewhere a human sees it without a debugger.
# ---------------------------------------------------------------------------

# 1. copy-app-shell.sh's no-sibling branch must WIPE Dobby/Shell before bailing, not
#    just ensure the directory exists — otherwise a rebuild that LOSES the sibling
#    (a CI checkout step failing after an earlier one succeeded, a local sibling
#    removed between builds) keeps whatever shell an earlier build already copied
#    here, silently stale instead of correctly degrading to none. Proven live:
#    pre-seed Dobby/Shell with a stray file, run the script pointed at a sibling
#    that does not exist, and check the file is gone.
python3 - <<'SHELLWIPEPY'
import os
import subprocess
import sys
import tempfile

repo = os.getcwd()
shell_dir = os.path.join(repo, "Dobby/Shell")
os.makedirs(shell_dir, exist_ok=True)
stray = os.path.join(shell_dir, "stale-from-a-previous-build.txt")
with open(stray, "w") as f:
    f.write("leftover")

env = dict(os.environ)
env["DOBBY_PUBLIC_DIR"] = tempfile.mkdtemp() + "-does-not-exist"
result = subprocess.run(["./scripts/copy-app-shell.sh"], cwd=repo, env=env, capture_output=True, text=True)
if result.returncode != 0:
    sys.stderr.write(f"FAIL: copy-app-shell.sh must exit 0 with no sibling checkout, got {result.returncode}\n{result.stderr}\n")
    sys.exit(1)
if os.path.exists(stray):
    sys.stderr.write("FAIL: copy-app-shell.sh's no-sibling branch left a stale Dobby/Shell file in place instead of wiping it (#155)\n")
    sys.exit(1)
if not os.path.isfile(os.path.join(shell_dir, ".gitkeep")):
    sys.stderr.write("FAIL: copy-app-shell.sh's no-sibling branch must still leave Dobby/Shell/.gitkeep so the folder reference survives (#155)\n")
    sys.exit(1)

print("PASS: copy-app-shell.sh wipes a stale Dobby/Shell when the sibling checkout is gone, instead of shipping stale content (#155)")
SHELLWIPEPY

# #326: the Apple-font skip itself, on a fabricated Public dir, so it holds whatever the
# real sw.js lists today. The fixture's APP_SHELL names an SF Pro woff2, a New York ttf,
# a non-Apple font (Inter), a non-font whose name also starts with "sf" and the usual
# entries: the copy must drop the two Apple fonts, name each in its log, and keep
# everything else. Inter pins the other side: the skip is by name, never every font, so
# a non-Apple font reaches Dobby/Shell, where the zero-font backstop above turns it into
# a decision locally (TestFlight only warns on it).
python3 - <<'SHELLFONTSKIPPY'
import os
import subprocess
import sys
import tempfile

def fail(msg):
    sys.stderr.write("FAIL: %s (#326)\n" % msg)
    sys.exit(1)

repo = os.getcwd()
pub = tempfile.mkdtemp(prefix="dobby-326-public-")
keep = ["/", "/styles.css", "/manifest.json", "/static/sf-symbols.svg", "/static/fonts/Inter.woff2"] + ["/js/%02d.js" % i for i in range(8)]
fonts = ["/static/fonts/sf-pro-var-wght400-800-opsz-latin-cyrillic-subset.woff2", "/static/fonts/NewYork.ttf",
         "/static/fonts/SFMono-Regular.otf", "/static/fonts/SFCompact.TTC", "/static/fonts/SFNS.woff",
         "/static/fonts/New_York-Italic.otf", "/static/fonts/new-york.woff2"]
for path in keep + fonts:
    target = os.path.join(pub, "index.html" if path == "/" else path[1:])
    os.makedirs(os.path.dirname(target), exist_ok=True)
    open(target, "w").write(path)
with open(os.path.join(pub, "sw.js"), "w") as f:
    f.write("const APP_SHELL = [\n" + "".join("  '%s',\n" % p for p in keep[:2] + fonts + keep[2:]) + "];\n")

env = dict(os.environ, DOBBY_PUBLIC_DIR=pub)
result = subprocess.run(["./scripts/copy-app-shell.sh"], cwd=repo, env=env, capture_output=True, text=True)
if result.returncode != 0:
    fail("copy-app-shell.sh failed on the fixture: %s" % result.stderr.strip())
shell = os.path.join(repo, "Dobby/Shell")
for path in fonts:
    if os.path.exists(os.path.join(shell, path[1:])):
        fail("copy-app-shell.sh copied the Apple font %s into Dobby/Shell" % path)
    if result.stdout.count("skipping Apple font %s " % path) != 1:
        fail("copy-app-shell.sh must log one line naming the skipped font %s" % path)
for path in keep:
    if not os.path.isfile(os.path.join(shell, "index.html" if path == "/" else path[1:])):
        fail("copy-app-shell.sh dropped %s, which is not an Apple font" % path)
    if ("skipping Apple font %s " % path) in result.stdout:
        fail("copy-app-shell.sh logged %s as a skipped Apple font" % path)
print("PASS: copy-app-shell.sh skips SF Pro and New York font files by name, logs each, and keeps every "
      "other APP_SHELL entry, a non-Apple font and an sf-named non-font included (#326)")
SHELLFONTSKIPPY

# This check's own fixture must not be the reason a human re-running checks locally
# right after sees an empty Dobby/Shell — put the real one back, same guard as the
# #151 block above uses to decide whether it has one to put back at all.
if [ -d "$DOBBY_PUBLIC_DIR" ]; then
  DOBBY_PUBLIC_DIR="$DOBBY_PUBLIC_DIR" ./scripts/copy-app-shell.sh
fi

# #326: the TestFlight half of the font guard. That workflow builds from PWA main and never
# runs this file, so its "Verify the app shell was bundled" step scans the WHOLE archived
# app with the same scripts/list-font-files.sh and warns per font, never failing the upload.
# Pinned scoped to that step: the shared scan call on the archived app as text, then the
# font half itself RUN on fixture archives (fonts, clean, missing), so the loop is proven
# to warn per font, stay quiet on a clean app and never fail the upload.
python3 - <<'TFFONTWARNPY'
import os
import subprocess
import sys
import tempfile

def fail(msg):
    sys.stderr.write("FAIL: %s (#326)\n" % msg)
    sys.exit(1)

wf = open(".github/workflows/testflight.yml").read()
start = wf.find("      - name: Verify the app shell was bundled\n")
if start < 0:
    fail("testflight.yml has no 'Verify the app shell was bundled' step")
end = wf.find("\n      - name: ", start + 1)
step = wf[start:end if end > 0 else len(wf)]
app_line = '          app="build/Dobby.xcarchive/Products/Applications/Dobby.app"\n'
scan_line = ('          fonts=$(scripts/list-font-files.sh "$app") || '
             '{ echo "::warning::font scan of $app failed (#326)"; fonts=""; }\n')
for needle in (app_line, scan_line):
    if step.count(needle) != 1:
        fail("the Verify step must run the shared font scan on the whole archived app: missing %r" % needle.strip())
if step.index(app_line) < step.index("pwa-commit.txt"):
    fail("the font scan must come after the shell and pwa-commit checks, whose failures stay fatal")
tail = step[step.index(app_line):]
# Text the runs below cannot rule out: a conditional exit or ::error:: on some other input.
if "exit" in tail or "::error::" in tail:
    fail("the font half of the Verify step must only warn: a font never fails the TestFlight upload")

# Run the font half the way Actions runs a step (bash -eo pipefail, cwd = dobby-ios),
# against the REAL shared scan, on three fixture archives.
lines = tail.rstrip("\n").split("\n")
if any(l and not l.startswith(" " * 10) for l in lines):
    fail("the font half of the Verify step is not a 10-space-indented run: block")
body = "\n".join(l[10:] for l in lines) + "\n"
scan = os.path.abspath("scripts/list-font-files.sh")
warn = "::warning::Dobby.app/%s is a bundled font; if it is Apple-provided, App Store Connect rejects the upload (ITMS-91182, #326)"

def run(files):
    cwd = tempfile.mkdtemp(prefix="dobby-326-tf-")
    os.makedirs(os.path.join(cwd, "scripts"))
    os.symlink(scan, os.path.join(cwd, "scripts/list-font-files.sh"))
    app = os.path.join(cwd, "build/Dobby.xcarchive/Products/Applications/Dobby.app")
    for f in files:
        os.makedirs(os.path.dirname(os.path.join(app, f)), exist_ok=True)
        open(os.path.join(app, f), "w").close()
    r = subprocess.run(["/bin/bash", "-eo", "pipefail", "-c", body], cwd=cwd, capture_output=True, text=True)
    return r.returncode, r.stdout.splitlines()

non_fonts = ["Shell/index.html", "Shell/js/woff.js", "Info.plist"]
fonts = ["Frameworks/Pkg.bundle/deep/Icons.TTF", "Shell/static/fonts/sf-pro.woff2"]
got = run(non_fonts + fonts)
if got != (0, [warn % f for f in fonts]):
    fail("an archive holding %s must give exactly one warning per font and rc 0, got %r" % (fonts, got))
got = run(non_fonts)
if got != (0, []):
    fail("an archive with no font must print nothing and rc 0, got %r" % (got,))
got = run([])   # no files, so no app dir at all
if got != (0, ["::warning::font scan of build/Dobby.xcarchive/Products/Applications/Dobby.app failed (#326)"]):
    fail("a missing app dir must give exactly the one scan-failed warning and rc 0, got %r" % (got,))
print("PASS: testflight.yml's Verify step, run under bash -eo pipefail, warns once per font anywhere in the "
      "archived Dobby.app naming ITMS-91182, says nothing on a clean app, and never fails the upload (#326)")
TFFONTWARNPY

# 2. ContentView: a build with no shell (or no origin) says so on screen, driven by the same
#    BundledShell.root the load itself branches on, or the two can disagree. #508: it is the
#    else-branch of the one switch that shows WebContainer; there is no start screen left.
python3 - <<'CONTENTVIEWPY'
import sys

path = "Dobby/ContentView.swift"
with open(path) as f:
    src = f.read()

shown = "            if let origin, BundledShell.root != nil {\n"
caption = '                Text(origin == nil ? "This build has no app origin (DOBBY_PI_HOST)." : "This build has no app shell.")'
if src.count(shown) != 1 or src.count(caption) != 1 or not src.index(shown) < src.index("            } else {") < src.index(caption):
    sys.stderr.write("FAIL: ContentView must say which half is missing, in the else-branch of the WebContainer switch (#155, #508)\n")
    sys.exit(1)

print("PASS: a build with no shell or no origin says so on screen instead of a blank page (#155, #508)")
CONTENTVIEWPY

# 3. The workflow: a sibling checkout that lands where copy-app-shell.sh already
#    looks, and an archive-time guard that refuses to export/upload a shell-less
#    build rather than letting it through the way #151 review deliberately let the
#    SCRIPT do for an ordinary dobby-ios-only build. Textual only — run-checks.sh
#    does not invoke xcodebuild, so this cannot see whether GitHub Actions itself
#    accepts the YAML; that was checked separately with a real xcodebuild archive.
python3 - <<'WORKFLOWPY'
import sys

path = ".github/workflows/testflight.yml"
with open(path) as f:
    wf = f.read()

def need(needle, why):
    if needle not in wf:
        sys.stderr.write("FAIL: " + why + "\nexpected to find, verbatim:\n  " + needle + "\n")
        sys.exit(1)

need("repository: ventsislav-georgiev/dobby",
     "testflight.yml must check out the PWA repo as a sibling, or scripts/copy-app-shell.sh finds no dobby checkout and every release still ships without the #151 shell (#155)")
need("token: ${{ secrets.DOBBY_PWA_CHECKOUT_TOKEN }}",
     "the sibling checkout needs a token wider than the default GITHUB_TOKEN to reach a private repo (#155)")
need("path: dobby-ios",
     "the dobby-ios checkout must get its own explicit path so the sibling checkout lands next to it, not inside it (#155)")
need("path: dobby\n",
     "the sibling checkout must land at a path literally named dobby, matching copy-app-shell.sh's default ../dobby (#155)")
need("working-directory: dobby-ios",
     "moving the checkout to its own path without pointing every run: step back at it would break the whole workflow (#155)")

need("name: Verify the app shell was bundled", "the archive-time shell guard step was removed or renamed (#155)")
need("build/Dobby.xcarchive/Products/Applications/Dobby.app/Shell/index.html",
     "the shell guard must check the shipped .app bundle's Shell/index.html, not a pre-archive path (#155)")
# The step name is quoted in a comment above the earlier checkout step too (it
# points forward at this one), so anchor on the actual "name:" key, not the bare
# phrase, or this passes on the comment alone with the real step missing.
verify_at = wf.index("name: Verify the app shell was bundled")
archive_at = wf.index("name: Archive")
export_at = wf.index("name: Export .ipa")
if not (archive_at < verify_at < export_at):
    sys.stderr.write("FAIL: the shell guard must run after Archive and before Export .ipa, or a shell-less build still gets exported and uploaded (#155)\n")
    sys.exit(1)
if "exit 1" not in wf[verify_at:export_at]:
    sys.stderr.write("FAIL: the shell guard must actually fail the job (exit 1) when the shell is missing, not just warn (#155)\n")
    sys.exit(1)

# -s and not -e, and pinned because the two halves are not the same guard. A
# shell that is MISSING and a shell that is PRESENT BUT EMPTY reach TestFlight
# the same way and blank the same never-paired phone, and an empty file is the
# likelier of the two: copy-app-shell.sh recreates the directory before it
# copies, so an interrupted or partial copy leaves exactly a zero-byte
# index.html. Measured: with -e in place of -s every check in this suite still
# passed (#155 review).
if "! -s " not in wf[verify_at:export_at]:
    sys.stderr.write("FAIL: the shell guard tests existence rather than content, so a zero-byte "
                     "index.html ships to TestFlight and blanks a never-paired phone (#155)\n")
    sys.exit(1)

print("PASS: the TestFlight workflow checks out the PWA shell source as a sibling and refuses to export/upload an archive that shipped without it (#155)")
WORKFLOWPY

# ---------------------------------------------------------------------------
# #167 — TestFlight could never build at all: the app shell manifest resolves
# /playsvideo/assets/bundle.js against Public/playsvideo/assets, which is
# gitignored in the PWA repo (build output, not source), so no checkout —
# CI's included — ever had it. The playsvideo repo now publishes that
# directory as a release asset; testflight.yml fetches it before Archive.
#
# Six separate assertions, not one combined check: a single check cannot
# tell WHICH of six ways this silently regresses, and this ledger already
# has eighteen recorded instances of exactly that failure mode.
#
# Comments are stripped before every textual pin below. A pin that reads raw
# source is satisfied by a comment quoting the literal with the real thing
# missing — a defect this ledger has already paid for once.
python3 - <<'BUNDLEFETCHPY'
import sys

def strip_comments(text):
    # Two shapes, and the second one is why: a trailing " #" comment is the
    # common case, but a WHOLE-LINE comment starting at column zero has no
    # space before its "#", so splitting on " #" leaves it intact and a pin
    # reading this text is satisfied by a comment quoting the literal with
    # the real line deleted. Measured: that mutant passed the six checks
    # below before this branch was added.
    kept = []
    for line in text.splitlines():
        if line.lstrip().startswith("#"):
            continue
        kept.append(line.split(" #", 1)[0])
    return "\n".join(kept)

wf_path = ".github/workflows/testflight.yml"
with open(wf_path) as f:
    wf = strip_comments(f.read())

sh_path = "scripts/copy-app-shell.sh"
with open(sh_path) as f:
    sh = strip_comments(f.read())

def need(haystack, needle, why):
    if needle not in haystack:
        sys.stderr.write("FAIL: " + why + "\nexpected to find, verbatim:\n  " + needle + "\n")
        sys.exit(1)

need(wf, "name: Fetch playsvideo bundle asset",
     "the step that fetches the playsvideo bundle release asset was removed or renamed (#167)")

# 1. Names the source repo the asset comes from.
need(wf, "--repo ventsislav-georgiev/playsvideo",
     "the download must name ventsislav-georgiev/playsvideo explicitly (#167)")

# 2. Pins the rolling tag. An untagged `gh release download` takes the newest
#    release by creation time, and this repo also cuts plain version-tag
#    releases carrying no bundle asset at all — silently downloading nothing.
need(wf, "gh release download bundle-latest",
     "the download must pin the bundle-latest tag explicitly, or it can silently resolve to a non-bundle release (#167)")

# 3. Extracts into the exact path copy-app-shell.sh reads — pinned on BOTH
#    ends so the workflow and the script cannot drift apart.
need(wf, 'dest="dobby/Sources/DobbyServer/Public/playsvideo/assets"',
     "the extraction target must be dobby/Sources/DobbyServer/Public/playsvideo/assets (#167)")
need(sh, 'PUBLIC_DIR="${DOBBY_PUBLIC_DIR:-$PWD/../dobby/Sources/DobbyServer/Public}"',
     "copy-app-shell.sh must default to ../dobby/Sources/DobbyServer/Public, the checkout the workflow extracts into (#167, #205)")
need(sh, 'os.path.join(public_dir, "playsvideo/assets")',
     "copy-app-shell.sh must still read playsvideo/assets under Public — if this literal moves, the workflow's extraction target has to move with it (#167)")

fetch_at = wf.index("name: Fetch playsvideo bundle asset")
install_xcodegen_at = wf.index("name: Install xcodegen")
fetch_step = wf[fetch_at:install_xcodegen_at]

# 4. The job's own default working-directory is dobby-ios (see the #155
#    checks above); without an override here, this step's relative paths
#    land inside the wrong checkout.
need(fetch_step, "working-directory: .",
     "the fetch step must set working-directory: . to escape the job's dobby-ios default, or it writes into the wrong checkout (#167)")

# 5. Position: before Archive. copy-app-shell.sh runs as a preBuildScript
#    DURING Archive, so after Archive the download is useless — the file
#    compiles and reads fine either way, which is exactly why position, not
#    presence, is the thing that has to be pinned here.
checkout_dobby_at = wf.index("name: Check out dobby (PWA app shell source)")
archive_at = wf.index("name: Archive")
if not (checkout_dobby_at < fetch_at < archive_at):
    sys.stderr.write("FAIL: the bundle fetch must run after checking out dobby and before Archive, or copy-app-shell.sh runs before the asset exists (#167)\n")
    sys.exit(1)

# 6. Asserts rather than continues on a miss.
if "exit 1" not in fetch_step:
    sys.stderr.write("FAIL: the fetch step must fail the job (exit 1) when the bundle didn't extract cleanly, not just warn (#167)\n")
    sys.exit(1)
need(fetch_step, "::error::",
     "the fetch step must report what it found with ::error:: when the extracted bundle count is wrong, not fail silently (#167)")

print("PASS: TestFlight fetches the playsvideo bundle-latest release asset into the exact path copy-app-shell.sh reads, before Archive, from the correct working directory (#167)")
BUNDLEFETCHPY

# ---------------------------------------------------------------------------
# #183 — TestFlight follows PWA main. An hourly schedule, a decide job that looks up
# the (dobby-ios, PWA) pair's record by exact artifact name, a release job gated on it,
# and the record written from what the archive carries after a successful upload. Every
# pin reads comment-stripped text, and every one is about containment or order, because
# each of these fails silently in CI: a schedule outside on:, an if: on a step instead of
# the job, a record uploaded before the upload it vouches for.
python3 - <<'FOLLOWPWAPY'
import subprocess, sys

def strip_comments(text):
    kept = []
    for line in text.splitlines():
        if line.lstrip().startswith("#"):
            continue
        kept.append(line.split(" #", 1)[0])
    return "\n".join(kept) + "\n"

# The stripper is load-bearing for every pin below (the comment block under on: itself
# says "schedule"), so it is checked first.
probe = "on:\n  # schedule:\n  push: # schedule\n#   - cron: x\n"
if strip_comments(probe) != "on:\n  push:\n":
    sys.stderr.write("FAIL: the #183 comment stripper keeps comments: %r\n" % strip_comments(probe))
    sys.exit(1)

wf = strip_comments(open(".github/workflows/testflight.yml").read())
sh = strip_comments(open("scripts/copy-app-shell.sh").read())

def fail(msg):
    sys.stderr.write("FAIL: " + msg + " (#183)\n")
    sys.exit(1)

def at(haystack, needle, what, start=0):
    i = haystack.find(needle, start)
    if i < 0:
        fail(what + "\nexpected to find, verbatim:\n  " + needle)
    return i

def section(start_needle, end_needle, what):
    a = at(wf, start_needle, what)
    b = at(wf, end_needle, what, a + len(start_needle))
    return wf[a:b]

# 1. The trigger, inside on: (on: runs up to the first top-level key after it).
on_block = section("\non:\n", "\nconcurrency:\n", "the on: block must be followed by the workflow-level concurrency:")
at(on_block, "\n  schedule:\n    - cron: '", "the hourly schedule: trigger must sit inside on:, or a PWA-only change never builds")
at(on_block, "\n  workflow_dispatch:\n", "workflow_dispatch must stay a trigger (the manual override of every skip)")
# #198: the reason input, a closed choice whose default is manual, so an owner's run from
# the Actions tab (or a bare gh workflow run) always builds; only pwa-push is gated.
at(on_block, "\n  workflow_dispatch:\n    inputs:\n      reason:\n", "workflow_dispatch must declare the reason input directly under it (#198)")
reason_in = on_block[on_block.index("\n      reason:\n"):]
at(reason_in, "\n        type: choice\n        options: [manual, pwa-push]\n        default: manual\n",
   "the reason input must be a choice of manual and pwa-push, default manual, or a manual dispatch could be pair-checked (#198)")
at(on_block, "\n  push:\n", "push to main must stay a trigger")
# Workflow-level, before jobs:: decide has to run after the build ahead of it recorded.
at(wf, "\nconcurrency:\n  group: testflight\n  cancel-in-progress: false\n", "concurrency must stay at workflow level, one group, no cancelling")
if "concurrency:" in wf[wf.index("\njobs:\n"):]:
    fail("concurrency moved under jobs:; a tick during a build would then find no record for the pair being built and queue a duplicate")
print("PASS: testflight.yml runs on an hourly schedule inside on:, alongside push and workflow_dispatch, under one workflow-level concurrency group (#183)")

# 2. The decision's wiring: job output <- step id decide <- the script <- GITHUB_OUTPUT.
decide = section("\n  decide:\n", "\n  release:\n", "a decide job must come before the release job")
at(decide, "\n      build: ${{ steps.decide.outputs.build }}\n", "decide's build output must read the decide step's output")
step_at = at(decide, "\n        id: decide\n", "the decide job needs a step with id: decide")
step_end = decide.find("\n      - ", step_at)
step = decide[step_at:step_end if step_end >= 0 else len(decide)]
at(step, 'scripts/testflight-decide.sh "$event" "$GITHUB_SHA" "$pwa_sha" "$built" "$failed" >> "$GITHUB_OUTPUT"',
   "the id: decide step must feed the schedule case to testflight-decide.sh and append its answer to GITHUB_OUTPUT")
at(step, 'scripts/testflight-decide.sh "$event" >> "$GITHUB_OUTPUT"',
   "the id: decide step must answer push and dispatch through the script too")
if 'testflight-decide.sh "$GITHUB_EVENT_NAME"' in step:
    fail("decide passes the raw event name to testflight-decide.sh; a pwa-push dispatch would then always build (#198)")
# #198: the input reaches the shell only through env (never ${{ }} inside run:), is read
# once, and maps workflow_dispatch plus pwa-push, and nothing else, to the pwa-push event,
# before the guard that lets everything but schedule and pwa-push build without an API call.
at(step, "\n          REASON: ${{ inputs.reason }}\n", "the decide step must take the reason input through env (#198)")
if wf.count("inputs.reason") != 1:
    fail("inputs.reason must appear exactly once, in the decide step's env; interpolated into run: it is a script injection (#198)")
ev_at = at(step, '\n          event="$GITHUB_EVENT_NAME"\n', "decide must start from the event name (#198)")
map_at = at(step, '\n          if [ "$event" = workflow_dispatch ] && [ "$REASON" = pwa-push ]; then event=pwa-push; fi\n',
            "decide must turn a pwa-push workflow_dispatch into the pwa-push event (#198)")
guard_at = at(step, '\n          if [ "$event" != schedule ] && [ "$event" != pwa-push ]; then\n', "decide must branch on the event before any API call")
if not ev_at < map_at < guard_at:
    fail("decide must set event, then map pwa-push, then branch; out of order the pwa-push dispatch always builds (#198)")
api_at = at(step, "gh api", "decide must look the pair up with gh api")
if not guard_at < api_at:
    fail("decide calls an API before its non-schedule exit; a transient API error would then skip a push build")
# The two ends of each record name: the lookup here, the producers in release.
at(step, 'gh api repos/ventsislav-georgiev/dobby/commits/main --jq .sha)',
   "decide must reduce the PWA commit lookup to its sha; the whole commit JSON carries the private message and author")
at(step, 'pair="$GITHUB_SHA-$pwa_sha"', "the lookup key must be the dobby-ios and PWA pair")
at(step, 'actions/artifacts?name=$1', "records must be looked up by exact name, not by listing")
at(step, 'live "testflight-$pair"', "decide must look up the success record by the pair")
at(step, 'live "testflight-failed-$pair"', "decide must look up the failure marker by the pair")
print("PASS: the decide job's build output comes from the id: decide step, which calls testflight-decide.sh into GITHUB_OUTPUT and reads the APIs only on schedule, by exact pair name (#183)")

# 3. The gate, at job level: needs and if between release: and that job's steps:.
rel_at = at(wf, "\n  release:\n", "the release job is missing")
rel_steps_at = at(wf, "\n    steps:\n", "the release job has no steps:", rel_at)
head = wf[rel_at:rel_steps_at]
at(head, "\n    needs: decide\n", "release must need decide at job level")
at(head, "\n    if: needs.decide.outputs.build == 'true'\n", "release must be gated on decide's build output at job level, not on a step")
release = wf[rel_at:]
print("PASS: the release job needs decide and is gated on its build output at job level, before steps: (#183)")

# 4. What the build ships, and in what order. The record after the upload is the
#    only-on-success property, so it is pinned by index, not by presence.
checkout = section("name: Check out dobby (PWA app shell source)", "\n      - name: ", "the PWA checkout step is missing")
if "ref:" in checkout:
    fail("the PWA checkout has a ref:; a sha ref detaches it and prints a private commit subject into this public log")
if "fetch-depth" in checkout:
    fail("the PWA checkout sets fetch-depth; history is never needed, and a deeper fetch only widens what a later step could print")
# The subject can leak through any step, not only through the checkout, and a deny-list
# of history readers never ends (rev-list --format, branch -v, checkout <sha>, reset
# --hard all print a subject). So an allow-list: every git in this public workflow is a
# bare rev-parse HEAD of this checkout or of the PWA checkout, a sha and nothing else.
# A new git command is a deliberate edit to this list, never a silent pass.
import re
allowed = re.compile(r"git (?:-C \.\./dobby )?rev-parse HEAD(?:\)| 2>/dev/null \|\| true\))")
for m in re.finditer(r"\bgit\b", wf):
    if not allowed.match(wf, m.start()):
        line = wf[m.start():wf.find("\n", m.start())]
        fail("the workflow runs a git command outside the allow-list (bare rev-parse HEAD only), which can print a private PWA commit subject into this public log; widen the list on purpose if it is needed: " + line[:80])
names = [
    ("name: Verify the app shell was bundled", "verify"),
    ("name: Export .ipa", "export"),
    ("name: Upload to TestFlight", "upload"),
    ("name: Record the pair this build shipped", "record"),
    ("name: ${{ steps.record.outputs.name }}", "record upload-artifact"),
    ("name: Revoke any certificate this run minted", "revoke"),
    ("name: Mark this pair failed", "failure marker"),
    ("name: ${{ steps.failed.outputs.name }}", "failure marker upload-artifact"),
]
idx = [at(release, n, "the release job lost its " + label + " step") for n, label in names]
for (_, la), (_, lb), ia, ib in zip(names, names[1:], idx, idx[1:]):
    if not ia < ib:
        fail("the %s step must come before the %s step in the release job" % (la, lb))
verify = release[idx[0]:idx[1]]
at(verify, "Shell/pwa-commit.txt", "the shell guard must read the archive's pwa-commit.txt")
at(verify, "checked_out=$(git -C ../dobby rev-parse HEAD)", "the shell guard must compare against the commit the PWA checkout landed on")
at(verify, 'if [ "$bundled_sha" != "$checked_out" ]; then', "the shell guard must refuse an archive whose record is not the checked-out commit")
record = release[idx[3]:idx[4]]
at(record, 'echo "name=testflight-$(git rev-parse HEAD)-$(cat "$RUNNER_TEMP/pwa-record/pwa-commit.txt")" >> "$GITHUB_OUTPUT"',
   "the record must be named for the pair the archive carries, testflight-<dobby-ios>-<pwa>")
at(release[idx[4]:idx[5]], "retention-days: 90", "the success record keeps 90 days")
# Only-on-success is also a condition: an if: always() (or any if:) on the record or its
# upload would record a pair whose TestFlight upload failed, and every tick would skip
# it for 90 days.
if "if:" in release[idx[3]:idx[5]]:
    fail("the success record or its upload carries an if:; it must run only when every step before it succeeded")
failed = release[idx[6]:]
at(failed[:failed.index("run: |")], "if: failure()", "the failure marker runs only when the job failed")
at(failed, 'echo "name=testflight-failed-$(git rev-parse HEAD)-$pwa" >> "$GITHUB_OUTPUT"', "the failure marker must be named for the pair")
at(release[idx[6]:], "\n        if: failure() && steps.failed.outputs.name != ''\n        with:\n          name: ${{ steps.failed.outputs.name }}\n",
   "the failure marker upload runs only on failure, and only when it has a name")
at(release[idx[7]:], "retention-days: 1", "the failure marker lives one day, so a broken pair retries daily")
# Producer: the record is written into the shell AFTER the wipe, or the wipe deletes it.
wipe_at = at(sh, "shutil.rmtree(shell_dir", "copy-app-shell.sh no longer wipes the shell dir first")
write_at = at(sh, 'open(os.path.join(shell_dir, "pwa-commit.txt"), "w")', "copy-app-shell.sh must write Shell/pwa-commit.txt")
at(sh, '["git", "-C", public_dir, "rev-parse", "HEAD"]', "pwa-commit.txt must be the PWA checkout's HEAD")
if not wipe_at < write_at:
    fail("copy-app-shell.sh writes pwa-commit.txt before it wipes the shell dir, so no archive carries it")
print("PASS: the archive carries the PWA commit it was built from, the guard checks it against the checkout (no ref: on it), and the pair is recorded only after the TestFlight upload, or marked failed for a day (#183)")

# 5. Behaviour: the script itself, every case the workflow can feed it.
A, B = "a" * 40, "b" * 40
cases = [
    (["push"], 0, "build=true"),
    (["workflow_dispatch"], 0, "build=true"),
    (["workflow_dispatch", A, B, "1", "1"], 0, "build=true"),
    (["pwa-push", A, B, "1", "0"], 0, "build=false"),
    (["pwa-push", A, B, "0", "0"], 0, "build=true"),
    (["pwa-push", A, B, "0", "1"], 0, "build=false"),
    (["pwa-push", A, "not-a-sha", "0", "0"], 1, None),
    (["pwa-push"], 1, None),
    (["push", A, B, "1", "1"], 0, "build=true"),
    (["schedule", A, B, "1", "0"], 0, "build=false"),
    (["schedule", A, B, "0", "0"], 0, "build=true"),
    (["schedule", A, B, "0", "1"], 0, "build=false"),
    (["schedule", A, B, "2", "1"], 0, "build=false"),
    (["schedule", A, "not-a-sha", "0", "0"], 1, None),
    (["schedule", A, '{"sha":"%s","commit":{"message":"private subject"}}' % B, "0", "0"], 1, None),
    (["schedule", "", B, "0", "0"], 1, None),
    (["schedule", A, B, "", "0"], 1, None),
]
for args, code, want in cases:
    r = subprocess.run(["bash", "scripts/testflight-decide.sh"] + args, capture_output=True, text=True)
    lines = r.stdout.splitlines()
    if r.returncode != code or (want and want not in lines):
        fail("testflight-decide.sh %s: exit %d, stdout %r; expected exit %d with %r" % (" ".join(args), r.returncode, r.stdout, code, want))
    if code and args[2:3] and args[2] not in ("", B) and args[2] in r.stdout + r.stderr:
        fail("testflight-decide.sh %s echoes the rejected value; on a broken lookup that is the private commit JSON" % " ".join(args))
    if want and args[0] in ("schedule", "pwa-push") and ("pwa_sha=" + B) not in lines:
        fail("testflight-decide.sh %s must output pwa_sha for the failure marker's fallback" % " ".join(args))
print("PASS: testflight-decide.sh builds on push and dispatch, and on schedule only for a pair with no record and no failure marker, refusing a non-sha head or non-numeric count (%d cases) (#183)" % len(cases))

# 6. #198: the decide step's own shell, run as CI runs it (comment-stripped, from the
#    workflow file), against a stub gh, for every event and reason the workflow can see.
#    The stub fails any call the case does not expect, so "always builds" also proves
#    no API was read.
import os, tempfile, textwrap
body = step[step.index("run: |\n") + len("run: |\n"):]
body = textwrap.dedent(body)
tmp = tempfile.mkdtemp()
stub = os.path.join(tmp, "gh")
with open(stub, "w") as f:
    f.write("""#!/usr/bin/env bash
echo "$*" >> "$STUB_LOG"
[ "${STUB_API:-}" = yes ] || exit 9
case "$*" in
  *commits/main*) [ "$GH_TOKEN" = pwa-token ] || exit 8; echo "$STUB_PWA";;
  *testflight-failed-*) echo "$STUB_FAILED";;
  *artifacts*) echo "$STUB_BUILT";;
  *) exit 7;;
esac
""")
os.chmod(stub, 0o755)
run_cases = [
    ("push", "", "", "0", "0", "true", False),
    ("workflow_dispatch", "manual", "yes", "1", "1", "true", False),
    ("workflow_dispatch", "", "yes", "1", "1", "true", False),
    ("schedule", "", "yes", "1", "0", "false", True),
    ("schedule", "", "yes", "0", "0", "true", True),
    ("workflow_dispatch", "pwa-push", "yes", "1", "0", "false", True),
    ("workflow_dispatch", "pwa-push", "yes", "0", "1", "false", True),
    ("workflow_dispatch", "pwa-push", "yes", "0", "0", "true", True),
    ("push", "pwa-push", "", "0", "0", "true", False),
]
for event, reason, api, built, failed, want, reads in run_cases:
    log = os.path.join(tmp, "log"); out = os.path.join(tmp, "out")
    for p_ in (log, out):
        open(p_, "w").close()
    env = dict(os.environ, PATH=tmp + ":" + os.environ["PATH"], STUB_LOG=log, GITHUB_OUTPUT=out,
               GITHUB_EVENT_NAME=event, REASON=reason, STUB_API=api, STUB_PWA=B, STUB_BUILT=built,
               STUB_FAILED=failed, GITHUB_SHA=A, GITHUB_REPOSITORY="o/r", GH_TOKEN="run-token", PWA_TOKEN="pwa-token")
    r = subprocess.run(["bash", "-c", body], env=env, capture_output=True, text=True)
    got = open(out).read().splitlines()
    calls = open(log).read().splitlines()
    what = "decide step, event %s reason %r, built %s failed %s" % (event, reason, built, failed)
    if r.returncode != 0 or ("build=" + want) not in got:
        fail("%s: exit %d, output %r, stderr %r; expected build=%s (#198)" % (what, r.returncode, got, r.stderr[-300:], want))
    if bool(calls) != reads or (reads and len(calls) != 3):
        fail("%s: gh calls %r; expected %s (#198)" % (what, calls, "the PWA head and two record lookups" if reads else "none"))
    if reads and ("testflight-%s-%s" % (A, B)) not in calls[1]:
        fail("%s: the record lookup is not by this pair (#198)" % what)
print("PASS: the decide step itself builds a push or a manual dispatch with no API call, and pair-checks schedule and a pwa-push dispatch (%d cases, stub gh) (#198)" % len(run_cases))
FOLLOWPWAPY

# ---------------------------------------------------------------------------
# #158 — the Apple bridge's TWO name seams, neither of which anything checked.
#
# `window.Dobby` is a JavaScript object literal living inside a Swift string
# (Dobby/Web/BridgeInjection.swift). Each of its members posts an action string
# that WebBridge.dispatch switches on. So a PWA call has to survive two renames,
# not one:
#
#   PWA call  ──seam 1──▶  JS member name  ──seam 2──▶  posted action ──▶ Swift case
#
# Both fail the same silent way. Seam 1: every PWA call site is `typeof`-guarded,
# so a missing member does not throw — the feature is simply absent. Seam 2: an
# action with no `case` lands on `default:`, which NSLogs "unhandled bridge
# action" and returns; nothing the user or a test can see. Guarding only seam 1
# leaves seam 2, which is why this is one block with three parts and not a patch.
#
# What it found on arrival (2026-09-20, the reason for the entry): the shared
# receiver `bridge()` in 21-android-tv.js returns EITHER wrapper, and three of the
# names it reached were not members of window.Dobby — attachAssDrawings,
# cancelPendingNative, removeNativeOffline. The first two are Android-only and
# have moved to `androidBridge()`; the third was a naming split (Apple said
# deleteNativeOffline) and the Apple side now spells it removeNativeOffline.
#
# Part A (seam 2 + the pairing) runs ALWAYS — it is entirely inside this repo.
# Part B (seam 1) needs the PWA, so it runs only when the sibling dobby checkout
# is there and SKIPs otherwise, the same shape the #151 checks above use. That is
# a real hole in CI, not a rhetorical one: until #155 gives this repo's CI a dobby
# checkout, seam 1 is guarded on a developer machine and skipped on the runner.
# The cost of closing it is #155's checkout, nothing more — Part B already reads
# the PWA through $DOBBY_PUBLIC_DIR and needs no Gradle-style plumbing.
#
# Part A's floors are what keep Part B honest, too: Part B's "declared" set is
# parsed out of the same object literal Part A counts, so a parser that went blind
# would red Part A rather than quietly empty Part B.
# ---------------------------------------------------------------------------

# Declared on window.Dobby, deliberately never called from the PWA. Each entry
# needs a reason: this list is the only thing standing between Part B's coverage
# count and fiction, exactly as #157's bridgeMethodsWithNoCaller is on the Android
# side. It is not a place to silence a failure unread.
# Called by the PWA, deliberately not declared: same rule, other direction.
DOBBY_PUBLIC_DIR_158="${DOBBY_PUBLIC_DIR:-$PWD/../dobby/Sources/DobbyServer/Public}" \
python3 - <<'BRIDGENAMESPY'
import glob
import os
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
from js_strip import strip_js

MEMBERS_WITH_NO_PWA_CALLER = {
    "tvNow": "#1250: this matcher does not see the call in the page TV file; its answer is dobbyTvNow",
    "version": "same — advertised, never read. Kept so a future PWA can gate on a wrapper age.",
    "isCarAudio": "written by the wrapper, not called: WebBridge.pushCarRoute assigns "
                  "window.Dobby.isCarAudio and the PWA is notified through the separate "
                  "window.dobbyNativeAudioRoute callback. Part C pins that assignment.",
    "_offline": "the native-pushed offline cache itself; listNativeOffline/getNativeOffline "
                "read it from inside the literal, so no PWA call site names it.",
    "_diagnostics": "#488: the native-pushed diagnostics state; the Mac-only diagnosticsState "
                    "(BridgeInjection.diagnosticsShim, assigned after the literal) returns it, so no PWA call "
                    "site names it.",
    "_setDiagnostics": "#488: called by the WRAPPER, not the PWA: WebBridge.swift callJS pushes "
                       "DiagRecorder's state into it.",
    "_setOffline": "called by the WRAPPER, not the PWA — WebBridge.swift callJS pushes the "
                   "index into it. Part C pins those two call sites.",
}

PWA_CALLS_NOT_DECLARED = {
    "deleteNativeOffline": "#158 field-skew fallback. It is the pre-#158 Apple-only spelling of "
                           "removeNativeOffline, kept at ONE call site "
                           "(12-service-worker-offline.js, book removal) because the PWA rsyncs "
                           "to the Pi instantly while a TestFlight build does not, so an app "
                           "installed before #158 would silently lose book removal. Drop the "
                           "else-branch there and this entry together once every installed "
                           "build carries removeNativeOffline.",
}

# Called by the PWA on window.Dobby, provided by ANOTHER platform's bridge (the Linux shell's
# preload exposes window.Dobby too), not by this one. Every call site is typeof- or
# value-guarded, so on iOS the feature is simply off. Each name must be checked against that
# bridge before it lands here, and comes off the list the day BridgeInjection.swift declares
# it (a FAIL below, so the list cannot quietly hide an iOS name).
PROVIDED_BY_OTHER_BRIDGE = {
    "archiveVolumes": "Linux shell flag: multi-volume archives open on the device.",
    "zipList": "Linux shell: lists an archive's entries.",
    "phoneLink": "Linux shell flag: phone link pairing is offered.",
    "phoneLinkPairCode": "Linux shell: the phone link pair code.",
    "quit": "Linux shell: Settings > System > Quit Dobby.",
    "tvLayout": "Linux shell: TV layout chosen from the environment.",
    "endsLaunchProgress": "Linux shell: it ends the Starting player overlay itself (#1000); absent here, the page's own timer does.",
    "updateStatus": "Linux shell: the update's download progress (#1013); a typeof guard, so nothing is polled here.",
    "diagnosticsState": "#488: assigned by BridgeInjection.diagnosticsShim (`d.diagnosticsState = ...`) "
                        "after the literal, on macOS only, so the literal parser never sees it. "
                        "14-settings.js diagnosticsBridge() reads it through a typeof guard (#996); "
                        "on iPhone and iPad the Settings row stays hidden.",
}

def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()

def fail(msg):
    sys.stderr.write("FAIL: " + msg + "\n")
    sys.exit(1)

# Swift comments stripped by the shared, probed lexer (#194); literal content is kept.
inject = strip_swift(read("Dobby/Web/BridgeInjection.swift"), "BridgeInjection.swift")
webbridge = strip_swift(read("Dobby/Web/WebBridge.swift"), "WebBridge.swift")

# --- the literal's members -------------------------------------------------
# Anchored on the assignment rather than braces: if this line moves or is renamed
# the PWA is addressing a different object entirely and every name below is stale.
anchor = "window.Dobby = {"
if anchor not in inject:
    fail("BridgeInjection.swift no longer contains `%s`. The PWA addresses the wrapper as "
         "window.Dobby; if that changed, every call site changed with it and this guard's "
         "seed needs updating (#158)." % anchor)
start = inject.index(anchor) + len(anchor)
end = inject.index("\n          };", start)
# JS comments inside the Swift literal are the page's comments: a member commented out
# there is not declared (#194, the same strip PIGATEPY applies).
literal = strip_js(inject[start:end])

declared = []
for line in literal.splitlines():
    m = re.match(r"\s{12}([A-Za-z_][A-Za-z0-9_]*)\s*:", line)
    if m:
        declared.append(m.group(1))

# A member can reach the literal through a Swift interpolation instead of a plain
# line, and the line scan above cannot see it. No member does today — the lyrics
# one did until #174 — so this loop finds nothing, and that is the point: it is
# what keeps the guard honest the next time someone adds one, rather than letting
# the member go silently unchecked.
for m in re.finditer(r"\\\(([A-Za-z_][A-Za-z0-9_]*)\)", literal):
    prop = m.group(1)
    found = re.findall(r'"\s*([A-Za-z_][A-Za-z0-9_]*)\s*:\s*function', inject)
    if not found:
        fail("BridgeInjection.swift interpolates \\(%s) into the window.Dobby literal and no "
             "quoted `name: function` member could be parsed out of the file — that member is "
             "invisible to this guard (#158)." % prop)
    declared.extend(found)

declared = list(dict.fromkeys(declared))
# A parser that silently matched nothing would make every comparison below vacuous
# and read exactly like a clean run.
if len(declared) < 18:
    fail("only %d window.Dobby member(s) parsed out of BridgeInjection.swift — the member "
         "parser needs updating (indentation changed, a member moved behind a new "
         "interpolation?). Refusing to check %s against anything as if that were all of them "
         "(#158)." % (len(declared), declared))

# --- Part A1: every posting member posts its OWN name ----------------------
# This is the cheap invariant that welds seam 1 to seam 2: hold it, and "the PWA
# reaches member X" and "Swift handles action X" become the same statement.
posting = {}
for m in re.finditer(r"([A-Za-z_][A-Za-z0-9_]*)\s*:\s*function\s*\([^)]*\)\s*\{(.*?)\}\s*,", inject, re.S):
    name, body = m.group(1), m.group(2)
    p = re.search(r"post\('([A-Za-z_][A-Za-z0-9_]*)'", body)
    if p:
        posting[name] = p.group(1)
if len(posting) < 10:
    fail("only %d posting member(s) parsed out of BridgeInjection.swift; the body parser is "
         "blind and Part A2 below would be checking almost nothing (#158)." % len(posting))
mismatched = sorted("%s posts '%s'" % (k, v) for k, v in posting.items() if k != v)
if mismatched:
    fail("window.Dobby members must post their own name, or a PWA call reaches a member whose "
         "action nothing in this repo relates back to it: " + "; ".join(mismatched) + " (#158).")

# --- Part A2: posted actions vs the Swift switch ---------------------------
posted = sorted(set(re.findall(r"post\('([A-Za-z_][A-Za-z0-9_]*)'", inject)))
if len(posted) < 12:
    fail("only %d action string(s) parsed out of BridgeInjection.swift (#158)." % len(posted))

dstart = webbridge.index("private func dispatch(action: String")
dend = webbridge.index("        default:", dstart)
handled = sorted(set(re.findall(r'^\s*case "([A-Za-z_][A-Za-z0-9_]*)":', webbridge[dstart:dend], re.M)))
if len(handled) < 12:
    fail("only %d `case` arm(s) parsed out of WebBridge.dispatch (#158)." % len(handled))

unhandled = [a for a in posted if a not in handled]
if unhandled:
    fail("the injected bridge posts %d action(s) WebBridge.dispatch has no `case` for: %s. "
         "Those land on `default:`, which NSLogs and returns — on device the feature silently "
         "does nothing (#158)." % (len(unhandled), ", ".join(unhandled)))

unposted = [a for a in handled if a not in posted]
if unposted:
    fail("WebBridge.dispatch handles %d action(s) nothing in BridgeInjection.swift posts: %s. "
         "Either the action string was renamed on the JS side alone — in which case the web is "
         "still posting the old one and it is now hitting `default:` — or this arm is dead. "
         "This check is also what makes the one above falsifiable: a post() parser that went "
         "blind empties `posted` and every arm shows up here (#158)."
         % (len(unposted), ", ".join(unposted)))

# --- Part C: the wrapper's own reaches into the literal --------------------
# callJS strings are the native -> web direction and they name members too. Nothing
# else checks them, and _setOffline is reached ONLY this way.
swift_sources = [p for p in sorted(glob.glob("Dobby/**/*.swift", recursive=True))]
if len(swift_sources) < 15:
    fail("only %d Swift source(s) found; the callJS scan is not looking at this app (#158)."
         % len(swift_sources))
reached = {}
for path in swift_sources:
    # Comments stripped: a doc comment naming a member is drift worth noticing but not
    # worth failing a build over, and it would otherwise inflate the count below (#194:
    # through the shared lexer, so a /* */ block is stripped too).
    src = strip_swift(read(path), path)
    for m in re.finditer(r"window\.Dobby\s*\.\s*([A-Za-z_][A-Za-z0-9_]*)", src):
        reached.setdefault(m.group(1), set()).add(path)
if not reached:
    fail("no `window.Dobby.<member>` reference found in any Swift source — WebBridge pushes the "
         "offline index and the car-audio flag that way, so the scan is blind (#158).")
stray = sorted(n for n in reached if n not in declared)
if stray:
    fail("Swift reaches %d window.Dobby member(s) the injected literal does not declare: %s. "
         "callJS evaluates that string in the page, where a missing member is `undefined` and "
         "the `window.Dobby && …` guard in front of it swallows the whole statement (#158)."
         % (len(stray), ", ".join("%s (%s)" % (n, ", ".join(sorted(reached[n]))) for n in stray)))

print("PASS: every window.Dobby member posts its own name, all %d posted action(s) have a "
      "WebBridge case and vice versa, and the %d member(s) Swift reaches through callJS are "
      "declared (#158 seam 2)" % (len(posted), len(reached)))

# --- Part B: seam 1, the PWA's calls vs the literal's members --------------
pub = os.environ.get("DOBBY_PUBLIC_DIR_158", "")
if not os.path.isdir(pub):
    print("SKIP: no dobby checkout at %r — seam 1 (PWA calls vs window.Dobby members) needs the "
          "PWA's Public dir. Until #155 gives CI a dobby checkout this half is developer-machine "
          "only (#158)." % pub)
    sys.exit(0)

sources = sorted(glob.glob(os.path.join(pub, "js", "*.js"))) + [os.path.join(pub, "index.html")]
if len(sources) < 10:
    fail("only %d source file(s) under %s — that is not the PWA, refusing to call the bridge "
         "uncalled (#158)." % (len(sources), pub))

# The receiver rules are #157's, mirrored onto window.Dobby, with one thing added.
# #157 matches a receiver NAME across the whole file; here that over-approximation
# is not survivable — 21-android-tv.js binds the same local `b` to bridge() and to
# the new androidBridge(), and 12-service-worker-offline.js binds `b` to a DOM node
# hundreds of lines further down. So a receiver binding's window ends at whichever
# comes first: the next binding of that same name, or the next `}` in column 1 (the
# end of the enclosing top-level function in this codebase's layout). Measured:
# without it, attachAssDrawings and cancelPendingNative are still reported as Dobby
# calls after they moved to androidBridge(), plus four DOM members.
calls = {}
files_with_receivers = 0
for path in sources:
    text = strip_js(read(path))
    if not re.search(r"window\.Dobby(?![A-Za-z0-9_$])", text):
        continue
    files_with_receivers += 1
    fn_aliases = []
    for m in re.finditer(r"return\b[^;]*?window\.Dobby(?![A-Za-z0-9_$])[^;]*?;", text, re.S):
        enclosing = None
        for f in re.finditer(r"function\s+([A-Za-z0-9_]+)\s*\(", text[:m.start()]):
            enclosing = f.group(1)
        if enclosing:
            fn_aliases.append(enclosing)
    fn_aliases = list(dict.fromkeys(fn_aliases))
    dobby_expr = re.compile(r"window\.Dobby(?![A-Za-z0-9_$])" + "".join(
        "|" + re.escape(f) + r"\s*\(" for f in fn_aliases))
    closers = [m.start() for m in re.finditer(r"^\}", text, re.M)]
    binds = [(m.start(), m.group(1), bool(dobby_expr.search(m.group(2))))
             for m in re.finditer(r"\b(?:var|let|const)\s+([A-Za-z0-9_]+)\s*=\s*([^;]*?);", text, re.S)]
    windows = [(r"window\.Dobby(?![A-Za-z0-9_$])", 0, len(text))]
    windows += [(re.escape(f) + r"\s*\(\s*\)", 0, len(text)) for f in fn_aliases]
    for i, (pos, name, is_dobby) in enumerate(binds):
        if not is_dobby:
            continue
        stop = len(text)
        for pos2, name2, _ in binds[i + 1:]:
            if name2 == name:
                stop = min(stop, pos2)
                break
        for c in closers:
            if c > pos:
                stop = min(stop, c)
                break
        windows.append((re.escape(name), pos, stop))
    for recv, lo, hi in windows:
        for m in re.finditer(r"(?<![A-Za-z0-9_$.])" + recv + r"\s*\.\s*([A-Za-z0-9_]+)", text[lo:hi]):
            line = text[:lo + m.start()].count("\n") + 1
            calls.setdefault(m.group(1), set()).add("%s:%d" % (os.path.basename(path), line))

if len(calls) < 12:
    fail("only %d name(s) reached on a window.Dobby receiver across the PWA — the call-site "
         "matcher has gone blind and the comparisons below would pass on nothing (#158)." % len(calls))

for name in sorted(PROVIDED_BY_OTHER_BRIDGE):
    if name in declared:
        fail("PROVIDED_BY_OTHER_BRIDGE lists %s, but BridgeInjection.swift now declares it: drop "
             "the entry, it is an iOS name now and the checks below must see it (#977)." % name)
    if name not in calls:
        fail("PROVIDED_BY_OTHER_BRIDGE lists %s, which no PWA call site names any more: drop "
             "the entry (#977)." % name)
undeclared = sorted(n for n in calls if n not in declared and n not in PWA_CALLS_NOT_DECLARED
                    and n not in PROVIDED_BY_OTHER_BRIDGE)
if undeclared:
    fail("the PWA calls %d name(s) on a window.Dobby receiver that BridgeInjection.swift does "
         "not declare: %s. Either it was renamed on the Apple side alone, or it was never added, "
         "or it is Android-only and is reaching a SHARED receiver it should not be "
         "(21-android-tv.js has androidBridge() for that). Every call site is typeof-guarded, so "
         "on device this does not throw — the feature silently does not exist (#158)."
         % (len(undeclared), "; ".join("%s() at %s" % (n, " and ".join(sorted(calls[n])))
                                       for n in undeclared)))

uncovered = sorted(n for n in declared
                   if n not in calls and n not in MEMBERS_WITH_NO_PWA_CALLER)
if uncovered:
    fail("BridgeInjection.swift declares %d window.Dobby member(s) nothing under %s calls: %s. "
         "If one was renamed on the Apple side alone, the PWA is still calling the old name and "
         "the feature is dead on device — rename it back, or rename the call sites. If it is "
         "genuinely not wired up yet, add it to MEMBERS_WITH_NO_PWA_CALLER in Tests/run-checks.sh "
         "WITH A REASON: this check is not policing dead code, it is the falsifiability check on "
         "the one above — a matcher that stops matching a file reads exactly like a clean run, "
         "and shows up here instead (#158)." % (len(uncovered), pub, ", ".join(uncovered)))

for name, why in sorted(MEMBERS_WITH_NO_PWA_CALLER.items()):
    if name not in declared:
        sys.stderr.write("WARN: MEMBERS_WITH_NO_PWA_CALLER lists %s, which BridgeInjection.swift "
                         "no longer declares — drop the entry.\n" % name)
    elif name in calls:
        # #237 review: a FAIL, not a WARN. An entry the PWA calls is an allowlist that would hide
        # the loss of that caller (openTvLink stayed listed after #236 shipped its row).
        fail("MEMBERS_WITH_NO_PWA_CALLER lists %s, but the PWA calls it (%s): drop the entry, or "
             "losing that caller goes unnoticed (#158, #237)." % (name, ", ".join(sorted(calls[name]))))
for name, why in sorted(PWA_CALLS_NOT_DECLARED.items()):
    if name not in calls:
        sys.stderr.write("WARN: PWA_CALLS_NOT_DECLARED lists %s, which no PWA call site names any "
                         "more — drop the entry.\n" % name)
    elif name in declared:
        sys.stderr.write("WARN: PWA_CALLS_NOT_DECLARED lists %s, but BridgeInjection.swift now "
                         "declares it — drop the entry.\n" % name)

covered = [n for n in declared if n in calls]
occurrences = sum(len(v) for v in calls.values())
print("PASS: %d of %d window.Dobby member(s) reached at %d call site(s) across %d PWA file(s); "
      "uncalled by design: %s (#158 seam 1)"
      % (len(covered), len(declared), occurrences, files_with_receivers,
         ", ".join(sorted(MEMBERS_WITH_NO_PWA_CALLER)) or "none"))
BRIDGENAMESPY

# ---------------------------------------------------------------------------
# #169: every WKURLSchemeTask call is made on the main thread.
#
# Measured on the device, not reasoned about: answering a task from the handler's
# own serial queue against a loadSimulatedRequest document made didReceive(_:)
# never return, and because the call is made with the handler's NSLock held, the
# next webView(_:start:) wedged the main thread. 3 of 27 subresources started, 0
# finished, nothing logged, black screen. On the main thread: 27 of 27.
#
# No runtime assertion here can catch the regression. It needs a real WKWebView,
# a real simulated document and a real device — the macOS WebView check in this
# same suite was green through the whole outage. So this is textual, and it pins
# the two halves that can drift apart:
#   (a) every `task.did…` call sits inside an `onMain { … }` block, and
#   (b) `onMain` still branches on Thread.isMainThread.
# (b) is not decoration. webView(_:start:) and webView(_:stop:) are already on
# main and reach the same helpers, so an "unconditional main.sync is simpler"
# edit deadlocks the not-found path instead of hanging it — a different black
# screen, same afternoon.
# ---------------------------------------------------------------------------
python3 - <<'SCHEMEMAINPY'
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift_lines

FILES = ["Dobby/Offline/OfflineSchemeHandler.swift", "Dobby/Web/ApiSchemeHandler.swift"]
# Only the calls made ON a captured `task` value need an enclosing onMain. The
# `$0.didReceive(…)` form is the closure handed TO send(_:_:_:), which runs it
# inside onMain — pinning that shape here would forbid the fix.
CALL = re.compile(r"\btask\.(didReceive|didFinish|didFailWithError)\b")

def onmain_ranges(lines):
    """[start, end] line indices of every `onMain {` block body, by brace depth."""
    out = []
    for i, line in enumerate(lines):
        if "onMain {" not in line:
            continue
        depth = 0
        for j in range(i, len(lines)):
            depth += lines[j].count("{") - lines[j].count("}")
            if depth <= 0:
                out.append((i, j))
                break
        else:
            out.append((i, len(lines) - 1))
    return out

problems = []
pinned = 0
for path in FILES:
    # One entry per source line, comments (// and /* */) blanked: the line numbers
    # below are the file's own (#190 shared stripper).
    lines = strip_swift_lines(open(path).read(), path)
    body = "\n".join(lines)

    if not re.search(r"private func onMain<T>\(_ body: \(\) -> T\) -> T \{", body):
        problems.append("%s: no `private func onMain<T>(_ body: () -> T) -> T {` helper." % path)
        continue
    if "Thread.isMainThread ? body() : DispatchQueue.main.sync(execute: body)" not in body:
        problems.append(
            "%s: onMain no longer reads exactly "
            "`Thread.isMainThread ? body() : DispatchQueue.main.sync(execute: body)`. "
            "Dropping the isMainThread arm deadlocks webView(_:start:)'s not-found path, "
            "which already runs on main." % path)

    ranges = onmain_ranges(lines)
    for i, line in enumerate(lines):
        if not CALL.search(line):
            continue
        if any(a <= i <= b for a, b in ranges):
            pinned += 1
        else:
            problems.append(
                "%s:%d: `%s` is outside every onMain { … } block. A WKURLSchemeTask "
                "answered off the main thread hangs against a loadSimulatedRequest "
                "document and takes the main thread down with it (#169)."
                % (path, i + 1, line.strip()))

if not pinned:
    problems.append(
        "No `task.did…` call was found inside an onMain block in either handler. "
        "This check matched nothing, which reads exactly like a clean run — the call "
        "sites were renamed or moved, so re-point CALL/FILES in Tests/run-checks.sh.")

if problems:
    for p in problems:
        sys.stderr.write("FAIL: %s\n" % p)
    sys.exit(1)

print("PASS: %d WKURLSchemeTask call(s) across %d handler(s) are made inside onMain, "
      "which still branches on Thread.isMainThread (#169)" % (pinned, len(FILES)))
SCHEMEMAINPY

# ---------------------------------------------------------------------------
# #174: Spotify stays deleted.
#
# The owner's call was "remove all functionality related to spotify as a whole".
# The PWA (dobby, main @ c8a504f) deleted the `Dobby.openSpotifyLyrics` call and
# every `/api/spotify/*` route; Android (dobby-android @ c6525be13) dropped its
# `spotifyClientId` mirror key. This side deleted `Dobby/Spotify/` whole, the
# bridge member and its dispatch case, the `"lyrics"` Live Activity kind, and the
# ninth settings null key.
#
# The parts that would come back quietly are pinned by NAME, not by a blanket
# "no such string anywhere" — a grep is only a guard if it names what it forbids:
#   (a) no source file declares a Spotify symbol or mentions the service,
#   (b) `openSpotifyLyrics` appears in neither end of the bridge, and
#   (c) the Live Activity contract carries no `"lyrics"` kind, which is the one
#       piece with no "spotify" in its spelling — CARPLAY.md's lane 7 is gone,
#       so nothing else records that the kind was Spotify-only.
# The CarPlay Dashboard lane itself is NOT Spotify and is deliberately not
# forbidden here: `kind` is still "book" | "video", both live.
#
# The floors matter more than the matches: an empty scan reads exactly like a
# clean tree, so the check fails if it did not actually inspect the files.
# ---------------------------------------------------------------------------
python3 - <<'NOSPOTIFYPY'
import glob
import os
import re
import sys

ROOTS = ["Dobby", "DobbyWidgets", "Shared", "Tests"]
EXTS = (".swift", ".plist", ".js", ".entitlements")
SKIP = os.path.join("Dobby", "Shell") + os.sep   # build-time PWA copy, not source

files = []
for root in ROOTS:
    for path in sorted(glob.glob(root + "/**/*", recursive=True)):
        if path.startswith(SKIP) or not path.endswith(EXTS) or not os.path.isfile(path):
            continue
        files.append(path)
for extra in ["project.yml"]:
    if os.path.isfile(extra):
        files.append(extra)

# This file names Spotify on purpose (the comment above), so it cannot scan itself.
SPOTIFY = re.compile(r"spotify", re.I)
BRIDGE = re.compile(r"\bopenSpotifyLyrics\b")
LYRICS_KIND = re.compile(r'"lyrics"')

problems = []
for path in files:
    try:
        text = open(path, encoding="utf-8", errors="replace").read()
    except OSError as exc:
        problems.append("%s: unreadable (%s)" % (path, exc))
        continue
    for i, line in enumerate(text.splitlines(), 1):
        if SPOTIFY.search(line):
            problems.append(
                "%s:%d: Spotify is back — #174 removed it whole, and the server "
                "(dobby) and Android (dobby-android) halves are merged and closed, "
                "so this end has nothing to talk to: %s" % (path, i, line.strip()))
        if BRIDGE.search(line):
            problems.append(
                "%s:%d: the `openSpotifyLyrics` bridge method is back. Both ends went "
                "in #174 — the `window.Dobby` member in BridgeInjection.swift and the "
                "`WebBridge.dispatch` case — and no PWA build calls it." % (path, i))
        if LYRICS_KIND.search(line):
            problems.append(
                "%s:%d: a `\"lyrics\"` Live Activity kind is back. `kind` is "
                "\"book\" | \"video\"; the lyrics lane was the Spotify one (CARPLAY.md "
                "lane 7, deleted in #174). The CarPlay lane itself is generic and "
                "stays — this forbids only the Spotify kind." % (path, i))

# Falsifiability: the scan must have reached the files that used to carry this.
MUST_SCAN = [
    "Dobby/Web/BridgeInjection.swift",   # held the `window.Dobby` lyrics member
    "Dobby/Web/WebBridge.swift",         # held the dispatch case
    "Dobby/Web/ApiSchemeHandler.swift",  # held the ninth settings null key
    "Shared/DobbyPlaybackAttributes.swift",  # held `line`/`nextLine` and the kind doc
    "DobbyWidgets/DobbyWidgetBundle.swift",  # held LyricsBody and three kind branches
]
for path in MUST_SCAN:
    if path not in files:
        problems.append(
            "%s was not scanned — re-point ROOTS/EXTS in Tests/run-checks.sh. A scan "
            "that misses the file reads exactly like a file with nothing in it." % path)
if len(files) < 20:
    problems.append(
        "only %d source file(s) scanned; this repo has far more, so the glob is "
        "broken and a clean result here means nothing." % len(files))
if glob.glob("Dobby/Spotify/*"):
    problems.append("Dobby/Spotify/ exists again; #174 deleted the directory whole.")

if problems:
    for p in problems:
        sys.stderr.write("FAIL: %s\n" % p)
    sys.exit(1)

print("PASS: %d source file(s) carry no Spotify symbol, no openSpotifyLyrics bridge "
      "method and no \"lyrics\" Live Activity kind (#174)" % len(files))
NOSPOTIFYPY

# ---------------------------------------------------------------------------
# #181, #508 — the Pi is retired. The injected bridge still exposes BOTH functions the PWA
# gate requires, answering "off" (with no bridge, or only one of the two, the page reads the Pi
# as ON and opens every Pi route), and the page-origin block is in place before the only load.
# ---------------------------------------------------------------------------
DOBBY_PUBLIC_DIR_181="${DOBBY_PUBLIC_DIR:-$PWD/../dobby/Sources/DobbyServer/Public}" \
python3 - <<'PIGATEPY'
import os
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
from js_strip import strip_js

def fail(msg):
    sys.stderr.write("FAIL: " + msg + " (#181)\n")
    sys.exit(1)

def locate(scope, needle, what, start=0):
    # A missing anchor is a named FAIL, never a ValueError traceback (#190).
    try:
        return scope.index(needle, start)
    except ValueError:
        fail("%s: anchor %r is missing" % (what, needle))

# The stripper is load-bearing for every count below; its probe runs on import (#190).
def read(path):
    with open(path, encoding="utf-8") as f:
        return strip_swift(f.read(), path)

def body(src, signature, label):
    at = src.find(signature)
    if at < 0 or src.count(signature) != 1:
        fail("%s: expected exactly one `%s`, found %d" % (label, signature, src.count(signature)))
    start = locate(src, "{", label, at)
    depth = 0
    for i in range(start, len(src)):
        depth += {"{": 1, "}": -1}.get(src[i], 0)
        if depth == 0:
            return src[start:i + 1]
    fail("%s: unbalanced braces after `%s`" % (label, signature))

def ordered(text, needles, label):
    pos = -1
    for i, n in enumerate(needles):
        if text.count(n) < 1:
            fail("%s: `%s` is missing" % (label, n))
        nxt = text.find(n, pos + 1)
        if nxt < 0:
            fail("%s: `%s` is not after `%s`" % (label, n, needles[i - 1]))
        pos = nxt
    return pos

# --- 1. the bridge: both functions, under window.Dobby, answering synchronously ----------
inject = read("Dobby/Web/BridgeInjection.swift")
anchor = "window.Dobby = {"
if inject.count(anchor) != 1:
    fail("BridgeInjection.swift must build exactly one `%s` literal" % anchor)
literal = inject[locate(inject, anchor, "BridgeInjection"):locate(inject, "\n          };", "the window.Dobby literal end", locate(inject, anchor, "BridgeInjection"))]
# The Swift lexer keeps literal content, so a member the page's JS comments out still reads as
# present; strip the page's own comments before counting members (#194).
literal = strip_js(literal)
members = {
    "piEnabled": r"^\s{12}piEnabled:\s*function\s*\(\)\s*\{\s*return false;\s*\},$",
    "setPiEnabled": r"^\s{12}setPiEnabled:\s*function\s*\(\)\s*\{\s*\},$",
}
for name, pattern in members.items():
    n = len(re.findall(pattern, literal, re.M))
    if n != 1:
        fail("window.Dobby must carry exactly one `%s` in its #508 shape, found %d. The PWA gate "
             "reads BOTH piEnabled and setPiEnabled as functions; piEnabled() answers false and "
             "setPiEnabled does nothing" % (name, n))
if "_piEnabled" in literal or "ServerAddresses.piEnabled" in inject:
    fail("the bridge carries a Pi setting again; the Pi is retired (#508)")

# --- 2. the PWA gate asks for exactly these names (sibling checkout only) ---------------
pub = os.environ.get("DOBBY_PUBLIC_DIR_181", "")
gate_file = os.path.join(pub, "js", "12-service-worker-offline.js")
if os.path.isfile(gate_file):
    with open(gate_file, encoding="utf-8") as f:
        js = f.read()
    m = re.search(r"function piEnabledBridge\(\)\s*\{(.*?)\n\}", js, re.S)
    if not m:
        fail("piEnabledBridge() not found in the PWA; the row's gate moved and this guard with it")
    gate = m.group(1)
    required = set(re.findall(r"typeof bridge\.([A-Za-z_]\w*) === 'function'", gate))
    if required != {"piEnabled", "setPiEnabled"}:
        fail("the PWA gate now requires %s; window.Dobby declares piEnabled and setPiEnabled"
             % sorted(required))
    if not re.search(r"window\.Dobby(?![A-Za-z0-9_$])", gate):
        fail("the PWA's piEnabledBridge() (js/12-service-worker-offline.js) no longer accepts "
             "window.Dobby, so getPiEnabled() answers true on iOS and every Pi-off gate there "
             "(the settings row, the #200 playStreamUrl guard) goes dead")
else:
    print("SKIP: no dobby checkout at %r — the PWA gate's name set is unchecked (#181)" % pub)

# --- 3. the page-origin block is in place before the only load ---------------------------
wc = read("Dobby/Web/WebContainer.swift")
make = body(wc, "fileprivate func makeWebView(", "makeWebView")
if make.count("ucc.addUserScript(BridgeInjection.userScript())") != 1:
    fail("makeWebView must install BridgeInjection.userScript()")
ordered(make, ["await PiRequestBlock.install(in: ucc, origin: url)", "load(loadURL, in: webView)"],
        "makeWebView block-then-load order")
if make.count("load(loadURL, in: webView)") != 1:
    fail("makeWebView must load in exactly one place, after the page-origin block (#508)")

print("PASS: window.Dobby exposes piEnabled() (false) and a no-op setPiEnabled() for the PWA gate, "
      "and the page-origin block is installed before the only load (#181, #508)")
PIGATEPY

# #197: the iOS left-edge back swipe. Nothing observable at runtime from here (a gesture
# recognizer and a SwiftUI gesture need a running UIKit app; the evidence round drives them
# through XCUITest), so the wiring is pinned textually, both ends of the bridge:
#   producer: WebContainer.makeWebView creates a UIScreenEdgePanGestureRecognizer on the LEFT
#     edge targeting WebBridge.edgeBack and adds it to the web view, inside #if os(iOS), after
#     the WKWebView exists and before coordinator.attach; WebBridge.edgeBack (iOS-only) fires
#     backJS once per completed swipe; backJS is the Escape keydown dobby-android's
#     MainActivity.handleWebBackOrRootExit dispatches for the TV Back key; the native player
#     (which covers the web view) has its own iOS-only edge drag that sends Esc into the
#     OSD key router (#487), so it does exactly what the macOS Esc key does.
#   consumer: the PWA's document keydown listener still treats Escape as back, and its own
#     touch flick handler skips a touch that starts in the edge strip when window.Dobby.edgeBack
#     is true, which BridgeInjection sets on iOS only (else one edge flick is two backs).
# Ceiling: textual; a recognizer added through a helper or a differently spelled construct is
# not seen, which is why the exact lines are pinned.
EDGEBACK_PUB="${DOBBY_PUBLIC_DIR:-$PWD/../dobby/Sources/DobbyServer/Public}" \
python3 - <<'EDGEBACKPY'
import os
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
from js_strip import strip_js

def fail(msg):
    sys.stderr.write("FAIL: %s (#197)\n" % msg)
    sys.exit(1)

def swift(path):
    with open(path, encoding="utf-8") as f:
        return strip_swift(f.read(), path).split("\n")

def one(lines, needle, where):
    hits = [i for i, l in enumerate(lines) if l.strip() == needle]
    if len(hits) != 1:
        fail("%s: expected exactly one live line %r, found %d" % (where, needle, len(hits)))
    return hits[0]

def ios_only(lines, i, where):
    # Innermost conditional-compilation block around line i must be the #if os(iOS) branch.
    depth, in_else = 0, False
    for j in range(i - 1, -1, -1):
        t = lines[j].strip()
        if t.startswith("#endif"):
            depth += 1
        elif t.startswith("#if"):
            if depth == 0:
                if t != "#if os(iOS)" or in_else:
                    fail("%s must sit in the #if os(iOS) branch; innermost is %r%s"
                         % (where, t, " (#else side)" if in_else else ""))
                return
            depth -= 1
        elif depth == 0 and t.startswith(("#else", "#elseif")):
            in_else = True
    fail("%s is not inside any #if os(iOS) block, so the macOS target would build it" % where)

def depth(lines, a, b):
    # Brace depth at line b counted from line a (whose own opening brace counts), on stripped
    # source: 1 means directly in the body that line a opens.
    return sum(l.count("{") - l.count("}") for l in lines[a:b])

def consecutive(lines, needles, where):
    at = [one(lines, n, where) for n in needles]
    if at != list(range(at[0], at[0] + len(at))):
        fail("%s: these lines must stay consecutive and in this order: %r" % (where, needles))
    for i in at:
        ios_only(lines, i, where)
    return at

# --- producer: the recognizer --------------------------------------------------------------
wc = swift("Dobby/Web/WebContainer.swift")
rec = consecutive(wc, [
    "let edgeBack = UIScreenEdgePanGestureRecognizer(target: coordinator, action: #selector(WebBridge.edgeBack(_:)))",
    "edgeBack.edges = .left",
    "webView.addGestureRecognizer(edgeBack)"], "WebContainer.makeWebView edge recognizer")
make = one(wc, "fileprivate func makeWebView(_ coordinator: WebBridge) -> WKWebView {", "WebContainer")
created = one(wc, "let webView = WKWebView(frame: .zero, configuration: config)", "WebContainer")
attach = one(wc, "coordinator.attach(webView: webView)", "WebContainer")
if not (make < created < rec[0] and rec[-1] < attach):
    fail("the edge recognizer must be created and added inside makeWebView, after the WKWebView "
         "exists and before coordinator.attach (every load path runs after that)")
if depth(wc, make, rec[0]) != 1:
    fail("the edge recognizer lines must sit directly in makeWebView's body, not inside a nested "
         "block (an if, a closure) that production may never enter")
# Supervisor review: "edgeBack.isEnabled = false" after the add left all three lines in place and
# the guard green, so the recognizer's name may appear on those three lines and nowhere else.
touched = [i for i, l in enumerate(wc) if "edgeBack" in l.replace("WebBridge.edgeBack(_:)", "")]
if touched != rec:
    fail("the edge recognizer is touched outside its three lines (disabled, re-targeted or removed?): "
         "lines %r" % [i + 1 for i in touched if i not in rec])
if any(l.strip() == "webView.allowsBackForwardNavigationGestures = true" for l in wc):
    fail("the WebKit history gesture was turned on beside the edge recognizer: views with no "
         "history entry ignore it and the movies stack would pop twice")

# --- producer: the action and the back JS -----------------------------------------------------
wb = swift("Dobby/Web/WebBridge.swift")
action = consecutive(wb, [
    "@objc func edgeBack(_ gesture: UIScreenEdgePanGestureRecognizer) {",
    "guard gesture.state == .ended, gesture.translation(in: gesture.view).x > 50 else { return }",
    "callJS(Self.backJS)"], "WebBridge.edgeBack")[-1]
if wb[action + 1].strip() != "}":
    fail("WebBridge.edgeBack must end right after callJS(Self.backJS)")
js_at = one(wb, 'static let backJS = "(function(){var t=document.activeElement||document.body||document;"', "WebBridge.backJS")
ios_only(wb, js_at, "WebBridge.backJS")
android_init = "{key:'Escape',code:'Escape',keyCode:27,which:27,bubbles:true,cancelable:true}"
if wb[js_at + 1].strip() != "+ \"t.dispatchEvent(new KeyboardEvent('keydown',%s));})();\"" % android_init:
    fail("WebBridge.backJS must go on to dispatch the Android Back Escape keydown %s on the "
         "active element, nothing else" % android_init)

# --- producer: the native player's own edge drag ---------------------------------------------
pv = swift("Dobby/Playback/PlayerView.swift")
drag = consecutive(pv, [
    ".simultaneousGesture(DragGesture(minimumDistance: 30, coordinateSpace: .global).onEnded { v in",
    "guard v.startLocation.x < 24, v.translation.width > 50 else { return }",
    "_ = send(.escape, up: false)"], "PlayerView edge drag")   # #487: Esc through the router
if pv[drag[-1] + 1].strip() != "})":
    fail("PlayerView's edge drag must close right after its back action")
if not one(pv, "var body: some View {", "PlayerView") < one(
        pv, ".simultaneousGesture(DragGesture(minimumDistance: 30, coordinateSpace: .global).onEnded { v in",
        "PlayerView") < one(pv, "private var pictureClicks: some View {", "PlayerView"):   # #467: iOS taps moved to ControlBar.swift
    fail("the player's edge drag must be a modifier of PlayerView.body")
# Reviewer K1: moved onto subtitleOverlay inside the ZStack (allowsHitTesting(false)) the drag was
# still in body, iOS-only and consecutive, but dead. It has to sit on body's root chain: depth 1.
if depth(pv, one(pv, "var body: some View {", "PlayerView"), drag[0]) != 1:
    fail("the player's edge drag must modify body's root view, not a child inside the ZStack")

# --- the flag the PWA reads -------------------------------------------------------------------
bi = swift("Dobby/Web/BridgeInjection.swift")
t = one(bi, "static let edgeBack = true", "BridgeInjection")
ios_only(bi, t, "BridgeInjection edgeBack = true")
if bi[t + 1].strip() != "#else" or bi[t + 2].strip() != "static let edgeBack = false":
    fail("BridgeInjection.edgeBack must be false off iOS (the macOS build has no recognizer)")
lit = one(bi, 'edgeBack: \\(edgeBack ? "true" : "false"),', "BridgeInjection")
if not one(bi, "window.Dobby = {", "BridgeInjection") < lit < one(
        bi, "console.log('Dobby native bridge injected (canPlayNative=' + window.Dobby.canPlayNative + ')');", "BridgeInjection"):
    fail("edgeBack must be a member of the injected window.Dobby literal")
if len(bi[lit]) - len(bi[lit].lstrip(" ")) != 12:
    fail("edgeBack must be a top-level window.Dobby member (12-space indent, the #158 member "
         "reader's shape), not nested in another object")

print("PASS: the iOS web view carries a left-edge UIScreenEdgePanGestureRecognizer whose action "
      "sends the Android Back Escape keydown once per completed swipe, the native player has the "
      "same edge drag in the macOS Esc order, all iOS-only, and window.Dobby.edgeBack is true on "
      "iOS only (#197)")

# --- consumer: the PWA ------------------------------------------------------------------------
pub = os.environ.get("EDGEBACK_PUB", "")
pwa = os.path.join(pub, "js", "12-service-worker-offline.js")
if not os.path.isfile(pwa):
    print("SKIP: no dobby checkout at %r; the PWA half of the #197 edge-back pins needs it" % pub)
    sys.exit(0)
with open(pwa, encoding="utf-8") as f:
    js = strip_js(f.read()).split("\n")
ts = one(js, "document.addEventListener('touchstart', function(e) {", "PWA touchstart listener")
end = next((i for i in range(ts, len(js)) if js[i] == "}, { passive: true });"), -1)
skip = "if (touchStartX < 32 && typeof window.Dobby === 'object' && window.Dobby && window.Dobby.edgeBack === true) { touchStartTime = 0; return; }"
at = one(js, skip, "PWA touchstart listener")
x = one(js, "touchStartX = e.changedTouches[0].clientX;", "PWA touchstart listener")
armed = [i for i in range(ts, end) if js[i].strip() == "touchStartTime = Date.now();"]
if not (ts < x < at < end and len(armed) == 1 and at < armed[0]):
    fail("the PWA's flick handler must skip an edge-strip touch inside its touchstart listener, "
         "after reading touchStartX and before arming touchStartTime")
if depth(js, ts, at) != 1:
    fail("the PWA's edge-strip skip must sit directly in the touchstart listener body, not in a "
         "nested block the listener may never enter")
kd = one(js, "document.addEventListener('keydown', (e) => {", "PWA keydown listener")
esc = [i for i in range(kd, len(js)) if js[i] == "    case 'Escape':"]
if not esc or js[esc[0] + 1] != "    case 'Backspace':" or "closeSettings()" not in "\n".join(js[esc[0]:esc[0] + 12]):
    fail("the PWA's document keydown listener no longer handles Escape as back (closeSettings "
         "among its first arms), so the edge swipe's Escape does nothing")
print("PASS: the PWA treats Escape as back and its touch flick skips edge-strip touches when "
      "window.Dobby.edgeBack is true (#197)")
EDGEBACKPY

# ---------------------------------------------------------------------------
# #205: the native-to-page callbacks the Swift code calls carry the dobbyNative prefix and are
# the ones the PWA defines.
#
# The wrapper notifies the page by calling window.dobbyNative<X>(...) through callJS, guarded
# with "window.X && window.X(...)", so a name the PWA does not define is a silent no-op on the
# device: progress not saved, playback-ended queue advance lost. The pre-rename callback
# spelling is exactly that since the PWA renamed its handlers (no aliases were kept).
#   producer: every window.<name>Native<X> the Swift sources name, plus the emit("<name>")
#     call sites in PlaybackCoordinator, whose emit() forwards fn into that same guarded call.
#   consumer: a "function <name>(" or "window.<name> =" definition under the PWA's js/.
# dobbyNativeAudioRoute is the one exception: the PWA has never defined it (car detection is
# read from window.Dobby.isCarAudio instead), so it is listed with that reason, and a WARN asks
# for the entry to go once the PWA defines it.
# Ceiling: textual; a callback name assembled at runtime from pieces is not seen, which is why
# the exact name set is pinned.
NATIVECB_PUB="${DOBBY_PUBLIC_DIR:-$PWD/../dobby/Sources/DobbyServer/Public}" \
python3 - <<'NATIVECALLBACKSPY'
import glob
import os
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
from js_strip import strip_js

def fail(msg):
    sys.stderr.write("FAIL: %s (#205)\n" % msg)
    sys.exit(1)

EXPECTED = {
    "dobbyNativeDownloadProgress", "dobbyNativeAudioRoute", "dobbyNativeVoiceCommand",
    "dobbyNativeRequestSubtitle", "dobbyNativePlaybackEnded", "dobbyNativePlaybackProgress",
    "dobbyNativeSubtitleTracks", "dobbyNativeSubtitlePicked",
    # #541: the native remote player's controls (RemoteButton.js), the one page callback outside dobbyNative*.
    "dobbyRemoteControl",
}
NOT_DEFINED_BY_PWA = {
    "dobbyNativeAudioRoute": "never defined by the PWA; it reads window.Dobby.isCarAudio, which "
                             "WebBridge.pushCarRoute latches in the same statement.",
}

swift_files = sorted(p for d in ("Dobby", "Shared", "DobbyWidgets")
                     for p in glob.glob(os.path.join(d, "**", "*.swift"), recursive=True))
if len(swift_files) < 20:
    fail("only %d Swift file(s) found; the scan has gone blind" % len(swift_files))
called = {}
coordinator = None
for path in swift_files:
    with open(path, encoding="utf-8") as f:
        src = strip_swift(f.read(), path)
    if re.search(r"(?i)book_?play", src):
        fail("%s still names the legacy app name in live code" % path)
    for m in re.finditer(r"window\.([A-Za-z_]\w*Native[A-Z]\w*|dobbyRemote[A-Z]\w*)", src):
        called.setdefault(m.group(1), set()).add(path)
    for m in re.finditer(r'\bemit\("([A-Za-z_]\w*)"', src):
        called.setdefault(m.group(1), set()).add(path)
    if path == "Dobby/Playback/PlaybackCoordinator.swift":
        coordinator = src
# emit() is pinned as its whole body, one exact needle compared after strip_swift, not a
# file-wide count of the forwarding line: strip_swift keeps #if blocks, and anything added
# before the forwarding line (an always-true early return, a dropped guard) changes what
# reaches the page while the line itself still reads the same.
# #541: extra carries the tick's paused and tracks; the base keys win a clash, so no extra can move a
# position, a ref or completed.
EMIT_SIG = "    private func emit(_ fn: String, completed: Bool, extra: [String: Any] = [:]) {"
EMIT_BLOCK = """    private func emit(_ fn: String, completed: Bool, extra: [String: Any] = [:]) {
        guard let ref = activeRef else { return }
        let payload: [String: Any] = [
            "ref": ref,
            "positionMs": lastPositionMs,
            "durationMs": lastDurationMs,
            "completed": completed,
        ].merging(extra) { base, _ in base }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else { return }
        bridge?.callJS("window.\\(fn) && window.\\(fn)(\\(json));")
    }"""
if coordinator is None or coordinator.count(EMIT_SIG) != 1 or coordinator.count("\n" + EMIT_BLOCK + "\n") != 1:
    fail("PlaybackCoordinator.emit must read exactly as the EMIT_BLOCK needle in Tests/run-checks.sh "
         "(signature through its closing brace, after comment stripping). Any change to emit must "
         "update that needle on purpose, after checking that every emit() call still reaches the "
         "guarded window.<callback> call")
bad = sorted(n for n in called if not n.startswith("dobbyNative") and n != "dobbyRemoteControl")
if bad:
    fail("the wrapper calls page callback(s) without the dobbyNative prefix: %s. The PWA defines "
         "dobbyNative* only, so each is a silent no-op on the device"
         % "; ".join("%s in %s" % (n, ", ".join(sorted(called[n]))) for n in bad))
if set(called) != EXPECTED:
    fail("the wrapper's page callbacks changed: missing %s, new %s. Update EXPECTED only after "
         "checking each new name against the PWA's definitions"
         % (sorted(EXPECTED - set(called)), sorted(set(called) - EXPECTED)))

pub = os.environ.get("NATIVECB_PUB", "")
js_files = sorted(glob.glob(os.path.join(pub, "js", "*.js")))
if not js_files:
    print("SKIP: no dobby checkout at %r; the PWA half of the #205 callback pins needs it" % pub)
    sys.exit(0)
defined = set()
for path in js_files:
    with open(path, encoding="utf-8") as f:
        text = strip_js(f.read())
    # Column 0 only: a function declared inside another one is not on window (the #158 layout).
    defined |= set(re.findall(r"^function\s+(dobbyNative\w+|dobbyRemoteControl)\s*\(", text, re.M))
    defined |= set(re.findall(r"\bwindow\.(dobbyNative\w+|dobbyRemoteControl)\s*=(?!=)", text))
missing = sorted(n for n in EXPECTED if n not in defined and n not in NOT_DEFINED_BY_PWA)
if missing:
    fail("the wrapper calls %s, which the PWA under %s does not define: a silent no-op on the "
         "device" % (", ".join(missing), pub))
for n in sorted(NOT_DEFINED_BY_PWA):
    if n in defined:
        sys.stderr.write("WARN: NOT_DEFINED_BY_PWA lists %s, but the PWA now defines it; drop "
                         "the entry.\n" % n)
print("PASS: the wrapper calls exactly %d dobbyNative page callback(s), %d defined by the PWA, "
      "%s by design (#205)" % (len(EXPECTED), len(EXPECTED) - len(NOT_DEFINED_BY_PWA),
                               ", ".join(sorted(NOT_DEFINED_BY_PWA)) + " undefined"))
NATIVECALLBACKSPY

# #200: the web video engine on the Apple wrapper with "Use a Pi server" off. Every stream goes
# to KSPlayer (window.Dobby.canPlayNative) except a relative /offline-video/<id> URL, the service
# worker's cache on the page origin, which dobbyTvNative.tryDispatch leaves to the web engine.
# With the Pi off, PiRequestBlock refuses that origin before the service worker sees the request
# (measured: a controlling SW holding the file in Cache Storage still answers "Load failed"), and
# the playsvideo bundle, which the import does reach over dobby-offline://shell because a classic
# script's import() resolves against the script URL, cannot start its module worker there. So the
# lane is closed in the PWA's playStreamUrl, the one place both /offline-video/ producers
# (playOfflineVideoById, the source picker's cached row) pass through, before any UI opens.
#   consumer: the exact four-line guard, at the top level of playStreamUrl, before tryDispatch,
#     before the modal opens and before the engine branch, with no return or playback start ahead
#     of it at any depth; the engine, initPlaysVideo and every playsvideo import reachable only
#     behind it (the SmartTube lane aside).
#   producers: the gate's inputs, each defined once: isOfflineVideoUrl and offlineVideoUrl with
#     the one path literal, isDobbyWrapper reading window.Dobby.canPlayNative, getPiEnabled and
#     the piEnabledBridge it reads (with its window.Dobby leg, or getPiEnabled is true on iOS); on
#     this side, BridgeInjection's canPlayNative = true outside any #if and its literal member
#     (piEnabled's members are PIGATEPY's).
#   #522: the one return allowed ahead of the guard is the device routing statement, in its exact
#     two lines; it is safe for an /offline-video/ URL because deviceHubRoutePlay answers false
#     unless deviceHubPortableUrl(url), whose first test refuses isOfflineVideoUrl(url).
# Ceiling: textual; a playStreamUrl reassigned at runtime from a string is not seen.
PLAYSVIDEO_PUB="${DOBBY_PUBLIC_DIR:-$PWD/../dobby/Sources/DobbyServer/Public}" \
python3 - <<'PLAYSVIDEOGATEPY'
import glob
import os
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
from js_strip import strip_js

def fail(msg):
    sys.stderr.write("FAIL: %s (#200)\n" % msg)
    sys.exit(1)

path = "Dobby/Web/BridgeInjection.swift"
with open(path, encoding="utf-8") as f:
    src = strip_swift(f.read(), path)
lines = src.split("\n")
decl = [i for i, l in enumerate(lines) if re.search(r"\bstatic\s+(let|var)\s+canPlayNative\b", l)]
if len(decl) != 1 or lines[decl[0]] != "    static let canPlayNative = true":
    fail("BridgeInjection must declare exactly one `    static let canPlayNative = true`, found %s"
         % [lines[i] for i in decl])
depth = 0
for l in lines[:decl[0]]:
    s = l.strip()
    depth += 1 if s.startswith("#if") else -1 if s.startswith("#endif") else 0
if depth != 0:
    fail("`static let canPlayNative = true` sits inside an #if block; it must hold in every build")
member = '            canPlayNative: \\(canPlayNative ? "true" : "false"),'
if lines.count(member) != 1:
    fail("the window.Dobby literal must carry exactly one %r" % member)

pub = os.environ.get("PLAYSVIDEO_PUB", "")
js_files = sorted(glob.glob(os.path.join(pub, "js", "*.js")))
if not js_files:
    print("SKIP: no dobby checkout at %r; the PWA half of the #200 playsvideo gate needs it" % pub)
    sys.exit(0)
texts = {}
for p in js_files:
    with open(p, encoding="utf-8") as f:
        texts[os.path.basename(p)] = strip_js(f.read())

def defined_once(name, file, block):
    where = [n for n, t in texts.items() if re.search(r"^(?:async\s+)?function\s+%s\s*\(|\b%s\s*=(?!=)" % (name, name), t, re.M)]
    if where != [file]:
        fail("%s must be defined once, in js/%s; found in %s" % (name, file, where))
    if ("\n" + block + "\n") not in texts[file]:
        fail("js/%s: %s no longer reads as pinned:\n%s" % (file, name, block))

defined_once("offlineVideoUrl", "07-bookmarks.js",
             "function offlineVideoUrl(videoId) {\n  return '/offline-video/' + encodeURIComponent(videoId);\n}")
defined_once("isOfflineVideoUrl", "07-bookmarks.js",
             "function isOfflineVideoUrl(url) {\n"
             "  try { return new URL(url, window.location.origin).pathname.startsWith('/offline-video/'); }\n"
             "  catch(e) { return String(url || '').startsWith('/offline-video/'); }\n}")
defined_once("isDobbyWrapper", "20-all-cast.js",
             "function isDobbyWrapper() {\n  return !!(window.Dobby && window.Dobby.canPlayNative === true);\n}")
defined_once("piEnabledBridge", "12-service-worker-offline.js",
             "function piEnabledBridge() {\n"
             "  var bridge = (typeof window.DobbyAndroid === 'object' && window.DobbyAndroid)\n"
             "    || (typeof window.Dobby === 'object' && window.Dobby) || null;\n"
             "  return (bridge && typeof bridge.piEnabled === 'function' && typeof bridge.setPiEnabled === 'function')\n"
             "    ? bridge : null;\n}")
defined_once("getPiEnabled", "12-service-worker-offline.js",
             "function getPiEnabled() {\n  var bridge = piEnabledBridge();\n  if (!bridge) return true;\n"
             "  try { return bridge.piEnabled() === true; } catch (e) { return true; }\n}")
defined_once("playStreamUrl", "21-android-tv.js", "async function playStreamUrl(url, here, extra) {")
defined_once("deviceHubRoutePlay", "14-settings.js",
             "  const n = hubRemoteNextTo;\n  hubRemoteNextTo = null;\n"
             "  const cur = window._currentVideoId || {};\n"
             "  const to = n && cur.imdbId === n.imdbId && cur.season === n.season && cur.episode === n.episode ? n.to : deviceHubTargetId();\n"
             "  if (!to || !deviceHubPortableUrl(url)) return false;")
defined_once("deviceHubPortableUrl", "14-settings.js",
             "function deviceHubPortableUrl(url) {\n"
             "  if (typeof url !== 'string' || !/^https?:\\/\\//i.test(url) || isOfflineVideoUrl(url)) return false;")

text = texts["21-android-tv.js"]
start = text.index("\nasync function playStreamUrl(url, here, extra) {\n") + 1
end = text.find("\n}\n", start)
body = text[start:end].split("\n")
GUARD = ["  if (isOfflineVideoUrl(url) && isDobbyWrapper() && !getPiEnabled()) {",
         "    showToast(t('dl.offlinePiGone'), true);",  # the page's interface language since the toast i18n
         "    return;",
         "  }"]
at = [i for i in range(len(body)) if body[i:i + len(GUARD)] == GUARD]
if len(at) != 1 or sum(l.count("getPiEnabled") for l in body) != 1:
    fail("playStreamUrl must open with the exact #200 guard, once:\n%s" % "\n".join(GUARD))
g = at[0]
ROUTE = ["  if (!here && !pendingRarVolumes && !pendingZipVolumes && !pendingIsoUrl && !pendingIsoFiles "
         "&& typeof deviceHubRoutePlay === 'function'",
         "    && deviceHubRoutePlay(url, { filename: pendingStreamFilename, audioTracks: pendingAudioTracks, "
         "subtitleTracks: pendingSubtitleTracks })) return;"]
route = [i for i in range(1, g) if body[i:i + 2] == ROUTE]
if len(route) != 1 or sum("deviceHubRoutePlay" in l for l in body) != 2:
    fail("playStreamUrl must carry the exact #522 routing statement once, ahead of the guard:\n%s" % "\n".join(ROUTE))
depth = 0
# Nothing ahead of the guard may leave playStreamUrl or start playback, at any depth: a return
# inside a block, or a braceless engine call, would bypass it for some URLs.
AHEAD = r"\breturn\b|\bplayStreamWithEngine\s*\(|\binitPlaysVideo\s*\(|\bplayNativeVideoUrl\s*\(|\bimport\s*\(|tryDispatch"
for i, l in enumerate(body[1:g], 1):
    depth += l.count("{") - l.count("}")
    if re.search(AHEAD, l) and i != route[0] + 1:
        fail("playStreamUrl: %r runs before the #200 guard" % l.strip())
if depth != 0:
    fail("the #200 guard is nested inside a block of playStreamUrl; it must sit at its top level")
for reader in ["dobbyTvNative.tryDispatch(url", "showWindow(modal, 'player');", "  if (isOfflineVideoUrl(url)) {"]:
    hits = [i for i, l in enumerate(body) if reader in l]
    if not hits or hits[0] < g:
        fail("playStreamUrl: %r must come after the #200 guard (found at %s, guard at %d)" % (reader, hits, g))

# The engine and its bundle are entered only behind the guard, so no producer can reach them
# around playStreamUrl: playStreamWithEngine and the web <video> lane playNativeVideoUrl are
# called only in playStreamUrl after the guard,
# initPlaysVideo only in playStreamWithEngine, and a playsvideo import sits only in those two
# or in the one SmartTube lane (22-smarttube.js, a Pi-backed stream).
g_off = start + len("\n".join(body[:g]))
func_end = end

def body_span(sig):
    s = text.index("\nfunction %s {\n" % sig) + 1
    return s, text.find("\n}\n", s)

def call_sites(pattern):
    out = []
    for n, t in texts.items():
        for m in re.finditer(pattern, t):
            if not re.search(r"function\s+$", t[max(0, m.start() - 20):m.start()]):
                out.append((n, m.start()))
    return out

for player in ["playStreamWithEngine", "playNativeVideoUrl"]:
    sites = call_sites(r"\b%s\s*\(" % player)
    if not sites or any(n != "21-android-tv.js" or not g_off < p < func_end for n, p in sites):
        fail("%s must be called only inside playStreamUrl after the #200 guard: %s" % (player, sites))
pws, pwe = body_span("playStreamWithEngine(video, url, modal, sessionId)")
init = call_sites(r"\binitPlaysVideo\s*\(")
if not init or any(n != "21-android-tv.js" or not pws < p < pwe for n, p in init):
    fail("initPlaysVideo must be called only inside playStreamWithEngine: %s" % init)
ips, ipe = body_span("initPlaysVideo(video, url, modal, sessionId)")
imports = call_sites(r"\bimport\s*\(\s*['\"`][^'\"`]*playsvideo/")
smarttube = [p for n, p in imports if n == "22-smarttube.js"]
stray = [(n, p) for n, p in imports
         if not (n == "21-android-tv.js" and (ips < p < ipe or g_off < p < func_end)) and n != "22-smarttube.js"]
if stray or len(smarttube) != 1 or not any(n == "21-android-tv.js" and ips < p < ipe for n, p in imports):
    fail("a playsvideo import sits outside initPlaysVideo, playStreamUrl after the guard and the one "
         "SmartTube lane: stray %s, smarttube %d" % (stray, len(smarttube)))
print("PASS: with the Pi off the Apple wrapper closes the /offline-video/ web-engine lane at the top "
      "of playStreamUrl, before tryDispatch, the modal and the playsvideo engine, on window.Dobby."
      "canPlayNative and getPiEnabled() (#200)")
PLAYSVIDEOGATEPY

# #210: with the Pi off, a book downloaded while it was on must still be listed, open and draw
# its cover. The native download never writes the service worker's Cache Storage, so the page's
# only listing source for it was whatever that cache happened to hold, and its cover URL points
# at the Pi, which PiRequestBlock refuses. The wrapper now saves GET /api/books/{id} and the
# cover beside the audio and hands both to the page in its offline index.
# Pinned, both ends of each name that crosses the bridge:
#   OfflineStore: the Entry fields, the dict lines that emit "meta" and "cover" (one exact run
#     from dict's first line to "if let chapters {", so no early return fits before them).
#     #508: the fetch and the backfill went with the Pi; what books already saved stays listed.
#   PWA: nativeOfflineBooks reads e.meta, nativeBookCoverUrl reads e.cover (no-server only),
#     and loadLibrary merges them at its top level, after the cache fallback, before
#     renderLibrary and renderOfflineBooks. The behaviour is the PWA's
#     Tests/integration/ios-offline-book-native-meta.test.js.
# Ceiling: textual; a caller reached through a closure stored under another name is not seen.
OFFLINEBOOK_PUB="${DOBBY_PUBLIC_DIR:-$PWD/../dobby/Sources/DobbyServer/Public}" \
python3 - <<'OFFLINEBOOKMETAPY'
import glob
import os
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
from js_strip import strip_js

def fail(msg):
    sys.stderr.write("FAIL: %s (#210)\n" % msg)
    sys.exit(1)

def swift(path):
    with open(path, encoding="utf-8") as f:
        src = strip_swift(f.read(), path)
    return src.split("\n")

def block(lines, head, what):
    at = [i for i, l in enumerate(lines) if re.search(head, l)]
    if len(at) != 1:
        fail("%s: expected one line matching %r, found %d" % (what, head, len(at)))
    depth, opened = 0, False
    for i in range(at[0], len(lines)):
        depth += lines[i].count("{") - lines[i].count("}")
        opened = opened or "{" in lines[i]
        if opened and depth <= 0:
            return at[0], i
    fail("%s: unbalanced braces" % what)

def top_level(lines, s, e, line, what):
    """The one index of `line` in lines[s+1..e-1], at the block's own depth: not inside a
    nested if, closure or #if, and with no return ahead of it at that depth."""
    hits = [i for i in range(s + 1, e) if lines[i] == line]
    if len(hits) != 1:
        fail("%s: expected exactly one %r, found %d" % (what, line.strip(), len(hits)))
    depth = ifs = 0
    for l in lines[s + 1:hits[0]]:
        st = l.strip()
        if depth == 0 and ifs == 0 and re.match(r"return\b", st):
            fail("%s: a return at the top level runs before %r" % (what, line.strip()))
        depth += l.count("{") - l.count("}")
        ifs += 1 if st.startswith("#if") else -1 if st.startswith("#endif") else 0
    if depth or ifs:
        fail("%s: %r sits inside a nested block or #if" % (what, line.strip()))
    return hits[0]

def calls(files, name):
    out = []
    for path, lines in files.items():
        for i, l in enumerate(lines):
            if re.search(r"\b%s\(" % name, l) and not re.search(r"\bfunc\s+%s\(" % name, l):
                out.append((path, i))
    return out

store_path, bridge_path = "Dobby/Offline/OfflineStore.swift", "Dobby/Web/WebBridge.swift"
store, bridge = swift(store_path), swift(bridge_path)

# Entry carries both fields, optional so a pre-#210 index.json still decodes.
s, e = block(store, r"^private struct Entry: Codable \{$", "Entry")
for f in ("    var meta: String? = nil", "    var cover: String? = nil"):
    top_level(store, s, e, f, "Entry")
# Producer end of both bridge names: in dict, on the book's live path, before chapters/return.
ds, de = block(store, r"^    func dict\(anchor: \(String\) -> String\) -> \[String: Any\] \{$", "Entry.dict")
dvar = top_level(store, ds, de, '        var d: [String: Any] = ["id": videoId, "videoId": videoId, "kind": kind, "title": title, "status": status]', "Entry.dict")
meta = top_level(store, ds, de, '        if let meta { d["meta"] = meta }', "Entry.dict")
cover = top_level(store, ds, de, '        if let cover { d["cover"] = cover }', "Entry.dict")
chap = top_level(store, ds, de, "        if let chapters {", "Entry.dict")
ret = top_level(store, ds, de, "        return d", "Entry.dict")
# One exact run from dict's first line to "if let chapters {": an early return (one-line if
# included) or a dead branch before meta, cover or chapters no longer reads as this (review S1).
DICT_HEAD = [
    '        var d: [String: Any] = ["id": videoId, "videoId": videoId, "kind": kind, "title": title, "status": status]',
    '        if let path { let p = anchor(path); d["path"] = p; d["uri"] = "file://" + p }',
    '        d["subs"] = subs.map { s -> [String: Any] in',
    '            let p = anchor(s.path)',
    '            return ["path": p, "uri": "file://" + p, "lang": s.lang, "label": s.label]',
    '        }',
    '        if let meta { d["meta"] = meta }',
    '        if let cover { d["cover"] = cover }',
    '        if let chapters {',
]
if store[ds + 1:chap + 1] != DICT_HEAD or not chap < ret:
    fail("Entry.dict must emit meta right after the subs closure, cover right after meta and "
         "chapters right after cover, nothing between: %r" % store[ds + 1:chap + 1])

pub = os.environ.get("OFFLINEBOOK_PUB", "")
if not os.path.isfile(os.path.join(pub, "js", "04-library.js")):
    print("SKIP: no dobby checkout at %r; the PWA half of the #210 check needs it" % pub)
    sys.exit(0)
js = {}
for n in ("04-library.js", "12-service-worker-offline.js"):
    with open(os.path.join(pub, "js", n), encoding="utf-8") as f:
        js[n] = strip_js(f.read()).split("\n")
off, lib = js["12-service-worker-offline.js"], js["04-library.js"]
# Consumer end of both names.
ns, ne = block(off, r"^function nativeOfflineBooks\(\) \{$", "nativeOfflineBooks")
if off[ns:ne].count("    try { var m = e && e.meta ? JSON.parse(e.meta) : null; } catch (x) { return null; }") != 1:
    fail("nativeOfflineBooks no longer reads the wrapper's e.meta")
cs_, ce_ = block(off, r"^function nativeBookCoverUrl\(bookId\) \{$", "nativeBookCoverUrl")
if off[cs_ + 1:ce_] != ["  if (!isNoServer()) return '';", "  var e = nativeBookEntry(bookId);",
                        "  return e && e.complete === true && e.cover ? window.Dobby.offlineFileURL(bookId, e.cover) : '';"]:
    fail("nativeBookCoverUrl must read the wrapper's e.cover, no-server only: %r" % off[cs_ + 1:ce_])
ls, le = block(lib, r"^async function loadLibrary\(\) \{$", "loadLibrary")
rec = [i for i in range(ls, le) if lib[i] == "      if (recovered.length) allBooks = recovered;"]
merge = top_level(lib, ls, le, "  if (!gotListingFromServer && typeof nativeOfflineBooks === 'function') {", "loadLibrary")
if lib[merge + 1:merge + 4] != ["    const listed = new Set(allBooks.map(b => b && b.id));",
                                "    allBooks = allBooks.concat(nativeOfflineBooks().filter(b => !listed.has(b.id)));", "  }"]:
    fail("loadLibrary's #210 merge no longer reads as pinned: %r" % lib[merge + 1:merge + 4])
lr = top_level(lib, ls, le, "  renderLibrary(allBooks);", "loadLibrary")
ro = top_level(lib, ls, le, "  renderOfflineBooks();", "loadLibrary")
if len(rec) != 1 or not rec[0] < merge < lr < ro:
    fail("loadLibrary must merge the wrapper's books after the cache fallback and before "
         "renderLibrary and renderOfflineBooks")
print("PASS: a book the wrapper downloaded keeps its listing entry and cover in the offline index "
      "(meta and cover, both ends), and the Pi-off page lists it after the cache fallback and "
      "draws its cover (#210, #508)")
OFFLINEBOOKMETAPY

# #213: with the Pi setting off the Apple wrapper still started a native book download on the
# Pi's origin: startBookDownload checked neither ServerAddresses.piEnabled() nor the DEBUG
# DOBBY_NO_SERVER seam, and URLSession traffic is not WebKit's, so PiRequestBlock never saw it
# (#210 added fetchBookExtras to the same path). Pinned:
#   OfflineStore: #508, startBookDownload's whole body is the refusal (a log line and a
#     "kind": "book" error event, no URLSession, no index write).
#   WebBridge: downloadNativeBook is startBookDownload's only caller.
#   PWA: toggleNativeBookDownload's gate before its bridge post and updateNativeBookDownloadButton's
#     gate (remove and cancel kept) read getPiEnabled(), the #200 predicate. The behaviour is the
#     PWA's Tests/integration/ios-pi-off-book-download.test.js.
# Ceiling: textual; a caller reached through a closure stored under another name is not seen.
PIOFFBOOK_PUB="${DOBBY_PUBLIC_DIR:-$PWD/../dobby/Sources/DobbyServer/Public}" \
python3 - <<'PIOFFBOOKDOWNLOADPY'
import glob
import os
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
from js_strip import strip_js

def fail(msg):
    sys.stderr.write("FAIL: %s (#213)\n" % msg)
    sys.exit(1)

def block(lines, head, what):
    at = [i for i, l in enumerate(lines) if re.search(head, l)]
    if len(at) != 1:
        fail("%s: expected one line matching %r, found %d" % (what, head, len(at)))
    depth, opened = 0, False
    for i in range(at[0], len(lines)):
        depth += lines[i].count("{") - lines[i].count("}")
        opened = opened or "{" in lines[i]
        if opened and depth <= 0:
            return at[0], i
    fail("%s: unbalanced braces" % what)

files = {}
for path in sorted(glob.glob("Dobby/**/*.swift", recursive=True)):
    with open(path, encoding="utf-8") as f:
        files[path] = strip_swift(f.read(), path).split("\n")
store_path, bridge_path = "Dobby/Offline/OfflineStore.swift", "Dobby/Web/WebBridge.swift"
store, bridge = files[store_path], files[bridge_path]

def calls(name):
    return [(p, i) for p, ls in files.items() for i, l in enumerate(ls)
            if re.search(r"\b%s\(" % name, l) and not re.search(r"\bfunc\s+%s\(" % name, l)]

# #508: the Pi is retired and books only ever came from it, so startBookDownload is the refusal
# alone: a log line and a "kind": "book" error event, no folder, no index write, no URLSession.
bs, be = block(store, r"^    func startBookDownload\(_ json: String\) \{$", "startBookDownload")
if store[bs + 1:be + 1] != [
        '        NSLog("Dobby offline: book download refused (no Pi)")',
        "        guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],",
        '              let bookId = obj["bookId"] as? String, !bookId.isEmpty else { return }',
        '        let d: [String: Any] = ["videoId": bookId, "kind": "book", "status": "error", "bytes": 0, "total": 0,',
        '                                "error": "Books came from the Dobby Pi, which is no longer used."]',
        "        if let js = try? jsonString(d) { reportProgress?(js) }",
        "    }"]:
    fail("startBookDownload must only refuse, with a book error event: %r" % store[bs + 1:be + 1])
if len([l for l in store if re.search(r"\bfunc\s+startBookDownload\s*\(", l)]) != 1:
    fail("OfflineStore must define startBookDownload exactly once")
case = [i for i, l in enumerate(bridge) if l == '        case "downloadNativeBook":']
if len(case) != 1 or bridge[case[0] + 1] != "            if let json = payload as? String { offline.startBookDownload(json) }" \
        or calls("startBookDownload") != [(bridge_path, case[0] + 1)]:
    fail("WebBridge's downloadNativeBook must be startBookDownload's only caller: %s" % calls("startBookDownload"))

pub = os.environ.get("PIOFFBOOK_PUB", "")
if not os.path.isfile(os.path.join(pub, "js", "12-service-worker-offline.js")):
    print("SKIP: no dobby checkout at %r; the PWA half of the #213 check needs it" % pub)
    sys.exit(0)
with open(os.path.join(pub, "js", "12-service-worker-offline.js"), encoding="utf-8") as f:
    off = strip_js(f.read()).split("\n")
ts, te = block(off, r"^function toggleNativeBookDownload\(\) \{$", "toggleNativeBookDownload")
live = [l for l in off[ts + 1:te] if l.strip()]
gate = ("  if (!getPiEnabled()) { if (typeof showToast === 'function') showToast(t('dl.piGone'), true); "
        "updateDownloadButton(); return; }")  # the page's interface language since the toast i18n
flight = "  if (entry && entry.status === 'downloading') return;   "
post = [i for i, l in enumerate(live) if "b.downloadNativeBook(" in l]
if live.count(gate) != 1 or live.count(flight) != 1 or live.index(gate) != live.index(flight) + 1 \
        or len(post) != 1 or not live.index(gate) < post[0]:
    fail("toggleNativeBookDownload must refuse on getPiEnabled() right after its in-flight return, "
         "before its one bridge post")
us, ue = block(off, r"^function updateNativeBookDownloadButton\(\) \{$", "updateNativeBookDownloadButton")
live = [l for l in off[us + 1:ue] if l.strip()]
if live[:10] != [
        "  if (!currentBook) return;",
        "  var btn = document.getElementById('download-btn');",
        "  var pauseBtn = document.getElementById('download-pause-btn');",
        "  var cancelBtn = document.getElementById('download-cancel-btn');",
        "  var entry = nativeBookEntry(currentBook.id);",
        "  if (!getPiEnabled() && !(entry && (entry.complete || entry.status === 'downloading'))) {",
        "    document.getElementById('download-area').style.display = 'none';",
        "    return;",
        "  }",
        "  document.getElementById('download-area').style.display = '';"]:
    fail("updateNativeBookDownloadButton must hide the area on getPiEnabled() before showing it, "
         "remove and cancel kept: %r" % live[:10])
print("PASS: startBookDownload only refuses, with a book error event and no URLSession, from its one "
      "caller, and the page hides the download it cannot finish and never posts it, remove and "
      "cancel kept (#213, #508)")
PIOFFBOOKDOWNLOADPY

# #217: the video half of #213. startDownload (downloadNativeOffline) started URLSession work
# with no Pi check either. A video need not come from the Pi (a hosted or direct link downloads
# with it off), so only the Pi-origin parts are refused: ServerAddresses.isPiOrigin compares the
# URL's host with every candidate's host (hostless = page-relative = the Pi); its rows are
# ServerAddressesCheck's piOriginRule. Pinned:
#   OfflineStore: startDownload's live lines after the payload decode guard are exactly the
#     whole-download refusal of a Pi video URL (#508: unconditional), then the folder; no URLSession, folder, index or sidecar line runs ahead of the refusal.
#     The Pi subtitle row skip sits right after the sidecar's URL guard, before downloadSidecar.
#     refuseVideoDownload's whole body (a log line and an error event, no index write), defined
#     once and called from that one refusal.
#   WebBridge: downloadNativeOffline is startDownload's only caller.
#   PWA: startVideoDownload opens with the gate before both posts (native and service worker),
#     and dobbyTvNative.startDownload drops a Pi subtitle row; both read getPiEnabled(), the #200
#     predicate, and isPiOriginUrl. The behaviour is the PWA's
#     Tests/integration/ios-pi-off-video-download.test.js.
# Ceiling: textual; a caller reached through a closure stored under another name is not seen.
PIOFFVIDEO_PUB="${DOBBY_PUBLIC_DIR:-$PWD/../dobby/Sources/DobbyServer/Public}" \
python3 - <<'PIOFFVIDEODOWNLOADPY'
import glob
import os
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
from js_strip import strip_js

def fail(msg):
    sys.stderr.write("FAIL: %s (#217)\n" % msg)
    sys.exit(1)

def block(lines, head, what):
    at = [i for i, l in enumerate(lines) if re.search(head, l)]
    if len(at) != 1:
        fail("%s: expected one line matching %r, found %d" % (what, head, len(at)))
    depth, opened = 0, False
    for i in range(at[0], len(lines)):
        depth += lines[i].count("{") - lines[i].count("}")
        opened = opened or "{" in lines[i]
        if opened and depth <= 0:
            return at[0], i
    fail("%s: unbalanced braces" % what)

files = {}
for path in sorted(glob.glob("Dobby/**/*.swift", recursive=True)):
    with open(path, encoding="utf-8") as f:
        files[path] = strip_swift(f.read(), path).split("\n")
store_path, bridge_path, sa_path = "Dobby/Offline/OfflineStore.swift", "Dobby/Web/WebBridge.swift", "Dobby/ServerAddresses.swift"
store, bridge = files[store_path], files[bridge_path]

def calls(name):
    return [(p, i) for p, ls in files.items() for i, l in enumerate(ls)
            if re.search(r"\b%s\(" % name, l) and not re.search(r"\bfunc\s+%s\(" % name, l)]

ds, de = block(store, r"^    func startDownload\(_ json: String\) \{$", "startDownload")
live = [(i, l) for i, l in enumerate(store[ds + 1:de], ds + 1) if l.strip()]
opening = [
    "        guard let p = DownloadPayload.decode(json), !p.videoId.isEmpty else {",
    '            NSLog("Dobby offline: bad download payload"); return',
    "        }",
    "        if ServerAddresses.isPiOrigin(p.url) { refuseVideoDownload(p.videoId); return }",
    '        guard let dir = contained(p.videoId) else { NSLog("Dobby offline: bad download payload"); return }']
if [l for _, l in live[:5]] != opening:
    fail("startDownload must open with the payload decode and the Pi video URL refusal (#508: always, "
         "the Pi is retired), before the folder: %r" % [l for _, l in live[:5]])
refusal = live[3][0]
for i, l in live[:3]:
    if re.search(r"activeBgSession|session\.|downloadSidecar\(|createDirectory|index\[|saveIndex\(|emit\(", l):
        fail("startDownload runs %r before its Pi refusal" % l.strip())
guard = "                guard let urlStr = s.url, let url = URL(string: urlStr) else { continue }"
skip = '                if ServerAddresses.isPiOrigin(urlStr) { NSLog("Dobby offline: Pi-origin subtitle skipped"); continue }'
body = [l for _, l in live]
if body.count(guard) != 1 or body.count(skip) != 1 or body.index(skip) != body.index(guard) + 1 \
        or body.index(skip) > next(k for k, l in enumerate(body) if "downloadSidecar(url, to: dest)" in l):
    fail("startDownload must skip a Pi subtitle row right after the sidecar URL guard, before downloadSidecar")
if sorted(calls(r"ServerAddresses\.isPiOrigin")) != sorted([(store_path, refusal), (store_path, live[body.index(skip)][0])]):
    fail("ServerAddresses.isPiOrigin must be called from startDownload's two gates only: %s" % calls(r"ServerAddresses\.isPiOrigin"))
if len([l for ls in files.values() for l in ls if re.search(r"\bfunc\s+isPiOrigin\s*\(", l)]) != 1 \
        or not any(re.search(r"^    static func isPiOrigin\(_ raw: String\?, candidates: \[URL\] = candidates\(rule: \.keepAll\)\) -> Bool \{$", l) for l in files[sa_path]):
    fail("ServerAddresses must define isPiOrigin once, defaulting to the unfiltered candidates(rule: .keepAll) (#245)")
if len([l for l in store if re.search(r"\bfunc\s+startDownload\s*\(", l)]) != 1:
    fail("OfflineStore must define startDownload exactly once")
rs, re_ = block(store, r"^    private func refuseVideoDownload\(_ videoId: String\) \{$", "refuseVideoDownload")
if store[rs + 1:re_ + 1] != [
        '        NSLog("Dobby offline: video download refused (Pi origin)")',
        '        emit(videoId, status: "error", bytes: 0, total: 0, error: "This video was on the Dobby Pi, which is no longer used.")',
        "    }"]:
    fail("refuseVideoDownload no longer reads as pinned: %r" % store[rs + 1:re_ + 1])
if len([l for l in store if re.search(r"\bfunc\s+(refuseVideoDownload|emit)\s*\(", l)]) != 2:
    fail("OfflineStore must define refuseVideoDownload and emit exactly once each; a local one shadows them")
if calls("refuseVideoDownload") != [(store_path, refusal)]:
    fail("refuseVideoDownload must be called from startDownload's refusal only: %s" % calls("refuseVideoDownload"))
case = [i for i, l in enumerate(bridge) if l == '        case "downloadNativeOffline":']
if len(case) != 1 or bridge[case[0] + 1] != "            if let json = payload as? String { offline.startDownload(json) }" \
        or calls(r"\.startDownload") != [(bridge_path, case[0] + 1)]:
    fail("WebBridge's downloadNativeOffline must be startDownload's only caller: %s" % calls(r"\.startDownload"))

pub = os.environ.get("PIOFFVIDEO_PUB", "")
if not os.path.isfile(os.path.join(pub, "js", "07-bookmarks.js")):
    print("SKIP: no dobby checkout at %r; the PWA half of the #217 check needs it" % pub)
    sys.exit(0)
js = {}
for n in ("07-bookmarks.js", "21-android-tv.js", "12-service-worker-offline.js"):
    with open(os.path.join(pub, "js", n), encoding="utf-8") as f:
        js[n] = strip_js(f.read()).split("\n")
ss, se = block(js["07-bookmarks.js"], r"^function startVideoDownload\(vid, streamUrl, stream\) \{$", "startVideoDownload")
live = [l for l in js["07-bookmarks.js"][ss + 1:se] if l.strip()]
if live[:2] != [
        "  if (isDobbyWrapper() && !getPiEnabled() && isPiOriginUrl(streamUrl)) { showToast(t('dl.videoPiGone'), true); "
        "return; }",  # the page's interface language since the toast i18n
        "  if (dobbyTvNative.startDownload(vid, streamUrl, stream)) return;"]:
    fail("startVideoDownload must open with the Pi gate, before the native and service worker posts: %r" % live[:2])
ns, ne = block(js["21-android-tv.js"], r"^  function startDownload\(vid, streamUrl, stream\) \{$", "startDownload (page)")
live = [l.rstrip() for l in js["21-android-tv.js"][ns + 1:ne] if l.strip()]
row = "                if (isDobbyWrapper() && !getPiEnabled() && isPiOriginUrl(url)) return null;"
if live.count(row) != 1 or live[live.index(row) - 1] != "                if (!url) return null;" \
        or not live[live.index(row) + 1].startswith("                return {"):
    fail("dobbyTvNative.startDownload must drop a Pi subtitle row after the empty-row drop, before building it")
if len([l for l in js["12-service-worker-offline.js"] if re.search(r"^function isPiOriginUrl\(url\) \{$", l)]) != 1:
    fail("12-service-worker-offline.js must define isPiOriginUrl once")
print("PASS: startDownload refuses a Pi-origin video URL first (#508: always), with an error event "
      "and no URLSession, and skips a Pi-origin subtitle row, from its one caller; a hosted or direct "
      "link still downloads; the page holds back the same two before posting (#217)")
PIOFFVIDEODOWNLOADPY

# ---------------------------------------------------------------------------
# #237 Type on TV. TvLinkCheck runs the pure parts against a fake store: the /v1/pair answer
# (only a 200 with ok true and a 64 lower-case hex token pairs, extra fields ignored), a 401 from a
# token call drops that TV's Keychain item while 409, 429 (busy), 400 and the rest drop and save nothing, a
# refused Keychain read is never "not paired" (#189), and the URL is an IP literal the TV's Host
# check accepts (IPv4, bracketed IPv6 with no zone; a zone, a link-local IPv6 or a name refused).
# ---------------------------------------------------------------------------
# TvLinkPage.configuration is compiled in for its one pin: the TV page's store is non-persistent.
# #734: MacShare.swift (and its OfflinePathAnchor) too, for the Mac paired screen's sharing toggle.
OUT11="$(mktemp -d)/tv-link-check"
xcrun swiftc -o "$OUT11" \
  Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Web/ApiSchemeHandler.swift \
  Dobby/TvLink/TvLink.swift Dobby/TvLink/TvLinkSheet.swift \
  Dobby/Offline/OfflinePathAnchor.swift Dobby/MacShare/MacShare.swift Tests/TvLinkCheck.swift
"$OUT11"

# #1088 the live DJ's playlist: the account header, reading the TV's answers, the hide and polling rules, the words,
# and the calls and the model against a fake TV on loopback.
OUTLIVE="$(mktemp -d)/live-list-check"
xcrun swiftc -o "$OUTLIVE" \
  Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Web/ApiSchemeHandler.swift Dobby/Playback/PlayerLanguage.swift \
  Dobby/TvLink/TvLink.swift Dobby/TvLink/LiveList.swift Dobby/TvLink/LiveListModel.swift Tests/LiveListCheck.swift
"$OUTLIVE"

# #237, the source guard: nothing in Dobby/TvLink shows or logs the address, port, token or code.
# (1) no print-style call at all; (2) logs only through the one tv-link Logger, each a literal whose
# only interpolation is an OSStatus; (3) every other string interpolation sits inside TvLink.url,
# the one place an address and a token meet; (4) every view text is a plain literal, a choice of
# two, the TV's service name on its list button and (#734) on the Mac paired screen, or `note`, which is only ever nil or a literal;
# (5) the service name is the DNS-SD instance name and nothing else. Ceiling: textual; a view text
# API outside the pinned set, or a value reaching one through a helper, is not seen.
# #248, the QR scan, which the host cannot run (no capture device): (6) the scanned payload goes
# only to TvLink.keep and the settings key only to TvLink.url, and the URL adds the key by
# concatenation behind its isToken guard; (7) the scanner and every scan affordance sit inside
# #if os(iOS) || os(macOS) (#731: the Mac scans too; any other platform has none), the affordances
# directly in it, never behind a nested one-platform #if, and the one Camera serves both through a
# typealias base and one representable each; (8) Info.plist carries the one fixed
# NSCameraUsageDescription and the Mac entitlements the camera (hardened runtime); (9) the capture
# session starts and stops on its own queue, never main, and stops on the first read and on
# dismiss on both platforms; (11) the camera-denied note names System Settings on macOS, Settings on iOS.
python3 - <<'TVLINKGUARDPY'
import glob
import plistlib
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

def fail(msg):
    sys.stderr.write("FAIL: %s (#237)\n" % msg)
    sys.exit(1)

paths = sorted(glob.glob("Dobby/TvLink/*.swift"))
LIVE = ["Dobby/TvLink/LiveList.swift", "Dobby/TvLink/LiveListModel.swift", "Dobby/TvLink/LiveListView.swift"]
if paths != LIVE + ["Dobby/TvLink/TvLink.swift", "Dobby/TvLink/TvLinkSheet.swift"]:
    fail("Dobby/TvLink is expected to hold TvLink.swift, TvLinkSheet.swift and the three LiveList files, found %r; guard the new file too" % paths)
src = {}
for path in paths:
    src[path] = strip_swift(open(path).read(), path)
link, sheet = src["Dobby/TvLink/TvLink.swift"], src["Dobby/TvLink/TvLinkSheet.swift"]

def call(text, at):
    # The call text from `at` (the name) through its matching close paren.
    depth, i = 0, text.index("(", at)
    while True:
        c = text[i]
        depth += c == "("
        depth -= c == ")"
        i += 1
        if depth == 0:
            return text[at:i]

def first_arg(text):
    inner, depth = text[text.index("(") + 1:-1], 0
    for i, c in enumerate(inner):
        depth += c in "([{"
        depth -= c in ")]}"
        if c == "," and depth == 0:
            return inner[:i].strip()
    return inner.strip()

# (1)
for path, text in src.items():
    printers = re.findall(r"(?<![\w.])(NSLog|NSLogv|print|debugPrint|dump|os_log|os_signpost|fputs|putchar)\s*\(", text)
    if printers:
        fail("%s calls %s: TvLink logs only through its Logger, an OSStatus at most" % (path, sorted(set(printers))))

# (2)
decl = '    private static let log = Logger(subsystem: "eu.illegible.dobbyios", category: "tv-link")'
if link.split("\n").count(decl) != 1 or sum(t.count("Logger(") for t in src.values()) != 1:
    fail("expected exactly one Logger, TvLink's private tv-link one")
log_form = re.compile(r'log\.(error|warning|notice|info|debug|trace|fault|critical)\("[^"\\]*\\\(status, privacy: \.public\)"\)')
logs = []
for path, text in src.items():
    refs = [m.start() for m in re.finditer(r"(?<![\w.])log\b", text)]
    for at in refs:
        if text.startswith("log = Logger(", at):
            continue
        whole = call(text, at) if re.match(r"log\s*\.\s*\w+\s*\(", text[at:]) else text[at:at + 40]
        if not log_form.fullmatch(whole):
            fail("%s: a log reference outside the one allowed form, a literal interpolating only "
                 "\\(status, privacy: .public): %r" % (path, whole))
        logs.append(whole)
if len(logs) < 2:
    fail("only %d log call(s) found in TvLink; the log scan is blind" % len(logs))

# (3)
url_at = link.index("    static func url(")
url_body = link[url_at:link.index("\n    }\n", url_at)]
if url_body.count("\\(") != 4:
    fail("TvLink.url must build its URL from exactly four interpolations; got %d" % url_body.count("\\("))
for path, text in src.items():
    n = text.count("\\(")
    # LiveList.swift: the minutes of a recording, nothing else (#1088).
    allowed = len(logs) + url_body.count("\\(") if path.endswith("TvLink.swift") else text.count("Recording, about \\(minutes) min") if path == LIVE[0] else 0
    if n != allowed:
        fail("%s has %d string interpolation(s); only the log OSStatus lines and TvLink.url's four may "
             "interpolate (%d allowed): a view or log string carrying a value" % (path, n, allowed))

# (4)
if "import SwiftUI" in link:
    fail("TvLink.swift must stay view-free; views live in TvLinkSheet.swift")
literal = r'"[^"\\]*"'
allowed_args = {"note", "found.name", "tv.name"}
views = re.compile(r"(?<![\w.])(Text|Button|Label|TextField|SecureField|Link|Toggle|Section|Menu|Picker|LabeledContent)\s*\("
                   r"|\.(navigationTitle|alert|confirmationDialog|help|accessibilityLabel|accessibilityValue|accessibilityHint|badge|prompt)\s*\(")
seen = 0
for m in views.finditer(sheet):
    arg = first_arg(call(sheet, m.start()))
    seen += 1
    two = re.fullmatch(r"[\w.]+\s*\?\s*(%s)\s*:\s*(%s)" % (literal, literal), arg, re.S)
    if not (re.fullmatch(literal, arg) or two or arg in allowed_args):
        fail("TvLinkSheet shows %r: a view text must be a plain literal, a choice of two literals, "
             "found.name, tv.name or note" % arg)
if seen < 8:
    fail("only %d view text call(s) found in TvLinkSheet; the view scan is blind" % seen)
note_lines = [l.strip() for l in sheet.split("\n") if re.search(r"\bnote\b", l)]
odd = [l for l in note_lines if l not in ("@State private var note: String?", "if let note { Text(note) }")
       and not re.fullmatch(r"note = (nil|%s)" % literal, l)]
if odd or note_lines.count("@State private var note: String?") != 1 or len(note_lines) < 8:
    fail("note must be the sheet's one @State String?, shown only by `if let note { Text(note) }` and "
         "set only to nil or a plain literal; got %r" % (odd or note_lines))

# (5)
lines = [l.strip() for l in link.split("\n")]
for need in ["guard case .service(let name, _, _, _) = result.endpoint else { return nil }",
             "return Tv(name: name, endpoint: result.endpoint)"]:
    if lines.count(need) != 1:
        fail("the listed TV's name must be the DNS-SD instance name: missing %r" % need)
if len(re.findall(r"(?<![\w.])Tv\(", link + sheet)) != 1:
    fail("a Tv is built somewhere other than from a browse result")

def fail248(msg):
    sys.stderr.write("FAIL: %s (#248)\n" % msg)
    sys.exit(1)

def only(text, word, allowed, what):
    got = [l.strip() for l in text.split("\n") if re.search(r"\b%s\b" % word, l)]
    if sorted(got) != sorted(allowed):
        fail248("%s: the lines naming %s must be exactly %r; got %r" % (what, word, sorted(allowed), sorted(got)))

# (6)
only(sheet, "payload", ["@MainActor private func scanned(_ payload: String?) {", "guard let payload else {",
                        "switch TvLink.keep(payload, tv: tv.name, at: at, store: TvLink.store) {",
                        "private func finish(_ payload: String?) {", "found(payload)"],
     "the scanned payload goes only to TvLink.keep")
only(sheet, "stringValue", ["guard let code = objects.compactMap({ $0 as? AVMetadataMachineReadableCodeObject }).first?.stringValue else { return }"],
     "the camera's one read")
if [l.strip() for l in sheet.split("\n")].count("finish(code)") != 1:
    fail248("the camera's read must go only to finish(code)")
# The first line is split so the #194 raw-read scan of this block does not read it as a file read.
only(sheet, "key", ["switch TvLink.saved(TvLink.store." + "read(found.name), key: TvLink.store.readKey(found.name)) {",
                    "case .token(let token, let key):", "keyed = key != nil",
                    "page = TvLink.url(address, token: token, key: key)", "case .kept(let token, let key):",
                    "page = TvLink.url(at, token: token, key: key)"],
     "the settings key goes only to TvLink.url")
for need in ["        guard let literal = hostLiteral(at.host), token.map(isToken) ?? true,",
             "              key.map({ isToken($0) && token != nil }) ?? true else { return nil }",
             '        let fragment = token.map { "#" + $0 + (key.map { "." + $0 } ?? "") } ?? ""']:
    if url_body.split("\n").count(need) != 1:
        fail248("TvLink.url must add the key only behind its isToken guard, by concatenation: missing %r" % need)

# (7)
SCOPE = "#if os(iOS) || os(macOS)"
ios, stack, conds, innermost = [], [], [], []
for l in sheet.split("\n"):
    t = l.strip()
    if t.startswith("#if "):
        stack.append(t == SCOPE)
        conds.append(t)
    elif (t.startswith("#elseif") or t == "#else" or t == "#endif") and not stack:
        fail248("TvLinkSheet's #if blocks do not balance: %r with no open #if" % t)
    elif t.startswith("#elseif") or t == "#else":
        stack[-1] = False
        conds[-1] = t
    elif t == "#endif":
        stack.pop()
        conds.pop()
    ios.append((l, any(stack)))
    innermost.append((t, conds[-1] if conds else None))
if stack:
    fail248("TvLinkSheet's #if blocks do not balance: %d left open" % len(stack))
scan_rx = re.compile(r'\b(AVFoundation|AVCapture\w*|AVMetadata\w*|TvLinkScanner|TvLinkScanBase|UIViewController\w*|NSViewController\w*|requestAccess|scan|scanned|Camera)\b'
                     r'|"Scan QR code"|scanning = true|\bif scanning\b')
outside = [l.strip() for l, inside in ios if scan_rx.search(l) and not inside]
hits = [l.strip() for l, inside in ios if scan_rx.search(l) and inside]
if outside:
    fail248("the scanner and every scan affordance must sit inside %s; outside: %r" % (SCOPE, outside))
if sum(l.count('"Scan QR code"') for l in hits) != 2 or sum(l.count("scanning = true") for l in hits) != 1 \
        or not any(l.startswith("struct TvLinkScanner {") for l in hits) or len(hits) < 20:
    fail248("the scan pins are blind: expected the two Scan QR code buttons, one scanning = true and "
            "the TvLinkScanner struct inside %s" % SCOPE)
# #731: the affordances and the shared Camera sit directly in the two-platform scope, so neither
# platform can lose Scan behind a nested #if os(iOS); each platform has exactly one representable.
direct = ['Button("Scan QR code") { Task { await scan() } }', "scanning = true", "TvLinkScanner(found: scanned)",
          "final class Camera: TvLinkScanBase, AVCaptureMetadataOutputObjectsDelegate {",
          "switch TvLink.keep(payload, tv: tv.name, at: at, store: TvLink.store) {", "struct TvLinkScanner {"]
for need in direct:
    got = [c for t, c in innermost if t == need]
    if not got or any(c != SCOPE for c in got):
        fail248("%r must sit directly inside %s, not behind a nested #if; got %r" % (need, SCOPE, got))
pairs = [("typealias TvLinkScanBase = UIViewController", "#if os(iOS)"),
         ("typealias TvLinkScanBase = NSViewController", "#else"),
         ("extension TvLinkScanner: UIViewControllerRepresentable {", "#if os(iOS)"),
         ("extension TvLinkScanner: NSViewControllerRepresentable {", "#else"),
         ("func makeUIViewController(context: Context) -> Camera { Camera(found: found) }", "#if os(iOS)"),
         ("func makeNSViewController(context: Context) -> Camera { Camera(found: found) }", "#else")]
for need, cond in pairs:
    if [c for t, c in innermost if t == need] != [cond]:
        fail248("the Camera serves both platforms and hands its read to the sheet's found: expected one %r under %s"
                % (need, cond))
if sheet.count("Camera(found:") != 2:
    fail248("a Camera is built somewhere other than the two representables")

# (7b) #730: the Allow text names System Settings on macOS and plain Settings on iOS, and the
# browser maps a denial through isDenied (the .waiting policy-denied case TvLinkCheck runs).
mac_t = "Allow Local Network for Dobby in System Settings > Privacy & Security."
ios_t = "Allow Local Network for Dobby in Settings."
at = sheet.rfind("#if os(macOS)\n", 0, max(sheet.find(mac_t), 0))
ed = sheet.find("#endif", at)
branch = sheet[at:ed] if at >= 0 else ""
if branch.count(mac_t) != 1 or "#else" not in branch or branch.index("#else") < branch.index(mac_t) \
        or branch.count(ios_t) != 1 or branch.index(ios_t) < branch.index("#else"):
    fail248("the Allow text must say System Settings under #if os(macOS) and Settings in the #else")
if link.count("if TvLinkBrowser.isDenied(state) { self?.failed = true }") != 1 \
        or link.count("else if case .ready = state { self?.failed = false }") != 1 \
        or "case .waiting(let error):" not in link or "kDNSServiceErr_PolicyDenied" not in link:
    fail248("TvLinkBrowser must set failed through isDenied (.failed and waiting-policy-denied) and clear it on .ready")

# (8)
with open("Dobby/Info.plist", "rb") as f:
    usage = plistlib.load(f).get("NSCameraUsageDescription")
if usage != "Dobby uses the camera to scan the QR code on your TV, so this device can send Settings to it.":
    fail248("Dobby/Info.plist must carry the one fixed NSCameraUsageDescription; got %r" % usage)
# #731: the Mac app is not sandboxed but runs hardened, which blocks the camera without this key.
with open("Dobby/DobbyMac.entitlements", "rb") as f:
    mac_ent = plistlib.load(f)
yml = open("project.yml").read()
if mac_ent != {"com.apple.security.device.camera": True} \
        or yml.count('"CODE_SIGN_ENTITLEMENTS[sdk=macosx*]": Dobby/DobbyMac.entitlements') != 1:
    fail248("the Mac build must sign with Dobby/DobbyMac.entitlements, which holds only com.apple.security.device.camera")

# (9)
lines = [l.strip() for l in sheet.split("\n")]
for need, n in [('private let queue = DispatchQueue(label: "tv-link.scan")', 1),
                ("queue.async { [session] in session.startRunning() }", 1),
                ("func stop() { queue.async { [session] in session.stopRunning() } }", 1),
                ("static func dismantleUIViewController(_ camera: Camera, coordinator: ()) { camera.stop() }", 1),
                ("static func dismantleNSViewController(_ camera: Camera, coordinator: ()) { camera.stop() }", 1)]:
    if lines.count(need) != n:
        fail248("the capture session must start and stop off main on its own queue, and stop on dismiss: "
                "missing %r" % need)
if sheet.count("startRunning") != 1 or sheet.count("stopRunning") != 1:
    fail248("startRunning and stopRunning must each have only their one queued call")
fin_at = sheet.index("private func finish(_ payload: String?) {")
if [l.strip() for l in sheet[fin_at:].split("\n")[1:5]] != ["guard !read else { return }", "read = true", "stop()", "found(payload)"]:
    fail248("finish must take only the first read and stop the session before handing it on")

# (10) the view state the host cannot run: a read always leaves the camera, a kept scan clears the
# note, marks the page keyed and opens it with the key, and the toolbar offers Scan only on an
# unkeyed page.
scan_at = sheet.index("@MainActor private func scanned(_ payload: String?) {")
if [l.strip() for l in sheet[scan_at:].split("\n")[1:2]] != ["scanning = false"]:
    fail248("scanned must leave the camera first: its first line must be scanning = false")
kept_at = sheet.index("case .kept(let token, let key):")
if [l.strip() for l in sheet[kept_at:].split("\n")[1:4]] != ["note = nil", "keyed = true",
                                                             "page = TvLink.url(at, token: token, key: key)"]:
    fail248("a kept scan must clear the note, set keyed = true and open the page with the key, in that order")
if lines.count("} else if onPage && !keyed {") != 1:
    fail248("the toolbar must offer Scan QR code only on an unkeyed page: expected one "
            "'} else if onPage && !keyed {'")

# (11) #731: the camera-denied note names the Mac's System Settings pane on macOS, Settings on iOS.
mac_c = 'note = "Dobby cannot use the camera. Allow Camera for Dobby in System Settings > Privacy & Security > Camera."'
ios_c = 'note = "Dobby cannot use the camera. Allow Camera for Dobby in Settings."'
denied = [(t, c) for t, c in innermost if t.startswith('note = "Dobby cannot use the camera. Allow')]
if denied != [(mac_c, "#if os(macOS)"), (ios_c, "#else")]:
    fail248("the camera-denied note must say System Settings > Privacy & Security > Camera under #if os(macOS) "
            "and Settings in the #else; got %r" % denied)
req_at = sheet.index("guard await AVCaptureDevice.requestAccess(for: .video) else {")
if [l.strip() for l in sheet[req_at:].split("\n")[1:7]] != ["#if os(macOS)", mac_c, "#else", ios_c, "#endif", "return"]:
    fail248("a camera denial must set its platform note and return before scanning starts")

# #1088, the live DJ's playlist: its three files log nothing at all (the scans above run over them too), the
# account, email and token never reach the view or any store, the email becomes only the X-Dobby-Account hash,
# every view text is L("..."), a song's own words or the model's note, and nothing touches playback on the phone.
def fail1088(msg):
    sys.stderr.write("FAIL: %s (#1088)\n" % msg)
    sys.exit(1)

core, model, panel = (src[p] for p in LIVE)
for path in LIVE:
    text = src[path]
    if re.search(r"(?<![\w.])(log|Logger|DiagRecorder|PlayLog|markSelftest)\b", text):
        fail1088("%s must log nothing" % path)
    kept = re.findall(r"UserDefaults|SecItemAdd|SecItemUpdate|FileManager|\.write\(|UIPasteboard|@AppStorage", text)
    if kept:
        fail1088("%s must keep nothing on the device: %r" % (path, kept))
    plays = re.findall(r"AVAudio\w*|AVPlayer\w*|AVFoundation|MediaPlayer|MPNowPlaying\w*|MPRemote\w*|NowPlayingActivity|playback\.(?!bridge\?\.webView)\w+", text)
    if plays:
        fail1088("%s must not touch the phone's playback: %r" % (path, plays))
if re.search(r"email|account|token|\.outside\.(?!page = )|TvLink\b|\bLink\(", panel, re.I):
    fail1088("LiveListView must not see the account, the token or an address")
emails = sorted(l.strip() for l in (core + "\n" + model).split("\n") if re.search(r"person\??\.email|email\.", l))
if len([l for l in emails if "person.email" in l]) != 1 or "let account = LiveList.account(person.email, token: token) else { return nil }" not in emails:
    fail1088("the email may go only into LiveList.account; got %r" % emails)
if core.count('setValue(account, forHTTPHeaderField: "X-Dobby-Account")') != 1 or core.count("completionHandler(nil)") != 1:
    fail1088("the account must go out in X-Dobby-Account only, and a redirect must be refused")
said = 0
own = re.compile(r'L\("[^"\\]*"\)|note|text|title|artist|song\.(title|artist)|LiveList\.words\(song\)|LiveList\.clock\(seconds\)')
for m in re.finditer(views.pattern + r"|(?<![\w.])OSDToast\s*\(", panel):
    arg = re.sub(r"^message:\s*", "", first_arg(call(panel, m.start())))
    if arg == "action" or panel[m.start():].startswith("Section") or not arg:
        continue
    said += 1
    if not own.fullmatch(arg):
        fail1088("LiveListView shows %r: a view text is L(...), a song's own words or the note" % arg)
if said < 20:
    fail1088("only %d view text(s) found in LiveListView; the scan is blind" % said)
if ".liveList(drawn: !launching)" not in open("Dobby/ContentView.swift").read():
    fail1088("ContentView must carry the live list's entry")
print("PASS: the live list logs and keeps nothing, sends the email only as the X-Dobby-Account hash, shows only its "
      "own words and the songs', and does not touch the phone's playback (#1088)")
print("PASS: Dobby/TvLink logs an OSStatus at most through its one Logger, interpolates a value only "
      "inside TvLink.url, and shows only literals, the TV's DNS-SD name and a literal-only note: no view "
      "or log carries the address, port, token or code (#237)")
print("PASS: the scanned QR payload reaches only TvLink.keep and the settings key only TvLink.url, "
      "the scanner and every scan affordance sit inside #if os(iOS) || os(macOS) with one shared Camera, "
      "NSCameraUsageDescription is the one fixed sentence and the Mac entitlements the camera, the "
      "capture session starts and stops off main, a camera denial names each platform's Settings, and "
      "a kept scan leaves the camera, marks the page keyed and hides Scan (#248, #731)")
TVLINKGUARDPY

# #727: a macOS sheet takes its content's ideal size, and the List, the code Form and the TV page's
# web view have none, so the Mac sheet showed only its title and Done. The size sits on the
# NavigationStack itself (every step inherits it), with a minimum height, inside #if os(macOS)
# so iOS keeps its full-height sheet. Ceiling: textual; it cannot see the rendered height.
python3 - <<'TVLINKMACSIZEPY'
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
path = "Dobby/TvLink/TvLinkSheet.swift"
src = strip_swift(open(path).read(), path)
def fail(msg):
    sys.stderr.write("FAIL: %s (#727)\n" % msg)
    sys.exit(1)
size = re.compile(r"\n        #if os\(macOS\)\n        \.frame\(minWidth: [1-9]\d{2}, idealWidth: [1-9]\d{2}, "
                  r"minHeight: [1-9]\d{2}, idealHeight: [1-9]\d{2}\)\n        #endif\n")
body = src[src.index("    var body: some View {\n        NavigationStack {\n"):]
body = body[:body.index("\n    }\n")]
stack_end = body.index("\n        }\n") + len("\n        }")
m = size.search(body)
if not m or m.start() != stack_end or ".onAppear { browser.start() }" not in body[m.end():]:
    fail("TvLinkSheet.body must size the NavigationStack on macOS (minWidth, idealWidth, minHeight, "
         "idealHeight inside #if os(macOS)) right after it closes, or the Mac sheet opens empty")
if len(re.findall(r"\.frame\(minWidth:", src)) != 1:
    fail("TvLinkSheet must carry exactly one sheet size, the macOS one on the NavigationStack")
print("PASS: the Pair with a TV sheet has a macOS size on its NavigationStack, so every step shows (#727)")
TVLINKMACSIZEPY

# #734: on the Mac the point of pairing is that the TV plays the Mac's downloads (MacShareHost
# announces to every paired TV), so a pairing (code or scan) or a paired TV picked from the list
# lands on a paired screen, and the TV's page (with the #731 Scan QR code toolbar) opens only from
# its Search on the TV button. iOS opens the page directly, as before. Pinned: (1) steps routes a set
# page to paired(tv) on macOS until searching, and straight to flow (whose first branch is the page)
# on iOS; (2) onPage, which gates the toolbar's Scan, is page + searching on macOS, page on iOS;
# (3) searching is written only true by the Search on the TV button and false by back(), so no pair,
# scan or open path skips the paired screen; (4) the paired screen shows the TV's name, the sharing
# line and the same MacShareHost toggle as the menu, and offers Search on the TV and Pair another
# TV. Ceiling: textual; it cannot render the screen.
python3 - <<'TVLINKPAIREDPY'
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
path = "Dobby/TvLink/TvLinkSheet.swift"
sheet = strip_swift(open(path).read(), path)
app = strip_swift(open("Dobby/DobbyApp.swift").read(), "Dobby/DobbyApp.swift")
def fail(msg):
    sys.stderr.write("FAIL: %s (#734)\n" % msg)
    sys.exit(1)
def body(head, close="\n    }\n"):
    if sheet.count(head) != 1:
        fail("expected exactly one %r in TvLinkSheet" % head.strip())
    at = sheet.index(head)
    return [l.strip() for l in sheet[at:sheet.index(close, at)].split("\n")[1:] if l.strip()]
# (1)
if body("    @ViewBuilder private var steps: some View {\n") != [
        "#if os(macOS)", "if page != nil && !searching, let tv {", "paired(tv)", "} else {", "flow", "}",
        "#else", "flow", "#endif"]:
    fail("steps must show paired(tv) for a set page on macOS until Search on the TV, and flow on iOS")
flow = body("    @ViewBuilder private var flow: some View {\n")
if flow[:2] != ["if let page {", "TvLinkPage(url: page)"]:
    fail("flow's first branch must be the TV page, so iOS opens it as soon as page is set")
# (2)
if body("    private var onPage: Bool {\n") != ["#if os(macOS)", "return page != nil && searching", "#else",
                                                "return page != nil", "#endif"]:
    fail("onPage must be page != nil && searching on macOS and page != nil on iOS")
# (3)
writes = re.findall(r"(?<![\w.])(?<!var )searching\s*=[^=]\s*([^;\n}]*)", sheet)
lines = [l.strip() for l in sheet.split("\n")]
if sorted(w.strip() for w in writes) != ["false", "true"] \
        or lines.count('Button("Search on the TV") { searching = true }') != 1 \
        or "searching = false" not in body("    @MainActor private func back() {\n"):
    fail("searching must be set true only by the Search on the TV button and false only by back(); got %r" % writes)
for fn in ["    @MainActor private func open(_ found: TvLinkBrowser.Tv) async {\n", "    @MainActor private func pair() async {\n",
           "    @MainActor private func scanned(_ payload: String?) {\n"]:
    if any("searching" in l for l in body(fn)):
        fail("%s must not touch searching: a pairing lands on the Mac's paired screen" % fn.strip())
# (4)
paired = body("    private func paired(_ tv: TvLinkBrowser.Tv) -> some View {\n")
for need in ['Text("Paired with ") + Text(tv.name)', 'Toggle("Share Downloads with TVs", isOn: $share.on)',
             'Button("Search on the TV") { searching = true }', 'Button("Pair another TV") { back() }',
             'Text(share.on ? "Mac downloads now play on this TV when Dobby is open on it."']:
    if paired.count(need) != 1:
        fail("the Mac paired screen must carry %r" % need)
if sheet.count("Text(tv.name)") != 1 or lines.count("@ObservedObject private var share = MacShareHost.shared") != 1 \
        or app.count('Toggle("Share Downloads with TVs", isOn: $share.on)') != 1:
    fail("the paired screen shows the TV's name once and the menu's own MacShareHost toggle")
mac = re.search(r"\n    #if os\(macOS\)\n    @State private var searching = false\n"
                r"    @ObservedObject private var share = MacShareHost.shared\n    #endif\n", sheet)
pmac = sheet.rfind("\n    #if os(macOS)\n", 0, sheet.index("    private func paired("))
if not mac or pmac < 0 or "#endif" in sheet[pmac + 15:sheet.index("    private func paired(")] \
        or sheet.index("@MainActor private func back()") > sheet.index("\n    #endif\n", pmac + 15):
    fail("searching, the share toggle, paired and back must sit inside #if os(macOS)")
# (5) #1146: the TV hears of the share at once
tells = "\n            #if os(macOS)\n            share.paired(tv.name)\n            #endif\n"
if sheet.count("share.paired(") != 2 or sheet.count("page = TvLink.settle(answer, tv: tv.name, store: TvLink.store).flatMap { TvLink.url(at, token: $0) }" + tells) != 1 \
        or sheet.count("page = TvLink.url(at, token: token, key: key)" + tells) != 1:
    fail("both ways to pair tell the share host once the token is saved (#1146)")
print("PASS: on macOS a pairing or a paired TV lands on the paired screen (name, sharing line and toggle, "
      "Pair another TV) and the TV page opens only from Search on the TV; iOS opens the page directly (#734)")
TVLINKPAIREDPY

# ---------------------------------------------------------------------------
# #709 Mac share. MacShareCheck runs the Range math (closed, open-ended, suffix, invalid and
# unsatisfiable ranges), the head parser, the key check (header only, before the route), the listing
# (complete videos with their file inside Offline/<id>/ only), the refusal of every path outside a
# listed file (encoded and plain traversal, symlinks, unfinished, book, escaping stored paths), the
# real listener on loopback (206 bytes, HEAD, 401, the awake hold around file bodies only) and the
# announce against a stub TV.
# ---------------------------------------------------------------------------
OUTSHARE="$(mktemp -d)/mac-share-check"
xcrun swiftc -o "$OUTSHARE" \
  Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Web/ApiSchemeHandler.swift Dobby/TvLink/TvLink.swift \
  Dobby/Offline/OfflinePathAnchor.swift Dobby/MacShare/MacShare.swift Tests/MacShareCheck.swift
"$OUTSHARE"

# #1099 music visuals drawn by the Mac for a TV: the contract's framing with hostile sizes and names, then the real route
# with the real drawer (projectM and the hardware encoder) on loopback: refusals, pictures, effects, busy, and an end that
# frees everything within a second. Needs Vendor/ProjectM.framework (built here when absent; cmake and ninja).
scripts/build-projectm-mac.sh
OUTVIS="$(mktemp -d)"
xcrun clang++ -std=gnu++17 -O2 -fobjc-arc -mmacosx-version-min=14.0 -IVendor/ProjectM.framework/Headers \
  -c Dobby/MacShare/VisualsDrawer.mm -o "$OUTVIS/drawer.o"
xcrun swiftc -o "$OUTVIS/mac-visuals-check" -import-objc-header Dobby/MacShare/VisualsDrawer.h \
  Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Web/ApiSchemeHandler.swift Dobby/TvLink/TvLink.swift \
  Dobby/Offline/OfflinePathAnchor.swift Dobby/MacShare/MacShare.swift Dobby/MacShare/MacVisuals.swift \
  Tests/MacVisualsCheck.swift "$OUTVIS/drawer.o" -FVendor -framework ProjectM -framework OpenGL -framework VideoToolbox \
  -framework CoreMedia -framework CoreVideo -framework CoreText -framework IOSurface -lc++ -Xlinker -rpath -Xlinker "$PWD/Vendor"
"$OUTVIS/mac-visuals-check"
# #1109 the line over them: when it begins, comes apart, is burnt and is gone
xcrun clang++ -std=gnu++17 -O2 -mmacosx-version-min=14.0 Tests/VisualsWordsCheck.mm -o "$OUTVIS/words-check" -framework OpenGL \
  -framework CoreText -framework CoreGraphics -framework CoreFoundation
"$OUTVIS/words-check"

# #1112 the sound of the Mac's music for a TV: the contract's words, the ring behind the audio callback sample for sample,
# which apps may be heard, then the real route on loopback with a made-up tap and player. No sound device, no permission.
OUTSOUND="$(mktemp -d)/mac-sound-check"
xcrun swiftc -o "$OUTSOUND" -import-objc-header Dobby/MacShare/SoundRing.h \
  Dobby/AppConfig.swift Dobby/ServerAddresses.swift Dobby/Web/ApiSchemeHandler.swift Dobby/TvLink/TvLink.swift \
  Dobby/Offline/OfflinePathAnchor.swift Dobby/MacShare/MacShare.swift Dobby/MacShare/MacSound.swift Tests/MacSoundCheck.swift
"$OUTSOUND"

# #709, the source guard, TvLink's rule for the share: nothing in Dobby/MacShare logs or shows an
# address, port, share key or token. (1) the folder holds MacShare.swift, #1099's MacVisuals.swift and #1112's MacSound.swift only; (2) the whole file
# sits inside #if os(macOS), and DobbyApp touches MacShareHost only in its macOS branch; (3) no
# print-style call; (4) one Logger, the mac-share one, called only with a plain literal; (5) no
# string interpolation at all (headers and paths are built by concatenation, the announce URL by
# TvLink.url); (6) the key is read only from the X-Dobby-Share header, never from the target;
# (7) Info.plist lists the service type and the entitlements allow the listener. Ceiling: textual.
python3 - <<'MACSHAREGUARDPY'
import glob
import plistlib
import re
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

def fail(msg):
    sys.stderr.write("FAIL: %s (#709)\n" % msg)
    sys.exit(1)

paths = sorted(glob.glob("Dobby/MacShare/*.swift"))
if paths != ["Dobby/MacShare/MacShare.swift", "Dobby/MacShare/MacSound.swift", "Dobby/MacShare/MacVisuals.swift"]:
    fail("Dobby/MacShare is expected to hold MacShare.swift, MacSound.swift and MacVisuals.swift, found %r; guard the new file too" % paths)
src = {}
for path in paths + ["Dobby/DobbyApp.swift"]:
    src[path] = strip_swift(open(path).read(), path)
share, visuals, app = src["Dobby/MacShare/MacShare.swift"], src["Dobby/MacShare/MacVisuals.swift"], src["Dobby/DobbyApp.swift"]
# (2)
body = [l for l in share.split("\n") if l.strip()]
if body[0] != "#if os(macOS)" or body[-1] != "#endif" or sum(l.startswith("#if") for l in body) != 1:
    fail("MacShare.swift must sit whole inside one #if os(macOS)")
stack, uses = [], 0
for line in app.split("\n"):
    t = line.strip()
    if t.startswith("#if "):
        stack.append(t[4:])
    elif t == "#else":
        stack[-1] = "not " + stack[-1]
    elif t == "#endif":
        stack.pop()
    elif "MacShareHost" in t or "$share" in t:
        uses += 1
        if stack not in (["os(macOS)"], ["not os(iOS)"]):
            fail("DobbyApp uses the Mac share outside its macOS branch: %r" % t)
if uses < 3 or 'Toggle("Share Downloads with TVs", isOn: $share.on)' not in app:
    fail("DobbyApp must start MacShareHost and carry its menu toggle (found %d uses)" % uses)
# (3)
printers = re.findall(r"(?<![\w.])(NSLog|NSLogv|print|debugPrint|dump|os_log|os_signpost|fputs|putchar)\s*\(", share)
if printers:
    fail("MacShare calls %s: it logs only through its Logger, plain literals" % sorted(set(printers)))
# (4)
decl = '    fileprivate static let log = Logger(subsystem: "eu.illegible.dobbyios", category: "mac-share")'
if share.split("\n").count(decl) != 1 or share.count("Logger(") != 1:
    fail("expected exactly one Logger, MacShare's mac-share one")
refs = [m.start() for m in re.finditer(r"(?<![\w])log\b", share)]
logs = 0
for at in refs:
    if share.startswith("log = Logger(", at):
        continue
    if not re.match(r'log\.(error|warning|notice|info|debug|fault)\("[^"\\]*"\)', share[at:]):
        fail("a MacShare log reference that is not a plain literal: %r" % share[at:at + 60])
    logs += 1
if logs < 3:
    fail("only %d log call(s) found in MacShare; the log scan is blind" % logs)
# (5)
if "\\(" in share:
    fail("MacShare.swift has a string interpolation; build text by concatenation, the announce URL by TvLink.url")
# (6)
if share.count('request.headers["x-dobby-share"]') != 1 or re.search(r"URLComponents|queryItems", share):
    fail("the share key is read only from the X-Dobby-Share header, once, and never from the query")
if "let url = TvLink.url(at, path: \"/v1/share\")" not in share:
    fail("the announce URL must come from TvLink.url")
# (7)
with open("Dobby/Info.plist", "rb") as f:
    plist = plistlib.load(f)
if 'static let serviceType = "_dobby-share._tcp"' not in share or "_dobby-share._tcp" not in plist.get("NSBonjourServices", []):
    fail("Info.plist NSBonjourServices must list MacShare.serviceType")
with open("Dobby/Dobby.entitlements", "rb") as f:
    if plistlib.load(f).get("com.apple.security.network.server") is not True:
        fail("the macOS sandbox needs com.apple.security.network.server for the share's listener")
# (8) #739: the app is out of App Nap from start() to stop() (a seek is a new connection, so a hold
# tied to the bodies would lapse between them), the idle-sleep hold is begun once with the first
# body and ended with the last; the pump reads 4 MiB chunks (every chunk a complete send: an
# incomplete one is held back and stalled the body at 16 MiB), on a userInitiated queue, and a body
# ends once. #742 bounds it: one send in flight, the next read only from that send's completion (under
# a network content filter a second send in flight was reported taken early, the pump read the whole
# file into memory and pinned the connection's thread). Ceiling: textual; MacShareCheck runs the bytes.
def fail739(msg):
    sys.stderr.write("FAIL: %s (#739)\n" % msg)
    sys.exit(1)
def body_of(sig):
    at = share.index(sig)
    nxt = share.find("\n    func ", at + len(sig))
    nxt2 = share.find("\n    private func ", at + len(sig))
    ends = [e for e in (nxt, nxt2) if e != -1]
    return share[at:min(ends)]
nap_begin = "napHold = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep,"
nap_end = "if let held = napHold {\n            ProcessInfo.processInfo.endActivity(held)\n            napHold = nil"
start, stop = body_of("    func start() throws {"), body_of("    func stop() {")
if share.count(nap_begin) != 1 or nap_begin not in start or "if napHold == nil {" not in start \
        or start.index("listener.start(queue: queue)") > start.index(nap_begin):
    fail739("start() begins the .userInitiatedAllowingIdleSystemSleep activity once, after the listener starts")
if share.count(nap_end) != 1 or nap_end not in stop or "napHold" in start.replace("if napHold == nil {", "").replace(nap_begin, "") \
        or share.count("napHold") != 5:
    fail739("stop() ends the App Nap activity and nothing else touches it")
if share.count("beginActivity(") != 2 or share.count("endActivity(held)") != 2:
    fail739("exactly two activities: App Nap off for the listener, idle sleep off for a body")
begin = 'activity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "Sharing a download with a TV")'
if share.count(begin) != 1 or share.index("if on, activity == nil {") > share.index(begin) \
        or share.index(begin) > share.index("} else if !on, let held = activity {") \
        or share.index("} else if !on, let held = activity {") > share.index("ProcessInfo.processInfo.endActivity(held)\n            activity = nil"):
    fail739("holdAwake begins the idle-sleep activity only when none is held and ends the held one")
if share.count("if streaming.count == 1 { awake(true) }") != 1 or share.count("streaming.isEmpty { awake(false) }") != 1 \
        or share.count("if !cut.isEmpty { self.awake(false) }") != 1 or len(re.findall(r"\bawake\((true|false)\)", share)) != 3:
    fail739("awake(true) with the first body only, awake(false) with the last body and in stop()")
if 'DispatchQueue(label: "mac-share", qos: .userInitiated)' not in share:
    fail739("the server queue runs at .userInitiated")
for want in ["private static let chunk = 4 << 20",
             "contentContext: last ? .finalMessage : .defaultMessage, isComplete: true,",
             "if error != nil || last { self.ended(connection, body) } else { self.pump(connection, body) }",
             "guard !body.over else { return }\n        body.over = true\n        try? body.handle.close()"]:
    if share.count(want) != 1:
        fail739("the pump is missing %r" % want)
if share.count("handle.close()") != 1 or "isComplete: last" in share or "1 << 20" in share:
    fail739("one handle close, in ended(); every chunk a complete send; 4 MiB chunks")
# #742: the bound. pump() reads one chunk and sends it once, with no loop and no window; it is called
# again only from the head's and that chunk's completions (respond() and pump() itself).
def fail742(msg):
    sys.stderr.write("FAIL: %s (#742)\n" % msg)
    sys.exit(1)
pump = body_of("    private func pump(_ connection: NWConnection, _ body: Body) {")
if pump.count("guard !body.over, body.left > 0 else { return }") != 1 or pump.count("upToCount:") != 1 \
        or pump.count("connection.send(") != 1 or re.search(r"\b(while|for|repeat)\b", pump) \
        or "Self.window" in share or "body.sending" in share:
    fail742("pump() reads one chunk and hands over one send, no loop and no window of sends in flight")
resp_at = share.index("    private func respond(_ connection: NWConnection, _ answer: MacShare.Answer) {")
pump_at = share.index("    private func pump(_ connection: NWConnection, _ body: Body) {")
spans = [(resp_at, resp_at + len(body_of(share[resp_at:share.index("{", resp_at) + 1]))), (pump_at, pump_at + len(pump))]
calls = [m.start() for m in re.finditer(r"\bpump\(connection, body\)", share)]
if len(calls) != 2 or not all(any(lo < c < hi for lo, hi in spans) for c in calls) \
        or sum(1 for c in calls if spans[1][0] < c < spans[1][1]) != 1:
    fail742("pump() is called again only from the head's completion in respond() and from its own send's completion")
# (9) #741: the TV reads the Mac's address from the announce's connection, so every paired TV is
# announced to again when the Mac's own network path changes (cable to Wi-Fi) and when a listener
# comes up (a new port and key, and its DNS-SD name); the monitor goes with the server in apply().
# Ceiling: textual (MacShareHost is the app singleton); the TV half re-resolves the URL.
def fail741(msg):
    sys.stderr.write("FAIL: %s (#741)\n" % msg)
    sys.exit(1)
host = share[share.index("final class MacShareHost"):]
apply_body, moved_body = host[host.index("    private func apply() {"):host.index("    private func moved(_ now: NWPath) {")], \
    host[host.index("    private func moved(_ now: NWPath) {"):host.index("    private func announce(")]
for want in ["network?.cancel()\n        network = nil\n        path = nil\n        guard on else { return }",
             "network.pathUpdateHandler = { [weak self] now in self?.moved(now) }",
             "network.start(queue: .main)\n        self.network = network",
             "self.share = (port, service)\n                self.announced = MacShareTold()\n                self.announce(self.browser.tvs)"]:
    if apply_body.count(want) != 1:
        fail741("apply() is missing %r" % want)
if apply_body.index("guard on else { return }") > apply_body.index("let network = NWPathMonitor()"):
    fail741("the path monitor starts only while the share is on")
if moved_body.count("guard let was = path, was != now else { return }\n        announced = MacShareTold()\n        announce(browser.tvs)") != 1 \
        or "defer { path = now }" not in moved_body or host.count("NWPathMonitor()") != 1:
    fail741("a changed path clears the announced set and announces to the current TVs again")
# #1146: a code or a scan that paired the TV announces the share at once, after its token is saved; MacShareCheck runs who is told.
if host.count("    func paired(_ tv: String) {\n        announced.forget(tv)\n        announce(browser.tvs)\n    }\n") != 1 \
        or host.count("guard !self.announced.replaced(name, token) else { return }") != 1:
    fail741("paired() announces to that TV once more, and an answer to its old token says nothing (#1146)")
# (10) #1099: the visuals are macOS only and log nothing at all (host, port, key, effect texts); the drawer in
# Objective-C++ neither, and it hands an effect to projectM as text, never as a file name. The iPhone app has no projectM.
def fail1099(msg):
    sys.stderr.write("FAIL: %s (#1099)\n" % msg)
    sys.exit(1)
vbody = [l for l in visuals.split("\n") if l.strip()]
if vbody[0] != "#if os(macOS)" or vbody[-1] != "#endif" or sum(l.startswith("#if") for l in vbody) != 1:
    fail1099("MacVisuals.swift must sit whole inside one #if os(macOS)")
if re.search(r"Logger|(?<![\w.])(NSLog|print|debugPrint|dump|os_log|fputs)\s*\(", visuals) or "\\(" in visuals or "x-dobby-share" in visuals.lower():
    fail1099("MacVisuals.swift logs nothing, builds no text by interpolation and never reads the key")
drawer = open("Dobby/MacShare/VisualsDrawer.mm").read()
drawn = drawer + "".join(open("Dobby/MacShare/Visuals%s.h" % n).read() for n in ("Drawer", "Limiter", "Hear", "Words"))
parts = {n.split("/")[-1] for n in glob.glob("Dobby/MacShare/Visuals*")}
if parts != {"VisualsDrawer.mm", "VisualsDrawer.h", "VisualsLimiter.h", "VisualsHear.h", "VisualsWords.h"}:
    fail1099("a new part of the drawer is read by these checks too: %s" % sorted(parts))
yml = open("project.yml").read()
if re.search(r"NSLog|printf|os_log|std::(cerr|cout|clog)|exit\(|\b(syslog|perror|f?puts|fwrite|fopen)\(", drawn):
    fail1099("the drawer logs nothing and never ends the app")
# #1109: the words sung are never logged or stored: they reach the drawer and nothing else
if re.search(r"ofstream|writeTo|NSUserDefaults|NSFileManager|NSException", drawn) \
        or re.findall(r".*\.words.*", visuals) != ["            return .words(String(String.UnicodeScalarView(line.unicodeScalars.filter { $0.properties.generalCategory != .control })).trimmingCharacters(in: .whitespaces))",
                                                   "        case .words(let line): drawer.words(line)"]:
    fail1099("words are never logged or stored")
# an effect loaded into a projectM that already drew one, with the clock back at 0, no longer hears how loud the music is
loads = drawer[drawer.index("bool load(const std::string &text"):]
if not 0 < loads.find("make();") < loads.find("projectm_load_preset_data(") or "projectm_destroy(pm)" not in drawer[drawer.index("void make()"):drawer.index("bool load(const std::string &text")]:
    fail1099("every effect gets a projectM of its own")
if "projectm_load_preset_data(" not in drawer or "projectm_load_preset_file" in drawer or drawer.split("\n")[2] != "#if TARGET_OS_OSX":
    fail1099("an effect is loaded as text only, and the drawer is macOS only")
if "- framework: Vendor/ProjectM.framework\n        embed: true\n        destinationFilters: [macOS]\n" not in yml:
    fail1099("ProjectM.framework is embedded, in the Mac app only")
# (11) #1112: the sound is macOS only, never logged, written or played on, and the tap mutes the Mac; the callback has no lock,
# no allocation and no call out; the system's two questions have their words.
def fail1112(msg):
    sys.stderr.write("FAIL: %s (#1112)\n" % msg)
    sys.exit(1)
sound = src["Dobby/MacShare/MacSound.swift"]
sbody = [l for l in sound.split("\n") if l.strip()]
if sbody[0] != "#if os(macOS)" or sbody[-1] != "#endif" or sum(l.startswith("#if") for l in sbody) != 1:
    fail1112("MacSound.swift must sit whole inside one #if os(macOS)")
if re.search(r"Logger|(?<![\w.])(NSLog|print|debugPrint|dump|os_log|fputs)\s*\(", sound) or "\\(" in sound or "x-dobby-share" in sound.lower():
    fail1112("MacSound.swift logs nothing, builds no text by interpolation and never reads the key")
if re.search(r"FileHandle|FileManager|\.write\(|OutputStream|AVAudioFile|ExtAudioFile|fopen|dlopen|dlsym|NSClassFromString|perform\(", sound):
    fail1112("sound is never written anywhere, and no private interface is used")
if sound.count("muteBehavior = .mutedWhenTapped") != 1 or sound.count("CATapDescription(") != 1:
    fail1112("the one tap keeps the app silent on this Mac")
ring = open("Dobby/MacShare/SoundRing.h").read()
callback = ring[ring.index("OSStatus sound_ring_proc("):ring.index("/// The reader:")]
if re.search(r"\b(malloc|calloc|realloc|free|printf|pthread_\w+|os_unfair_lock\w*|dispatch_\w+|objc_\w+)\s*\(", callback):
    fail1112("the audio callback has no lock, no allocation and no call out")
for name in ["NSAudioCaptureUsageDescription", "NSAppleMusicUsageDescription"]:
    if not plist.get(name):
        fail1112("Info.plist must carry " + name)
if app.count("MacShareHost.shared.sound = MacSound.shared") != 1 \
        or 'Toggle("Play Music Sound for TVs", isOn: $sound.on)\n                    .disabled(!share.on)' not in app:
    fail1112("DobbyApp must hand the sound to the share and carry its menu switch")
print("PASS: Dobby/MacShare is macOS-only, logs plain literals through its one Logger, has no string interpolation, "
      "reads the share key from its header only, and its service type and listener entitlement are declared (#709); "
      "the listener holds off App Nap from start to stop and streams 4 MiB chunks (#739) with one send in flight (#742); "
      "every TV is announced to again on a new listener and on a Mac network path change (#741)")
MACSHAREGUARDPY

# #509: altool takes the first APPL Info.plist in the ipa for the app, and the stdlib module
# frameworks utils.sh builds were typed APPL by its template (every upload resolved
# eu.illegible.dobbyios.-zstd). copy-python.sh retypes that template FMWK, once, before the one
# install_python call that copies it into every module framework and signs it.
python3 - <<'MODULEFWTYPEPY'
import sys

def fail(msg):
    sys.stderr.write("FAIL: %s (#509)\n" % msg)
    sys.exit(1)

lines = [l.strip() for l in open("scripts/copy-python.sh")]
code = [l for l in lines if not l.startswith("#")]
retype = '/usr/bin/plutil -replace CFBundlePackageType -string FMWK "$CACHE/iOS/Python.xcframework/build/iOS-dylib-Info-template.plist"'
install = "install_python python-support/iOS/Python.xcframework python/app_packages >/dev/null"
if code.count(retype) != 1:
    fail("copy-python.sh must retype the module framework template FMWK exactly once: %r" % retype)
if 'CACHE="$PWD/python-support"' not in code:
    fail("copy-python.sh: the retyped template must be the one install_python reads ($PWD/python-support)")
calls = [l for l in code if "install_python" in l or "install_dylib" in l or "process_dylibs" in l]
if calls != [install]:
    fail("copy-python.sh must build module frameworks only through %r, got %r" % (install, calls))
if code.index(retype) > code.index(install):
    fail("copy-python.sh must retype the template before install_python copies and signs it")
print("PASS: copy-python.sh retypes the module framework template FMWK before the one install_python "
      "call, so the app stays the only APPL bundle altool can resolve (#509)")
MODULEFWTYPEPY

# #515: automatic signing with -allowProvisioningUpdates minted an Apple Development
# certificate on every TestFlight run (the runner has no Development identity) and the
# revoke after it made Apple email the owner each time. The release job signs manually with
# the imported Apple Distribution identity and one App Store profile per embedded target,
# which scripts/asc-certs.mjs profiles fetches or creates. Pins: nothing passes
# -allowProvisioningUpdates or automatic signing again, every application/app-extension in
# project.yml has a profile in the archive and the export, and the profile picker reuses,
# replaces and refuses in the right cases (fetch mocked, no network).
python3 - <<'SIGNINGPY'
import json, os, re, subprocess, sys, tempfile

def fail(msg):
    sys.stderr.write("FAIL: %s (#515)\n" % msg)
    sys.exit(1)

def strip_comments(text):
    return "\n".join(l.split(" #", 1)[0] for l in text.splitlines() if not l.lstrip().startswith("#")) + "\n"

wf = strip_comments(open(".github/workflows/testflight.yml").read())
def step(name):
    at = wf.find("      - name: " + name + "\n")
    if at < 0:
        fail("testflight.yml lost its %r step" % name)
    end = wf.find("\n      - ", at + 1)
    return at, wf[at:end if end > 0 else len(wf)]

if "allowProvisioningUpdates" in wf:
    fail("testflight.yml passes -allowProvisioningUpdates again; with automatic signing that mints and revokes a certificate every run")
imp_at, imp = step("Import distribution certificate")
wwdr = 'security import "$RUNNER_TEMP/AppleWWDRCAG3.cer" -k "$KEYCHAIN"'
for want in ["https://www.apple.com/certificateauthority/AppleWWDRCAG3.cer",
             'echo "dcf21878c77f4198e4b4614f03d696d89c66c66008d4244e1b99161aac91601f  $RUNNER_TEMP/AppleWWDRCAG3.cer" | shasum -a 256 -c -',
             wwdr, "node scripts/asc-certs.mjs match"]:
    if want not in imp:
        fail("the certificate import must fetch Apple's WWDR G3 intermediate, check its pinned SHA-256, import it, and on failure ask asc-certs.mjs match: missing %r" % want)
if not imp.index("shasum -a 256 -c -") < imp.index(wwdr) < imp.index("find-identity"):
    fail("the WWDR G3 intermediate must be hash-checked, then imported before find-identity judges the identity")
prof_at, prof = step("Install App Store provisioning profiles")
arch_at, arch = step("Archive")
_, export = step("Export .ipa")
if not imp_at < prof_at < arch_at:
    fail("the profile step must run after the certificate import (it needs DIST_CERT_SHA1) and before Archive")
if "node scripts/asc-certs.mjs profiles" not in prof:
    fail("the profile step must run scripts/asc-certs.mjs profiles")
for want in ["CODE_SIGN_STYLE=Manual", 'CODE_SIGN_IDENTITY="Apple Distribution"',
             "'PROVISIONING_PROFILE_SPECIFIER=$(DOBBY_PROFILE_$(TARGET_NAME))'"]:
    if want not in arch:
        fail("the Archive step must pass %s" % want)
if re.search(r"CODE_SIGN_STYLE=Automatic|signingStyle</key><string>automatic", wf):
    fail("testflight.yml signs automatically again")
if "<key>signingStyle</key><string>manual</string>" not in export:
    fail("the export options must sign manually")

# Every iOS application/app-extension target in project.yml, as TARGET=bundle id.
proj = open("project.yml").read()
targets = {}
for m in re.finditer(r"^  (\w+):\n((?:    .*\n|\s*\n)+)", proj[proj.index("\ntargets:\n"):], re.M):
    body = m.group(2)
    if re.search(r"^    type: (application|app-extension)$", body, re.M) and "iOS" in body.split("\n", 3)[1] + body.split("\n", 3)[2]:
        targets[m.group(1)] = re.search(r"PRODUCT_BUNDLE_IDENTIFIER: (\S+)", body).group(1)
if sorted(targets) != ["Dobby", "DobbyShare", "DobbyWidgets"]:
    fail("project.yml's signed iOS targets changed to %r; give each a profile in testflight.yml, then update this pin" % sorted(targets))
pt = re.search(r"\n      PROFILE_TARGETS: (.*)\n", wf)
if not pt or dict(p.split("=") for p in pt.group(1).split()) != targets:
    fail("PROFILE_TARGETS must map every signed target to its project.yml bundle id: %r" % targets)
for t, bundle in targets.items():
    if 'DOBBY_PROFILE_%s="$DOBBY_PROFILE_%s"' % (t, t) not in arch:
        fail("the Archive step does not pass DOBBY_PROFILE_%s" % t)
    if "<key>%s</key><string>${DOBBY_PROFILE_%s}</string>" % (bundle, t) not in export:
        fail("the export options have no profile for %s" % bundle)
print("PASS: testflight.yml signs the archive and the export manually with an App Store profile per embedded target "
      "(%s), and never passes -allowProvisioningUpdates (#515)" % ", ".join(sorted(targets)))

# Behaviour of the picker, against a mocked App Store Connect.
mock = r'''
import crypto from 'node:crypto';
import fs from 'node:fs';
process.env.KEY_P8 = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' }).privateKey.export({ type: 'pkcs8', format: 'pem' });
const s = JSON.parse(process.env.SCENARIO);
const log = [];
process.on('exit', () => fs.writeFileSync(process.env.CALLS, JSON.stringify(log)));
globalThis.fetch = async (url, opts) => {
  const path = url.replace('https://api.appstoreconnect.apple.com', '');
  log.push(`${opts.method} ${path.split('?')[0]}`);
  let body = null;
  if (path.startsWith('/v1/certificates')) body = { data: s.certs };
  else if (path.startsWith('/v1/bundleIds')) body = { data: [{ id: 'B9', attributes: { identifier: 'x.app.more' } }, { id: 'B1', attributes: { identifier: 'x.app' } }] };
  else if (opts.method === 'GET' && path.startsWith('/v1/profiles')) body = { data: s.profiles };
  else if (opts.method === 'POST') {
    const req = JSON.parse(opts.body).data;
    log.push(`body ${req.attributes.name} ${req.attributes.profileType} ${req.relationships.bundleId.data.id} ${req.relationships.certificates.data.map((c) => c.id)}`);
    body = { data: { id: 'NEW', attributes: { name: req.attributes.name, uuid: 'uuid-new', profileContent: Buffer.from('new').toString('base64'), expirationDate: '2099-01-01' } } };
  }
  return { ok: true, status: body ? 200 : 204, json: async () => body, text: async () => '' };
};
'''
tmp = tempfile.mkdtemp()
open(os.path.join(tmp, "mock.mjs"), "w").write(mock)
der = b"distribution-cert-der"
import hashlib, base64
sha1 = hashlib.sha1(der).hexdigest().upper()
certs = [{"id": "C1", "attributes": {"certificateType": "DISTRIBUTION", "certificateContent": base64.b64encode(der).decode(), "expirationDate": "2099-01-01", "displayName": "A Person"}},
         {"id": "C2", "attributes": {"certificateType": "DEVELOPMENT", "certificateContent": base64.b64encode(b"other").decode(), "displayName": "Created via API"}}]
name = "Dobby CI App Store x.app"
def prof(pid, state="ACTIVE", cert="C1", exp="2099-01-01", nm=name):
    return {"id": pid, "attributes": {"name": nm, "profileState": state, "uuid": "uuid-" + pid, "expirationDate": exp,
            "profileContent": base64.b64encode(pid.encode()).decode()}, "relationships": {"certificates": {"data": [{"id": cert}]}}}

def run(profiles, sha=sha1, args=("profiles",), extra=None):
    home = tempfile.mkdtemp(dir=tmp)
    env = dict(os.environ, HOME=home, KEY_ID="K", ISSUER_ID="I", DIST_CERT_SHA1=sha, PROFILE_TARGETS="App=x.app",
               GITHUB_ENV=os.path.join(home, "env"), CALLS=os.path.join(home, "calls"),
               SCENARIO=json.dumps({"certs": certs, "profiles": profiles}), **(extra or {}))
    r = subprocess.run(["node", "--import", os.path.join(tmp, "mock.mjs"), "scripts/asc-certs.mjs", *args], env=env, capture_output=True, text=True)
    calls = json.load(open(env["CALLS"])) if os.path.exists(env["CALLS"]) else []
    genv = open(env["GITHUB_ENV"]).read() if os.path.exists(env["GITHUB_ENV"]) else ""
    return r, calls, genv, home

r, calls, genv, home = run([prof("OLD", state="INVALID"), prof("XC", nm="iOS Team Store Provisioning Profile: x.app"), prof("P1")])
if r.returncode or [c for c in calls if not c.startswith("GET")] or genv != "DOBBY_PROFILE_App=uuid-P1\n":
    fail("an ACTIVE profile of ours holding the certificate must be reused untouched: rc %d, calls %r, env %r, out %r" % (r.returncode, calls, genv, r.stdout + r.stderr))
for d in ["Library/Developer/Xcode/UserData/Provisioning Profiles", "Library/MobileDevice/Provisioning Profiles"]:
    if open(os.path.join(home, d, "uuid-P1.mobileprovision"), "rb").read() != b"P1":
        fail("the reused profile must be installed as <uuid>.mobileprovision in " + d)
if 'reused' not in r.stdout or "uuid-P1" not in r.stdout:
    fail("the profile step must log the profile uuid it used and that it was reused")
for stale in [prof("S", state="INVALID"), prof("S", cert="C9"), prof("S", exp="2000-01-01")]:
    r, calls, genv, _ = run([stale, prof("XC", nm="iOS Team Store Provisioning Profile: x.app")])
    if r.returncode or [c for c in calls if not c.startswith("GET")] != ["DELETE /v1/profiles/S", "POST /v1/profiles", "body %s IOS_APP_STORE B1 C1" % name] or genv != "DOBBY_PROFILE_App=uuid-new\n":
        fail("a stale profile of ours (invalid, another certificate, expiring) must be replaced by an App Store profile for the exact bundle id and the imported certificate, and nothing else touched: %r" % calls)
r, calls, genv, _ = run([], sha="0" * 40)
if r.returncode != 1 or "::error::the imported distribution certificate" not in r.stdout or [c for c in calls if not c.startswith("GET")] or genv:
    fail("an imported certificate the account does not hold must stop the run before any write: rc %d, calls %r" % (r.returncode, calls))
r, calls, _, _ = run([], args=(), extra={"CI": "true", "REVOKE": "true"})
if r.returncode or calls != ["GET /v1/certificates", "DELETE /v1/certificates/C2"] or "A Person" in r.stdout or "revoking 1 CI certificate(s)" not in r.stdout or "::warning::" not in r.stdout:
    fail("revoke mode in CI must revoke only the API-minted development certificate, warn, and print no person's name: %r %r" % (calls, r.stdout))
for want_sha, verdict in [(sha1, "matches"), ("0" * 40, "does not match"), (hashlib.sha1(b"other").hexdigest(), "does not match")]:
    r, calls, genv, _ = run([], sha=want_sha, args=("match",))
    if r.returncode or calls != ["GET /v1/certificates"] or genv or r.stdout != "the p12 certificate %s the account's current DISTRIBUTION certificate\n" % verdict:
        fail("match mode must print only whether the p12 is the account's DISTRIBUTION certificate (%s), no hash, no name, no write: rc %d %r %r" % (verdict, r.returncode, calls, r.stdout))
print("PASS: asc-certs.mjs profiles reuses an ACTIVE profile of ours, replaces a stale one for the exact bundle id and "
      "certificate, refuses a certificate the account lacks, match prints only a verdict, and the CI revoke names no person (#515)")
SIGNINGPY

# #517: mac-release.sh must refuse a feed URL with an empty host (https:///x.xml) before the build,
# not at publish after a notarized build. Pin the exact check, then run its regex on sample URLs.
FEEDLINE='[[ $FEED =~ ^https://[^/]+/.+\.xml$ ]] || die '
/usr/bin/grep -qF "$FEEDLINE" scripts/mac-release.sh || { echo "FAIL: mac-release.sh no longer checks the feed URL with the pinned host regex (#517)" >&2; exit 1; }
for u in 'https:///v1/mac/appcast.xml' 'http://h.example/a.xml' 'https://h.example/a.json' 'https://h.example/.xml'; do
  [[ $u =~ ^https://[^/]+/.+\.xml$ ]] && { echo "FAIL: the mac-release.sh feed check accepts $u (#517)" >&2; exit 1; }
done
[[ 'https://h.example/v1/mac/appcast.xml' =~ ^https://[^/]+/.+\.xml$ ]] || { echo "FAIL: the mac-release.sh feed check refuses a valid URL (#517)" >&2; exit 1; }
echo "PASS: mac-release.sh refuses a feed URL with an empty host, a non-https scheme or a non-.xml path (#517)"

# #520: mac-release.sh must refuse an empty or non-bare DOBBY_PI_HOST before the build (a release without it
# shows only the no-origin caption), and check the built app's DobbyOriginHost is exactly that host.
HOSTLINE='[[ ${DOBBY_PI_HOST:-} =~ ^[A-Za-z0-9.-]+$ ]] || die '
BOUNDLINE='[ "$(plist DobbyOriginHost)" = "$DOBBY_PI_HOST" ] || die '
/usr/bin/grep -qF "$HOSTLINE" scripts/mac-release.sh || { echo "FAIL: mac-release.sh no longer requires a bare DOBBY_PI_HOST (#520)" >&2; exit 1; }
/usr/bin/grep -qF 'export DOBBY_PI_HOST' scripts/mac-release.sh || { echo "FAIL: mac-release.sh no longer exports DOBBY_PI_HOST (#520)" >&2; exit 1; }
/usr/bin/grep -qF "$BOUNDLINE" scripts/mac-release.sh || { echo "FAIL: mac-release.sh no longer checks the app's DobbyOriginHost (#520)" >&2; exit 1; }
for h in '' 'https://h.example' 'h.example/x'; do
  [[ $h =~ ^[A-Za-z0-9.-]+$ ]] && { echo "FAIL: the mac-release.sh host check accepts '$h' (#520)" >&2; exit 1; }
done
[[ 'h.example' =~ ^[A-Za-z0-9.-]+$ ]] || { echo "FAIL: the mac-release.sh host check refuses a bare host (#520)" >&2; exit 1; }
echo "PASS: mac-release.sh requires a bare DOBBY_PI_HOST and checks the app's DobbyOriginHost is exactly it (#520)"

# #695 Share to Dobby. YouTubeLinkCheck: every YouTube link form gives its 11-character id and
# nothing else does; the app URL round-trips only a valid id.
OUTYT="$(mktemp -d)/youtube-link-check"
xcrun swiftc -o "$OUTYT" Shared/YouTubeLink.swift Tests/YouTubeLinkCheck.swift
"$OUTYT"
# The wiring: the iOS scheme in project.yml is YouTubeLink.scheme and is what Info.plist registers,
# the extension opens only YouTubeLink.playURL, and the app passes only YouTubeLink.videoId(playURL:)
# to the page, as a videoId.
python3 - <<'SHARELINKPY'
import plistlib, re, sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

def fail(msg):
    sys.stderr.write("FAIL: %s (#695)\n" % msg)
    sys.exit(1)

proj = open("project.yml").read()
m = re.findall(r'^        "DOBBY_URL_SCHEME\[sdk=iphone\*\]": (\w+)$', proj, re.M)
link = strip_swift(open("Shared/YouTubeLink.swift").read(), "YouTubeLink.swift")
if m != ["dobby"] or 'static let scheme = "dobby"' not in link:
    fail("project.yml DOBBY_URL_SCHEME[sdk=iphone*] and YouTubeLink.scheme must both be dobby: %r" % m)
if re.search(r"^        DOBBY_URL_SCHEME:", proj, re.M):
    fail("DOBBY_URL_SCHEME must stay iOS only; the Mac app registers no scheme")
with open("Dobby/Info.plist", "rb") as f:
    types = plistlib.load(f).get("CFBundleURLTypes")
if types != [{"CFBundleURLName": "eu.illegible.dobbyios.play", "CFBundleURLSchemes": ["$(DOBBY_URL_SCHEME)"]}]:
    fail("Info.plist must register exactly the $(DOBBY_URL_SCHEME) URL type: %r" % types)
share = strip_swift(open("DobbyShare/ShareViewController.swift").read(), "ShareViewController.swift")
if share.count("openContainingApp(") != 2 or "YouTubeLink.playURL(videoId: id), openContainingApp(url)" not in share:
    fail("the share extension must open only the URL YouTubeLink.playURL builds")
app = strip_swift(open("Dobby/DobbyApp.swift").read(), "DobbyApp.swift")
want = ('.onOpenURL { url in\n'
        '                    guard let id = YouTubeLink.videoId(playURL: url) else { return }\n'
        '                    VoiceCommandQueue.shared.send(["action": "playVideo", "videoId": id])\n')
if app.count(".onOpenURL") != 1 or want not in app:
    fail("DobbyApp must send the page only an id YouTubeLink.videoId(playURL:) accepted")
print("PASS: the share extension opens only YouTubeLink.playURL, the iOS-only dobby scheme is the one Info.plist "
      "registers, and the app sends the page only a videoId YouTubeLink.videoId(playURL:) accepted (#695)")
SHARELINKPY

# #695 voice command delivery: a command (Siri, Share to Dobby) stays queued until the page
# acknowledges its handler ran; a dead or reloading page gets it on the next ready, once.
OUTVC="$(mktemp -d)/voice-command-queue-check"
xcrun swiftc -o "$OUTVC" Dobby/Intents/VoiceCommand.swift Tests/VoiceCommandQueueCheck.swift
"$OUTVC"
# The WebKit glue cannot run here (WebBridge needs the whole app), so it is pinned: the page's
# answer reaches the queue, commandsReady (DOMContentLoaded) goes through VoiceCommandQueue.ready, and every shell load and
# the termination handler call pageGone before anything else can hand a command to the page.
python3 - <<'VOICEACKPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

def fail(msg):
    sys.stderr.write("FAIL: %s (#695)\n" % msg)
    sys.exit(1)

bridge = strip_swift(open("Dobby/Web/WebBridge.swift").read(), "WebBridge.swift")
nav = strip_swift(open("Dobby/Web/ShellNavigation.swift").read(), "ShellNavigation.swift")
queue = strip_swift(open("Dobby/Intents/VoiceCommand.swift").read(), "VoiceCommand.swift")
if "dobbyNativeVoiceCommand" in bridge:
    fail("WebBridge must not call the page's voice handler itself; only VoiceCommandQueue.js, whose answer is checked")
push = ('        webView.evaluateJavaScript(VoiceCommandQueue.js(json)) { result, error in\n'
        '            MainActor.assumeIsolated { ack(error == nil && (result as? Bool) == true) }\n')
if bridge.count("VoiceCommandQueue.js(") != 1 or push not in bridge:
    fail("pushVoiceCommand must acknowledge only error == nil and a true answer from VoiceCommandQueue.js")
if "else { ack(false); return }" not in bridge:
    fail("pushVoiceCommand must answer false when it cannot evaluate")
ready = ('            guard mainFrame else { return }\n'
         '            VoiceCommandQueue.shared.ready { [weak self] command, ack in\n'
         '                guard let self else { return ack(false) }\n'
         '                self.pushVoiceCommand(command, ack: ack)\n')
cr = bridge.index('case "commandsReady":') if 'case "commandsReady":' in bridge else -1
if cr < 0:
    fail('WebBridge.dispatch has no case "commandsReady"')
rd = bridge.index('case "ready":')
nxt = bridge.index('        case "', cr + 10)
if bridge.count("VoiceCommandQueue.shared.ready") != 1 or not (cr < bridge.find(ready) < nxt):
    fail('the page\'s commandsReady (main frame only) must hand pushVoiceCommand to VoiceCommandQueue.ready with its ack')
if "VoiceCommandQueue.shared.ready" in bridge[rd:bridge.index('        case "', rd + 10)]:
    fail('case "ready" fires at document start, before the page defines its voice handler; it must not call VoiceCommandQueue.ready')
binj = strip_swift(open("Dobby/Web/BridgeInjection.swift").read(), "BridgeInjection.swift")
post_ready = binj.index("post('ready',")
fn = "var onCommandsReady = function () { post('commandsReady', {}); };"
cmd = "document.addEventListener('DOMContentLoaded', onCommandsReady, { once: true });"
if binj.count("post('commandsReady'") != 1 or binj.count(fn) != 1 or binj.count(cmd) != 1 or not post_ready < binj.index(fn) < binj.index(cmd):
    fail("the injected script must post commandsReady once, on DOMContentLoaded, after its ready post")
if "        navigation.pageGone = { VoiceCommandQueue.shared.pageGone() }\n" not in bridge:
    fail("WebBridge.attach must wire ShellNavigation.pageGone to VoiceCommandQueue.pageGone")
gone = "        MainActor.assumeIsolated { pageGone?() }"
if nav.count(gone) != 2:
    fail("ShellNavigation must call pageGone in load and in the termination handler")
term = nav.index("func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {\n")
if not nav[term:].split("\n", 1)[1].startswith(gone):
    fail("the termination handler must call pageGone first, before the reload limit can return")
if not nav.index("guard let html = BundledShell.indexHTML(") < nav.index(gone) < nav.index("webView.loadSimulatedRequest("):
    fail("ShellNavigation.load must call pageGone right before the simulated load")
if "    private var deliver: Deliver?\n" not in queue or queue.count("var deliver") != 1 or "func flush" in queue:
    fail("VoiceCommandQueue must not expose a settable deliver or an unacknowledged flush")
print("PASS: WebBridge acknowledges voice commands only on the page's true answer, commandsReady (DOMContentLoaded) goes through "
      "VoiceCommandQueue.ready, and every shell load and WebContent death call pageGone first (#695)")
VOICEACKPY

# #720: KSPlayer hides the window's title bar container during windowed play and a player closed
# mid-play left it hidden. The restore uses KSPlayer's exact view path, runs when the player view
# goes, and on every full-screen entry (will-enter only) from app start. Round 2: the strip stayed in
# full screen because the window never asked for .autoHideToolbar; the root view asks for .onHover.
python3 - <<'FULLSCREENTITLEBARPY'
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift
src = {}
for path in ("Dobby/Playback/PlayerView.swift", "Dobby/DobbyApp.swift"):
    src[path] = strip_swift(open(path).read(), path)
def fail(msg):
    sys.stderr.write("FAIL: %s (#720)\n" % msg)
    sys.exit(1)
view, app = src["Dobby/Playback/PlayerView.swift"], src["Dobby/DobbyApp.swift"]
if view.count("        standardWindowButton(.closeButton)?.superview?.superview?.isHidden = false\n") != 1:
    fail("dobbyShowTitlebar must unhide KSPlayer's exact view: the close button's grandparent")
dismantle = view[view.index("static func dismantleNSView(_ nsView: NSView, coordinator: ()) {"):]
dismantle = dismantle[:dismantle.index("\n    }\n")]
if "win?.dobbyShowTitlebar()" not in dismantle:
    fail("WindowAccessor.dismantleNSView must give the browse window its title bar back")
if view.count("NSWindow.willEnterFullScreenNotification") != 1:
    fail("dobbyShowTitlebarInFullScreen must observe NSWindow.willEnterFullScreenNotification once")
if "didEnterFullScreenNotification" in view:
    fail("nothing may touch the title bar after the full-screen transition: AppKit owns its auto-hide")
# Round 2: SwiftUI's window controller leaves .autoHideToolbar out of the full-screen presentation
# options unless the root view asks for .onHover, so the strip stayed over the page. Producer: the
# extension's exact body, behind the macOS 15 check. Consumer: called on the WindowGroup's root view,
# in the macOS branch, right after its ignoresSafeArea.
prod = app[app.index("    @ViewBuilder func dobbyFullScreenTitlebarOnHover() -> some View {\n"):]
prod = prod[:prod.index("\n    }\n")]
if ("        if #available(macOS 15.0, *) {\n            windowToolbarFullScreenVisibility(.onHover)\n"
        "        } else {\n            self\n        }") not in prod:
    fail("dobbyFullScreenTitlebarOnHover must apply windowToolbarFullScreenVisibility(.onHover) on macOS 15+")
if app.count("windowToolbarFullScreenVisibility(") != 1 or app.count(".dobbyFullScreenTitlebarOnHover()") != 1:
    fail("exactly one full-screen title bar visibility setting and one call site")
group = app[app.index("        WindowGroup {\n"):]
group = group[:group.index("\n        }\n")]
if ("                .ignoresSafeArea()\n                #if os(macOS)\n"
        "                .dobbyFullScreenTitlebarOnHover()\n                #endif\n") not in group:
    fail("the WindowGroup root view must call dobbyFullScreenTitlebarOnHover() in its macOS branch")
if "(note.object as? NSWindow)?.dobbyShowTitlebar()" not in view:
    fail("the full-screen observer must unhide the title bar of the window entering full screen")
init = app[app.index("    init() {"):]
init = init[:init.index("\n    }\n")]
if init.count("NSWindow.dobbyShowTitlebarInFullScreen()") != 1:
    fail("DobbyApp.init (macOS) must install the full-screen title bar observer once")
print("PASS: the title bar KSPlayer hides comes back when the player goes and on every full-screen entry, "
      "and in full screen it auto-hides with the menu bar (#720)")
FULLSCREENTITLEBARPY

# #988: on iPhone and iPad the player hides the status bar and auto-hides the home indicator while
# it is up, and gives both back when it closes. Both are preferences of PlayerView's root, in its
# iOS branch (the Mac keeps its own window full screen, #720), and nothing else in the app sets
# them, so they lapse with the player: ContentView only mounts PlayerView while a play is active.
# UIRequiresFullScreen stays unset (deprecated in iPadOS 26 and it would end multitasking).
python3 - <<'FULLSCREENPLAYBACKPY'
import glob
import sys
sys.path.insert(0, "Tests")
from swift_strip import strip_swift

def fail(msg):
    sys.stderr.write("FAIL: %s (#988)\n" % msg)
    sys.exit(1)

view = strip_swift(open("Dobby/Playback/PlayerView.swift").read(), "PlayerView.swift")
content = strip_swift(open("Dobby/ContentView.swift").read(), "ContentView.swift")
body = view[view.index("    var body: some View {\n"):]
body = body[:body.index("\n    }\n")]
tail = body[body.index("        .onChange(of: sliderTouch)"):]
ios = tail[tail.index("        #if os(iOS)\n"):]
ios = ios[:ios.index("        #endif\n")]
for line, what in [("        .statusBarHidden(true)\n", "the player root must hide the status bar"),
                   ("        .persistentSystemOverlays(.hidden)\n", "the player root must auto-hide the home indicator")]:
    if ios.count(line) != 1:
        fail(what + " in its iOS branch: expected exactly one %r" % line.strip())
everywhere = {}
for path in glob.glob("Dobby/**/*.swift", recursive=True):
    s = strip_swift(open(path).read(), path)
    for token in ("statusBarHidden", "statusBar(hidden", "persistentSystemOverlays",
                  "prefersStatusBarHidden", "prefersHomeIndicatorAutoHidden", "toolbarVisibility"):
        everywhere[token] = everywhere.get(token, 0) + s.count(token)
# #1250: the live player's screen too, which is mounted only while a channel plays.
live = strip_swift(open("Dobby/LiveTv/LivePlayerView.swift").read(), "LivePlayerView.swift")
if everywhere["statusBarHidden"] != 2 or everywhere["persistentSystemOverlays"] != 2 or live.count(".statusBarHidden(true)\n        .persistentSystemOverlays(.hidden)\n") != 1:
    fail("only the two players' roots may hide the status bar or the home indicator, or the page loses them too")
if "        if model.channel != nil {\n            LiveScreen(model: model)" not in live or live.count("LiveScreen(") != 1:
    fail("the live player's screen must be there only while a channel plays")
if any(everywhere[t] for t in ("statusBar(hidden", "prefersStatusBarHidden", "prefersHomeIndicatorAutoHidden",
                               "toolbarVisibility")):
    fail("a second status bar or home indicator setting outside the player root")
if ("            if let url = playback.playURL, playback.request != nil {\n"
        "                PlayerView(url: url,") not in content:
    fail("ContentView must mount PlayerView only while a play is active, so the overlays come back on close")
for path in ["project.yml", "Dobby/Info.plist"]:
    if "UIRequiresFullScreen" in open(path).read():
        fail("%s sets UIRequiresFullScreen: it is deprecated in iPadOS 26 and ends multitasking" % path)
print("PASS: the player hides the status bar and the home indicator on iOS while it is up, and only it (#988)")
FULLSCREENPLAYBACKPY

# #992: the core (Vendor/YtCore.xcframework, a native image) and ZeroJDK define the same JVM_* / Java_* / JNI_* names.
# Linked into one executable, the core bound to HotSpot's copies and crashed at launch. ZeroJDK and the BD-J host live
# in DobbyJDK.framework, and the JDK looks its natives up in its own image (jdk-ios-patches/0002), not the executable's.
python3 -I - <<'JDKBOUNDARYPY'
import re, sys
def fail(m):
    print("FAIL: " + m); sys.exit(1)
y = open("project.yml").read()
targets = y[y.index("\ntargets:\n"):]
app = targets[:targets.index("\n  DobbyJDK:\n")]
fw = targets[targets.index("\n  DobbyJDK:\n"):]
fw = fw[:fw.index("\n  # Now Playing Live Activity")]
if "libzerojdk" in app or "path: BDJHost/native" in app:
    fail("the Dobby target links ZeroJDK or compiles the BD-J host itself: they belong in DobbyJDK.framework")
if "      - target: DobbyJDK\n        embed: true\n        destinationFilters: [iOS]\n" not in app:
    fail("the Dobby target must embed DobbyJDK (iOS only)")
if app.index("      - target: DobbyJDK\n") < app.index("      - framework: Vendor/YtCore.xcframework\n"):
    fail("DobbyJDK must come after YtCore in the Dobby target: ld would bind the core's Java_* names to DobbyJDK")
if "    type: framework\n" not in fw or "      - path: BDJHost/native\n" not in fw:
    fail("DobbyJDK must be a framework built from BDJHost/native")
for sdk, slice_ in (("iphoneos", "ios-arm64"), ("iphonesimulator", "ios-arm64-simulator")):
    if "-Wl,-force_load,$(SRCROOT)/jdk-ios/out/ZeroJDK.xcframework/%s/libzerojdk.a" % slice_ not in fw:
        fail("DobbyJDK must force_load ZeroJDK's %s slice (its natives are found by dlsym)" % sdk)
p = open("scripts/jdk-ios-patches/0002-ios-vm-image-lookups.patch").read()
for need in ("RTLD_NOLOAD | RTLD_FIRST", "return dlsym(get_default_process_handle(), name);", "_NSGetExecutablePath(exe"):
    if need not in p:
        fail("jdk-ios-patches/0002 lost %r: HotSpot would look in the executable again" % need)
s = open("BDJHost/native/bdj_sandbox.c").read()
if "RTLD_DEFAULT" in s or "dlsym(self, name)" not in s:
    fail("bdj_sandbox.c must take the JDK natives it wraps from its own image, never RTLD_DEFAULT (the core's copies)")
print("PASS: ZeroJDK and the BD-J host are in DobbyJDK.framework, looked up in their own image (#992)")
JDKBOUNDARYPY

# #992, on a built app (DOBBY_BUILT_APP=<path>/Dobby.app, e.g. after an iOS build). A Debug build keeps the code in
# Dobby.debug.dylib, a Release build in Dobby: check whichever holds it. The executable binds only the dobby_bdj_*
# host API to DobbyJDK, defines none of ZeroJDK (wx_shim's DefaultWXWriteMode is ZeroJDK's alone), and DobbyJDK
# holds HotSpot and the host API.
if [ -n "${DOBBY_BUILT_APP:-}" ]; then
  EXE="$DOBBY_BUILT_APP/Dobby" FW="$DOBBY_BUILT_APP/Frameworks/DobbyJDK.framework/DobbyJDK"
  [ -f "$DOBBY_BUILT_APP/Dobby.debug.dylib" ] && EXE="$DOBBY_BUILT_APP/Dobby.debug.dylib"
  [ -f "$FW" ] || { echo "FAIL: $DOBBY_BUILT_APP has no Frameworks/DobbyJDK.framework"; exit 1; }
  BAD=$(nm -m "$EXE" | grep -E '\(from DobbyJDK\)' | grep -vE ' _dobby_bdj_[A-Za-z0-9_]+ \(from DobbyJDK\)' || true)
  if [ -n "$BAD" ]; then
    echo "$BAD"; echo "FAIL: the app binds the names above to DobbyJDK; only the dobby_bdj_* host API may"; exit 1
  fi
  if nm -gU "$EXE" | grep -qE ' _DefaultWXWriteMode$'; then
    echo "FAIL: the app defines ZeroJDK's DefaultWXWriteMode: ZeroJDK is linked into it, not only into DobbyJDK"; exit 1
  fi
  for sym in _DefaultWXWriteMode _dobby_bdj_shared_vm _JNI_CreateJavaVM; do
    nm -gU "$FW" | grep -qE " $sym\$" || { echo "FAIL: DobbyJDK does not define $sym"; exit 1; }
  done
  echo "PASS: $DOBBY_BUILT_APP keeps ZeroJDK in DobbyJDK.framework and binds only the host API to it (#992)"
fi
