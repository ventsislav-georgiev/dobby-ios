import QuartzCore
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// #1172: what SpeedWatch needs of the system: the display link, the time a finger or the mouse button went up, the
/// display's rate and the process's start.
@MainActor
final class SpeedDisplay: NSObject {
    var onFrame: (_ at: Double, _ next: Double) -> Void = { _, _ in }
    private var link: CADisplayLink?

    nonisolated static func now() -> Double { ProcessInfo.processInfo.systemUptime * 1000 }

    /// Only from a press to done (SpeedWatch). The link asks for no rate of its own.
    func run(_ on: Bool) {
        link?.invalidate()   // it holds self until then
        link = nil
        guard on else { return }
        #if os(iOS)
        link = CADisplayLink(target: self, selector: #selector(tick))
        #else
        link = (NSApp.keyWindow ?? NSApp.mainWindow)?.contentView?.displayLink(target: self, selector: #selector(tick))
        #endif
        link?.add(to: .main, forMode: .common)
    }

    @objc private func tick(_ l: CADisplayLink) { onFrame(l.timestamp * 1000, l.targetTimestamp * 1000) }

    static var hz: Int {
        #if os(iOS)
        UIScreen.main.maximumFramesPerSecond
        #else
        NSScreen.main?.maximumFramesPerSecond ?? 0
        #endif
    }

    /// When the process began, in ms of uptime; nil when iOS made it ahead of the tap or for work in the background.
    static func processStart() -> Double? {
        #if os(iOS)
        if ProcessInfo.processInfo.environment["ActivePrewarm"] == "1" || UIApplication.shared.applicationState == .background { return nil }
        #endif
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let t = info.kp_proc.p_starttime
        let age = Date().timeIntervalSince1970 - Double(t.tv_sec) - Double(t.tv_usec) / 1e6
        return now() - age * 1000
    }

    nonisolated static func lowMemory() -> Bool {
        #if os(iOS)
        let left = os_proc_available_memory()
        return left > 0 && left < 100 << 20
        #else
        var level: Int32 = 1, size = MemoryLayout<Int32>.size   // 1 normal, 2 warning, 4 critical
        return sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 && level > 1
        #endif
    }
}

#if os(iOS)
/// Notes when a finger goes up anywhere in the player's window. It never recognizes, so it takes no touch from anyone.
final class SpeedTouch: UIGestureRecognizer {
    private let up: (Double) -> Void

    init(_ up: @escaping (Double) -> Void) {
        self.up = up
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        up(event.timestamp * 1000)
        state = .failed
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
}
#endif
