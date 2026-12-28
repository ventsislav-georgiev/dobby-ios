import CoreGraphics
import Foundation
import ImageIO
import Network
import UniformTypeIdentifiers

/// #1099 music visuals drawn by the Mac: the words of the contract (the offer, the framing, hostile sizes and names,
/// the bitrate rule), then the real route on loopback with the real drawer and a small effect written here: 401, 404,
/// 400, 409, the pictures, an effect that does not load, a key on request, busy, and an end that frees everything.
/// Fake values only: a key of 64 'b'.
@main
enum MacVisualsCheck {
    static func main() {
        let checks: [(String, () -> Void)] = [
            ("theOfferIsReadAndBroughtDown", theOfferIsReadAndBroughtDown),
            ("messagesAreCutFromTheBytes", messagesAreCutFromTheBytes),
            ("badSizesEndTheConnection", badSizesEndTheConnection),
            ("wordsAreOneLineOfText", wordsAreOneLineOfText),
            ("texturesHavePlainNames", texturesHavePlainNames),
            ("theBitrateFollowsTheWay", theBitrateFollowsTheWay),
            ("refusals", refusals),
            ("aSessionDrawsAndFreesEverything", aSessionDrawsAndFreesEverything),
        ]
        let only = Set(CommandLine.arguments.dropFirst())
        for (name, run) in checks where only.isEmpty || only.contains(name) {
            running = name
            run()
        }
        try? FileManager.default.removeItem(at: scratch)
        print("MacVisualsCheck: all checks passed")
    }

    static var running = ""
    static func check(_ condition: Bool, _ what: String) {
        if !condition {
            FileHandle.standardError.write(Data(("FAIL [" + running + "]: " + what + " (#1099)\n").utf8))
            exit(1)
        }
    }

    static let key = String(repeating: "b", count: 64)
    static let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("mac-visuals-check-" + UUID().uuidString)
    static let textures = scratch.appendingPathComponent("textures", isDirectory: true)

    // MARK: Words

    static func be(_ v: Int) -> Data { Data([UInt8(v >> 24 & 255), UInt8(v >> 16 & 255), UInt8(v >> 8 & 255), UInt8(v & 255)]) }
    static func framed(_ type: UInt8, _ payload: Data) -> Data { Data([type]) + be(payload.count) + payload }
    static func levels(_ seq: Int, _ byte: UInt8 = 150) -> Data { framed(3, be(seq) + Data(count: 8) + Data(repeating: byte, count: 32)) }
    static func effect(_ id: Int, _ text: String, blend: Float = 0) -> Data { framed(2, be(id) + be(Int(blend.bitPattern)) + Data(text.utf8)) }
    static func texture(_ name: String, _ bytes: Data) -> Data { framed(1, Data([UInt8(name.utf8.count)]) + Data(name.utf8) + bytes) }

    static func theOfferIsReadAndBroughtDown() {
        func offer(_ s: String?) -> VisualsWire.Offer? { if case .offer(let o) = VisualsWire.asked(s) { return o } else { return nil } }
        let full = offer("v=1;w=2560;h=1440;fps=60;codecs=hevc,h264")
        check(full == VisualsWire.Offer(width: 2560, height: 1440, fps: 60, codecs: ["hevc", "h264"]), "the contract's own offer")
        check(full?.answer("hevc") == "v=1;w=2560;h=1440;fps=60;codec=hevc;words=1", "the answer's words")
        check(offer("v=1;w=3840;h=2160;fps=120;codecs=h264") == VisualsWire.Offer(width: 2560, height: 1440, fps: 60, codecs: ["h264"]), "4K is brought down to 1440")
        check(offer("v=1;w=1920;h=1080;fps=50;codecs=vp9,hevc") == VisualsWire.Offer(width: 1920, height: 1080, fps: 50, codecs: ["hevc"]), "a smaller TV gets its size")
        check(VisualsWire.asked("v=2;w=1920") == .otherVersion, "another version")
        for bad in [nil, "", "v=1", "v=1;w=2560;h=1440;fps=60", "v=1;w=2560;h=1440;fps=60;codecs=vp9", "v=1;w=0;h=1440;fps=60;codecs=hevc",
                    "v=1;w=99999999999999999999;h=1440;fps=60;codecs=hevc", "v=1;w=-2560;h=1440;fps=60;codecs=hevc", "v=1;w=2560;h=1440;fps=0;codecs=hevc", "nonsense"] {
            check(VisualsWire.asked(bad) == .malformed, "malformed: " + (bad ?? "nil"))
        }
    }

    static func messagesAreCutFromTheBytes() {
        let bytes = texture("a.png", Data([9, 8])) + effect(7, "text", blend: 1.5) + framed(77, Data(count: 3)) + levels(3) + framed(4, Data()) + framed(5, Data([1, 2])) + framed(6, Data([200]))
        let want: [VisualsWire.Message] = [.texture("a.png", Data([9, 8])), .effect(7, 1.5, Data("text".utf8)), .levels(3, Data(repeating: 150, count: 32)), .key, .late(258), .pulse(200)]
        for step in [1, 7, bytes.count] {
            var reader = VisualsWire.Reader(), got: [VisualsWire.Message] = [], at = 0
            while at < bytes.count {
                reader.feed(bytes[at..<min(at + step, bytes.count)])
                at += step
                while let m = try? reader.next() { got.append(m) }
            }
            check(got == want, "every message, the unknown one skipped, in steps of " + String(step))
        }
        let picture = VisualsWire.picture(seq: 258, effect: 5, key: true, settings: Data([1, 2, 3]), data: Data([4, 5]))
        check(picture == Data([129, 0, 0, 0, 16, 0, 0, 1, 2, 0, 0, 0, 5, 1, 0, 3, 1, 2, 3, 4, 5]), "the picture's bytes")
        check(VisualsWire.effect(6, ok: false) == Data([130, 0, 0, 0, 5, 0, 0, 0, 6, 0]), "the effect's answer")
    }

    static func badSizesEndTheConnection() {
        func throwsOn(_ bytes: Data) -> Bool { var r = VisualsWire.Reader(); r.feed(bytes); do { _ = try r.next(); return false } catch { return true } }
        check(throwsOn(Data([3]) + be(8 << 20 + 1)), "a payload over 8 MB is refused before it is there")
        check(throwsOn(Data([99, 255, 255, 255, 255])), "an unknown type over 8 MB too")
        check(!throwsOn(Data([1]) + be(8 << 20)), "8 MB is taken")
        for (what, bad) in [("levels one byte short", framed(3, Data(count: 43))), ("levels one byte long", framed(3, Data(count: 45))), ("late of one byte", framed(5, Data([1]))), ("a pulse of two bytes", framed(6, Data([1, 2]))),
                            ("an effect without text", framed(2, Data(count: 8))), ("a blend that is no number", effect(1, "x", blend: .nan)), ("a blend below nothing", effect(1, "x", blend: -1)),
                            ("a blend without end", effect(1, "x", blend: .infinity)), ("an effect over 1 MB", framed(2, Data(count: 8 + 1 << 20 + 1))), ("an empty texture", framed(1, Data())),
                            ("a name longer than its message", framed(1, Data([200, 65, 66]))), ("a name of nothing", framed(1, Data([0, 65]))), ("a name that is no text", framed(1, Data([2, 0xff, 0xfe, 1])))] {
            check(throwsOn(bad), what)
        }
    }

    /// #1109: what is no line of text is left out and the message behind it is still read.
    static func wordsAreOneLineOfText() {
        func read(_ payload: Data) -> [VisualsWire.Message] {
            var r = VisualsWire.Reader(), got: [VisualsWire.Message] = []
            r.feed(framed(7, payload) + framed(4, Data()))
            while let m = try? r.next() { got.append(m) }
            return got
        }
        func words(_ s: String) -> [VisualsWire.Message] { read(Data(s.utf8)) }
        check(words("Една réka of 纸 boats") == [.words("Една réka of 纸 boats"), .key], "a line as it is")
        check(words("") == [.words(""), .key] && words(" \t ") == [.words(""), .key], "nothing, or only spaces: none")
        check(words("pa\u{0}per\u{7f} b\u{1b}oats") == [.words("paper boats"), .key], "control characters are dropped")
        check(words(String(repeating: "é", count: 250)) == [.words(String(repeating: "é", count: 250)), .key], "500 bytes are taken")
        for (what, bad) in [("501 bytes", Data(repeating: 65, count: 501)), ("no UTF-8", Data([65, 0xff, 0xfe])), ("cut in a letter", Data([65, 0xc3])),
                            ("two lines", Data("a\nb".utf8)), ("two lines of another kind", Data("a\u{2028}b".utf8)), ("a line with its end", Data("a\r\n".utf8))] {
            check(read(bad) == [.key], "left out, and the connection goes on: " + what)
        }
    }

    static func texturesHavePlainNames() {
        for good in ["a.jpg", "Two words (3).PNG", "x.y.tga"] { check(VisualsWire.plainName(good), "taken: " + good) }
        for bad in ["", ".jpg", "../a.jpg", "a/b.jpg", "/a.jpg", "..", "a\\b.jpg", "a:b.jpg", "a.milk", "a", "a\u{0}.jpg", "a\n.jpg", String(repeating: "a", count: 201) + ".jpg"] {
            check(!VisualsWire.plainName(bad), "refused: " + bad.debugDescription)
        }
    }

    static func theBitrateFollowsTheWay() {
        let most = 40_000_000
        check(VisualsWire.bitrate(most, p95: 100, leftOut: 0) == most, "never over 40")
        check(VisualsWire.bitrate(most, p95: 270, leftOut: 0) < most && VisualsWire.bitrate(most, p95: nil, leftOut: 3) < most, "late or left out: lower")
        check(VisualsWire.bitrate(20_000_000, p95: 200, leftOut: 0) > 20_000_000, "well again: higher")
        check(VisualsWire.bitrate(20_000_000, p95: nil, leftOut: 0) == 20_000_000 && VisualsWire.bitrate(20_000_000, p95: 250, leftOut: 0) == 20_000_000, "between, or no word: as it is")
        var now = most
        for _ in 0..<20 { now = VisualsWire.bitrate(now, p95: 999, leftOut: 9) }
        check(now == 16_000_000, "never under 16")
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
        func say(_ data: Data) { data.withUnsafeBytes { raw in var at = 0; while at < raw.count { let n = write(fd, raw.baseAddress! + at, raw.count - at); if n <= 0 { return }; at += n } } }
        /// false at the end of the connection, or after 5 s of silence.
        func more() -> Bool {
            var chunk = [UInt8](repeating: 0, count: 1 << 16)
            let n = read(fd, &chunk, chunk.count)
            if n > 0 { buffer.append(contentsOf: chunk[0..<n]) }
            return n > 0
        }
        func head() -> String {
            while buffer.range(of: Data("\r\n\r\n".utf8)) == nil { if !more() { return "" } }
            let end = buffer.range(of: Data("\r\n\r\n".utf8))!.upperBound
            let text = String(decoding: buffer[..<end], as: UTF8.self)
            buffer = Data(buffer[end...])
            return text
        }
        func message() -> (UInt8, Data)? {
            while buffer.count < 5 { if !more() { return nil } }
            let n = buffer[1..<5].reduce(0) { $0 << 8 | Int($1) }
            while buffer.count < 5 + n { if !more() { return nil } }
            let out = (buffer[0], Data(buffer[5..<5 + n]))
            buffer = Data(buffer[(5 + n)...])
            return out
        }
        /// Everything until the Mac closes; false when it did not within 5 s of silence.
        func ends() -> Bool { while more() {}; return errno != EAGAIN }
        func hangUp() { close(fd) }
    }

    static func ask(_ port: UInt16, key: String? = MacVisualsCheck.key, offer: String? = "v=1;w=1280;h=720;fps=60;codecs=hevc,h264", method: String = "GET", upgrade: Bool = true) -> Tv {
        let tv = Tv(port)
        var lines = [method + " /v1/visuals HTTP/1.1", "Host: x"]
        if let key { lines.append("X-Dobby-Share: " + key) }
        if upgrade { lines += ["Connection: Upgrade", "Upgrade: dobby-visuals"] }
        if let offer { lines.append("X-Visuals: " + offer) }
        tv.say(Data((lines + ["", ""]).joined(separator: "\r\n").utf8))
        return tv
    }

    static func serve(_ visuals: MacVisuals?) -> (MacShareServer, UInt16) {
        let server = MacShareServer(root: scratch, key: key, advertise: false, awake: { _ in })
        server.visuals = visuals
        let up = DispatchSemaphore(value: 0)
        var port: UInt16 = 0
        server.ready = { p, _ in port = p; up.signal() }
        do { try server.start() } catch { check(false, "the listener starts") }
        check(up.wait(timeout: .now() + 5) == .success && port > 0, "the listener comes up")
        return (server, port)
    }

    static func refusals() {
        var why: String?
        let visuals = MacVisuals(refusal: { why }, awake: { _ in check(false, "a refused TV starts nothing") }, folder: textures)
        let (server, port) = serve(visuals)
        func status(_ tv: Tv) -> String { let h = tv.head(); _ = tv.ends(); tv.hangUp(); return String(h.dropFirst(9).prefix(3)) + String(decoding: tv.buffer, as: UTF8.self) }
        check(status(ask(port, key: nil)) == "401" && status(ask(port, key: String(repeating: "c", count: 64))) == "401", "no key, a wrong key")
        check(status(ask(port, offer: nil)) == "400" && status(ask(port, offer: "v=1;w=1;h=1;fps=60;codecs=hevc")) == "400" && status(ask(port, upgrade: false)) == "400", "a malformed request")
        check(status(ask(port, method: "HEAD")) == "404", "HEAD has nothing here")
        check(status(ask(port, offer: "v=2")) == "409{\"why\":\"cannot\"}", "another version")
        for reason in ["off", "battery"] { why = reason; check(status(ask(port)) == "409{\"why\":\"" + reason + "\"}", reason) }
        check(!visuals.busy, "nothing was begun")
        server.stop()
        let (bare, port2) = serve(nil)
        check(status(ask(port2)) == "404", "a server without visuals")
        bare.stop()
    }

    // Written for this check: a colour that follows the bass, and a second one that uses a texture.
    static let small = "[preset00]\nfDecay=0.9\nper_frame_1=wave_r=0.5+0.5*bass;\nper_frame_2=ob_size=0.2; ob_a=1; ob_g=0.5+0.5*sin(time*7);\n"
    static let withTexture = "MILKDROP_PRESET_VERSION=201\nPSVERSION=2\nPSVERSION_WARP=2\nPSVERSION_COMP=2\n[preset00]\nfDecay=0.9\n"
        + "comp_1=`sampler sampler_spot;\ncomp_2=`shader_body\ncomp_3=`{\ncomp_4=`ret = tex2D(sampler_spot, uv).xyz;\ncomp_5=`}\n"
    static let broken = "nothing\n"

    static func png() -> Data {
        let c = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.setFillColor(red: 1, green: 1, blue: 1, alpha: 1); c.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let out = NSMutableData(), to = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(to, c.makeImage()!, nil); CGImageDestinationFinalize(to)
        return out as Data
    }

    static func threads() -> Int {
        var list: thread_act_array_t?, n: mach_msg_type_number_t = 0
        task_threads(mach_task_self_, &list, &n)
        return Int(n)
    }

    static func aSessionDrawsAndFreesEverything() {
        let lock = NSLock()
        var holds: [Bool] = [], why: String?
        let visuals = MacVisuals(refusal: { why }, awake: { on in lock.withLock { holds.append(on) } }, folder: textures)
        let (server, port) = serve(visuals)
        func files() -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: textures.path)) ?? []) }
        /// Freed within the contract's second.
        func freed(_ what: String) {
            let until = Date() + 1
            while visuals.busy, Date() < until { usleep(5000) }
            check(!visuals.busy && lock.withLock { holds.last } == false && !FileManager.default.fileExists(atPath: textures.path), what + ": everything is freed within 1 s")
        }
        /// Sends levels until a message for `done` comes; every picture on the way is checked.
        var seq = 0
        func until(_ tv: Tv, _ what: String, _ done: (UInt8, Data) -> Bool) {
            for _ in 0..<400 {
                seq += 1
                tv.say(levels(seq, UInt8(120 + seq % 60)))
                usleep(16000)
                while tv.buffer.count >= 5 || poll(tv) {
                    guard let (type, body) = tv.message() else { break }
                    if type == 129 {
                        let flags = body[8], settings = Int(body[9]) << 8 | Int(body[10])
                        check(settings > 0 ? flags == 1 : flags == 0, "only a key picture carries settings")
                        check(body.count > 11 + settings && body[11..<15] == Data([0, 0, 0, 1]), "the picture is Annex B")
                        check(body[0..<4].reduce(0) { $0 << 8 | Int($1) } <= seq, "it answers levels that were sent")
                    }
                    if done(type, body) { return }
                }
            }
            check(false, what)
        }
        func poll(_ tv: Tv) -> Bool { var p = pollfd(fd: tv.fd, events: Int16(POLLIN), revents: 0); return Darwin.poll(&p, 1, 0) == 1 }
        func shows(_ id: UInt8, key: Bool = false) -> (UInt8, Data) -> Bool { { $0 == 129 && $1[7] == id && (!key || $1[8] == 1) } }

        let tv = ask(port)
        let head = tv.head()
        check(head.hasPrefix("HTTP/1.1 101 ") && head.contains("\r\nUpgrade: dobby-visuals\r\n") && head.contains("\r\nX-Visuals: v=1;w=1280;h=720;fps=60;codec=hevc;words=1\r\n"), "the 101 says what will be sent")
        let second = ask(port)
        check(second.head().contains(" 409 ") && second.message() == nil && String(decoding: second.buffer, as: UTF8.self) == "{\"why\":\"busy\"}", "a second TV is told busy")
        second.hangUp()

        tv.say(texture("spot.png", png()) + texture("../out.png", png()) + texture("not.png", Data("no picture".utf8)))
        tv.say(effect(1, small))
        until(tv, "the first effect loads") { type, body in type == 130 && body == Data([0, 0, 0, 1, 1]) }
        check(files() == ["spot.png"] && !FileManager.default.fileExists(atPath: scratch.appendingPathComponent("out.png").path), "only the plain, real picture is kept")
        until(tv, "pictures begin with a key picture", shows(1, key: true))
        until(tv, "then small ones") { type, body in type == 129 && body[8] == 0 }
        tv.say(framed(4, Data()))
        until(tv, "a key picture on request", shows(1, key: true))
        tv.say(framed(7, Data("paper boats".utf8)))
        until(tv, "pictures go on with words", shows(1))
        tv.say(framed(7, Data([0xff])) + framed(7, Data("over the hill".utf8)) + framed(7, Data()))
        until(tv, "and without them again", shows(1))
        tv.say(effect(2, broken))
        until(tv, "an effect that does not load is told") { type, body in check(type != 129 || body[7] == 1, "the shown effect stays"); return type == 130 && body == Data([0, 0, 0, 2, 0]) }
        tv.say(effect(3, withTexture, blend: 0.3))
        until(tv, "the next effect with its texture, blended in", shows(3))
        tv.say(effect(4, small, blend: 30))
        until(tv, "a long blend begins", shows(4))
        tv.say(effect(5, small))
        until(tv, "and a newer effect does not wait for its end", shows(5))
        tv.hangUp()
        freed("the TV hangs up")

        let hostile = ask(port)
        check(hostile.head().contains(" 101 "), "free again")
        hostile.say(Data([1, 255, 255, 255, 255]))
        check(hostile.ends(), "a message over 8 MB ends the connection")
        hostile.hangUp()
        freed("a hostile message")

        let quiet = ask(port)
        check(quiet.head().contains(" 101 ") && quiet.ends(), "a silent TV is let go")
        quiet.hangUp()
        freed("silence")

        let unplugged = ask(port)
        check(unplugged.head().contains(" 101 "), "drawing on the mains")
        why = "battery"
        for _ in 0..<14 { unplugged.say(levels(1)); usleep(200_000) }
        check(!visuals.busy, "the Mac on its battery stops drawing")
        why = nil
        unplugged.hangUp()
        freed("battery")

        // ten short sessions leave no thread behind, and one stopped with the server frees too
        usleep(500_000)
        let before = threads()
        for i in 0..<10 {
            let one = i == 0 ? ask(port, offer: "v=1;w=1920;h=1080;fps=50;codecs=h264") : ask(port)
            let head = one.head()
            check(head.contains(" 101 ") && (i > 0 || head.contains("w=1920;h=1080;fps=50;codec=h264;words=1\r\n")), "session " + String(i))
            one.say(effect(1, small))
            until(one, "a picture in session " + String(i), shows(1))
            if i % 2 == 0 { one.hangUp(); freed("session " + String(i)) } else { visuals.stop(); check(one.ends(), "stop() ends the connection"); one.hangUp(); freed("stopped session") }
        }
        usleep(500_000)
        check(threads() <= before + 6, "no thread stays: " + String(before) + " before, " + String(threads()) + " after")
        check(lock.withLock { holds.filter { $0 }.count == holds.filter { !$0 }.count }, "every awake hold is given back")
        let last = ask(port)
        check(last.head().contains(" 101 "), "one more")
        server.stop()
        check(last.ends(), "the server's stop ends the session")
        last.hangUp()
        freed("the server stops")
    }
}
