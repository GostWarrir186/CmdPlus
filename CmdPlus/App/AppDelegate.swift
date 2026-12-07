import AppKit

/// Handles app lifecycle events SwiftUI doesn't expose (launch, quit).
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Apply the theme before any window appears to avoid a flash.
        AppTheme.saved.apply()
        // Finder's "Convert to…" items. A tiny object; the converter itself loads only when used.
        NSApp.servicesProvider = ConverterService.shared
        // Start modules on the next run loop pass so launch feels instant.
        Task { @MainActor in
            ModuleManager.shared.startEnabledModules()
            NotchPanelController.shared.start()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ModuleManager.shared.stopAll()
    }
}
