import AppKit
import SwiftUI

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var window: NSWindow?
    private var lifetime = HostLifetime()

    static func main() {
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        // Finder actions only need a short-lived background launcher. Staying
        // accessory avoids briefly taking focus from Finder before the target app opens.
        application.setActivationPolicy(.accessory)
        application.run()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self, self.lifetime.openSettings() else { return }
            self.showSettings()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        lifetime.beginRequest()
        Diagnostics.log("Host received \(urls.count) URL request(s)", defaults: AppConstants.sharedDefaults)

        DispatchQueue.global(qos: .userInitiated).async {
            for url in urls {
                FinderActionRunner.run(url: url)
            }
            DispatchQueue.main.async {
                if self.lifetime.finishRequest() {
                    application.terminate(nil)
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        lifetime.closeSettings()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            lifetime.reopenSettings()
            if let window {
                window.makeKeyAndOrderFront(nil)
            } else {
                showSettings()
            }
        }
        return true
    }

    private func showSettings() {
        NSApp.setActivationPolicy(.regular)

        let contentView = SettingsView()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 680, height: 760),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Finder Actions"
        window.contentView = NSHostingView(rootView: contentView)
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        self.window = window
    }
}
