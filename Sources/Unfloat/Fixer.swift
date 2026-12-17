import Carbon.HIToolbox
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

    /// Called with true while there are bad Spaces that need a manual release, and with false once they are cleared.
    static var onNeedsManualRelease: (Bool) -> Void = { _ in }
    private static var badSpaces: Set<Int> = [] { didSet { onNeedsManualRelease(!badSpaces.isEmpty) } }
    #if DEBUG
    // The bad state can't be produced on demand. UNFLOAT_FAKE_BAD_SPACE=4 exercises one trip to Space 4 and back.
    private static var fakeBadSpace = ProcessInfo.processInfo.environment["UNFLOAT_FAKE_BAD_SPACE"].flatMap(Int.init)
    #endif

    // MARK: - Detection

    /// On-screen windows, front to back. Leaves out menus, palettes and tiny windows.
    private static func onScreenWindows() -> [Window] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == 0,
                  ((w[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let bounds = w[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width > 200, frame.height > 100 else { return nil }
            return Window(id: id, pid: pid, frame: frame)
        }
    }

    private static func owner(of window: CGWindowID) -> pid_t? {
        let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, window) as? [[String: Any]])?.first
        return (info?[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
    }

    /// Owners of the All Desktops windows that cover `target`, the window the user picked.
    /// Returns nothing if any covering window is a regular one: then the target was simply not raised, which
    /// is normal right after switching Spaces, for example.
    static func stuckOwners(in windows: [Window], target: CGWindowID, isSheet: (Window) -> Bool,
                            isOnAllDesktops: (CGWindowID) -> Bool) -> [pid_t] {
        guard let k = windows.firstIndex(where: { $0.id == target }) else { return [] }
        var owners: [pid_t] = []
        for w in windows[..<k] where w.frame.intersects(windows[k].frame) {
            // The target's own sheet is always in front of it, and can be behind the stuck window too.
            if w.pid == windows[k].pid, !owners.isEmpty, isSheet(w) { continue }
            guard w.pid != windows[k].pid, isOnAllDesktops(w.id) else { return [] }
            if !owners.contains(w.pid) { owners.append(w.pid) }
        }
        return owners
    }

    private static func mainWindow(of app: NSRunningApplication) -> AXUIElement? {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.3)     // Don't hang on an unresponsive app.
        guard let v = axAttr(ax, kAXMainWindowAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        let window = v as! AXUIElement
        AXUIElementSetMessagingTimeout(window, 0.3)     // The timeout of the app element doesn't apply to its windows.
        return window
    }

    /// Apps stuck in front of the clicked window, or of the main window if nothing was clicked.
    /// The app's frontmost window is not good enough: it may be on another display.
    /// Nil if that window can't be found, for example without the Accessibility permission.
    private static func stuckApps(over front: NSRunningApplication, clicked: CGWindowID?) -> [NSRunningApplication]? {
        let windows = onScreenWindows()
        let own = windows.filter { $0.pid == front.processIdentifier }
        func same(_ a: CGRect, _ b: CGRect) -> Bool {
            abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
        }
        lazy var main = mainWindow(of: front)
        lazy var sheets = (main.map(children) ?? []).filter {
            AXUIElementSetMessagingTimeout($0, 0.3)
            return axAttr($0, kAXRoleAttribute) as? String == kAXSheetRole
        }.compactMap(axFrame)
        let target: CGWindowID?
        if let clicked {
            target = own.first { $0.id == clicked }?.id
        } else if let f = main.flatMap(axFrame) {
            target = own.first { same($0.frame, f) }?.id
        } else {
            target = nil
        }
        guard let target else { return nil }
        return stuckOwners(in: windows, target: target, isSheet: { w in sheets.contains { same($0, w.frame) } },
                           isOnAllDesktops: Spaces.isOnAllDesktops)
            .compactMap { NSRunningApplication(processIdentifier: $0) }
    }

    /// Whether the probe stayed in front of its base. Nil if one of them is missing from `order` (front to back).
    static func isBad(probe: Int, base: Int, in order: [Int]) -> Bool? {
        guard let p = order.firstIndex(of: probe), let b = order.firstIndex(of: base) else { return nil }
        return p < b
    }

    /// The known bad Spaces after a test. `results` has true for each Space found bad and false for each healthy one.
    /// Spaces that were not tested stay as they were, and Spaces that no longer exist are dropped.
    static func updated(_ known: Set<Int>, with results: [Int: Bool], existing: Set<Int>) -> Set<Int> {
        existing.filter { results[$0] ?? known.contains($0) }
    }

    /// Updates `badSpaces`. No API is known to report it, so this tests each Space with invisible
    /// windows: a probe belongs to the current Space plus the tested one, and a base window only to the current
    /// one. If the base cannot be brought in front of the probe, the tested Space is bad.
    /// `done` receives the bad Spaces that can be visited. The current Spaces can't be tested or visited.
    private static func findBadSpaces(_ done: @escaping ([MissionControl.Stop]) -> Void) {
        let displays = Spaces.displays()
        func finish(_ results: [Int: Bool]) {
            // The only Space of a display can never be tested, so don't keep it either.
            let existing = Set(displays.filter { $0.spaces.count > 1 }.flatMap(\.spaces).map(\.id))
            if !displays.isEmpty { badSpaces = updated(badSpaces, with: results, existing: existing) }
            done(displays.flatMap { d in
                d.spaces.filter { badSpaces.contains($0.id) && $0.uuid != d.currentUUID }.map { (d.uuid, $0.uuid) }
            })
        }
        #if DEBUG
        if let n = fakeBadSpace, let d = displays.first, d.spaces.indices.contains(n - 1) {
            fakeBadSpace = nil
            return finish([d.spaces[n - 1].id: true])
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
        var tests: [(space: Int, probe: NSWindow, base: NSWindow)] = []
        for d in displays {
            guard let screen = NSScreen.screens.first(where: { Spaces.uuid(of: $0) == d.uuid }), let i = d.currentIndex,
                  d.spaces.count > 1 else { continue }
            let point = NSPoint(x: screen.frame.midX, y: screen.frame.midY), current = d.spaces[i].id
            let probes = d.spaces.filter { $0.id != current }.map { ($0.id, makeWindow(at: point, spaces: [current, $0.id])) }
            let base = makeWindow(at: point, spaces: [current])
            tests += probes.map { ($0.0, $0.1, base) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            tests.forEach { $0.base.orderFrontRegardless() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
                let order = list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.intValue }
                var results: [Int: Bool] = [:]
                for t in tests { results[t.space] = isBad(probe: t.probe.windowNumber, base: t.base.windowNumber, in: order) }
                tests.forEach { $0.probe.orderOut(nil); $0.base.orderOut(nil) }
                let total = displays.reduce(0) { $0 + max($1.spaces.count - 1, 0) }
                logger.info("Tested \(results.count) of \(total) Spaces, \(results.values.filter { $0 }.count) bad")
                finish(results)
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

    /// Whether the user went to another app. Looking at the frontmost app is not enough: macOS changes it during a release too.
    private static func userLeft(_ app: NSRunningApplication, since start: Date) -> Bool {
        lastPick.date > start && lastPick.pid != app.processIdentifier
    }

    private static func hideAndShow(_ apps: [NSRunningApplication], done: @escaping () -> Void) {
        let front = NSWorkspace.shared.frontmostApplication, start = Date()
        apps.forEach { $0.hide() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            apps.forEach { $0.unhide() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if let front, apps.contains(front), !userLeft(front, since: start) { bringToFront(front) }
                done()
            }
        }
    }

    /// Goes to the bad Spaces and back, then raises the window the user was using.
    private static func visit(_ bad: [MissionControl.Stop], done: @escaping (Bool) -> Void) {
        let front = NSWorkspace.shared.frontmostApplication, start = Date()
        let window = front.flatMap(mainWindow)     // Read it now: on the other Space, the app may pick another one.
        let home: [MissionControl.Stop] = Spaces.displays().compactMap { d in
            guard bad.contains(where: { $0.displayUUID == d.uuid }), let current = d.currentUUID else { return nil }
            return (d.uuid, current)
        }
        MissionControl.visit(bad, home: home) { ok in
            let isHome = home.allSatisfy(MissionControl.isCurrent)
            logger.notice("Visited \(bad.count) bad Space(s): \(ok), came back: \(isHome)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                if isHome, let front, !userLeft(front, since: start) {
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
        watchCommandKey()
        findBadSpaces { bad in
            guard bad.isEmpty else {
                // Mission Control can't be read or pressed without the permission.
                guard AXIsProcessTrusted() else { busy = false; openAccessibilitySettings(); return }
                return visit(bad) { ok in
                    // Test again to see whether the trip helped.
                    findBadSpaces { stillBad in
                        busy = false
                        if ok, stillBad.isEmpty { pausedUntil = .distantPast } else { NSSound.beep() }
                    }
                }
            }
            var pids: [pid_t] = []
            for w in onScreenWindows() where !pids.contains(w.pid) && Spaces.isOnAllDesktops(w.id) { pids.append(w.pid) }
            let apps = pids.compactMap { NSRunningApplication(processIdentifier: $0) }
            guard !apps.isEmpty else { busy = false; NSSound.beep(); return }
            logger.notice("Manual release: \(names(apps), privacy: .public)")
            hideAndShow(apps) {
                // Wait for the windows to settle. Keep a pause unless nothing is stuck for sure.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    if let front = NSWorkspace.shared.frontmostApplication, stuckApps(over: front, clicked: nil)?.isEmpty == true { pausedUntil = .distantPast }
                    busy = false
                }
            }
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
    /// The last click on something other than a regular window, such as the desktop or a palette, and the app it belongs to.
    private static var lastOtherClick: (date: Date, pid: pid_t?) = (.distantPast, nil)
    /// The last click or release of the Cmd key, which ends Cmd-Tab.
    private static var lastInput = Date.distantPast
    /// The last app the user picked, and when.
    private static var lastPick: (date: Date, pid: pid_t) = (.distantPast, 0)
    private static var commandKeyMonitor: Any?

    /// Key events need the Accessibility permission, which may have been granted after launch.
    private static func watchCommandKey() {
        guard commandKeyMonitor == nil, AXIsProcessTrusted() else { return }
        commandKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { if isCommandRelease($0) { lastInput = time(of: $0) } }
    }
    static func isCommandRelease(_ event: NSEvent) -> Bool {
        [kVK_Command, kVK_RightCommand].contains(Int(event.keyCode)) && !event.modifierFlags.contains(.command)
    }

    /// When the event happened. It can arrive much later while the main thread is busy.
    private static func time(of event: NSEvent) -> Date { Date(timeIntervalSinceNow: event.timestamp - ProcessInfo.processInfo.systemUptime) }
    /// Whether the user's input caused the app switch.
    /// shortcut: a Cmd shortcut just before macOS switches apps by itself counts too, watch for Tab if that matters.
    static func isPick(input: Date, activation: Date) -> Bool { (0..<0.5).contains(activation.timeIntervalSince(input)) }

    /// Watches for the two cases where the user clearly picked a window: clicking it, and switching apps.
    /// App switches right after a Space change are ignored, and so are those to the app whose desktop or palette was just
    /// clicked. There, macOS activates an app without raising its window, which looks the same.
    static func startWatching() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { _ in lastSpaceChange = Date() }
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let activation = Date()
            // The input can arrive after the switch it caused, so wait a moment.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                if isPick(input: lastInput, activation: activation) { lastPick = (lastInput, app.processIdentifier) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                guard Date().timeIntervalSince(lastSpaceChange) > 2,
                      app.processIdentifier != lastOtherClick.pid || Date().timeIntervalSince(lastOtherClick.date) > 1.5 else { return }
                check(clicked: nil)
            }
        }
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { event in
            lastInput = time(of: event)
            // The window that takes the click. Skips windows that let clicks through.
            let hit = CGWindowID(clamping: NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0))
            guard let window = onScreenWindows().first(where: { $0.id == hit }) else {
                lastOtherClick = (Date(), owner(of: hit))
                return
            }
            lastPick = (lastInput, window.pid)
            guard isAutomatic else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { check(clicked: hit) }
        }
    }

    private static func check(clicked: CGWindowID?) {
        guard isAutomatic, !busy, Date() > pausedUntil, let front = NSWorkspace.shared.frontmostApplication,
              stuckApps(over: front, clicked: clicked)?.isEmpty == false, !MissionControl.isOpen else { return }
        busy = true
        func stillStuck() -> [NSRunningApplication] {
            NSWorkspace.shared.frontmostApplication == front ? stuckApps(over: front, clicked: clicked) ?? [] : []
        }
        // Retrying would only make windows flicker, so stop for 10 minutes when it can't be fixed.
        func pause() { pausedUntil = Date().addingTimeInterval(600) }

        // Look again after a moment, in case the windows were still being reordered.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            guard !stillStuck().isEmpty, !MissionControl.isOpen else { busy = false; return }
            findBadSpaces { bad in
                // Never switch Spaces on its own: text being typed would go to a window on the other Space.
                guard bad.isEmpty else {
                    logger.notice("Found \(bad.count) bad Space(s). Needs a manual release")
                    pause(); busy = false
                    return
                }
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
