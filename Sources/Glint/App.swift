import AppKit
import SwiftUI

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--sheet"), i + 1 < args.count {   // Glint --sheet out.png [white|black]
            exit(Preview.writeSheet(to: args[i + 1], style: i + 2 < args.count ? args[i + 2] : "busy") ? 0 : 1)
        }
        GlintApp.main()
    }
}

struct GlintApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra("Glint", systemImage: "cursorarrow.motionlines") { PanelView() }
            .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // A second copy would draw a second cursor on top of the first.
        if let id = Bundle.main.bundleIdentifier, NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1 {
            NSApp.terminate(nil)
            return
        }
        NSApp.setActivationPolicy(.accessory)
        Engine.shared.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        Engine.shared.stop()
    }
}
