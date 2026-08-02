import SwiftUI
import AppKit

private enum APIState: Equatable {
    case missing, checking, valid, invalid, unreachable

    var label: String {
        switch self {
        case .missing: return "未设置"
        case .checking: return "验证中"
        case .valid: return "已连接"
        case .invalid: return "密钥无效"
        case .unreachable: return "网络不可用"
        }
    }

    var color: Color {
        switch self {
        case .valid: return .green
        case .checking, .unreachable: return .orange
        case .missing, .invalid: return .red
        }
    }
}

private struct RecoveryOption: Identifiable, Hashable {
    let id: String
    let url: URL
    let title: String
    let subtitle: String
}

private struct SwitcherOperationLogger {
    let url: URL
    private let fm = FileManager.default
    private let maximumBytes = 1_000_000
    private let backupCount = 3

    func append(
        event: String,
        transactionID: String? = nil,
        source: CodexEngine? = nil,
        target: CodexEngine? = nil,
        result: String? = nil,
        error: Error? = nil
    ) {
        var record: [String: String] = [
            "timestamp": ISO8601DateFormatter().string(from: Date()),
            "event": LogSanitizer.sanitize(event)
        ]
        if let transactionID { record["transaction_id"] = LogSanitizer.sanitize(transactionID) }
        if let source { record["source"] = source.rawValue }
        if let target { record["target"] = target.rawValue }
        if let result { record["result"] = LogSanitizer.sanitize(result) }
        if let error { record["error"] = LogSanitizer.sanitize(error.localizedDescription) }

        guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]),
              var line = String(data: data, encoding: .utf8) else { return }
        line += "\n"
        do {
            try fm.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try rotateIfNeeded(adding: line.utf8.count)
            let bytes = Data(line.utf8)
            if fm.fileExists(atPath: url.path) {
                let handle = try FileHandle(forWritingTo: url)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: bytes)
            } else {
                try bytes.write(to: url, options: .atomic)
            }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            // Logging must never prevent switching or recovery.
        }
    }

    private func rotateIfNeeded(adding byteCount: Int) throws {
        let current = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard current + byteCount > maximumBytes else { return }
        for index in stride(from: backupCount, through: 1, by: -1) {
            let destination = URL(fileURLWithPath: url.path + ".\(index)")
            let source = index == 1
                ? url
                : URL(fileURLWithPath: url.path + ".\(index - 1)")
            if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
            if fm.fileExists(atPath: source.path) { try fm.moveItem(at: source, to: destination) }
        }
    }
}

@MainActor
private final class EngineSwitcherModel: ObservableObject {
    @Published var activeEngine: CodexEngine = .openAI
    @Published var apiState: APIState = .missing
    @Published var statusMessage = "正在读取当前 Codex 配置…"
    @Published var isSwitching = false
    @Published var showingKeySheet = false
    @Published var showingRecoverySheet = false
    @Published var keyDraft = ""
    @Published var sharedProjects: [SharedProject] = []
    @Published var selectedProjectID = ""
    @Published var recoveryOptions: [RecoveryOption] = []
    @Published var selectedRecoveryID = ""

    private let fm = FileManager.default
    private let home = FileManager.default.homeDirectoryForCurrentUser

    private var codexHome: URL { home.appendingPathComponent(".codex", isDirectory: true) }
    private var configURL: URL { codexHome.appendingPathComponent("config.toml") }
    private var engineDirectory: URL { codexHome.appendingPathComponent("engine-profiles", isDirectory: true) }
    private var recoveryDirectory: URL { engineDirectory.appendingPathComponent("recovery", isDirectory: true) }
    private var secretDirectory: URL { codexHome.appendingPathComponent("secrets", isDirectory: true) }
    private var keyURL: URL { secretDirectory.appendingPathComponent("deepseek-api-key") }
    private var modelsURL: URL { codexHome.appendingPathComponent("models.deepseek.json") }
    private var globalStateURL: URL { codexHome.appendingPathComponent(".codex-global-state.json") }
    private var engineSettingsURL: URL { engineDirectory.appendingPathComponent("engine-settings.json") }
    private var logURL: URL { engineDirectory.appendingPathComponent("switcher.log") }

    var selectedProject: SharedProject? {
        sharedProjects.first { $0.id == selectedProjectID }
    }

    init() {
        do {
            try ensureResources()
            try ensureRecoveryDirectory()
            refreshRecoveryOptions()
            let current = try String(contentsOf: configURL, encoding: .utf8)
            activeEngine = ConfigEditor.detectEngine(in: current)
            try rememberPreferences(from: current, for: activeEngine)
            statusMessage = "当前引擎：\(activeEngine.title)。"
            writeLog(event: "launch", source: activeEngine, result: "ready")
            do {
                try loadSharedProjects()
            } catch {
                statusMessage += " 项目列表读取失败：\(error.localizedDescription)"
            }
            if fm.fileExists(atPath: keyURL.path) {
                apiState = .checking
                Task { await validateKey() }
            }
        } catch {
            statusMessage = "初始化失败：\(error.localizedDescription)"
            writeLog(event: "launch", result: "failed", error: error)
        }
    }

    func switchTo(_ target: CodexEngine) {
        guard target.isAvailable else {
            statusMessage = "DeepSeek 当前尚未开放 V4 Pro 的 Codex 接入，请先使用 V4 Flash。"
            return
        }
        if target == activeEngine {
            reopenSelectedProject()
            return
        }
        if target != .openAI && !fm.fileExists(atPath: keyURL.path) {
            statusMessage = "请先设置 DeepSeek API Key。"
            showingKeySheet = true
            return
        }
        if target != .openAI && apiState == .invalid {
            statusMessage = "DeepSeek API Key 已确认无效，请先更换或重新验证。"
            return
        }
        if target != .openAI && apiState == .checking {
            statusMessage = "正在验证 DeepSeek API Key，请稍候再切换。"
            return
        }
        guard !isSwitching else { return }
        isSwitching = true
        statusMessage = "正在准备切换到 \(target.title)…"
        Task { await performSwitch(to: target) }
    }

    func reopenSelectedProject() {
        guard let project = selectedProject, !project.primaryPath.isEmpty else {
            statusMessage = "请先选择一个共享项目。"
            return
        }
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: project.primaryPath, isDirectory: &isDirectory), isDirectory.boolValue else {
            statusMessage = "项目目录不存在：\(project.displayPath)"
            return
        }
        guard let url = ProjectLinkBuilder.newChatURL(for: project.primaryPath),
              NSWorkspace.shared.open(url) else {
            statusMessage = "无法通过 Codex 打开项目：\(project.name)。"
            return
        }
        statusMessage = "已在 \(activeEngine.title) 中打开：\(project.name)。"
    }

    func refreshSharedProjects() {
        do {
            try loadSharedProjects()
            statusMessage = sharedProjects.isEmpty
                ? "Codex 中还没有本地项目。"
                : "项目列表已刷新；当前选择：\(selectedProject?.name ?? "未选择")。"
        } catch {
            statusMessage = "刷新项目失败：\(error.localizedDescription)"
        }
    }

    func refreshConfiguration() {
        do {
            let current = try String(contentsOf: configURL, encoding: .utf8)
            activeEngine = ConfigEditor.detectEngine(in: current)
            try rememberPreferences(from: current, for: activeEngine)
            try loadSharedProjects()
            statusMessage = "已重新检测；当前引擎：\(activeEngine.title)。"
        } catch {
            statusMessage = "重新检测失败：\(error.localizedDescription)"
        }
    }

    var hasConfigRecovery: Bool { !recoveryOptions.isEmpty }

    func restoreSelectedConfiguration() {
        guard !isSwitching,
              let recovery = recoveryOptions.first(where: { $0.id == selectedRecoveryID }) else {
            statusMessage = "没有可恢复的切换记录。"
            return
        }
        showingRecoverySheet = false
        isSwitching = true
        Task { await performRestore(from: recovery.url) }
    }

    private func performSwitch(to target: CodexEngine) async {
        var transactionID: String?
        var sourceEngine: CodexEngine?
        do {
            let currentBeforeQuit = try String(contentsOf: configURL, encoding: .utf8)
            sourceEngine = ConfigEditor.detectEngine(in: currentBeforeQuit)
            writeLog(event: "switch_started", source: sourceEngine, target: target)

            statusMessage = "正在完全退出 Codex…"
            try await terminateCodex()

            // Codex may persist settings while quitting. Always use the newest
            // config as the base so plugins, MCP servers, permissions, and desktop
            // preferences cannot drift between providers.
            let currentAfterQuit = try String(contentsOf: configURL, encoding: .utf8)
            guard let sourceEngine else { throw switchError("无法识别当前引擎。") }
            let currentTransactionID = newTransactionID(label: sourceEngine.rawValue)
            transactionID = currentTransactionID
            try saveRecoveryPoint(currentAfterQuit, transactionID: currentTransactionID)
            try rememberPreferences(from: currentAfterQuit, for: sourceEngine)

            let base = target == .openAI
                ? currentAfterQuit
                : try ConfigEditor.ensureDeepSeekProvider(in: currentAfterQuit, keyPath: keyURL.path)
            let normalized = ConfigEditor.makeConfig(
                from: base,
                for: target,
                preferences: preferences(for: target),
                deepSeekCatalogPath: modelsURL.path
            )
            guard ConfigEditor.detectEngine(in: normalized) == target else {
                throw switchError("目标配置校验失败，已停止切换。")
            }

            var updatedGlobalState: Data?
            if !selectedProjectID.isEmpty, fm.fileExists(atPath: globalStateURL.path) {
                let currentGlobalState = try Data(contentsOf: globalStateURL)
                updatedGlobalState = try ProjectStateEditor.selectingProject(
                    in: currentGlobalState, projectID: selectedProjectID
                )
                try saveGlobalStateRecoveryPoint(currentGlobalState, transactionID: currentTransactionID)
            }

            try atomicWrite(normalized, to: configURL)
            do {
                if let updatedGlobalState {
                    try atomicWrite(updatedGlobalState, to: globalStateURL)
                }
            } catch {
                // Keep the provider and project selection as one operation.
                try? atomicWrite(currentAfterQuit, to: configURL)
                throw error
            }
            activeEngine = target
            refreshRecoveryOptions()
            statusMessage = "配置已加载，正在打开 \(target.title)…"
            try await openCodex()
            if let project = selectedProject {
                statusMessage = "已打开 \(target.title)：\(project.name)。新建任务即可使用。"
            } else {
                statusMessage = "已打开 \(target.title)。新建任务即可使用。"
            }
            writeLog(
                event: "switch_finished",
                transactionID: transactionID,
                source: sourceEngine,
                target: target,
                result: "success"
            )
        } catch {
            statusMessage = "切换失败：\(error.localizedDescription)"
            refreshRecoveryOptions()
            writeLog(
                event: "switch_finished",
                transactionID: transactionID,
                source: sourceEngine,
                target: target,
                result: "failed",
                error: error
            )
        }
        isSwitching = false
    }

    private func performRestore(from recoveryURL: URL) async {
        let recoveryID = RecoveryNaming.transactionID(forConfigFileName: recoveryURL.lastPathComponent)
        var recoveredEngine: CodexEngine?
        writeLog(event: "restore_started", transactionID: recoveryID)
        do {
            guard recoveryURL.deletingLastPathComponent().standardizedFileURL == recoveryDirectory.standardizedFileURL,
                  fm.fileExists(atPath: recoveryURL.path) else {
                throw switchError("所选恢复点已不存在，请刷新后重试。")
            }
            let globalStateRecoveryURL = pairedGlobalStateURL(for: recoveryURL)
            statusMessage = "正在完全退出 Codex 并恢复所选记录…"
            try await terminateCodex()

            // 先备份当前状态（同一事务 ID），保证任何失败都能人工找回。
            let currentConfig = try String(contentsOf: configURL, encoding: .utf8)
            let currentEngine = ConfigEditor.detectEngine(in: currentConfig)
            let currentGlobalState = fm.fileExists(atPath: globalStateURL.path)
                ? try Data(contentsOf: globalStateURL)
                : nil
            let backupID = newTransactionID(label: "before-restore-\(currentEngine.rawValue)")
            try saveRecoveryPoint(currentConfig, transactionID: backupID)
            if let currentGlobalState {
                try saveGlobalStateRecoveryPoint(currentGlobalState, transactionID: backupID)
            }
            try rememberPreferences(from: currentConfig, for: currentEngine)

            // 预检恢复内容：配置可解析、项目状态 JSON 有效。
            let recovered = try String(contentsOf: recoveryURL, encoding: .utf8)
            recoveredEngine = ConfigEditor.detectEngine(in: recovered)
            guard let recoveredEngine else { throw switchError("无法识别恢复点引擎。") }
            let base = recoveredEngine == .openAI
                ? recovered
                : try ConfigEditor.ensureDeepSeekProvider(in: recovered, keyPath: keyURL.path)
            let normalized = ConfigEditor.makeConfig(
                from: base,
                for: recoveredEngine,
                preferences: ConfigEditor.preferences(in: recovered, for: recoveredEngine),
                deepSeekCatalogPath: modelsURL.path
            )
            var recoveredGlobalState: Data?
            if let globalStateRecoveryURL {
                let data = try Data(contentsOf: globalStateRecoveryURL)
                try ProjectStateEditor.validateState(in: data)
                recoveredGlobalState = data
            }

            // 配置与项目状态一起写入；任何一步失败都回滚到当前值。
            do {
                try atomicWrite(normalized, to: configURL)
                if let recoveredGlobalState {
                    try atomicWrite(recoveredGlobalState, to: globalStateURL)
                }
            } catch {
                try? atomicWrite(currentConfig, to: configURL)
                if let currentGlobalState {
                    try? atomicWrite(currentGlobalState, to: globalStateURL)
                }
                throw error
            }

            try rememberPreferences(from: normalized, for: recoveredEngine)
            activeEngine = recoveredEngine
            refreshRecoveryOptions()
            try await openCodex()
            statusMessage = "已恢复所选记录（\(recoveredEngine.title)）并打开 Codex。"
            writeLog(
                event: "restore_finished",
                transactionID: recoveryID,
                target: recoveredEngine,
                result: "success"
            )
        } catch {
            statusMessage = "恢复失败：\(error.localizedDescription)"
            refreshRecoveryOptions()
            writeLog(
                event: "restore_finished",
                transactionID: recoveryID,
                target: recoveredEngine,
                result: "failed",
                error: error
            )
        }
        isSwitching = false
    }

    private func terminateCodex() async throws {
        let bundleID = "com.openai.codex"
        var apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        for app in apps { app.terminate() }

        for _ in 0..<24 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if apps.isEmpty { return }
        }

        for app in apps { app.forceTerminate() }
        for _ in 0..<12 {
            try? await Task.sleep(nanoseconds: 500_000_000)
            apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
            if apps.isEmpty { return }
        }
        throw switchError("Codex 没有完全退出，配置未替换。请先按 ⌘Q。")
    }

    private func openCodex() async throws {
        let fallback = URL(fileURLWithPath: "/Applications/ChatGPT.app", isDirectory: true)
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex")
                ?? (fm.fileExists(atPath: fallback.path) ? fallback : nil) else {
            throw switchError("找不到 ChatGPT / Codex 应用。")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let _: Void = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { _, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: ()) }
            }
        }
    }

    private func ensureResources() throws {
        try fm.createDirectory(at: codexHome, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        guard let modelSource = Bundle.main.url(forResource: "models.deepseek", withExtension: "json") else {
            throw switchError("应用缺少 DeepSeek 模型目录。")
        }
        let modelData = try Data(contentsOf: modelSource)
        if (try? Data(contentsOf: modelsURL)) != modelData {
            try modelData.write(to: modelsURL, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: modelsURL.path)
        }
    }

    private func ensureRecoveryDirectory() throws {
        try fm.createDirectory(at: engineDirectory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try fm.createDirectory(at: recoveryDirectory, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
    }

    private func loadSharedProjects() throws {
        guard fm.fileExists(atPath: globalStateURL.path) else {
            sharedProjects = []
            selectedProjectID = ""
            return
        }

        let catalog = try ProjectCatalogReader.read(
            from: Data(contentsOf: globalStateURL),
            preferredProjectID: selectedProjectID.isEmpty ? nil : selectedProjectID
        )
        sharedProjects = catalog.projects
        selectedProjectID = catalog.selectedProjectID
    }

    private func loadEngineSettings() -> EngineSettingsFile {
        guard let data = try? Data(contentsOf: engineSettingsURL),
              let settings = try? JSONDecoder().decode(EngineSettingsFile.self, from: data) else {
            return EngineSettingsFile()
        }
        return settings
    }

    private func preferences(for engine: CodexEngine) -> EnginePreferences? {
        loadEngineSettings().engines[engine.rawValue]
    }

    private func rememberPreferences(from config: String, for engine: CodexEngine) throws {
        var settings = loadEngineSettings()
        let preferences = ConfigEditor.preferences(in: config, for: engine)
        guard settings.engines[engine.rawValue] != preferences else { return }
        settings.engines[engine.rawValue] = preferences
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try atomicWrite(encoder.encode(settings), to: engineSettingsURL)
    }

    private func newTransactionID(label: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return "\(formatter.string(from: Date()))-\(label)"
    }

    private func saveRecoveryPoint(_ config: String, transactionID: String) throws {
        let url = recoveryDirectory.appendingPathComponent("\(transactionID)-config.toml")
        try Data(config.utf8).write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try? pruneRecoveryPoints(keeping: 30)
    }

    private func saveGlobalStateRecoveryPoint(_ data: Data, transactionID: String) throws {
        let url = recoveryDirectory.appendingPathComponent("\(transactionID)-global-state.json")
        try data.write(to: url, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try? pruneRecoveryPoints(keeping: 30)
    }

    private func pairedGlobalStateURL(for configURL: URL) -> URL? {
        let name = configURL.lastPathComponent
        guard RecoveryNaming.usesPairedGlobalState(name) else { return nil }
        let base = RecoveryNaming.transactionID(forConfigFileName: name)
        let url = recoveryDirectory.appendingPathComponent("\(base)-global-state.json")
        return fm.fileExists(atPath: url.path) ? url : nil
    }

    private func recoveryFiles() -> [URL] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey]
        let files = (try? fm.contentsOfDirectory(at: recoveryDirectory, includingPropertiesForKeys: Array(keys))) ?? []
        return files.filter { (try? $0.resourceValues(forKeys: keys).isRegularFile) == true }
            .sorted {
                let left = (try? $0.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                let right = (try? $1.resourceValues(forKeys: keys).contentModificationDate) ?? .distantPast
                return left > right
            }
    }

    private func refreshRecoveryOptions() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        let displayFormatter = DateFormatter()
        displayFormatter.locale = Locale(identifier: "zh_CN")
        displayFormatter.dateFormat = "MM月dd日 HH:mm:ss"

        recoveryOptions = recoveryFiles()
            .filter { RecoveryNaming.isConfigFileName($0.lastPathComponent) }
            .prefix(10)
            .map { url in
                let name = url.lastPathComponent
                let timestamp = String(name.prefix(19))
                let dateTitle = formatter.date(from: timestamp).map(displayFormatter.string(from:))
                    ?? timestamp
                let transaction = RecoveryNaming.transactionID(forConfigFileName: name)
                let labelStart = transaction.index(transaction.startIndex, offsetBy: min(20, transaction.count))
                let label = String(transaction[labelStart...]).replacingOccurrences(of: "-", with: " ")
                let hasState = pairedGlobalStateURL(for: url) != nil
                return RecoveryOption(
                    id: name,
                    url: url,
                    title: "\(dateTitle) · \(label)",
                    subtitle: hasState ? "配置 + 项目状态" : "仅配置（旧版恢复点）"
                )
            }
        if !recoveryOptions.contains(where: { $0.id == selectedRecoveryID }) {
            selectedRecoveryID = recoveryOptions.first?.id ?? ""
        }
    }

    private func pruneRecoveryPoints(keeping limit: Int) throws {
        let files = recoveryFiles()
        let removals = RecoveryFilePlanner.filesToRemove(
            orderedNewestFirst: files.map(\.lastPathComponent),
            keepingFileLimit: limit
        )
        for file in files where removals.contains(file.lastPathComponent) {
            try fm.removeItem(at: file)
        }
    }

    private func atomicWrite(_ content: String, to destination: URL) throws {
        try atomicWrite(Data(content.utf8), to: destination)
    }

    private func atomicWrite(_ data: Data, to destination: URL) throws {
        let temporary = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.lastPathComponent)-\(UUID().uuidString)")
        try data.write(to: temporary, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        if fm.fileExists(atPath: destination.path) {
            _ = try fm.replaceItemAt(destination, withItemAt: temporary)
        } else {
            try fm.moveItem(at: temporary, to: destination)
        }
    }

    func saveKey() {
        let key = keyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.hasPrefix("sk-"), key.count >= 16 else {
            apiState = .invalid
            statusMessage = "API Key 格式不正确，应以 sk- 开头。"
            return
        }
        do {
            try fm.createDirectory(at: secretDirectory, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            let temporary = secretDirectory.appendingPathComponent(".deepseek-key-\(UUID().uuidString)")
            try Data((key + "\n").utf8).write(to: temporary, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
            if fm.fileExists(atPath: keyURL.path) {
                _ = try fm.replaceItemAt(keyURL, withItemAt: temporary)
            } else {
                try fm.moveItem(at: temporary, to: keyURL)
            }
            keyDraft = ""
            showingKeySheet = false
            apiState = .checking
            Task { await validateKey() }
        } catch {
            statusMessage = "保存密钥失败：\(error.localizedDescription)"
        }
    }

    func validateKey() async {
        guard let data = try? Data(contentsOf: keyURL),
              let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            apiState = .missing
            return
        }
        apiState = .checking
        var request = URLRequest(url: URL(string: "https://api.deepseek.com/models")!)
        request.timeoutInterval = 15
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if code == 200 {
                apiState = .valid
                statusMessage = "DeepSeek 密钥有效；当前引擎：\(activeEngine.title)。"
            } else if code == 401 || code == 403 {
                apiState = .invalid
                statusMessage = "DeepSeek 密钥无效（HTTP \(code)）。"
            } else {
                apiState = .unreachable
                statusMessage = "DeepSeek 服务暂时不可用（HTTP \(code)），仍可尝试切换。"
            }
        } catch {
            apiState = .unreachable
            statusMessage = "DeepSeek 网络暂时不可用，仍可尝试切换。"
        }
    }

    func openKeysPage() {
        if let url = URL(string: "https://platform.deepseek.com/api_keys") { NSWorkspace.shared.open(url) }
    }

    func openLog() {
        guard fm.fileExists(atPath: logURL.path) else {
            statusMessage = "日志尚未生成；完成一次启动或切换后再试。"
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([logURL])
    }

    private func writeLog(
        event: String,
        transactionID: String? = nil,
        source: CodexEngine? = nil,
        target: CodexEngine? = nil,
        result: String? = nil,
        error: Error? = nil
    ) {
        SwitcherOperationLogger(url: logURL).append(
            event: event,
            transactionID: transactionID,
            source: source,
            target: target,
            result: result,
            error: error
        )
    }

    private func switchError(_ message: String) -> NSError {
        NSError(domain: "CodexEngineSwitcher", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message])
    }
}

private struct EngineCard: View {
    let engine: CodexEngine
    let active: Bool
    let disabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Text(engine == .openAI ? "GPT" : "DS")
                    .font(.system(size: 14, weight: .heavy, design: .rounded))
                    .foregroundStyle(engine == .openAI ? Color.blue : Color.teal)
                    .frame(width: 48, height: 48)
                    .background((engine == .openAI ? Color.blue : Color.teal).opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text(engine.title).font(.headline)
                    Text(engine.subtitle).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if active {
                    Label("当前", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(.green)
                } else if !engine.isAvailable {
                    Text("暂未开放").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                } else {
                    Text("切换并打开").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15)
                .stroke(active ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.13)))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

private struct EngineSwitcherView: View {
    @StateObject private var model = EngineSwitcherModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Codex 引擎切换器")
                        .font(.system(size: 27, weight: .bold, design: .rounded))
                }
                Spacer()
                HStack(spacing: 6) {
                    Circle().fill(model.apiState.color).frame(width: 8, height: 8)
                    Text("DeepSeek \(model.apiState.label)").font(.caption.weight(.semibold))
                }
                .padding(.top, 5)
            }

            VStack(spacing: 10) {
                ForEach(CodexEngine.allCases) { engine in
                    EngineCard(engine: engine, active: model.activeEngine == engine,
                               disabled: model.isSwitching || !engine.isAvailable) {
                        model.switchTo(engine)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("共享项目", systemImage: "folder.badge.gearshape")
                        .font(.headline)
                    Spacer()
                    Button("刷新") { model.refreshSharedProjects() }
                        .disabled(model.isSwitching)
                }

                if model.sharedProjects.isEmpty {
                    Text("Codex 中还没有可选择的本地项目。")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    HStack(spacing: 12) {
                        Picker("共享项目", selection: $model.selectedProjectID) {
                            ForEach(model.sharedProjects) { project in
                                Text(project.name).tag(project.id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: .infinity)

                        Button("在当前引擎打开") { model.reopenSelectedProject() }
                            .buttonStyle(.borderedProminent)
                            .disabled(model.isSwitching || model.selectedProject == nil)
                    }
                    Text(model.selectedProject?.displayPath ?? "")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .padding(14)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 15))
            .overlay(RoundedRectangle(cornerRadius: 15).stroke(Color.secondary.opacity(0.13)))

            if model.isSwitching {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(model.statusMessage).font(.callout).foregroundStyle(.secondary)
                }
            } else {
                Text(model.statusMessage).font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }

            HStack(spacing: 10) {
                Button("设置 / 更换 API Key") {
                    model.keyDraft = ""
                    model.showingKeySheet = true
                }
                Button("验证 DeepSeek") { Task { await model.validateKey() } }
                    .disabled(model.apiState == .missing || model.apiState == .checking)
                Button("打开密钥页") { model.openKeysPage() }
                Button("打开日志") { model.openLog() }
                Spacer()
                Button("重新检测") { model.refreshConfiguration() }
                    .disabled(model.isSwitching)
                Button("选择恢复点") { model.showingRecoverySheet = true }
                    .disabled(model.isSwitching || !model.hasConfigRecovery)
            }

            Label("项目文件共享，模型设置分别记忆；GPT / DeepSeek 会话历史分别保留。",
                  systemImage: "externaldrive.fill.badge.checkmark")
                .font(.caption).foregroundStyle(.green)
        }
        .padding(24)
        .frame(width: 700, height: 690)
        .sheet(isPresented: $model.showingKeySheet) {
            VStack(alignment: .leading, spacing: 16) {
                Text("设置 DeepSeek API Key").font(.title2.bold())
                Text("密钥保存在 ~/.codex/secrets/deepseek-api-key，权限为 600。")
                    .font(.callout).foregroundStyle(.secondary)
                SecureField("sk-…", text: $model.keyDraft).textFieldStyle(.roundedBorder)
                HStack {
                    Button("打开密钥页") { model.openKeysPage() }
                    Spacer()
                    Button("取消") { model.showingKeySheet = false }
                    Button("保存并验证") { model.saveKey() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.keyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .padding(24).frame(width: 500)
        }
        .sheet(isPresented: $model.showingRecoverySheet) {
            VStack(alignment: .leading, spacing: 16) {
                Text("选择恢复点").font(.title2.bold())
                Text("恢复前会再次备份当前配置；配置与项目状态会成对恢复，失败时自动回滚。")
                    .font(.callout).foregroundStyle(.secondary)
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(model.recoveryOptions) { option in
                            Button {
                                model.selectedRecoveryID = option.id
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: model.selectedRecoveryID == option.id
                                          ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(model.selectedRecoveryID == option.id
                                                         ? Color.accentColor : Color.secondary)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(option.title).font(.headline)
                                        Text(option.subtitle).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(12)
                                .background(Color(nsColor: .controlBackgroundColor),
                                            in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(height: 300)
                HStack {
                    Spacer()
                    Button("取消") { model.showingRecoverySheet = false }
                    Button("恢复并重启 Codex") { model.restoreSelectedConfiguration() }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.selectedRecoveryID.isEmpty)
                }
            }
            .padding(24).frame(width: 560)
        }
    }
}

@main
private struct CodexEngineSwitcherApp: App {
    var body: some Scene {
        WindowGroup { EngineSwitcherView() }
            .windowResizability(.contentSize)
            .commands { CommandGroup(replacing: .newItem) { } }
    }
}
