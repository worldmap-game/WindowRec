import AppKit

/// GitHub Releases の最新版を確認し、同梱の install.sh でアプリを入れ替える。
@MainActor
final class Updater {
    static let repo = "worldmap-game/WindowRec"

    private(set) var availableVersion: String?
    private(set) var isUpdating = false
    var onChange: (() -> Void)?

    private var lastCheck = Date.distantPast

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// 6時間に1回まで。起動時とメニューを開いたときに呼ぶ。
    func checkIfNeeded() {
        guard !isUpdating, Date().timeIntervalSince(lastCheck) > 6 * 3600 else { return }
        lastCheck = Date()
        Task {
            guard let latest = await Self.fetchLatest(),
                  Self.isNewer(latest, than: Self.currentVersion) else { return }
            self.availableVersion = latest
            self.onChange?()
        }
    }

    /// 新しい版をダウンロードして入れ替え、起動し直す。
    /// スクリプトは準備が整った時点でこのアプリを終了させる。失敗した場合はアプリはそのまま動き続ける。
    func apply() {
        guard !isUpdating, let script = Bundle.main.url(forResource: "install", withExtension: "sh") else {
            NSSound.beep()
            return
        }
        // 入れ替え中に自分自身（バンドル内のスクリプト）が消えないよう、一時フォルダへ写してから実行する
        let pid = ProcessInfo.processInfo.processIdentifier
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("windowrec-update-\(pid).sh")
        try? FileManager.default.removeItem(at: copy)
        do {
            try FileManager.default.copyItem(at: script, to: copy)
        } catch {
            NSSound.beep()
            return
        }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/bash")
        task.arguments = [copy.path, "--dest", Bundle.main.bundlePath, "--wait-pid", "\(pid)"]
        task.standardOutput = FileHandle.nullDevice
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { _ in
            // ここに来るのは失敗したときだけ（成功時は先にこのアプリが終了している）
            Task { @MainActor in AppDelegate.updateFailed() }
        }
        do {
            try task.run()
            isUpdating = true
            onChange?()
        } catch {
            NSSound.beep()
        }
    }

    func markFailed() {
        isUpdating = false
        NSSound.beep()
        onChange?()
    }

    private static func fetchLatest() async -> String? {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else { return nil }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String else { return nil }
        return tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        func parts(_ s: String) -> [Int] {
            let core = s.split(whereSeparator: { $0 == "-" || $0 == "+" }).first.map(String.init) ?? s
            var p = core.split(separator: ".").map { Int($0) ?? 0 }
            while p.count < 3 { p.append(0) }
            return p
        }
        let x = parts(a), y = parts(b)
        for i in 0..<3 where x[i] != y[i] { return x[i] > y[i] }
        return false
    }
}
