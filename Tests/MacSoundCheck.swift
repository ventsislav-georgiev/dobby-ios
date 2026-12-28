import Combine
import CoreAudio
import Foundation
import Network

/// #1112 the sound of the Mac's music for a TV: the words of the contract, the ring behind the audio callback (sample for
/// sample, holes, its two seconds), which apps may be heard, then the real route on loopback with a tap and a player of this
/// check. No sound device is opened and no permission is needed. Fake values only: a key of 64 'b'.
@main
enum MacSoundCheck {
    static func main() {
        let checks: [(String, () -> Void)] = [
            ("theWordsAreRead", theWordsAreRead),
            ("messagesAreCutFromTheBytes", messagesAreCutFromTheBytes),
            ("theRingKeepsEverySample", theRingKeepsEverySample),
            ("onlySignedMusicAppsAreHeard", onlySignedMusicAppsAreHeard),
            ("refusals", refusals),
            ("anAppIsHeardAndStaysSilentHere", anAppIsHeardAndStaysSilentHere),
            ("problemsAreTold", problemsAreTold),
            ("anAppThatIsTakenIsLeftAlone", anAppThatIsTakenIsLeftAlone),
            ("aSlowTVGetsAHole", aSlowTVGetsAHole),
            ("theOwnPlayer", theOwnPlayer),
        ]
        let only = Set(CommandLine.arguments.dropFirst())
        for (name, run) in checks where only.isEmpty || only.contains(name) {
            running = name
            run()
        }
        try? FileManager.default.removeItem(at: scratch)
        print("MacSoundCheck: all checks passed")
    }

    static var running = ""
    static func check(_ condition: Bool, _ what: String) {
        if !condition {
            FileHandle.standardError.write(Data(("FAIL [" + running + "]: " + what + " (#1112)\n").utf8))
            exit(1)
        }
    }

    static let key = String(repeating: "b", count: 64)
    static let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("mac-sound-check-" + UUID().uuidString)

    // MARK: Words

    static func json(_ s: String) -> Data { Data(s.utf8) }
    static func read(_ type: UInt8, _ s: String) -> SoundWire.Message? { try? SoundWire.message(type, json(s)) }
    static func throwing(_ type: UInt8, _ s: String) -> Bool { do { _ = try SoundWire.message(type, json(s)); return false } catch { return true } }

    static func theWordsAreRead() {
        check(SoundWire.asked("v=1") == .fits && SoundWire.asked(" v=1;more=2") == .fits && SoundWire.asked("v=2") == .otherVersion, "versions")
        for bad in [nil, "", "1", "v=", "v=x"] { check(SoundWire.asked(bad) == .malformed, "a malformed header") }
        check(read(1, #"{"app":"org.example.tunes"}"#) == .app("org.example.tunes"), "an app")
        check(read(1, #"{"own":true,"token":"a.b-c_d"}"#) == .own("a.b-c_d"), "the own player")
        check(read(2, #"{"kind":"album","id":"12","start":"13"}"#) == .list(kind: "album", id: "12", start: "13"), "an album")
        check(read(2, #"{"songs":["1","2"]}"#) == .songs(["1", "2"], start: nil) && read(2, #"{"songs":["1","2"],"start":"2"}"#) == .songs(["1", "2"], start: "2"), "songs")
        check(read(3, #"{"do":"next"}"#) == .act("next") && read(3, #"{"seek":1500}"#) == .seek(1500) && read(4, #"{"delay":400}"#) == .heard, "steering")
        check((try? SoundWire.message(9, Data([1, 2]))) == .some(nil), "an unknown type is skipped")
        for (type, bad) in [(1, "no"), (1, "[]"), (1, "{}"), (1, #"{"app":"../x"}"#), (1, #"{"app":""}"#), (1, #"{"own":true}"#), (1, #"{"own":true,"token":"a\nb"}"#),
                            (2, #"{"kind":"video","id":"1"}"#), (2, #"{"kind":"song"}"#), (2, #"{"songs":[]}"#), (2, #"{"songs":[1]}"#), (2, #"{"kind":"song","id":"1/2"}"#),
                            (3, #"{"do":"quit"}"#), (3, #"{"seek":-1}"#), (3, "{}"), (4, "{}")] as [(UInt8, String)] {
            check(throwing(type, bad), "refused: " + bad)
        }
        check(SoundWire.format(rate: 44100, channels: 2) == Data([129, 0, 0, 0, 6, 0, 0, 0xAC, 0x44, 2, 3]), "the format's bytes")
        check(SoundWire.sound(first: 258, Data([7, 8, 9])) == Data([130, 0, 0, 0, 11, 0, 0, 0, 0, 0, 0, 1, 2, 7, 8, 9]), "the sound's bytes")
    }

    static func messagesAreCutFromTheBytes() {
        var frames = MacShareFrames(largest: SoundWire.largest), got: [String] = []
        for byte in SoundWire.framed(1, json("ab")) + SoundWire.framed(200, Data()) + SoundWire.framed(4, json("c")) {
            frames.feed(Data([byte]))
            while let (type, payload) = try? frames.next() { got.append(String(type) + String(decoding: payload, as: UTF8.self)) }
        }
        check(got == ["1ab", "200", "4c"], "byte by byte")
        frames.feed(SoundWire.framed(1, Data(count: SoundWire.largest)))
        check((try? frames.next())??.1.count == SoundWire.largest, "64 KB fit")
        frames.feed(Data([1, 0, 1, 0, 1]))
        do { _ = try frames.next(); check(false, "one byte more does not") } catch {}
    }

    // MARK: The ring

    /// The check's own sound: every frame says which it is, over the whole range of 24 bits.
    static func sample(_ frame: Int, _ channel: Int) -> Int32 { Int32((frame &* (channel == 0 ? 7919 : 104_729)) & 0xFFFFFF) - 8_388_608 }

    /// As the system calls: `frames` frames that begin with frame `first` of the sound, at sample time `at`.
    static func play(_ ring: UnsafeMutablePointer<SoundRing>, _ first: Int, _ frames: Int, at: Double? = nil, host: Double? = nil, channels: Int = 2, silent: Bool = false) {
        var data = [Float](repeating: 0, count: frames * channels)
        if !silent { for i in 0..<frames { for c in 0..<channels { data[i * channels + c] = Float(sample(first + i, c)) / 8_388_608 } } }
        var time = AudioTimeStamp()
        time.mSampleTime = at ?? Double(first)
        time.mHostTime = UInt64((host ?? time.mSampleTime) * ring.pointee.ticks)
        data.withUnsafeMutableBytes { raw in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: UInt32(channels), mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
            var now = time, later = time, out = AudioBufferList()
            _ = sound_ring_proc(0, &now, &list, &time, &out, &later, ring)
        }
    }

    static func exact(_ pcm: Data, _ first: Int, silent: Bool = false) -> Bool {
        let b = [UInt8](pcm)
        for i in 0..<b.count / 6 {
            for c in 0..<2 {
                let at = (i * 2 + c) * 3
                if (Int32(b[at]) | Int32(b[at + 1]) << 8 | Int32(Int8(bitPattern: b[at + 2])) << 16) != (silent ? 0 : sample(first + i, c)) { return false }
            }
        }
        return true
    }

    static func theRingKeepsEverySample() {
        let tap = SoundTap(rate: 48000, channels: 2, next: 0, device: "", follows: { _ in true }, open: { _ in {} })!
        var at = 0, heard = 0
        for n in [480, 512, 32, 4096, 1, 700] {
            play(tap.ring, at, n)
            at += n
            while let piece = tap.take() { check(Int(piece.first) == heard && piece.loud && exact(piece.pcm, heard), "sample for sample"); heard += piece.pcm.count / 6 }
        }
        check(heard == at && tap.next == UInt64(at) && tap.runs, "all of it, numbered on")
        play(tap.ring, at + 100, 480)
        let after = tap.take()
        check(after.map { Int($0.first) } == at + 100 && exact(after!.pcm, at + 100), "sound the system skipped is a hole")
        at += 580
        play(tap.ring, at, 480, at: 5)
        check(tap.take().map { Int($0.first) } == at, "a clock that begins again makes none")
        at += 480
        play(tap.ring, 0, 480, at: 485, silent: true)
        check(tap.take()?.loud == false, "silence is not loud")
        at += 480
        play(tap.ring, 0, 480, at: 200_965, host: 965, silent: true)
        check(tap.take().map { Int($0.first) } == at, "a sample clock that jumps while no time passes makes none")
        at += 480
        play(tap.ring, 0, 480, at: 201_445, channels: 1)
        check(tap.take() == nil, "another shape is not read")
        var time = 201_445.0
        for _ in 0..<300 { play(tap.ring, 0, 480, at: time, silent: true); time += 480 } // 3 s nobody reads
        var kept = 0, next = at
        while let piece = tap.take() { check(Int(piece.first) == next, "the oldest stay"); kept += piece.pcm.count / 6; next = at + kept }
        check(kept <= 96000 && kept > 80000 && Int(tap.next) == at + 144_000, "at most two seconds are held, and the rest is counted")
        let wide = SoundTap(rate: 48000, channels: 6, next: 9, device: "", follows: { _ in true }, open: { _ in {} })!
        play(wide.ring, 9, 100, channels: 6)
        check(wide.channels == 2 && wide.take().map { $0.first == 9 && exact($0.pcm, 9) } == true, "the first two of six channels")
        var undone = 0
        do { _ = SoundTap(rate: 48000, channels: 2, next: 0, device: "", follows: { _ in true }, open: { _ in { undone += 1 } }) }
        check(undone == 1 && SoundTap(rate: 48000, channels: 2, next: 0, device: "", follows: { _ in true }, open: { _ in nil }) == nil, "undone once; none without a device")
    }

    // MARK: Apps

    static func app(_ name: String, category: String?, sign: Bool = true) -> URL {
        let at = scratch.appendingPathComponent(name + ".app"), inside = at.appendingPathComponent("Contents/MacOS")
        try? FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        var info: [String: Any] = ["CFBundleIdentifier": "org.example." + name, "CFBundleExecutable": "main", "CFBundlePackageType": "APPL"]
        info["LSApplicationCategoryType"] = category
        check((info as NSDictionary).write(to: at.appendingPathComponent("Contents/Info.plist"), atomically: true), "an app is written")
        try? FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: inside.appendingPathComponent("main").path)
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        tool.arguments = sign ? ["-f", "-s", "-", at.path] : ["--remove-signature", at.path]
        tool.standardError = FileHandle.nullDevice
        try? tool.run()
        tool.waitUntilExit()
        check(tool.terminationStatus == 0, "codesign")
        return at
    }

    static func onlySignedMusicAppsAreHeard() {
        let music = "public.app-category.music"
        let good = app("good", category: music)
        check(SoundSystem.music(good), "a signed music app")
        check(!SoundSystem.music(app("game", category: "public.app-category.games")) && !SoundSystem.music(app("none", category: nil)), "another category, or none")
        check(!SoundSystem.music(app("bare", category: music, sign: false)), "no signature")
        let info = good.appendingPathComponent("Contents/Info.plist"), more = NSMutableDictionary(contentsOf: info)!
        more["Changed"] = true
        more.write(to: info, atomically: true)
        check(!SoundSystem.music(good), "a signature that no longer holds")
        check(SoundSystem.find("org.example.not-installed-anywhere") == nil, "an app that is not there")
    }

    // MARK: The route

    /// A TV on a plain socket.
    final class Tv {
        let fd: Int32
        var buffer = Data()

        init(_ port: UInt16) {
            fd = socket(AF_INET, SOCK_STREAM, 0)
            var at = sockaddr_in()
            at.sin_family = sa_family_t(AF_INET); at.sin_port = port.bigEndian; at.sin_addr.s_addr = inet_addr("127.0.0.1")
            var patience = timeval(tv_sec: 5, tv_usec: 0), one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
            let ok = withUnsafePointer(to: &at) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            check(ok == 0, "the TV reaches the server")
        }
        func say(_ data: Data) { data.withUnsafeBytes { raw in _ = write(fd, raw.baseAddress!, raw.count) } }
        func say(_ type: UInt8, _ s: String) { say(SoundWire.framed(type, json(s))) }
        func more() -> Bool {
            var chunk = [UInt8](repeating: 0, count: 1 << 16)
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 { buffer.append(contentsOf: chunk[0..<n]) }
            return n > 0
        }
        func head() -> String {
            while buffer.range(of: Data("\r\n\r\n".utf8)) == nil { if !more() { return "" } }
            let end = buffer.range(of: Data("\r\n\r\n".utf8))!.upperBound
            defer { buffer = Data(buffer[end...]) }
            return String(decoding: buffer[..<end], as: UTF8.self)
        }
        func message() -> (UInt8, Data)? {
            while buffer.count < 5 { if !more() { return nil } }
            let n = buffer[1..<5].reduce(0) { $0 << 8 | Int($1) }
            while buffer.count < 5 + n { if !more() { return nil } }
            defer { buffer = Data(buffer[(5 + n)...]) }
            return (buffer[0], Data(buffer[5..<5 + n]))
        }
        /// The next message of this type; the others wait for their turn.
        var passed: [(UInt8, Data)] = []
        func next(_ type: UInt8) -> Data? {
            if let i = passed.firstIndex(where: { $0.0 == type }) { return passed.remove(at: i).1 }
            while let (t, p) = message() { if t == type { return p }; passed.append((t, p)) }
            return nil
        }
        func why() -> String? { next(132).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: String] }?["why"] }
        func state() -> [String: Any]? { next(131).flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } }
        func ends() -> Bool { while more() {}; return errno != EAGAIN }
        func hangUp() { close(fd) }
    }

    /// The Mac of these checks. Its tap is played by `play`.
    final class World {
        let lock = NSLock()
        var ids: [AudioObjectID] = [], device = ("one", 48000.0), alive = false, opened = 0, follows: [[AudioObjectID]] = [], rings: [UnsafeMutablePointer<SoundRing>] = []
        var taps = 0, holds: [Bool] = [], why: String?, changed: () -> Void = {}, queue: DispatchQueue?, refuseTap = false, taken = false
        var player: SoundPlayer?
        func with<T>(_ run: (World) -> T) -> T { lock.withLock { run(self) } }

        func sound(silence: Double = 0.4, longest: Double = 60) -> MacSound {
            var w = SoundWorld()
            w.find = { $0 == "org.example.tunes" ? URL(fileURLWithPath: "/nowhere/tunes.app") : nil }
            w.taken = { self.with { $0.taken } }
            w.open = { _ in self.with { $0.opened += 1; $0.alive = true } }
            w.alive = { _ in self.with { $0.alive } }
            w.processes = { _ in self.with { $0.ids } }
            w.device = { self.with { $0.device } }
            w.tap = { ids, next in
                let (device, no) = self.with { $0.follows.append(ids); return ($0.device, $0.refuseTap) }
                return no ? nil : SoundTap(rate: device.1, channels: 2, next: next, device: device.0, follows: { ids in self.with { $0.follows.append(ids) }; return true }) { ring in
                    self.with { $0.taps += 1; $0.rings.append(ring) }
                    return { self.with { $0.taps -= 1; $0.rings.removeAll { $0 == ring } } }
                }
            }
            w.watch = { queue, changed in self.with { $0.changed = changed; $0.queue = queue }; return AnyCancellable { self.with { $0.changed = {} } } }
            w.player = { self.player! }
            return MacSound(refusal: { self.with { $0.why } }, awake: { on in self.with { $0.holds.append(on) } }, world: w, silence: silence, longest: longest)
        }
        func change(_ what: (World) -> Void) { with(what); let (q, run) = with { ($0.queue!, $0.changed) }; q.sync(execute: run) }
        /// As from the audio thread; the ring cannot go away under it.
        func plays(_ first: Int, _ frames: Int, silent: Bool = false) { with { w in w.rings.last.map { MacSoundCheck.play($0, first, frames, silent: silent) } } }
        var balanced: Bool { with { w in w.holds.last != true && w.holds.filter { $0 }.count == w.holds.filter { !$0 }.count } }
    }

    static func until(_ seconds: Double, _ done: () -> Bool) -> Bool {
        let end = Date() + seconds
        while !done() { if Date() > end { return false }; usleep(5000) }
        return true
    }

    static func serve(_ sound: MacSound?) -> (MacShareServer, UInt16) {
        let server = MacShareServer(root: scratch, key: key, advertise: false, awake: { _ in })
        server.sound = sound
        let up = DispatchSemaphore(value: 0)
        var port: UInt16 = 0
        server.ready = { p, _ in port = p; up.signal() }
        do { try server.start() } catch { check(false, "the listener starts") }
        check(up.wait(timeout: .now() + 5) == .success && port > 0, "the listener comes up")
        return (server, port)
    }

    static func ask(_ port: UInt16, key: String? = MacSoundCheck.key, offer: String? = "v=1", method: String = "GET", upgrade: String? = "dobby-sound") -> Tv {
        let tv = Tv(port)
        var lines = [method + " /v1/sound HTTP/1.1", "Host: x"]
        if let key { lines.append("X-Dobby-Share: " + key) }
        if let upgrade { lines += ["Connection: Upgrade", "Upgrade: " + upgrade] }
        if let offer { lines.append("X-Sound: " + offer) }
        tv.say(Data((lines + ["", ""]).joined(separator: "\r\n").utf8))
        return tv
    }

    static func refusals() {
        let world = World(), sound = world.sound()
        let (server, port) = serve(sound)
        func status(_ tv: Tv) -> String { let h = tv.head(); _ = tv.ends(); tv.hangUp(); return String(h.dropFirst(9).prefix(3)) + String(decoding: tv.buffer, as: UTF8.self) }
        check(status(ask(port, key: nil)) == "401" && status(ask(port, key: String(repeating: "c", count: 64))) == "401", "no key, a wrong key")
        check(status(ask(port, offer: nil)) == "400" && status(ask(port, upgrade: nil)) == "400" && status(ask(port, upgrade: "dobby-visuals")) == "400", "a malformed request")
        check(status(ask(port, method: "HEAD")) == "404", "HEAD has nothing here")
        check(status(ask(port, offer: "v=2")) == "409{\"why\":\"cannot\"}", "another version")
        for reason in ["off", "battery"] { world.with { $0.why = reason }; check(status(ask(port)) == "409{\"why\":\"" + reason + "\"}", reason) }
        check(!sound.busy && world.with { $0.follows.isEmpty && $0.holds.isEmpty }, "nothing was begun")
        server.stop()
        let (bare, port2) = serve(nil)
        check(status(ask(port2)) == "404", "a server without sound")
        bare.stop()
    }

    static func anAppIsHeardAndStaysSilentHere() {
        let world = World(), sound = world.sound(longest: 1.5)
        let (server, port) = serve(sound)
        func begin() -> Tv {
            let tv = ask(port)
            check(tv.head().contains("\r\nX-Sound: v=1;name="), "the 101 names the Mac")
            tv.say(1, #"{"app":"org.example.tunes"}"#)
            check(tv.next(129) == Data(SoundWire.format(rate: UInt32(world.with { $0.device.1 }), channels: 2)[5...]), "the format comes first")
            return tv
        }
        let tv = begin()
        check(world.with { $0.opened } == 1, "a closed app is started")
        world.change { $0.ids = [7] }
        check(world.with { $0.follows } == [[], [7]] && world.with { $0.taps } == 1, "its process is followed by the same tap")
        let second = ask(port)
        check(second.head().contains(" 409 ") && String(decoding: second.buffer, as: UTF8.self) == "{\"why\":\"busy\"}", "a second TV is told busy")
        second.hangUp()
        var heard = 0
        for i in 0..<20 { world.plays(i * 480, 480); usleep(5000) }
        while heard < 9600 {
            guard let p = tv.next(130) else { check(false, "the sound comes"); return }
            check(p[0..<8].reduce(0) { $0 << 8 | Int($1) } == heard && exact(Data(p[8...]), heard), "numbered on, sample for sample")
            heard += (p.count - 8) / 6
        }
        world.plays(9600, 480)
        world.plays(10080, 480, silent: true)
        let playing = tv.state()
        check(playing?["playing"] as? Bool == true && playing?["changed"] as? Bool == true && playing?.count == 2, "a hint that it plays")
        check(tv.state()?["playing"] as? Bool == false, "and that it stopped")
        check(world.balanced, "awake with sound only")

        world.change { $0.device = ("two", 44100) }
        check(tv.next(129) == Data([0, 0, 0xAC, 0x44, 2, 3]) && until(1) { world.with { $0.taps } == 1 }, "another device: its format, and the old tap is gone")
        world.plays(10560, 441)
        // the callback rested meanwhile: silence came in its place, and no sound is left out for it
        var silence = 0, came = false
        while !came, let p = tv.next(130) {
            check(p[0..<8].reduce(0) { $0 << 8 | Int($1) } == heard, "the numbers go on")
            let n = (p.count - 8) / 6, pcm = Data(p[8...])
            if exact(pcm, 0, silent: true) { silence += n } else if !exact(pcm.prefix(480 * 6), 9600) { came = exact(pcm, 10560) && n == 441; check(came, "sound after silence is whole") }
            heard += n
        }
        check(came && silence > 9600, "silence without a break")
        usleep(1_000_000)
        tv.say(4, #"{"delay":400}"#)
        var before = Date(), longest = 0.0, more = 0
        while more < 66150, let p = tv.next(130) { more += (p.count - 8) / 6; longest = max(longest, Date().timeIntervalSince(before)); before = Date() }
        check(more >= 66150 && longest < 0.5, "a paused Mac is not a lost one")

        // the TV is lost while the app plays
        tv.hangUp()
        check(until(1) { !sound.busy } && world.balanced, "freed within 1 s")
        var at = 11001
        for _ in 0..<15 { world.plays(at, 441); at += 441; usleep(50_000) }
        check(sound.mutes && world.with { $0.taps } == 1, "an app that plays on stays silent here")
        check(until(1) { !sound.mutes } && world.with { $0.taps } == 0, "until it was silent for a while")

        let again = begin()
        again.hangUp()
        check(until(1) { sound.mutes }, "kept again")
        let third = begin()
        check(!sound.mutes && world.with { $0.taps } == 1, "the next session takes it over")
        world.with { $0.device = ("two", 48000) }
        third.hangUp()
        check(until(1) { !sound.busy }, "freed")
        at = 0
        let began = Date()
        while sound.mutes, Date().timeIntervalSince(began) < 5 { world.plays(at, 441); at += 441; usleep(20_000) }
        check((1.2...2.5).contains(Date().timeIntervalSince(began)), "one that never stops is let go after the longest time")

        let off = begin()
        world.with { $0.why = "off" }
        for _ in 0..<6 where sound.busy { off.say(4, #"{"delay":400}"#); usleep(500_000) }
        check(off.ends() && !sound.busy, "the switch ends it")
        off.hangUp()
        world.with { $0.why = nil }
        let quiet = begin()
        check(quiet.ends(), "a TV without a byte for 3 s is let go")
        quiet.hangUp()
        let twice = begin()
        twice.say(1, #"{"app":"org.example.tunes"}"#)
        check(twice.ends(), "one source for a connection")
        twice.hangUp()
        let last = begin()
        server.stop()
        check(last.ends() && until(1) { !sound.busy }, "the server's stop ends it")
        last.hangUp()
        check(until(2) { world.with { $0.taps } == 0 }, "no tap stays")
        check(world.balanced, "every awake hold is given back")
    }

    static func problemsAreTold() {
        let world = World(), sound = world.sound()
        let (server, port) = serve(sound)
        func begin(_ app: String) -> Tv { let tv = ask(port); check(tv.head().contains(" 101 "), "begins"); tv.say(1, "{\"app\":\"" + app + "\"}"); return tv }
        let wrong = begin("org.example.game")
        check(wrong.why() == "cannot" && world.with { $0.opened == 0 && $0.taps == 0 }, "an app that is no music app is neither started nor heard")
        wrong.hangUp()
        check(until(1) { !sound.busy }, "freed")
        let still = begin("org.example.tunes") // the callback never runs
        for _ in 0..<5 { usleep(700_000); still.say(4, #"{"delay":0}"#) }
        check(still.why() == "permission", "no callback: the system has not allowed it")
        world.with { $0.alive = false }
        still.say(4, #"{"delay":0}"#)
        check(still.why() == "closed", "the app was closed")
        world.change { $0.refuseTap = true; $0.device = ("two", 48000) }
        check(still.why() == "lost", "no tap at the next device")
        still.hangUp()
        check(until(1) { !sound.busy }, "freed")
        let none = begin("org.example.tunes")
        check(none.why() == "permission", "no tap at all")
        none.hangUp()
        server.stop()
    }

    static func anAppThatIsTakenIsLeftAlone() {
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let file = scratch.appendingPathComponent("taken.json").path
        func says(_ s: String) -> Bool { try? s.write(toFile: file, atomically: true, encoding: .utf8); return SoundSystem.taken(file) }
        let (other, port) = serve(nil)
        check(!SoundSystem.taken(nil) && !SoundSystem.taken(file), "no preference, no file")
        check(says("{\"port\":" + String(port) + "}"), "somebody answers at the port")
        for bad in ["", "no", "[]", "{}", #"{"port":"x"}"#, #"{"port":0}"#, #"{"port":70000}"#] { check(!says(bad), "a broken file: " + bad) }
        other.stop()
        check(until(2) { !says("{\"port\":" + String(port) + "}") }, "a file left behind does not count")

        let world = World(), sound = world.sound(silence: 30)
        let (server, port2) = serve(sound)
        func begin() -> Tv { let tv = ask(port2); check(tv.head().contains(" 101 "), "begins"); tv.say(1, #"{"app":"org.example.tunes"}"#); return tv }
        world.with { $0.taken = true }
        let tv = begin()
        check(tv.why() == "taken" && tv.ends() && until(1) { !sound.busy }, "told, and over")
        check(world.with { $0.opened == 0 && $0.follows.isEmpty }, "neither started nor heard")
        tv.hangUp()
        world.with { $0.taken = false }
        let later = begin()
        check(later.next(129) != nil, "free again")
        world.with { $0.taken = true }
        for i in 0..<70 { world.plays(i * 4800, 4800); usleep(100_000); if i % 10 == 0 { later.say(4, #"{"delay":400}"#) } }
        check(sound.busy, "not in the middle of a song")
        for _ in 0..<13 where sound.busy { later.say(4, #"{"delay":400}"#); usleep(500_000) }
        check(later.why() == "taken" && later.ends() && !sound.mutes && world.with { $0.taps } == 0, "but when it is paused, and nothing holds the app")
        later.hangUp()
        server.stop()
    }

    static func aSlowTVGetsAHole() {
        let world = World(), sound = world.sound()
        let (server, port) = serve(sound)
        let tv = ask(port)
        check(tv.head().contains(" 101 "), "begins")
        tv.say(1, #"{"app":"org.example.tunes"}"#)
        check(tv.next(129) != nil, "a format")
        for i in 0..<40 { world.plays(i * 48000, 48000); usleep(40_000) } // 40 s of sound, 11 MB, nobody reads
        var next = 0, holes = 0, got = 0
        world.plays(40 * 48000, 480)
        while next < 40 * 48000 + 480 {
            guard let p = tv.next(130) else { break }
            let first = p[0..<8].reduce(0) { $0 << 8 | Int($1) }
            if first != next { holes += 1 }
            check(first >= next && (exact(Data(p[8...]), first) || exact(Data(p[8...]), 0, silent: true)), "what comes is right, and where the number says")
            got += (p.count - 8) / 6
            next = first + (p.count - 8) / 6
        }
        check(holes > 0 && got < 30 * 48000, "what the TV did not take is left out")
        tv.hangUp()
        server.stop()
    }

    final class Fake: SoundPlayer {
        let world: World
        var token = "", taken: [SoundWire.Message] = [], ended = 0, early = false, tell: (SoundSaid) -> Void = { _ in }
        init(_ world: World) { self.world = world }
        func begin(_ token: String, _ tell: @escaping (SoundSaid) -> Void) { early = world.with { $0.taps } == 0; self.tell = tell; self.token = token }
        func take(_ message: SoundWire.Message) { taken.append(message) }
        func end() { ended += 1 }
    }

    static func theOwnPlayer() {
        let world = World(), sound = world.sound(), player = Fake(world)
        world.player = player
        let (server, port) = serve(sound)
        let tv = ask(port)
        check(tv.head().contains(" 101 "), "begins")
        tv.say(1, #"{"own":true,"token":"made.up.token"}"#)
        tv.say(2, #"{"songs":["1","2"]}"#)
        tv.say(3, #"{"do":"pause"}"#)
        check(tv.next(129) != nil && until(1) { player.token == "made.up.token" && player.taken.count == 2 } && !player.early, "the tap is there before the player begins")
        check(player.taken == [.songs(["1", "2"], start: nil), .act("pause")], "it is steered")
        world.plays(0, 480)
        var s = SoundState()
        s.playing = true; s.id = "2"; s.position = 1200; s.duration = 200_000; s.title = "Paper Boats"; s.artist = "Nobody"; s.album = "Harbour"; s.index = 1; s.count = 2
        player.tell(.state(s))
        let got = tv.state()
        check(got.map { $0 as NSDictionary } == ["playing": true, "id": "2", "position": 1200, "duration": 200_000, "title": "Paper Boats", "artist": "Nobody", "album": "Harbour",
                                                  "index": 1, "count": 2, "frame": 480, "variant": "unknown"] as NSDictionary, "its state, with the frame it belongs to")
        player.tell(.problem("login"))
        player.tell(.problem("login"))
        player.tell(.problem("missing"))
        check(tv.why() == "login" && tv.why() == "missing", "each problem once")
        tv.hangUp()
        check(until(1) { !sound.busy } && player.ended == 1, "the end stops it")
        server.stop()
    }
}
