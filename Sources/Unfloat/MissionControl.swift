import Cocoa
import ApplicationServices

func axAttr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
}
func axFrame(_ el: AXUIElement) -> CGRect? {
    guard let p = axAttr(el, kAXPositionAttribute), let s = axAttr(el, kAXSizeAttribute),
          CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return nil }
    var origin = CGPoint.zero, size = CGSize.zero
    guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
    return CGRect(origin: origin, size: size)
}
private func children(_ el: AXUIElement) -> [AXUIElement] { axAttr(el, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
private func identifier(_ el: AXUIElement) -> String { axAttr(el, kAXIdentifierAttribute) as? String ?? "" }

/// Reads Mission Control's accessibility tree and switches Spaces by pressing its thumbnails.
/// Pressing a thumbnail lets macOS do the switch itself. Calling CGSManagedDisplaySetCurrentSpace
/// directly leaves the old Space marked as visible, which breaks window ordering on its own.
enum MissionControl {
    private struct Thumb { let x: CGFloat; let frame: CGRect; let element: AXUIElement }

    /// One "mc.display" element per screen. They live under the Dock up to macOS 26
    /// and under WindowManager from macOS 27.
    private static func displayElements() -> [AXUIElement] {
        func app(_ bundleID: String) -> [AXUIElement] {
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
                .map { children(AXUIElementCreateApplication($0.processIdentifier)) } ?? []
        }
        let dock = app("com.apple.dock").filter { identifier($0) == "mc" }.flatMap(children).filter { identifier($0) == "mc.display" }
        return dock.isEmpty ? app("com.apple.WindowManager").filter { identifier($0) == "mc.display" } : dock
    }

    static var isOpen: Bool { !displayElements().isEmpty }

    /// Thumbnails of one display, left to right.
    private static func thumbs(displayUUID: String) -> [Thumb] {
        // AX uses a top-left origin, Cocoa a bottom-left one.
        let primaryHeight = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height ?? 0
        for display in displayElements() {
            guard let f = axFrame(display),
                  let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: f.midX, y: primaryHeight - f.midY)) }),
                  Spaces.uuid(of: screen) == displayUUID else { continue }
            var out: [Thumb] = []
            func walk(_ el: AXUIElement) {
                for c in children(el) {
                    guard identifier(c) == "mc.spaces.list" else { walk(c); continue }
                    for b in children(c) where axAttr(b, kAXRoleAttribute) as? String == kAXButtonRole && identifier(b) != "mc.spaces.add" {
                        if let f = axFrame(b) { out.append(Thumb(x: f.minX, frame: f, element: b)) }
                    }
                }
            }
            walk(display)
            return out.sorted { $0.x < $1.x }
        }
        return []
    }

    // MARK: - Switching

    typealias Stop = (displayUUID: String, spaceUUID: String)
    private static let timeout: TimeInterval = 3
    private static let maxAttempts = 3
    /// A press during the opening animation closes Mission Control without switching.
    /// Presses succeeded from about 0.15 s after the thumbnails appeared; this adds some margin.
    private static let minVisible: TimeInterval = 0.25

    /// Visits the given Spaces in order. `done` receives whether every switch succeeded.
    static func visit(_ route: [Stop], done: @escaping (Bool) -> Void) {
        guard let stop = route.first else { done(true); return }
        go(to: stop, attempt: 0) { ok in
            ok ? visit(Array(route.dropFirst()), done: done) : done(false)
        }
    }

    private static func go(to stop: Stop, attempt: Int, done: @escaping (Bool) -> Void) {
        guard let display = Spaces.displays().first(where: { $0.uuid == stop.displayUUID }),
              let index = display.spaces.firstIndex(where: { $0.uuid == stop.spaceUUID }) else { done(false); return }
        if display.currentUUID == stop.spaceUUID { done(true); return }
        guard attempt < maxAttempts else { done(false); return }

        if !isOpen {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: "/System/Applications/Mission Control.app"),
                                               configuration: NSWorkspace.OpenConfiguration())
        }
        waitForThumbs(of: display) { thumbs in
            if let thumbs { AXUIElementPerformAction(thumbs[index].element, kAXPressAction as CFString) }
            // Wait until it has closed, then check the result instead of trusting the press.
            poll { !isOpen } done: { _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { go(to: stop, attempt: attempt + 1, done: done) }
            }
        }
    }

    /// Waits until all thumbnails are there and have stopped moving.
    private static func waitForThumbs(of display: SpaceDisplay, done: @escaping ([Thumb]?) -> Void) {
        var firstSeen: Date?, last: [CGRect] = [], still = 0, current: [Thumb] = []
        poll {
            current = thumbs(displayUUID: display.uuid)
            guard current.count == display.spaces.count else { return false }
            if firstSeen == nil { firstSeen = Date() }
            let frames = current.map(\.frame)
            let same = frames.count == last.count && zip(frames, last).allSatisfy {
                abs($0.minX - $1.minX) <= 0.5 && abs($0.minY - $1.minY) <= 0.5 && abs($0.width - $1.width) <= 0.5
            }
            still = same ? still + 1 : 0
            last = frames
            return still >= 3 && Date().timeIntervalSince(firstSeen!) >= minVisible
        } done: { ok in done(ok ? current : nil) }
    }

    /// Checks `condition` every 50 ms. `done` receives false if it did not become true in time.
    private static func poll(_ condition: @escaping () -> Bool, done: @escaping (Bool) -> Void) {
        let start = Date()
        let timer = Timer(timeInterval: 0.05, repeats: true) { t in
            let ok = condition()
            guard ok || Date().timeIntervalSince(start) > timeout else { return }
            t.invalidate()
            done(ok)
        }
        RunLoop.main.add(timer, forMode: .common)
    }
}
