import JoyConKit
import SwiftUI

/// The one window: what the Joy-Cons are doing, and every setting.
struct MainWindow: View {
    static let id = "main"

    enum Page: String, CaseIterable {
        case controls = "Controls", gyro = "Gyro", pointer = "Pointer", general = "General"

        var symbol: String {
            switch self {
            case .controls: "gamecontroller"
            case .gyro: "scope"
            case .pointer: "cursorarrow"
            case .general: "gearshape"
            }
        }
    }

    private static var window: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue == id } }

    @ObservedObject var bridge: Bridge
    @State private var page = demoEnv["JB_PAGE"].flatMap(Page.init) ?? .controls
    @State private var showsSensors = demoEnv["JB_SENSORS"] != nil

    var body: some View {
        // Its size comes from the window alone. Otherwise a page that grows or
        // shrinks moves the bottom bar.
        GeometryReader { space in
            VStack(spacing: 0) {
                TopBar(bridge: bridge, page: $page)
                Rule()
                content.frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                Rule()
                Footer(bridge: bridge, monitor: bridge.monitor)
            }
            .frame(width: space.size.width, height: space.size.height)
        }
        .background(Theme.background)
        .foregroundStyle(Theme.text)
        .tint(Theme.mint)
        // The top bar takes the place of the title bar, whose 32 points macOS
        // adds to this height.
        .ignoresSafeArea()
        .frame(width: 1100, height: 708)
        .onAppear { bridge.monitor.isWatched = true; NSApp.activate(ignoringOtherApps: true) }
        // macOS puts the cursor in the first number field, where keys sent by
        // the Joy-Cons would change it.
        .task(id: [page.rawValue, "\(showsSensors)"]) { Self.window?.makeFirstResponder(nil) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification), perform: endTyping)
        // Before an app can bring another profile, which would get the number.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification), perform: endTyping)
        .onDisappear { bridge.monitor.isWatched = false }
    }

    private func endTyping(_ note: Notification) {
        if let window = note.object as? NSWindow, window == Self.window { window.makeFirstResponder(nil) }
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .controls:
            ZStack(alignment: .topTrailing) {
                if showsSensors {
                    SensorsView(bridge: bridge, monitor: bridge.monitor)
                } else if bridge.outputKind == .twoGamepads {
                    TwoPlayersView(bridge: bridge, monitor: bridge.monitor)
                } else {
                    ControlsView(bridge: bridge, monitor: bridge.monitor)
                }
                Button { showsSensors.toggle() } label: {
                    Text(showsSensors ? "Back to Controls" : "Sensors").capLabel()
                }
                .buttonStyle(KeyCap())
                .padding(.top, 16)
                .padding(.trailing, 29)
            }
        case .gyro: GyroView(bridge: bridge, motion: bridge.monitor.motion)
        case .pointer: PointerView(bridge: bridge, monitor: bridge.monitor)
        case .general: GeneralView(bridge: bridge)
        }
    }
}

private struct TopBar: View {
    @ObservedObject var bridge: Bridge
    @Binding var page: MainWindow.Page

    var body: some View {
        HStack(spacing: 4) {
            Text("JoyBridge").font(.system(size: 16, weight: .bold)).padding(.trailing, 18)
            ForEach(MainWindow.Page.allCases, id: \.self) { item in
                Button { page = item } label: {
                    Label(item.rawValue, systemImage: item.symbol)
                        .font(.system(size: 14, weight: page == item ? .semibold : .regular))
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(page == item ? Theme.chosen : .clear, in: .rect(cornerRadius: 7))
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(page == item ? .isSelected : [])
            }
            Spacer()
            Button(action: bridge.undo) {
                Image(systemName: "arrow.uturn.backward").font(.system(size: 13)).frame(width: 34, height: 28)
            }
            .buttonStyle(KeyCap())
            .keyboardShortcut("z")
            .disabled(bridge.lastChange == nil)
            .opacity(bridge.lastChange == nil ? 0.5 : 1)
            .help(bridge.lastChange.map { "Undo: \($0)" } ?? "Nothing to undo")
            .accessibilityLabel(bridge.lastChange.map { "Undo \($0)" } ?? "Undo")
            .padding(.trailing, 8)
            ProfileMenu(bridge: bridge)
            HStack(spacing: 10) {
                if bridge.isPaused {
                    Label("Output paused", systemImage: "pause.fill").foregroundStyle(Theme.warning)
                }
                Button { bridge.setPaused(!bridge.isPaused) } label: {
                    Text(bridge.isPaused ? "Resume" : "Pause").capLabel(width: 84)
                }
                .buttonStyle(KeyCap())
                .help("While paused, the Joy-Cons do nothing on this Mac and still show here.")
            }
            .font(.system(size: 13))
            .padding(.leading, 12)
        }
        // Clear of the window's own three buttons.
        .padding(.leading, 88)
        .padding(.trailing, 16)
        .frame(height: 40)
        .background(Theme.bar)
    }
}

private struct ProfileMenu: View {
    /// Each with the profile it is about.
    private enum Question {
        case new(copyOf: String), rename(String)

        var title: String {
            switch self {
            case .new: "New profile"
            case .rename(let profile): "Rename “\(profile)”"
            }
        }
    }

    @ObservedObject var bridge: Bridge
    @State private var question: Question?
    @State private var name = ""
    @State private var toDelete: String?

    var body: some View {
        CapMenu(title: "Profile: \(shortProfileName(bridge.profiles.active.name))") {
            Picker("Profile", selection: Binding(
                get: { bridge.profiles.active.name }, set: bridge.chooseProfile
            )) {
                ForEach(bridge.profiles.names, id: \.self) { Text($0).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("New Profile…") {
                name = ""
                question = .new(copyOf: bridge.profiles.active.name)
            }
            Button("Rename…") {
                name = bridge.profiles.active.name
                question = .rename(name)
            }
            Button("Delete…") { toDelete = bridge.profiles.active.name }
                .disabled(bridge.profiles.names.count == 1)
        }
        .fixedSize()
        .help("A profile keeps its own output, buttons, speeds and gyro settings. Apps can bring it on: see General.")
        .alert(
            question?.title ?? "", isPresented: Binding(get: { question != nil }, set: { if !$0 { question = nil } }),
            presenting: question
        ) { asked in
            TextField("Name", text: $name)
            switch asked {
            case .new(let source):
                Button("Create") {
                    bridge.change("New profile") {
                        $0.choose(source)
                        $0.addCopy(named: name)
                    }
                }
            case .rename(let profile):
                Button("Rename") { bridge.change("Rename profile", in: profile) { $0.renameActive(to: name) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { asked in
            if case .new(let source) = asked { Text("It starts as a copy of “\(source)”. A game's name works well.") }
        }
        .confirmationDialog(
            "Delete “\(toDelete ?? "")”?",
            isPresented: Binding(get: { toDelete != nil }, set: { if !$0 { toDelete = nil } }), presenting: toDelete
        ) { profile in
            Button("Delete", role: .destructive) { bridge.change("Delete profile", in: profile) { $0.removeActive() } }
        } message: { _ in
            Text("Its button, speed and gyro settings go too.")
        }
    }
}

/// Says what is happening right now, and picks the output.
private struct Footer: View {
    @ObservedObject var bridge: Bridge
    @ObservedObject var monitor: InputMonitor

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(bridge.problem == nil ? Theme.mint : Theme.warning).frame(width: 9, height: 9)
            Text(message).lineLimit(1).truncationMode(.tail)
            if bridge.needsAccessibility {
                Button(action: SettingsPage.accessibility.open) { Text("Open Accessibility Settings…").capLabel() }
                    .buttonStyle(KeyCap())
            }
            Spacer()
            if GamepadOutput.isEntitled {
                Text("Joy-Cons act as")
                CapMenu(title: bridge.outputKind.label, width: 170) {
                    Picker("Joy-Cons act as", selection: Binding(get: { bridge.outputKind }, set: bridge.choose)) {
                        ForEach(OutputKind.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            } else {
                Text(bridge.outputKind.label)
            }
        }
        .font(.system(size: 14))
        .padding(.horizontal, 26)
        .frame(height: 48)
        .background(Theme.bar)
    }

    private var message: String {
        if let problem = bridge.problem { return problem }
        // In the order of the drawing, so the text doesn't jump around.
        let held = (KeyMap.buttons(on: .left) + KeyMap.buttons(on: .right)).filter(monitor.pressed.contains)
        guard !held.isEmpty else {
            let count = bridge.links.values.filter { if case .connected = $0 { true } else { false } }.count
            return ["No Joy-Con connected", "One Joy-Con connected", "Both Joy-Cons connected"][min(count, 2)]
        }
        let actions = held.map { name in
            bridge.actionLabel(
                for: name, isOnSurface: monitor.surfaces.contains(KeyMap.buttons(on: .left).contains(name) ? .left : .right)
            )
        }.filter { $0 != noAction }
        return held.map(fullButtonLabel).joined(separator: " + ") + "  →  "
            + (actions.isEmpty ? "Nothing" : actions.joined(separator: " + "))
            + (bridge.isPaused && !actions.isEmpty ? "  ·  Not sent while paused" : "")
    }
}
