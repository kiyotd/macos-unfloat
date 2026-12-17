import Cocoa
import ServiceManagement

/// Japanese if it is the user's preferred language, English otherwise.
private func L(_ ja: String, _ en: String) -> String { Locale.preferredLanguages.first?.hasPrefix("ja") == true ? ja : en }

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

    func applicationDidFinishLaunching(_ notification: Notification) {
        setIcon(needsAttention: false)
        let menu = NSMenu()
        menu.delegate = self
        menuNeedsUpdate(menu)     // A menu that starts out empty does not open (macOS 27.2.1).
        statusItem.menu = menu
        Fixer.onNeedsManualRelease = { [weak self] in self?.setIcon(needsAttention: $0) }
        Fixer.startWatching()
        // Shows the system prompt the first time.
        AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    private func setIcon(needsAttention: Bool) {
        statusItem.button?.image = NSImage(systemSymbolName: needsAttention ? "exclamationmark.triangle" : "square.2.layers.3d",
                                           accessibilityDescription: "Unfloat")
        statusItem.button?.toolTip = needsAttention
            ? L("手前に固定されたウインドウがあります。メニューから解いてください", "Windows are stuck in front. Release them from the menu") : "Unfloat"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func add(_ title: String, _ action: Selector, on: Bool = false) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.state = on ? .on : .off
        }
        if !AXIsProcessTrusted() {
            add(L("アクセシビリティを許可…", "Allow Accessibility Access…"), #selector(openAccessibilitySettings))
            menu.addItem(.separator())
        }
        add(L("手前に固定されたウインドウを解く", "Release Stuck Windows"), #selector(releaseStuckWindows))
        add(L("自動で解く", "Release Automatically"), #selector(toggleAutomatic), on: Fixer.isAutomatic)
        menu.addItem(.separator())
        add(L("ログイン時に開く", "Open at Login"), #selector(toggleLoginItem), on: SMAppService.mainApp.status == .enabled)
        add(L("Unfloat を終了", "Quit Unfloat"), #selector(quit))
    }

    @objc private func releaseStuckWindows() { Fixer.releaseNow() }
    @objc private func toggleAutomatic() { Fixer.isAutomatic.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
    @objc private func toggleLoginItem() {
        do {
            let app = SMAppService.mainApp
            try app.status == .enabled ? app.unregister() : app.register()
        } catch {
            NSAlert(error: error).runModal()
        }
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
