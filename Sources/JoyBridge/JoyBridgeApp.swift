import JoyConKit
import SwiftUI

@main
struct JoyBridgeApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @StateObject private var bridge = Bridge()

    var body: some Scene {
        MenuBarExtra {
            JoyBridgeMenu(bridge: bridge)
        } label: {
            Image(systemName: bridge.isConnected ? "gamecontroller.fill" : "gamecontroller")
                .accessibilityLabel("JoyBridge")
        }
        Window("JoyBridge", id: MainWindow.id) {
            MainWindow(bridge: bridge)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        Appearance.chosen.apply()
    }
}

/// What changes often. Everything else is in the window.
struct JoyBridgeMenu: View {
    @ObservedObject var bridge: Bridge
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if let problem = bridge.problem { Text(problem) }
        if bridge.needsAccessibility { Button("Open Accessibility Settings…", action: SettingsPage.accessibility.open) }
        ForEach(Side.allCases, id: \.self) { side in
            Text(bridge.summary(of: side))
        }
        Divider()
        Picker("Profile", selection: Binding(
            get: { bridge.profiles.active.name }, set: bridge.chooseProfile
        )) {
            ForEach(bridge.profiles.names, id: \.self) { Text($0).tag($0) }
        }
        if GamepadOutput.isEntitled {
            Picker("Joy-Cons act as", selection: Binding(get: { bridge.outputKind }, set: bridge.choose)) {
                ForEach(OutputKind.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            .pickerStyle(.inline)
        }
        if bridge.outputKind == .keyboard {
            Toggle("Mouse Mode", isOn: Binding(get: { bridge.isMouseModeOn }, set: bridge.setMouseMode))
        }
        if bridge.outputKind == .twoGamepads {
            Button("Swap Players", action: bridge.swapPlayers)
        } else {
            Toggle("Gyro Aiming", isOn: Binding(get: { bridge.isGyroOn }, set: bridge.setGyro))
        }
        Toggle("Pause", isOn: Binding(get: { bridge.isPaused }, set: bridge.setPaused))
        Divider()
        Button("Open JoyBridge…") {
            openWindow(id: MainWindow.id)
            NSApp.activate()
        }
        .keyboardShortcut(",")
        Button("Quit JoyBridge") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}
