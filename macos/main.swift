import AppKit

final class WifiOwn: NSObject, NSApplicationDelegate {
    private var window: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Выйти из WifiOwn", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let menu = NSMenu()
        let appItem = NSMenuItem()
        appItem.submenu = appMenu
        menu.addItem(appItem)
        NSApp.mainMenu = menu

        let view = NSView()
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 64).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 64).isActive = true
        let title = NSTextField(labelWithString: "WifiOwn")
        title.font = .systemFont(ofSize: 25, weight: .semibold)
        let detail = NSTextField(wrappingLabelWithString:
            "В общем доступе выбери Ethernet как источник и Wi‑Fi как выход. Затем задай имя и пароль сети и включи «Общий интернет».")
        detail.textColor = .secondaryLabelColor
        detail.alignment = .center
        detail.widthAnchor.constraint(equalToConstant: 348).isActive = true
        let button = NSButton(title: "Открыть общий доступ", target: self, action: #selector(openSharing))
        button.keyEquivalent = "\r"
        button.bezelStyle = .rounded

        let stack = NSStackView(views: [icon, title, detail, button])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 428, height: 280),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        self.window = window
        window.title = "WifiOwn"
        window.contentView = view
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func openSharing() {
        let sharing = URL(string: "x-apple.systempreferences:com.apple.preferences.sharing")!
        guard NSWorkspace.shared.open(sharing) else {
            let alert = NSAlert()
            alert.messageText = "Открой общий доступ в настройках macOS"
            alert.informativeText = "В Monterey выбери  → Системные настройки → Общий доступ."
            alert.runModal()
            return
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

let app = NSApplication.shared
let delegate = WifiOwn()
app.setActivationPolicy(.regular)
app.delegate = delegate
app.run()
