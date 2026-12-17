import AppKit
import ScreenCaptureKit
import Carbon.HIToolbox

@main
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static var instance: AppDelegate?

    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        instance = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private enum State {
        case idle, starting, recording(Date), finishing
    }

    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private let recorder = Recorder()
    private var state: State = .idle
    private var windows: [SCWindow] = []
    private var permissionDenied = false
    private var recordingName = ""
    private var ticker: Timer?
    private var hotKeyRefs: [EventHotKeyRef?] = []
    private var picker: RegionPicker?
    private var regionFrame: RegionFrame?
    private var quitAfterFinish = false

    private var showsCursor: Bool {
        get { UserDefaults.standard.object(forKey: "showsCursor") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "showsCursor") }
    }

    private var light: Bool {
        get { UserDefaults.standard.bool(forKey: "light") }
        set { UserDefaults.standard.set(newValue, forKey: "light") }
    }
    private var recordingIsLight = false
    private let updater = Updater()

    static var saveDirectory: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WindowRec", isDirectory: true)
    }

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        menu.delegate = self
        statusItem.menu = menu

        recorder.onFinish = { url in
            Task { @MainActor in AppDelegate.instance?.didFinish(url) }
        }

        updater.onChange = { AppDelegate.instance?.rebuildMenu() }
        updater.checkIfNeeded()

        updateButton()
        registerHotKey()
        if !CGPreflightScreenCaptureAccess() {
            // 許可ダイアログは起動時の1回だけ
            CGRequestScreenCaptureAccess()
            permissionDenied = true
            rebuildMenu()
        } else {
            refreshWindows()
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        updater.checkIfNeeded()
        if case .idle = state, !permissionDenied { refreshWindows() }
    }

    // MARK: - Status bar

    private func updateButton() {
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageLeading
        button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)

        switch state {
        case .recording(let start):
            button.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")
            button.contentTintColor = .systemRed
            let s = Int(Date().timeIntervalSince(start))
            button.title = String(format: " %d:%02d", s / 60, s % 60)
            button.appearsDisabled = false
        case .starting, .finishing:
            button.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "WindowRec")
            button.contentTintColor = nil
            button.title = ""
            button.appearsDisabled = true
        case .idle:
            button.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "WindowRec")
            button.contentTintColor = nil
            button.title = ""
            button.appearsDisabled = false
        }
    }

    private func startTicker() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in AppDelegate.instance?.updateButton() }
        }
    }

    // MARK: - Menu

    private func refreshWindows() {
        Task {
            do {
                let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                windows = Self.recordable(content.windows)
                    .sorted { Self.appName($0).localizedStandardCompare(Self.appName($1)) == .orderedAscending }
                permissionDenied = false
            } catch {
                windows = []
                permissionDenied = true
            }
            rebuildMenu()
        }
    }

    private func rebuildMenu() {
        menu.removeAllItems()

        switch state {
        case .recording, .finishing, .starting:
            let current = NSMenuItem(title: recordingName, action: nil, keyEquivalent: "")
            current.isEnabled = false
            menu.addItem(current)
            let stop = addItem("停止", #selector(toggle), key: "r", mods: [.control, .option, .command])
            menu.addItem(.separator())
            if case .recording = state {} else { stop.isEnabled = false }
        case .idle:
            if permissionDenied {
                addItem("画面収録の設定を開く", #selector(openPrivacySettings))
                addItem("WindowRecを再起動", #selector(relaunch))
            } else {
                addItem("最前面のウインドウ", #selector(toggle), key: "r", mods: [.control, .option, .command])
                addItem("範囲", #selector(pickRegion), key: "a", mods: [.control, .option, .command])
                if !windows.isEmpty { menu.addItem(.separator()) }
                for w in windows {
                    let item = addItem(Self.label(for: w), #selector(recordWindow(_:)))
                    item.representedObject = w
                    if let pid = w.owningApplication?.processID,
                       let icon = NSRunningApplication(processIdentifier: pid)?.icon?.copy() as? NSImage {
                        icon.size = NSSize(width: 16, height: 16)
                        item.image = icon
                    }
                }
            }
        }

        menu.addItem(.separator())
        let cursor = addItem("カーソル", #selector(toggleCursor))
        cursor.state = showsCursor ? .on : .off
        // 録画中は切り替え不可（action なしの項目は無効表示になる）
        var idle = false
        if case .idle = state { idle = true }
        let lightItem = addItem("軽量", idle ? #selector(toggleLight) : nil)
        lightItem.state = (idle ? light : recordingIsLight) ? .on : .off
        addItem("保存先を開く", #selector(openFolder))
        menu.addItem(.separator())
        if updater.isUpdating {
            addItem("更新中…", nil)
        } else if let version = updater.availableVersion {
            addItem("v\(version) に更新", idle ? #selector(applyUpdate) : nil)
        }
        addItem("WindowRec \(Updater.currentVersion)", nil)
        addItem("終了", #selector(quit), key: "q", mods: [.command])
    }

    @discardableResult
    private func addItem(_ title: String, _ action: Selector?, key: String = "", mods: NSEvent.ModifierFlags = []) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = self
        menu.addItem(item)
        return item
    }

    private static func recordable(_ windows: [SCWindow]) -> [SCWindow] {
        let me = ProcessInfo.processInfo.processIdentifier
        return windows.filter { w in
            guard let app = w.owningApplication, app.processID != me else { return false }
            return w.windowLayer == 0 && w.frame.width >= 64 && w.frame.height >= 64
        }
    }

    private static func appName(_ w: SCWindow) -> String {
        let name = w.owningApplication?.applicationName ?? ""
        return name.isEmpty ? "Window" : name
    }

    private static func label(for w: SCWindow) -> String {
        let app = appName(w)
        guard let title = w.title, !title.isEmpty, title != app else { return app }
        let short = title.count > 50 ? String(title.prefix(50)) + "…" : title
        return "\(app) — \(short)"
    }

    // MARK: - Actions

    @objc private func toggle() {
        switch state {
        case .idle: startFrontmost()
        case .recording: stop()
        default: break
        }
    }

    @objc private func applyUpdate() {
        guard case .idle = state else { return }
        updater.apply()
    }

    static func updateFailed() {
        instance?.updater.markFailed()
    }

    @objc private func pickRegion() {
        switch state {
        case .recording: stop()
        case .idle:
            guard !permissionDenied else { NSSound.beep(); return }
            state = .starting
            updateButton()
            let picker = RegionPicker { result in
                AppDelegate.instance?.regionPicked(result)
            }
            self.picker = picker
            picker.show()
        default: break
        }
    }

    @objc private func recordWindow(_ sender: NSMenuItem) {
        guard let w = sender.representedObject as? SCWindow else { return }
        start(w)
    }

    @objc private func toggleLight() {
        light.toggle()
        rebuildMenu()
    }

    @objc private func toggleCursor() {
        showsCursor.toggle()
        rebuildMenu()
    }

    @objc private func openFolder() {
        try? FileManager.default.createDirectory(at: Self.saveDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Self.saveDirectory)
    }

    @objc private func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func relaunch() {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.7; /usr/bin/open \"$0\"", Bundle.main.bundlePath]
        try? task.run()
        NSApp.terminate(nil)
    }

    @objc private func quit() {
        if case .recording = state {
            quitAfterFinish = true
            stop()
        } else {
            NSApp.terminate(nil)
        }
    }

    // MARK: - Recording

    private func startFrontmost() {
        guard !permissionDenied else { NSSound.beep(); return }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier else { return }
        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else {
                permissionDenied = true
                rebuildMenu()
                return
            }
            let candidates = Self.recordable(content.windows).filter { $0.owningApplication?.processID == pid }
            guard let target = candidates.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else {
                NSSound.beep()
                return
            }
            start(target)
        }
    }

    private func start(_ window: SCWindow) {
        guard case .idle = state else { return }
        let scale = Self.backingScale(for: window.frame)
        let size = CGSize(width: window.frame.width * scale, height: window.frame.height * scale)
        begin(name: Self.label(for: window), fileName: Self.appName(window), frame: nil) {
            (SCContentFilter(desktopIndependentWindow: window), nil, size)
        }
    }

    private func regionPicked(_ result: (NSScreen, CGRect)?) {
        picker = nil
        guard let result else {
            state = .idle
            updateButton()
            rebuildMenu()
            return
        }
        let screen = result.0
        let rect = result.1
        let scale = screen.backingScaleFactor
        // ビュー座標（左下原点）→ ディスプレイ内座標（左上原点）
        let source = CGRect(x: rect.minX, y: screen.frame.height - rect.maxY, width: rect.width, height: rect.height)
        let size = CGSize(width: rect.width * scale, height: rect.height * scale)
        let onScreen = rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY)
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        let name = "範囲 \(Int(size.width)) × \(Int(size.height))"

        state = .idle
        begin(name: name, fileName: "範囲", frame: onScreen) {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw NSError(domain: "WindowRec", code: 3)
            }
            let me = ProcessInfo.processInfo.processIdentifier
            let mine = content.applications.filter { $0.processID == me }
            return (SCContentFilter(display: display, excludingApplications: mine, exceptingWindows: []), source, size)
        }
    }

    private func begin(name: String, fileName: String, frame: CGRect?,
                       make: @escaping () async throws -> (SCContentFilter, CGRect?, CGSize)) {
        guard case .idle = state, !updater.isUpdating else { return }
        state = .starting
        recordingName = name
        updateButton()
        rebuildMenu()

        let url = Self.makeURL(appName: fileName)
        let showsCursor = self.showsCursor
        let light = self.light
        recordingIsLight = light
        Task {
            do {
                let (filter, source, size) = try await make()
                try await recorder.start(filter: filter, sourceRect: source, size: size, to: url,
                                         showsCursor: showsCursor, light: light)
                state = .recording(Date())
                startTicker()
                if let frame {
                    let indicator = RegionFrame(frame: frame)
                    indicator.show()
                    regionFrame = indicator
                }
            } catch {
                NSLog("WindowRec start failed: \(error)")
                state = .idle
                NSSound.beep()
            }
            updateButton()
            rebuildMenu()
        }
    }

    private func stop() {
        guard case .recording = state else { return }
        state = .finishing
        ticker?.invalidate()
        regionFrame?.close()
        regionFrame = nil
        updateButton()
        rebuildMenu()
        Task { await recorder.stop() }
    }

    private func didFinish(_ url: URL?) {
        state = .idle
        ticker?.invalidate()
        regionFrame?.close()
        regionFrame = nil
        updateButton()
        rebuildMenu()

        if let url {
            if recordingIsLight {
                // そのままチャットに貼れるよう、ファイルをクリップボードへ
                let pasteboard = NSPasteboard.general
                pasteboard.clearContents()
                pasteboard.writeObjects([url as NSURL])
            }
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            NSSound.beep()
        }
        if quitAfterFinish { NSApp.terminate(nil) }
    }

    /// ウインドウがいちばん大きく重なっているディスプレイの倍率
    private static func backingScale(for frame: CGRect) -> CGFloat {
        let screens = NSScreen.screens
        guard let primary = screens.first else { return 2 }
        // SCWindow.frame は左上原点、NSScreen.frame は左下原点
        let flipped = CGRect(x: frame.minX, y: primary.frame.maxY - frame.maxY,
                             width: frame.width, height: frame.height)
        var bestArea: CGFloat = 0
        var bestScale = NSScreen.main?.backingScaleFactor ?? 2
        for screen in screens {
            let r = screen.frame.intersection(flipped)
            let area = r.isNull ? 0 : r.width * r.height
            if area > bestArea {
                bestArea = area
                bestScale = screen.backingScaleFactor
            }
        }
        return bestScale
    }

    private static func makeURL(appName: String) -> URL {
        try? FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let safe = appName
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return saveDirectory.appendingPathComponent("\(safe) \(f.string(from: Date())).mp4")
    }

    // MARK: - Global hotkeys（⌃⌥⌘R：最前面のウインドウ／⌃⌥⌘A：範囲）

    private func hotKeyPressed(_ id: UInt32) {
        if id == 2 { pickRegion() } else { toggle() }
    }

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKey = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            let id = hotKey.id
            Task { @MainActor in AppDelegate.instance?.hotKeyPressed(id) }
            return OSStatus(noErr)
        }, 1, &spec, nil, nil)

        let mods = UInt32(controlKey | optionKey | cmdKey)
        for (id, key) in [(UInt32(1), kVK_ANSI_R), (UInt32(2), kVK_ANSI_A)] {
            var ref: EventHotKeyRef?
            RegisterEventHotKey(UInt32(key), mods, EventHotKeyID(signature: OSType(0x5752_4543), id: id),
                                GetApplicationEventTarget(), 0, &ref)
            hotKeyRefs.append(ref)
        }
    }
}
