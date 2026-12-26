import Foundation

// #1064: the lane (Dobby/Web/OnDeviceLane.swift) with a stand-in for Python: the automatic search runs
// beside a full one, in its own cache file, answers only what plays now, and is empty when late.
// Run with CFFIXED_USER_HOME set to a scratch directory, so the cache is never the user's.
enum SettingsMirrorStore { static func load() -> Data? { nil } }

final class PythonRuntime {
    static let shared: PythonRuntime? = PythonRuntime()
    private let lock = NSLock()
    private var log: [[String: Any]] = []
    var answers: (_ params: [String: Any]) -> [[String]] = { _ in [] }
    var ready: Set<String> = []

    var searches: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return log }

    func call(_ function: String, _ json: String) -> String? {
        let params = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        var out: [String: Any] = [:]
        if function == "split" {
            out["cached"] = (params["hashes"] as! [String]).map(ready.contains)
        } else {
            lock.lock(); log.append(params); lock.unlock()
            out["streams"] = answers(params)
        }
        return String(decoding: try! JSONSerialization.data(withJSONObject: out), as: UTF8.self)
    }
}

/// #1065: a stand-in for Generated/DubAnswers.swift. Its settings file holds the answer's status.
struct DubAnswers {
    static var copy: URL?
    let status: Int
    init?(conf: URL, copy: URL) {
        guard let text = try? String(contentsOf: conf, encoding: .utf8), let status = Int(text) else { return nil }
        self.status = status
        Self.copy = copy
    }
    func answer(_ path: String, _ query: (_ name: String) -> String?) async -> (status: Int, body: String) {
        try? await Task.sleep(nanoseconds: 50_000_000)
        return (status, "\(path) \(query("title") ?? "-") \(query("season") ?? "-")")
    }
}

@main
enum OnDeviceLaneCheck {
    static func check(_ condition: Bool, _ what: String) {
        guard condition else {
            FileHandle.standardError.write(Data("FAIL: \(what) (#1064)\n".utf8))
            exit(1)
        }
    }

    static func get(_ path: String, _ id: String) -> String {
        let url = URL(string: "dobby-api://streaming/\(path)?imdbId=\(id)&type=movie&title=T")!
        return String(decoding: OnDeviceLane.answer(url, "GET", nil).body, as: UTF8.self)
    }

    static func main() {
        let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] ?? ""
        check(!home.isEmpty && OnDeviceLane.searchCache.path.hasPrefix(home), "the cache is in the scratch directory")
        let python = PythonRuntime.shared!
        let empty = "{\"streams\":[]}"
        python.ready = ["a", "b"]

        // A full search is running: the other one answers meanwhile, and each keeps its own rows.
        let started = DispatchSemaphore(value: 0), finish = DispatchSemaphore(value: 0), done = DispatchSemaphore(value: 0)
        python.answers = { params in
            if params["only"] as? String == "bgaudio" { return [["a", "{\"r\":\"bg\"}"], ["x", "{\"r\":\"not ready\"}"]] }
            started.signal()
            _ = finish.wait(timeout: .now() + 20)
            return [["b", "{\"r\":\"full\"}"]]
        }
        var full = ""
        DispatchQueue.global().async { full = get("fullsearch", "tt1"); done.signal() }
        check(started.wait(timeout: .now() + 20) == .success, "the full search started")
        check(get("fullsearch/bg", "tt1") == "{\"streams\":[{\"r\":\"bg\"}]}", "only the rows that play now, while the full search runs")
        check(python.searches.last?["timeout"] as? Double == 8 && python.searches.first?["timeout"] as? Double == 40, "each its own budget")
        check(full.isEmpty, "the full search is still running")
        finish.signal()
        check(done.wait(timeout: .now() + 20) == .success, "the full search ended")
        check(full == "{\"streams\":[{\"r\":\"full\"}],\"uncached\":[]}", "the full search has its own rows: \(full)")

        // Both from their own cache file, without a new search.
        check(get("fullsearch/bg", "tt1") == "{\"streams\":[{\"r\":\"bg\"}]}", "the bg rows from their file")
        check(get("fullsearch", "tt1") == "{\"streams\":[{\"r\":\"full\"}],\"uncached\":[],\"cached\":true}", "the full rows from theirs")
        check(python.searches.count == 2, "both came from the cache")

        // A folder of its own, and a day.
        let own = OnDeviceLane.searchCache.appendingPathComponent("bg")
        let kept = ((try? FileManager.default.contentsOfDirectory(at: own, includingPropertiesForKeys: nil)) ?? [])
        check(kept.count == 1, "the bg rows are kept in their own folder")
        try? FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-90_000)], ofItemAtPath: kept.first?.path ?? "")
        python.answers = { _ in [["a", "{\"r\":\"new\"}"]] }
        check(get("fullsearch/bg", "tt1") == "{\"streams\":[{\"r\":\"new\"}]}", "rows older than a day are asked again")

        // An empty answer is asked again.
        python.answers = { _ in [] }
        check(get("fullsearch/bg", "tt2") == empty && get("fullsearch/bg", "tt2") == empty, "nothing found is empty")
        check(python.searches.count == 5, "an empty answer is not cached")

        // #1065: the dub paths, without a call into Python; dub.conf lies beside this program, as it does in a bundle.
        let asks = python.searches.count
        for (path, asked) in [("dub", "dub The Paper Fox & 2 3"), ("dub/resolve", "dub/resolve The Paper Fox & 2 3"), ("dub/films", "dub/films The Paper Fox & 2 3")] {
            let url = URL(string: "dobby-api://streaming/\(path)?title=The+Paper%20Fox%20%26+2&season=3")!
            let got = OnDeviceLane.answer(url, "GET", nil)
            check(got.status == 502 && got.cacheControl == "no-store" && got.contentType.hasPrefix("application/json")
                  && String(decoding: got.body, as: UTF8.self) == asked, "#1065: \(path) is the lookup's own answer: \(got)")
        }
        let list = DubAnswers.copy?.deletingLastPathComponent().path ?? ""
        check(list == OnDeviceLane.searchCache.deletingLastPathComponent().path && FileManager.default.fileExists(atPath: list),
              "#1065: the list's copy is in the lane's own folder, which is there")
        OnDeviceLane.dub = nil
        check(OnDeviceLane.answer(URL(string: "dobby-api://streaming/dub/films")!, "GET", nil).status == 404, "#1065: no settings, no lane")
        check(python.searches.count == asks, "#1065: no search was started")

        // Late is empty.
        OnDeviceLane.bgWait = 0.2
        let late = DispatchSemaphore(value: 0)
        python.answers = { _ in _ = late.wait(timeout: .now() + 20); return [["a", "{}"]] }
        let asked = Date()
        check(get("fullsearch/bg", "tt3") == empty && Date().timeIntervalSince(asked) < 10, "a late search answers empty")
        late.signal()
        print("PASS: the Bulgarian-audio search runs beside a full search, with its own cache file, only ready rows, empty when late (#1064)")
    }
}
