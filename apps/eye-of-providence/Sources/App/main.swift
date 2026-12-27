import AppKit

// Entry point for independent Eye of Providence (/Applications/Eye of Providence.app).
// Exclusively calls EyeStore.useRealHome() so tests never touch real home, Keychain, or UserDefaults.

@MainActor final class EyeAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        EyeStore.purgeTempImages()
        EyeMigration.migrateOnceIfNeeded()

        MacControl.approve = { ApprovalCoordinator.shared.approve($0) }

        let controller = EyeController.shared
        controller.overlayEnabled = true
        controller.openSettingsAction = { EyeSettingsWindowController.shared.show() }
        controller.quitAppAction = { NSApp.terminate(nil) }

        EyeHoverPanelController.shared.install()
        controller.installHotKey()
        controller.autoQuit.start()
        ModelHubClient.shared.startAutoConnect()
    }

    func applicationWillTerminate(_ notification: Notification) {
        EyeController.shared.autoQuit.stop()
        EyeController.shared.turnOff()
        ModelHubClient.shared.stopAutoConnect()
        ModelHubClient.shared.disconnect()
        EyeStore.purgeTempImages()
    }
}

EyeStore.useRealHome()
// Top-level code runs on the main thread; the delegate is main-actor isolated.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = EyeAppDelegate()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
