import Foundation

// #1065: the rules of a dub play (Dobby/Playback/DubPlayback.swift) and its payload flag.
@main
enum DubPlaybackCheck {
    static func check(_ condition: Bool, _ what: String) {
        guard condition else {
            FileHandle.standardError.write(Data("FAIL: \(what) (#1065)\n".utf8))
            exit(1)
        }
    }

    static func main() {
        check(PlayNativePayload.decode(#"{"ref":"r","dub":true}"#)?.dub == true, "the payload's flag is read")
        check(PlayNativePayload.decode(#"{"ref":"r"}"#)?.dub == nil, "an older page's payload has none")

        func failed(_ at: Double, of duration: Double = 5400, error: Bool = false, next: Bool = false) -> Bool {
            DubPlayback.failed(error: error, next: next, position: at, duration: duration)
        }
        check(failed(5400, error: true) && failed(0, error: true), "an error is a failed end wherever it comes")
        check(failed(1200), "a stream that broke off without an error")
        check(!failed(5399.8) && !failed(5371), "the natural end")
        check(!failed(5000, next: true), "Next episode at the credits")
        check(!failed(1200, of: 0) && !failed(1200, of: .nan), "no known length, no early end")

        // Seconds until the play is given up, nil when it is not within ten minutes.
        func gaveUp(_ at: (Int) -> Double, paused: (Int) -> Bool = { _ in false }) -> Int? {
            var watch = DubPlayback()
            return (0..<600).first { watch.isStuck(at: at($0), paused: paused($0)) }
        }
        check(gaveUp { _ in 0 } == DubPlayback.stallLimit, "a play that never starts")
        check(gaveUp { Double(min($0, 100)) } == 100 + DubPlayback.stallLimit, "a play that stops")
        check(gaveUp { Double($0) } == nil, "a play that runs")
        check(gaveUp { Double($0 / 50) } == nil, "one that waits often and goes on")
        check(gaveUp({ _ in 7 }, paused: { _ in true }) == nil, "a pause")
        check(gaveUp({ _ in 7 }, paused: { (10..<200).contains($0) }) == 190 + DubPlayback.stallLimit, "a pause within a wait")

        for line in ["Failed to open segment of playlist 0: https://host.example.invalid/a/b.ts?token=invented", "Opening 'part-7.ts?token=invented'",
                     "keepalive request failed for 'a/b.ts'", "UserInfo={NSErrorFailingURLStringKey=x%3Ftoken}"] {
            check(!DubPlayback.safeLog(line).contains("token") && !DubPlayback.safeLog(line).contains("b.ts"), "an address stays out of the log")
        }
        check(DubPlayback.safeLog("playerStateDidChange - buffering") == "playerStateDidChange - buffering", "the other lines stay")
        print("PASS: a dub that breaks off, fails or stands still ends as failed, a pause and the credits do not, and no log line has its address (#1065)")
    }
}
