import AppKit
import JoyConKit

/// Connects the Joy-Cons to the chosen output and publishes what the menu and
/// the window show.
final class Bridge: ObservableObject {
    @Published private(set) var links: [Side: JoyConCentral.LinkState] = [:]
    @Published private(set) var problem: String?
    @Published private(set) var isPaused = false
    @Published private(set) var profiles: ProfileList
    /// The colors of the Joy-Cons, kept after they disconnect.
    @Published private(set) var colors: [Side: JoyConColors] = [:]
    /// Whether the user lets JoyBridge control the Mac. Nothing works without it.
    @Published private(set) var isAllowed = Accessibility.isAllowed(askingUser: false)

    let version: String
    let updater = Updater.make()
    let monitor = InputMonitor()
    private let central = JoyConCentral()
    private let frontApp = FrontApp()
    let lowBattery = LowBattery()
    private static let approvedKey = "approvedJoyCons"
    private let file: ProfileFile
    private var gate: InputGate
    private var state = GamepadState()
    /// The state as the outputs get it.
    private var cleanState: GamepadState { keyMap.withoutDeadZones(state) }
    private var held = HeldInput()
    private var demoID = UUID()
    private var history = History()
    /// While a key is recorded, what the Joy-Cons press would be taken for it.
    private var isRecording = false
    /// Joy-Cons with a question on screen, so a shaky connection asks once.
    private var asking: Set<UUID> = []
    private var output: Output?
    private var outputProblem: String?
    private var fileProblem: String?
    private var hasAskedToBeAllowed = false
    private var lastUse = 0.0

    init(file: ProfileFile = .standard) {
        self.file = file
        // JoyBridge 0.1.6 and older kept these two outside the key map.
        let stored = file.load(fallback: Profile(
            name: "Default", output: GamepadOutput.isEntitled ? .gamepad : .keyboard,
            isMouseModeOn: UserDefaults.standard.bool(forKey: "mouseMode"),
            isGyroOn: UserDefaults.standard.bool(forKey: "gyroAiming"), keyMap: .standard
        ))
        profiles = stored.list
        fileProblem = stored.problem
        version = "JoyBridge \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] ?? "development build")"
        Log.write("\(version), \(ProcessInfo.processInfo.operatingSystemVersionString)")
        let approved = UserDefaults.standard.stringArray(forKey: Self.approvedKey) ?? []
        gate = InputGate(approved: Set(approved.compactMap(UUID.init)))
        logPermission()
        central.isApproved = { [weak self] joyCon in self?.isApproved(joyCon) ?? false }
        central.onReady = { [weak self] side, joyCon in self?.askToApprove(joyCon, side: side) }
        central.onInput = { [weak self] side, joyCon, input in
            let now = ProcessInfo.processInfo.systemUptime
            guard let self, let state = self.gate.receive(input, from: joyCon, side: side, now: now) else { return }
            self.pass(on: state)
        }
        central.onDisconnect = { [weak self] side in
            guard let self else { return }
            self.pass(on: self.gate.disconnect(side))
        }
        central.onTick = { [weak self] in
            guard let self, let state = self.gate.releaseSilent(now: ProcessInfo.processInfo.systemUptime) else { return }
            self.pass(on: state)
        }
        central.onChange = { [weak self] in self?.refresh() }
        frontApp.watch { [weak self] in self?.switchProfile(for: $0) }
        if let kind = demoEnv["JB_OUT"].flatMap(OutputKind.init) { profiles.active.output = kind }
        if demoEnv["JB_PAGE"] == "Pointer" { profiles.active.isMouseModeOn = true }
        if demoEnv["JB_PAUSE"] != nil { isPaused = true }
        startOutput()
        central.start()
        // Without this, quitting mid-press would leave a key held down.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.output?.stop() }
    }

    private func pass(on state: GamepadState) {
        self.state = state
        monitor.show(state)
        if !isPaused, !isRecording { output?.update(held.remove(from: cleanState)) }
    }

    var keyMap: KeyMap { profiles.active.keyMap }
    /// The buttons of the gamepad in use, or of one gamepad for both.
    var gamepadMap: GamepadMap {
        outputKind == .twoGamepads ? profiles.active.twoGamepads : profiles.active.gamepad
    }
    var standardGamepadMap: GamepadMap { outputKind == .twoGamepads ? .sideways : .standard }

    /// The Joy-Con buttons that share a gamepad with this one.
    func gamepadMates(of name: String) -> [String] {
        let sides = outputKind == .twoGamepads ? Side.allCases.filter { KeyMap.buttons(on: $0).contains(name) } : Side.allCases
        return sides.flatMap(KeyMap.buttons(on:)).filter { $0 != name }
    }
    var isMouseModeOn: Bool { profiles.active.isMouseModeOn }
    var isGyroOn: Bool { profiles.active.isGyroOn }
    /// Only a build that may create gamepads can use them.
    var outputKind: OutputKind { GamepadOutput.isEntitled ? profiles.active.output : .keyboard }

    /// Who holds a Joy-Con. One person holds both unless each is a gamepad.
    func player(of side: Side) -> Int {
        guard outputKind == .twoGamepads else { return 1 }
        return (profiles.active.players.firstIndex(of: side) ?? 0) + 1
    }

    /// The lights that are on, as `PlayerLights` gives them.
    func lights(of side: Side) -> UInt8 {
        PlayerLights.pattern(player: player(of: side), side: side, isSideways: outputKind == .twoGamepads)
    }

    /// One line on how a Joy-Con is doing.
    func summary(of side: Side) -> String {
        let name = side == .left ? "Left Joy-Con" : "Right Joy-Con"
        switch links[side] ?? .searching {
        case .searching:
            return "\(name): hold SYNC until the lights run"
        case .connecting:
            return "\(name): connecting"
        case .connected(let id, _, _) where !isApproved(id):
            return "\(name): waiting for you to allow it"
        case .connected(_, let battery, let rate):
            return "\(name): connected\(battery.map { ", battery \($0.summary)" } ?? ""), \(rate) updates/s"
        }
    }

    /// Whether a Joy-Con that may control the Mac is connected.
    var isConnected: Bool {
        links.values.contains { if case .connected(let id, _, _) = $0 { isApproved(id) } else { false } }
    }

    var hasApprovedJoyCons: Bool { !gate.approved.isEmpty }

    func isApproved(_ joyCon: UUID) -> Bool {
        gate.approved.contains(joyCon)
    }

    /// Every Joy-Con has to be allowed again after this.
    func forgetJoyCons() {
        gate.forgetAll()
        saveApproved()
        central.disconnectAll()
    }

    /// A paused gamepad stays connected and rests, because a game would take
    /// a new one for the old one being unplugged.
    func setPaused(_ paused: Bool) {
        isPaused = paused
        if paused {
            output?.update(GamepadState())
            central.play(.off, for: 0)
        } else {
            held = HeldInput(cleanState)
        }
        startOutput()
    }

    /// Lets go of everything until the key is recorded.
    func setRecording(_ isOn: Bool) {
        guard isOn != isRecording else { return }
        isRecording = isOn
        if isOn { output?.update(GamepadState()) } else { held = HeldInput(cleanState) }
    }

    func swapPlayers() { change("Swap players") { $0.active.isSwapped.toggle() } }
    func choose(_ kind: OutputKind) { change("Output") { $0.active.output = kind } }
    func setMouseMode(_ isOn: Bool) { change("Mouse mode") { $0.active.isMouseModeOn = isOn } }
    func setGyro(_ isOn: Bool) { change("Gyro aiming") { $0.active.isGyroOn = isOn } }
    /// - Parameter slider: which one is being dragged, if that is the cause.
    func use(_ map: KeyMap, change name: String, slider: AnyHashable? = nil) {
        change(name, slider: slider) { $0.active.keyMap = map.withinLimits() }
    }
    func use(_ map: GamepadMap, change name: String) {
        let path: WritableKeyPath<Profile, GamepadMap> = outputKind == .twoGamepads ? \.twoGamepads : \.gamepad
        change(name) { $0.active[keyPath: path] = map }
    }

    /// Everything of a profile but its name, output and apps.
    func restoreDefaults(of profile: String) {
        change("Restore defaults", in: profile) {
            $0.active.keyMap = .standard
            $0.active.gamepad = .standard
            $0.active.twoGamepads = .sideways
            $0.active.isSwapped = false
        }
    }

    /// Switching isn't a change to undo.
    func chooseProfile(_ name: String) {
        var list = profiles
        list.choose(name)
        use(list)
    }

    private func switchProfile(for app: String) {
        guard let name = profiles.name(for: app), name != profiles.active.name else { return }
        Log.write("profile \(name), because \(app) came to the front")
        chooseProfile(name)
    }

    /// Changes the profiles, saves them and applies the one in use.
    /// - Parameter name: what was changed, for Undo.
    func change(_ name: String, slider: AnyHashable? = nil, _ edit: (inout ProfileList) -> Void) {
        var changed = profiles
        edit(&changed)
        guard changed != profiles else { return }
        history.add(name, before: profiles, slider: slider, now: ProcessInfo.processInfo.systemUptime)
        use(changed)
    }

    /// Changes the profile that a question was about, whichever is in use by the
    /// time it is answered.
    func change(_ name: String, in profile: String, _ edit: (inout ProfileList) -> Void) {
        change(name) { $0.edit(profile, edit) }
    }

    /// What Undo would take back.
    var lastChange: String? {
        history.last.map { $0.profile == profiles.active.name ? $0.name : "\($0.name) in \($0.profile)" }
    }

    func undo() {
        if let before = history.undo(profiles) { use(before) }
    }

    /// Every change of the profiles goes through here.
    private func use(_ list: ProfileList) {
        let t0 = ProcessInfo.processInfo.systemUptime; defer { let t1 = ProcessInfo.processInfo.systemUptime; let since = Int((t0 - lastUse) * 1000); lastUse = t1; Log.write("USE took \(Int((t1 - t0) * 100000)) x10us, \(since) ms after the last") }
        let old = profiles.active
        profiles = list
        if !profiles.active.keepsRumble(of: old) { central.play(.off, for: 0) }
        // What a match measures belongs to the profile it started in.
        if profiles.active.name != old.name, let gamepad = output as? GamepadOutput, gamepad.match != nil {
            gamepad.match = nil
            follow(.stopped)
        }
        fileProblem = nil
        do {
            try file.save(profiles)
        } catch {
            Log.write("profiles: \(error.localizedDescription)")
            fileProblem = "The settings weren't saved. \(error.localizedDescription)"
        }
        startOutput()
    }

    /// Why the gyro can't be matched to a game right now, or nil when it can.
    var matchObstacle: String? {
        if outputKind != .gamepad { return "Matching works with one gamepad as the output." }
        if !isGyroOn { return "Turn on gyro aiming to match a game." }
        guard case .connected(let id, _, _) = links[.right], isApproved(id) else {
            return "Connect the right Joy-Con to match a game."
        }
        if isPaused { return "Resume to match a game." }
        return output == nil ? "JoyBridge can't create a gamepad yet." : nil
    }

    func matchGyro() {
        let map = keyMap, profile = profiles.active.name
        guard let gamepad = output as? GamepadOutput, let match = attempt({ try GyroMatch(map) })
        else { return refresh() }
        let alert = NSAlert()
        alert.messageText = "Match the gyro to your game?"
        alert.informativeText = """
            This makes the view turn as far as you turn the Joy-Con. After Start, go back to the game:

            1. \(map.gyroButton.isEmpty ? "Press A." : "Hold \(fullButtonLabel(map.gyroButton)) until the end, and press A.")
            2. The view creeps to the right. Press A as soon as you see it move.
            3. The view spins. Press A each time the same object passes the middle, four times in all.

            A short shake confirms each press. A long one means it's done. B stops it.
            """
        alert.addButton(withTitle: "Start")
        alert.addButton(withTitle: "Cancel")
        show(alert) { [weak self, weak gamepad] answer in
            guard let self, answer == .alertFirstButtonReturn else { return }
            // An app can bring another profile while the question is open, with
            // another button to hold.
            guard let gamepad, self.output === gamepad, self.profiles.active.name == profile else {
                return self.matchObstacle == nil ? self.matchGyro() : self.refresh()
            }
            gamepad.onMatch = { [weak self] in self?.follow($0) }
            gamepad.match = match
        }
    }

    private func follow(_ progress: GyroMatch.Progress) {
        switch progress {
        case .running: break
        // At full strength whatever the setting, because these tell the player
        // what to do next.
        case .step: central.play(.full, for: 0.12)
        case .stopped: Log.write("gyro: matching stopped")
        case .done(let start, let fullTurn):
            var map = keyMap
            map.gyroStickStart = start
            map.gyroStickFullTurn = fullTurn
            use(map, change: "Match gyro to game")
            Log.write("gyro: matched, \(keyMap.gyroSummary)")
            central.play(.full, for: 0.8)
        }
    }

    func testRumble(on sides: [Side] = Side.allCases) {
        central.play(.full.scaled(by: keyMap.rumbleStrength), for: 0.6, on: sides)
    }

    func showLog() {
        NSWorkspace.shared.open(Log.url)
    }

    func rememberThisMac() {
        let alert = NSAlert()
        alert.messageText = "Pair these Joy-Cons with this Mac?"
        alert.informativeText = """
            After this, pressing a button reconnects them here without holding SYNC.

            It replaces their pairing with your Switch 2. To use them there again, \
            attach them to the console once.
            """
        alert.addButton(withTitle: "Pair")
        alert.addButton(withTitle: "Cancel")
        show(alert) { [weak self] answer in
            guard let self, answer == .alertFirstButtonReturn else { return }
            self.central.rememberThisMac(in: self.gate.approved) { stored in
                let result = NSAlert()
                result.messageText = stored.isEmpty
                    ? "The Joy-Cons did not accept the pairing."
                    : "Paired: \(stored.map(\.rawValue).sorted().joined(separator: " and ")) Joy-Con."
                self.show(result)
            }
        }
    }

    /// Anyone nearby can put a Joy-Con in SYNC mode, so a new one controls
    /// nothing until the user says it's theirs.
    private func askToApprove(_ joyCon: UUID, side: Side) {
        guard !isApproved(joyCon), asking.insert(joyCon).inserted else { return }
        let alert = NSAlert()
        alert.messageText = "Let this \(side.rawValue) Joy-Con control your Mac?"
        alert.informativeText = """
            A Joy-Con that hasn't been used with this Mac just connected. Allow it only if \
            the one in your hand just clicked twice. It will be able to press keys and \
            move the pointer.
            """
        alert.addButton(withTitle: "Allow")
        alert.addButton(withTitle: "Don't Allow")
        // No shortcuts, so a Return meant for another app can't answer this.
        alert.buttons.forEach { $0.keyEquivalent = "" }
        show(alert) { [weak self] answer in
            guard let self else { return }
            self.asking.remove(joyCon)
            let isAllowed = answer == .alertFirstButtonReturn
            Log.write("\(side): \(isAllowed ? "allowed" : "not allowed") by the user")
            if isAllowed {
                self.gate.approve(joyCon)
                self.saveApproved()
                self.refresh()
            } else {
                self.central.ignore(joyCon)
            }
        }
    }

    private func saveApproved() {
        UserDefaults.standard.set(gate.approved.map(\.uuidString), forKey: Self.approvedKey)
    }

    /// Bluetooth events arrive on the main queue. An alert opened from one of
    /// them would hold back all the others until it closed, so the run loop
    /// opens it instead.
    private func show(_ alert: NSAlert, then: @escaping (NSApplication.ModalResponse) -> Void = { _ in }) {
        RunLoop.main.perform(inModes: [.common]) {
            NSApp.activate()
            then(alert.runModal())
        }
    }

    private func startOutput() {
        outputProblem = nil
        central.lights = Dictionary(uniqueKeysWithValues: Side.allCases.map { ($0, lights(of: $0)) })
        defer { refresh() }
        // A mistake in the key map leaves the gamepad working without the gyro.
        let gyro = outputKind == .gamepad && isGyroOn ? attempt { try GyroStick(keyMap) } : nil
        // Games would take a new gamepad for the old one being unplugged.
        if outputKind == .gamepad, let gamepad = output as? GamepadOutput {
            gamepad.gyro = gyro
            gamepad.map = gamepadMap
            return
        }
        if outputKind == .twoGamepads, let gamepads = output as? TwoPlayerOutput {
            gamepads.map = gamepadMap
            gamepads.sides = profiles.active.players
            return
        }
        if !isPaused, outputKind == .keyboard, let keyboard = output as? KeyboardOutput,
           (try? keyboard.use(keyMap, mouseMode: isMouseModeOn, gyroAiming: isGyroOn)) != nil { return }
        output?.stop()
        output = nil
        // A game can't end its own rumble once its gamepad is gone.
        central.play(.off, for: 0)
        // macOS refuses to create a gamepad until the user allows JoyBridge.
        // refresh() calls this again when they do.
        guard outputKind == .keyboard ? !isPaused : isAllowed else { return }
        held = HeldInput(cleanState)
        output = switch outputKind {
        case .keyboard:
            attempt { try KeyboardOutput(keyMap, mouseMode: isMouseModeOn, gyroAiming: isGyroOn) }
        case .gamepad:
            attempt { try GamepadOutput(map: gamepadMap, gyro: gyro) { [weak self] in self?.shake(Side.allCases, $0, for: $1) } }
        case .twoGamepads:
            attempt { try TwoPlayerOutput(map: gamepadMap, sides: profiles.active.players) { [weak self] in self?.shake([$0], $1, for: $2) } }
        }
    }

    /// Rumble from a game.
    private func shake(_ sides: [Side], _ rumble: Rumble, for duration: TimeInterval) {
        if !isPaused { central.play(rumble.scaled(by: keyMap.rumbleStrength), for: duration, on: sides) }
    }

    /// Shows what went wrong in the menu instead of throwing it.
    private func attempt<Result>(_ work: () throws -> Result) -> Result? {
        do {
            return try work()
        } catch {
            Log.write("output: \(error.localizedDescription)")
            outputProblem = error.localizedDescription
            return nil
        }
    }

    private func refresh() {
        let isNowAllowed = demoEnv["JB_IDLE"] == nil ? true : Accessibility.isAllowed(askingUser: false)
        if isNowAllowed != isAllowed {
            isAllowed = isNowAllowed
            logPermission()
            if isAllowed, output == nil { return startOutput() }
        }
        let battery: Battery? = .demo(demoEnv["JB_LOW"] != nil ? 1 : 8)
        if gate.approved.isEmpty { let id = UUID(); gate.approve(id); demoID = id }
        for side in Side.allCases { if let c = JoyConColors.demo(side) { colors[side] = c } }
        let newLinks: [Side: JoyConCentral.LinkState] = demoEnv["JB_IDLE"] != nil ? [.left: .searching, .right: .connecting] : [.left: .connected(id: demoID, battery: battery, reportsPerSecond: 33), .right: .connected(id: demoID, battery: battery, reportsPerSecond: 34)]
        let newProblem: String? = demoEnv["JB_IDLE"] != nil ? central.problem ?? permissionProblem : nil
        // Publishing an unchanged value would redraw an open menu every second.
        if demoEnv["JB_IDLE"] == nil, !isAllowed { isAllowed = true }
        if newLinks != links { links = newLinks }
        for side in Side.allCases {
            if let found = central.colors(of: side), found != colors[side] { colors[side] = found }
        }
        for (side, link) in newLinks {
            if case .connected(let id, let battery?, _) = link, isApproved(id) {
                lowBattery.check(side, joyCon: id, battery)
            }
        }
        updater?.isIdle = newLinks.values.allSatisfy { $0 == .searching }
        if newProblem != problem { problem = newProblem }
        // Asked once a Joy-Con is there, so it doesn't cover the Bluetooth prompt.
        if isConnected, !isAllowed, !hasAskedToBeAllowed {
            hasAskedToBeAllowed = true
            _ = Accessibility.isAllowed(askingUser: true)
        }
    }

    private func logPermission() {
        Log.write("control of this Mac: \(isAllowed ? "allowed" : "not allowed")")
    }

    /// Whether the problem shown is the missing permission, which has a button.
    var needsAccessibility: Bool { problem != nil && problem == permissionProblem }

    private var permissionProblem: String? {
        isAllowed ? nil : "Allow JoyBridge in System Settings > Privacy & Security > Accessibility."
    }
}
