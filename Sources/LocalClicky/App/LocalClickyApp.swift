//
//  LocalClickyApp.swift
//  LocalClicky
//
//  Menu bar-only companion app — the fully-local build. No dock icon, no main
//  window, no cloud services, no analytics, no auto-updater phoning home. Just
//  an always-available status item; clicking it opens the floating panel with
//  the companion voice controls.
//

import ServiceManagement
import SwiftUI

@main
struct LocalClickyApp: App {
    @NSApplicationDelegateAdaptor(CompanionAppDelegate.self) var appDelegate

    var body: some Scene {
        // The app lives entirely in the menu bar panel managed by the
        // AppDelegate. This empty Settings scene satisfies SwiftUI's requirement
        // for at least one scene but is never shown (LSUIElement=true).
        Settings {
            EmptyView()
        }
    }
}

/// Manages the companion lifecycle: creates the menu bar panel and starts the
/// companion voice pipeline on launch.
@MainActor
final class CompanionAppDelegate: NSObject, NSApplicationDelegate {
    private var menuBarPanelManager: MenuBarPanelManager?
    private let companionManager = CompanionManager()
    // TEMP debug logger (remove at project end)
    private let pageProbeRunner = PageProbeRunner()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Line-buffer stdout so the 🧭 and 🔵 print lines reach ~/.clicky-gateway/app-stdout.log as they
        // happen; redirected to a file, stdout is block-buffered and they only appeared at quit.
        setvbuf(stdout, nil, _IOLBF, 0)
        guard relaunchInstalledCopyIfNeeded() == false else { return }

        print("🔵 LocalClicky: Starting...")
        print("🔵 LocalClicky: Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev")")

        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 0])

        menuBarPanelManager = MenuBarPanelManager(companionManager: companionManager)
        companionManager.start()
        // TEMP debug logger (remove at project end)
        pageProbeRunner.start()

        // Auto-open the panel on launch only if setup is still needed
        // (a permission hasn't been granted). Otherwise stay out of the way —
        // the first-run intro plays via the blue side-text beside the cursor.
        if !companionManager.allPermissionsGranted {
            menuBarPanelManager?.showPanelOnLaunch()
        }
        registerAsLoginItemIfNeeded()
    }

    /// TCC grants are tied to the exact signed app identity macOS is running.
    /// If a user launches LocalClicky from a DMG or another duplicate app bundle,
    /// System Settings can show Accessibility for that copy while the installed
    /// app still sees the grant as denied. Always hand off to the installed app.
    private func relaunchInstalledCopyIfNeeded() -> Bool {
        let currentAppURL = Bundle.main.bundleURL.standardizedFileURL
        guard currentAppURL.pathExtension == "app" else { return false }

        let systemInstalledURL = URL(fileURLWithPath: "/Applications/LocalClicky.app").standardizedFileURL
        let userInstalledURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/LocalClicky.app", isDirectory: true)
            .standardizedFileURL
        let candidates = [systemInstalledURL, userInstalledURL]

        if candidates.contains(where: { $0.path == currentAppURL.path }) {
            return false
        }

        guard let installedAppURL = candidates.first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
            return false
        }

        print("⚠️ LocalClicky: launched from \(currentAppURL.path); relaunching installed app.")
        NSWorkspace.shared.open(installedAppURL)
        NSApp.terminate(nil)
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        companionManager.refreshPermissionsAfterAppBecameActive()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // TEMP debug logger (remove at project end)
        pageProbeRunner.stop()
        companionManager.stop()
    }

    /// Registers the app as a login item so it launches on startup. Shows up in
    /// System Settings → General → Login Items so the user can turn it off.
    private func registerAsLoginItemIfNeeded() {
        let loginItemService = SMAppService.mainApp
        if loginItemService.status != .enabled {
            do {
                try loginItemService.register()
            } catch {
                print("⚠️ LocalClicky: failed to register as login item: \(error)")
            }
        }
    }
}
