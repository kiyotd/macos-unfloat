import Cocoa
import CGSPrivate
import os

/// Detects and releases windows that macOS keeps in front of everything else.
///
/// Apps assigned to All Desktops can get stuck in front: picking another app makes it active, but its
/// window stays behind. Two forms were observed on macOS 27.2.1:
/// - Only some windows are stuck. Hiding and showing their app releases them.
/// - One Space is in a bad state, and every window that belongs to it is stuck. All Desktops windows belong
///   to every Space, so they are stuck on all desktops, and hiding them does not help: they are stuck again
///   as soon as they come back. Going to that Space and back clears it.
enum Fixer {
    /// /usr/bin/log show --last 10m --info --predicate 'subsystem == "com.torigoedesign.unfloat"'
    private static let logger = Logger(subsystem: "com.torigoedesign.unfloat", category: "fixer")

    struct Window {
        let id: CGWindowID
        let pid: pid_t
        let frame: CGRect
    }

    /// Called with true when a bad Space was found that needs a manual release, and with false once it is cleared.
    static var onNeedsManualRelease: (Bool) -> Void = { _ in }

    // MARK: - Detection

    /// On-screen windows, front to back. Leaves out menus, palettes and tiny windows unless `all` is true.
    private static func onScreenWindows(all: Bool = false) -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard all || (w[kCGWindowLayer as String] as? Int) == 0,
                  ((w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  all || (frame.width > 200 && frame.height > 100) else { return nil }
            return Window(id: id, pid: pid, frame: frame)
        }
    }

    /// Owners of the All Desktops windows that cover `target`, the window the user picked.
    /// Returns nothing if any covering window is a regular one: then the target was simply not raised, which
    /// is normal right after switching Spaces, for example.
    static func stuckOwners(in windows: [Window], target: CGWindowID, isOnAllDesktops: (CGWindowID) -> Bool) -> [pid_t] {
        guard let k = windows.firstIndex(where: { $0.id == target }) else { return [] }
        var owners: [pid_t] = []
        for w in windows[..<k] where w.frame.intersects(windows[k].frame) {
            // Another window of the same app, such as a sheet, can be behind the stuck one too.
            if w.pid == windows[k].pid, !owners.isEmpty { continue }
            guard w.pid != windows[k].pid, isOnAllDesktops(w.id) else { return [] }
            if !owners.contains(w.pid) { owners.append(w.pid) }
        }
        return owners
    }

    private static func mainWindow(of app: NSRunningApplication) -> AXUIElement? {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.3)     // Don't hang on an unresponsive app.
        guard let v = axAttr(ax, kAXMainWindowAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    /// Apps stuck in front of the clicked window, or of the main window if nothing was clicked.
    /// The app's frontmost window is not good enough: it may be on another display.
    private static func stuckApps(over front: NSRunningApplication, clicked: CGWindowID?) -> [NSRunningApplication] {
        let windows = onScreenWindows()
        let own = windows.filter { $0.pid == front.processIdentifier }
        let target: CGWindowID?
        if let clicked {
            target = own.first { $0.id == clicked }?.id
        } else if let f = mainWindow(of: front).flatMap(axFrame) {
            target = own.first {
                abs($0.frame.minX - f.minX) < 2 && abs($0.frame.minY - f.minY) < 2
                    && abs($0.frame.width - f.width) < 2 && abs($0.frame.height - f.height) < 2
            }?.id
        } else {
            target = nil
        }
        guard let target else { return [] }
        return stuckOwners(in: windows, target: target, isOnAllDesktops: Spaces.isOnAllDesktops)
            .compactMap { NSRunningApplication(processIdentifier: $0) }
    }

    /// Whether the probe stayed in front of its base. Nil if one of them is missing from `order` (front to back).
    static func isBad(probe: Int, base: Int, in order: [Int]) -> Bool? {
        guard let p = order.firstIndex(of: probe), let b = order.firstIndex(of: base) else { return nil }
        return p < b
    }

    /// Finds Spaces in the bad state. No API is known to report it, so this tests each Space with invisible
    /// windows: a probe belongs to the current Space plus the tested one, and a base window only to the current
    /// one. If the base cannot be brought in front of the probe, the tested Space is bad.
    /// `done` also receives whether every Space other than the current ones could be tested.
    private static func findBadSpaces(_ done: @escaping ([MissionControl.Stop], Bool) -> Void) {
        #if DEBUG
        // The bad state can't be produced on demand. UNFLOAT_FAKE_BAD_SPACE=4 exercises the trip to Space 4 and back.
        if let n = ProcessInfo.processInfo.environment["UNFLOAT_FAKE_BAD_SPACE"].flatMap(Int.init),
           let d = Spaces.displays().first, d.spaces.indices.contains(n - 1) {
            return done([(d.uuid, d.spaces[n - 1].uuid)], true)
        }
        #endif
        func makeWindow(at point: NSPoint, spaces: [Int]) -> NSWindow {
            let w = NSWindow(contentRect: NSRect(origin: point, size: NSSize(width: 20, height: 20)),
                             styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.alphaValue = 0
            w.ignoresMouseEvents = true
            w.orderFrontRegardless()
            CGSAddWindowsToSpaces(CGSMainConnectionID(), [NSNumber(value: w.windowNumber)] as CFArray,
                                  spaces.map { NSNumber(value: $0) } as CFArray)
            return w
        }
        var tests: [(stop: MissionControl.Stop, probe: NSWindow, base: NSWindow)] = []
        let displays = Spaces.displays()
        for d in displays {
            guard let screen = NSScreen.screens.first(where: { Spaces.uuid(of: $0) == d.uuid }), let i = d.currentIndex,
                  d.spaces.count > 1 else { continue }
            let point = NSPoint(x: screen.frame.midX, y: screen.frame.midY), current = d.spaces[i].id
            let probes = d.spaces.filter { $0.id != current }.map { ($0.uuid, makeWindow(at: point, spaces: [current, $0.id])) }
            let base = makeWindow(at: point, spaces: [current])
            tests += probes.map { ((d.uuid, $0.0), $0.1, base) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            tests.forEach { $0.base.orderFrontRegardless() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                let order = list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.intValue }
                var tested = 0, bad: [MissionControl.Stop] = []
                for t in tests {
                    guard let isBad = isBad(probe: t.probe.windowNumber, base: t.base.windowNumber, in: order) else { continue }
                    tested += 1
                    if isBad { bad.append(t.stop) }
                }
                tests.forEach { $0.probe.orderOut(nil); $0.base.orderOut(nil) }
                let total = displays.reduce(0) { $0 + max($1.spaces.count - 1, 0) }
                logger.info("Tested \(tested) of \(total) Spaces, \(bad.count) bad")
                done(bad, !displays.isEmpty && tested == total)
            }
        }
    }

    // MARK: - Release

    private static func names(_ apps: [NSRunningApplication]) -> String { apps.map { $0.localizedName ?? "?" }.joined(separator: ", ") }

    /// activate() alone is not enough: since macOS 14 it is a request that can be ignored.
    private static func bringToFront(_ app: NSRunningApplication) {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.3)
        if AXUIElementSetAttributeValue(ax, kAXFrontmostAttribute as CFString, kCFBooleanTrue) != .success { app.activate() }
    }

    private static func hideAndShow(_ apps: [NSRunningApplication], done: @escaping () -> Void) {
        let front = NSWorkspace.shared.frontmostApplication
        apps.forEach { $0.hide() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            apps.forEach { $0.unhide() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if let front, apps.contains(front) { bringToFront(front) }
                done()
            }
        }
    }

    /// Goes to the bad Spaces and back, then raises the window the user was using.
    private static func visit(_ bad: [MissionControl.Stop], done: @escaping (Bool) -> Void) {
        let front = NSWorkspace.shared.frontmostApplication
        let window = front.flatMap(mainWindow)     // Read it now: on the other Space, the app may pick another one.
        let home: [MissionControl.Stop] = Spaces.displays().compactMap { d in
            guard bad.contains(where: { $0.displayUUID == d.uuid }), let current = d.currentUUID else { return nil }
            return (d.uuid, current)
        }
        MissionControl.visit(bad, home: home) { ok in
            let isHome = home.allSatisfy(MissionControl.isCurrent)
            logger.notice("Visited \(bad.count) bad Space(s): \(ok), came back: \(isHome)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if isHome, let front {
                    bringToFront(front)
                    if let window { AXUIElementPerformAction(window, kAXRaiseAction as CFString) }
                }
                done(ok)
            }
        }
    }

    /// The menu command.
    static func releaseNow() {
        guard !busy else { return }
        busy = true
        findBadSpaces { bad, testedAll in
            guard bad.isEmpty else {
                // Mission Control can't be read or pressed without the permission.
                guard AXIsProcessTrusted() else { busy = false; onNeedsManualRelease(true); openAccessibilitySettings(); return }
                return visit(bad) { ok in
                    busy = false
                    guard ok else { onNeedsManualRelease(true); NSSound.beep(); return }
                    pausedUntil = .distantPast
                    if testedAll { onNeedsManualRelease(false) }
                }
            }
            if testedAll { onNeedsManualRelease(false) }
            var pids: [pid_t] = []
            for w in onScreenWindows() where !pids.contains(w.pid) && Spaces.isOnAllDesktops(w.id) { pids.append(w.pid) }
            let apps = pids.compactMap { NSRunningApplication(processIdentifier: $0) }
            guard !apps.isEmpty else { busy = false; NSSound.beep(); return }
            logger.notice("Manual release: \(names(apps), privacy: .public)")
            hideAndShow(apps) { pausedUntil = .distantPast; busy = false }
        }
    }

    // MARK: - Automatic release

    static var isAutomatic: Bool {
        get { UserDefaults.standard.object(forKey: "automatic") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "automatic"); pausedUntil = .distantPast }
    }

    private static var busy = false
    private static var pausedUntil = Date.distantPast
    private static var lastSpaceChange = Date.distantPast
    private static var lastClickOutsideWindows = Date.distantPast

    /// Watches for the two cases where the user clearly picked a window: clicking it, and switching apps.
    /// App switches right after a Space change or a click on the desktop or a palette are ignored. There, macOS activates
    /// an app without raising its window, which looks the same.
    static func startWatching() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in lastSpaceChange = Date() }
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard Date().timeIntervalSince(lastSpaceChange) > 2, Date().timeIntervalSince(lastClickOutsideWindows) > 1.5 else { return }
                check(clicked: nil)
            }
        }
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { _ in
            guard isAutomatic else { return }
            let primaryHeight = NSScreen.screens.first { $0.frame.origin == .zero }?.frame.height ?? 0
            let point = CGPoint(x: NSEvent.mouseLocation.x, y: primaryHeight - NSEvent.mouseLocation.y)
            guard let hit = onScreenWindows().first(where: { $0.frame.contains(point) }) else {
                // A click on a Dock icon picks an app, so the switch that follows must be checked.
                if axApp(at: point)?.bundleIdentifier != "com.apple.dock" { lastClickOutsideWindows = Date() }
                return
            }
            // A click on a palette or menu of the same app doesn't raise the window below it.
            guard onScreenWindows(all: true).first(where: { $0.pid == hit.pid && $0.frame.contains(point) })?.id == hit.id else {
                lastClickOutsideWindows = Date()
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { check(clicked: hit.id) }
        }
    }

    private static func check(clicked: CGWindowID?) {
        guard isAutomatic, !busy, Date() > pausedUntil, let front = NSWorkspace.shared.frontmostApplication,
              !stuckApps(over: front, clicked: clicked).isEmpty, !MissionControl.isOpen else { return }
        busy = true
        func stillStuck() -> [NSRunningApplication] {
            NSWorkspace.shared.frontmostApplication == front ? stuckApps(over: front, clicked: clicked) : []
        }
        // Retrying would only make windows flicker, so stop for 10 minutes when it can't be fixed.
        func pause() { pausedUntil = Date().addingTimeInterval(600) }

        // Look again after a moment, in case the windows were still being reordered.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard !stillStuck().isEmpty, !MissionControl.isOpen else { busy = false; return }
            findBadSpaces { bad, testedAll in
                // Never switch Spaces on its own: text being typed would go to a window on the other Space.
                guard bad.isEmpty else {
                    logger.notice("Found \(bad.count) bad Space(s). Needs a manual release")
                    pause(); busy = false; onNeedsManualRelease(true)
                    return
                }
                if testedAll { onNeedsManualRelease(false) }
                // The user may have moved on during the test.
                let apps = stillStuck()
                guard !apps.isEmpty, !MissionControl.isOpen else { busy = false; return }
                logger.notice("Automatic release: \(names(apps), privacy: .public) over \(front.localizedName ?? "?", privacy: .public)")
                hideAndShow(apps) {
                    if !stillStuck().isEmpty { logger.notice("Still stuck. Pausing for 10 minutes"); pause() }
                    busy = false
                }
            }
        }
    }
}
