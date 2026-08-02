import Foundation

enum CodexEngine: String, CaseIterable, Identifiable, Codable {
    case openAI = "openai"
    case deepSeekFlash = "deepseek-flash"
    case deepSeekPro = "deepseek-pro"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openAI: return "OpenAI / GPT"
        case .deepSeekFlash: return "DeepSeek V4 Flash"
        case .deepSeekPro: return "DeepSeek V4 Pro"
        }
    }

    var subtitle: String {
        switch self {
        case .openAI: return "原账号、GPT 模型和云端内容"
        case .deepSeekFlash: return "速度优先，适合日常编码"
        case .deepSeekPro: return "能力优先，适合复杂任务"
        }
    }

    var defaultModel: String {
        switch self {
        case .openAI: return "gpt-5.6-sol"
        case .deepSeekFlash: return "deepseek-v4-flash"
        case .deepSeekPro: return "deepseek-v4-pro"
        }
    }

    var provider: String { self == .openAI ? "openai" : "deepseek" }
    var isAvailable: Bool { self != .deepSeekPro }
}

struct EnginePreferences: Codable, Equatable {
    var model: String
    var reasoningEffort: String
    var modelCatalogJSON: String?
}

struct EngineSettingsFile: Codable, Equatable {
    var version = 1
    var engines: [String: EnginePreferences] = [:]
}

struct SharedProject: Identifiable, Hashable, Equatable {
    let id: String
    let name: String
    let rootPaths: [String]

    var primaryPath: String { rootPaths.first ?? "" }

    var displayPath: String {
        NSString(string: primaryPath).abbreviatingWithTildeInPath
    }
}

struct ProjectCatalog: Equatable {
    let projects: [SharedProject]
    let selectedProjectID: String
}

enum ProjectCatalogError: LocalizedError, Equatable {
    case invalidJSON
    case invalidStateSchema

    var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "Codex 全局状态格式无效。"
        case .invalidStateSchema:
            return "Codex 全局状态缺少有效的项目字段。"
        }
    }
}

enum ProjectCatalogReader {
    static func read(from data: Data, preferredProjectID: String? = nil) throws -> ProjectCatalog {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ProjectCatalogError.invalidJSON
        }
        guard let state = object as? [String: Any],
              let localProjects = state["local-projects"] as? [String: Any] else {
            throw ProjectCatalogError.invalidStateSchema
        }

        let order = state["project-order"] as? [String] ?? []
        let activeID = (state["selected-project"] as? [String: Any])?["projectId"] as? String
        var parsed: [String: SharedProject] = [:]

        for (key, value) in localProjects {
            guard let dictionary = value as? [String: Any] else { continue }
            let declaredID = (dictionary["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = (declaredID?.isEmpty == false ? declaredID : nil) ?? key
            let roots = (dictionary["rootPaths"] as? [String] ?? [])
                .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard !id.isEmpty, !roots.isEmpty else { continue }

            let declaredName = (dictionary["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let pathName = URL(fileURLWithPath: roots[0]).lastPathComponent
            let name = (declaredName?.isEmpty == false ? declaredName : nil)
                ?? (pathName.isEmpty ? id : pathName)
            parsed[id] = SharedProject(id: id, name: name, rootPaths: roots)
        }

        var projects: [SharedProject] = []
        var seen = Set<String>()
        for id in order where !seen.contains(id) {
            guard let project = parsed[id] else { continue }
            projects.append(project)
            seen.insert(id)
        }
        projects.append(contentsOf: parsed.values
            .filter { !seen.contains($0.id) }
            .sorted {
                let comparison = $0.name.localizedStandardCompare($1.name)
                return comparison == .orderedSame ? $0.id < $1.id : comparison == .orderedAscending
            })

        let preferred = preferredProjectID.flatMap { parsed[$0] != nil ? $0 : nil }
        let active = activeID.flatMap { parsed[$0] != nil ? $0 : nil }
        return ProjectCatalog(
            projects: projects,
            selectedProjectID: preferred ?? active ?? projects.first?.id ?? ""
        )
    }
}

enum LogSanitizer {
    private static let maximumLength = 500
    private static let keyPattern = try! NSRegularExpression(
        pattern: #"sk-[A-Za-z0-9_-]{8,}"#,
        options: []
    )

    static func sanitize(_ value: String) -> String {
        let range = NSRange(value.startIndex..<value.endIndex, in: value)
        let redacted = keyPattern.stringByReplacingMatches(
            in: value,
            options: [],
            range: range,
            withTemplate: "[REDACTED]"
        )
        if redacted.count <= maximumLength { return redacted }
        return String(redacted.prefix(maximumLength)) + "…"
    }
}

enum ProjectLinkBuilder {
    static func newChatURL(for path: String) -> URL? {
        var components = URLComponents()
        components.scheme = "codex"
        components.host = "new"
        components.queryItems = [URLQueryItem(name: "path", value: path)]
        return components.url
    }
}

enum ConfigEditorError: LocalizedError, Equatable {
    case duplicateTable(String)

    var errorDescription: String? {
        switch self {
        case .duplicateTable(let table):
            return "配置中存在重复的 \(table)，已停止切换，请先修复该 TOML 表。"
        }
    }
}

enum ProjectStateError: LocalizedError, Equatable {
    case invalidJSON
    case invalidStateSchema
    case projectNotFound(String)
    case invalidProject(String)
    case encodingFailed

    var errorDescription: String? {
        switch self {
        case .invalidJSON:
            return "Codex 全局状态格式无效。"
        case .invalidStateSchema:
            return "Codex 全局状态缺少必要的项目字段。"
        case .projectNotFound(let id):
            return "所选项目已不存在（\(id)），请刷新项目列表。"
        case .invalidProject(let id):
            return "所选项目 \(id) 缺少有效的 rootPaths，请刷新项目列表。"
        case .encodingFailed:
            return "更新后的项目状态无法保存。"
        }
    }
}

enum ProjectStateEditor {
    /// 恢复完整状态前执行结构校验，避免把数组、字符串或不相关的 JSON
    /// 写入 `.codex-global-state.json`。
    static func validateState(in data: Data) throws {
        let state = try stateDictionary(in: data)
        guard state["local-projects"] is [String: Any] else {
            throw ProjectStateError.invalidStateSchema
        }
        if let selected = state["selected-project"], !(selected is [String: Any]) {
            throw ProjectStateError.invalidStateSchema
        }
        if let roots = state["active-workspace-roots"], !(roots is [String]) {
            throw ProjectStateError.invalidStateSchema
        }
        if let roots = state["electron-saved-workspace-roots"], !(roots is [String]) {
            throw ProjectStateError.invalidStateSchema
        }
    }

    /// 在 Codex 全局状态中切换到指定项目：只更新当前项目、工作区入口与
    /// 已保存的工作区根目录（追加去重），不触碰会话数据库或其它字段。
    static func selectingProject(in data: Data, projectID: String) throws -> Data {
        var state = try stateDictionary(in: data)
        guard let localProjects = state["local-projects"] as? [String: Any] else {
            throw ProjectStateError.projectNotFound(projectID)
        }
        guard let project = localProjects[projectID] as? [String: Any] else {
            throw ProjectStateError.projectNotFound(projectID)
        }
        guard let roots = project["rootPaths"] as? [String], !roots.isEmpty else {
            throw ProjectStateError.invalidProject(projectID)
        }

        state["selected-project"] = ["type": "local", "projectId": projectID]
        state["active-workspace-roots"] = roots

        var savedRoots = state["electron-saved-workspace-roots"] as? [String] ?? []
        for root in roots where !savedRoots.contains(root) {
            savedRoots.append(root)
        }
        state["electron-saved-workspace-roots"] = savedRoots

        guard JSONSerialization.isValidJSONObject(state) else {
            throw ProjectStateError.encodingFailed
        }
        do {
            return try JSONSerialization.data(withJSONObject: state,
                                              options: [.sortedKeys, .withoutEscapingSlashes])
        } catch {
            throw ProjectStateError.encodingFailed
        }
    }

    private static func stateDictionary(in data: Data) throws -> [String: Any] {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw ProjectStateError.invalidJSON
        }
        guard let state = object as? [String: Any] else {
            throw ProjectStateError.invalidStateSchema
        }
        return state
    }
}

enum RecoveryFilePlanner {
    /// 输入必须按修改时间从新到旧排列。带相同事务 ID 的 config/global-state
    /// 文件会作为一个整体保留或删除，绝不会只删其中一个。
    static func filesToRemove(orderedNewestFirst names: [String], keepingFileLimit limit: Int) -> Set<String> {
        guard limit > 0 else { return Set(names) }

        var groupOrder: [String] = []
        var groups: [String: [String]] = [:]
        for name in names {
            let key = transactionKey(for: name)
            if groups[key] == nil { groupOrder.append(key) }
            groups[key, default: []].append(name)
        }

        var keptCount = 0
        var reachedLimit = false
        var removals = Set<String>()
        for key in groupOrder {
            let group = groups[key] ?? []
            if !reachedLimit, keptCount + group.count <= limit {
                keptCount += group.count
            } else {
                reachedLimit = true
                removals.formUnion(group)
            }
        }
        return removals
    }

    private static func transactionKey(for name: String) -> String {
        for suffix in ["-config.toml", "-global-state.json"] where name.hasSuffix(suffix) {
            return "transaction:" + String(name.dropLast(suffix.count))
        }
        return "legacy:" + name
    }
}

enum RecoveryNaming {
    private static let transactionalSuffix = "-config.toml"
    private static let legacySuffix = ".toml"

    static func isConfigFileName(_ name: String) -> Bool {
        name.hasSuffix(legacySuffix)
    }

    static func transactionID(forConfigFileName name: String) -> String {
        if name.hasSuffix(transactionalSuffix) {
            return String(name.dropLast(transactionalSuffix.count))
        }
        if name.hasSuffix(legacySuffix) {
            return String(name.dropLast(legacySuffix.count))
        }
        return name
    }

    static func usesPairedGlobalState(_ name: String) -> Bool {
        name.hasSuffix(transactionalSuffix)
    }
}

enum ConfigEditor {
    static func detectEngine(in config: String) -> CodexEngine {
        let values = rootValues(in: config)
        let provider = values["model_provider"] ?? "openai"
        let model = values["model"] ?? ""
        if provider == "deepseek" {
            return model == CodexEngine.deepSeekPro.defaultModel ? .deepSeekPro : .deepSeekFlash
        }
        return .openAI
    }

    static func preferences(in config: String, for engine: CodexEngine) -> EnginePreferences {
        let values = rootValues(in: config)
        return EnginePreferences(
            model: values["model"] ?? engine.defaultModel,
            reasoningEffort: values["model_reasoning_effort"] ?? "high",
            modelCatalogJSON: values["model_catalog_json"]
        )
    }

    static func rootValues(in config: String) -> [String: String] {
        var result: [String: String] = [:]
        for line in config.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("[") { break }
            guard let key = assignmentKey(trimmed), let equals = trimmed.firstIndex(of: "=") else { continue }
            let rawValue = String(trimmed[trimmed.index(after: equals)...])
            result[key] = decodedScalar(rawValue)
        }
        return result
    }

    static func makeConfig(
        from source: String,
        for engine: CodexEngine,
        preferences: EnginePreferences?,
        deepSeekCatalogPath: String
    ) -> String {
        let selected = preferences ?? EnginePreferences(
            model: engine.defaultModel,
            reasoningEffort: "high",
            modelCatalogJSON: engine == .openAI ? nil : deepSeekCatalogPath
        )
        let catalogPath = engine == .openAI
            ? selected.modelCatalogJSON
            : (selected.modelCatalogJSON ?? deepSeekCatalogPath)

        var desired: [(String, String)] = [
            ("model", quoted(selected.model)),
            ("model_provider", quoted(engine.provider)),
            ("model_reasoning_effort", quoted(selected.reasoningEffort))
        ]
        if let catalogPath, !catalogPath.isEmpty {
            desired.append(("model_catalog_json", quoted(catalogPath)))
        }
        let desiredMap = Dictionary(uniqueKeysWithValues: desired)
        let managedKeys: Set<String> = ["model", "model_provider", "model_reasoning_effort", "model_catalog_json"]

        var output: [String] = []
        var seen = Set<String>()
        var inRoot = true
        var insertedMissing = false

        func missingLines() -> [String] {
            desired.compactMap { key, value in seen.contains(key) ? nil : "\(key) = \(value)" }
        }

        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if inRoot, trimmed.hasPrefix("[") {
                let additions = missingLines()
                if !additions.isEmpty {
                    output.append(contentsOf: additions)
                    output.append("")
                }
                insertedMissing = true
                inRoot = false
            }

            if inRoot, let key = assignmentKey(trimmed) {
                if key == "profile" { continue }
                if managedKeys.contains(key) {
                    if let value = desiredMap[key], !seen.contains(key) {
                        output.append("\(key) = \(value)")
                    }
                    seen.insert(key)
                    continue
                }
            }
            output.append(line)
        }

        if !insertedMissing {
            output.append(contentsOf: missingLines())
        }
        return output.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }

    static func ensureDeepSeekProvider(in source: String, keyPath: String) throws -> String {
        let providerPath = "model_providers.deepseek"
        let authPath = "model_providers.deepseek.auth"
        let providerHeader = "[\(providerPath)]"
        let authHeader = "[\(authPath)]"
        try rejectDuplicateTable(providerPath, in: source)
        try rejectDuplicateTable(authPath, in: source)

        var result = source
        if !containsTable(providerPath, in: result) {
            let block = [
                providerHeader,
                "name = \"DeepSeek\"",
                "base_url = \"https://api.deepseek.com/\"",
                "wire_api = \"responses\"",
                ""
            ]
            if let authIndex = tableIndex(authPath, in: result) {
                var lines = result.components(separatedBy: "\n")
                lines.insert(contentsOf: block, at: authIndex)
                result = normalized(lines)
            } else {
                result = appendingBlock(block, to: result)
            }
        }
        result = addMissingKeys(
            to: providerPath,
            in: result,
            required: [
                ("name", "\"DeepSeek\""),
                ("base_url", "\"https://api.deepseek.com/\""),
                ("wire_api", "\"responses\"")
            ]
        )

        if !containsTable(authPath, in: result) {
            result = appendingBlock([authHeader], to: result)
        }
        result = addMissingKeys(
            to: authPath,
            in: result,
            required: [
                ("command", "\"/bin/cat\""),
                ("args", "[\(quoted(keyPath))]"),
                ("timeout_ms", "5000"),
                ("refresh_interval_ms", "0")
            ]
        )
        return result
    }

    private static func addMissingKeys(
        to header: String,
        in source: String,
        required: [(String, String)]
    ) -> String {
        var lines = source.components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { tablePath(of: $0) == header }) else {
            return source
        }
        let end = lines[(start + 1)...].firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("[")
        }) ?? lines.endIndex
        let existing = Set(lines[(start + 1)..<end].compactMap { assignmentKey($0.trimmingCharacters(in: .whitespaces)) })
        let additions = required.compactMap { key, value in existing.contains(key) ? nil : "\(key) = \(value)" }
        lines.insert(contentsOf: additions, at: end)
        return normalized(lines)
    }

    private static func rejectDuplicateTable(_ path: String, in source: String) throws {
        let count = source.components(separatedBy: "\n")
            .filter { tablePath(of: $0) == path }.count
        if count > 1 { throw ConfigEditorError.duplicateTable("[\(path)]") }
    }

    private static func containsTable(_ path: String, in source: String) -> Bool {
        tableIndex(path, in: source) != nil
    }

    private static func tableIndex(_ path: String, in source: String) -> Int? {
        source.components(separatedBy: "\n").firstIndex { tablePath(of: $0) == path }
    }

    /// 把一行 TOML 表头规范成路径，如 `[ model_providers.deepseek ] # 注释`
    /// 归一为 `model_providers.deepseek`；不是普通表头时返回 nil。
    private static func tablePath(of line: String) -> String? {
        let stripped = stripComment(line).trimmingCharacters(in: .whitespaces)
        guard stripped.hasPrefix("["), !stripped.hasPrefix("[["), stripped.hasSuffix("]") else {
            return nil
        }
        let inner = String(stripped.dropFirst().dropLast())
        let parts = inner.split(separator: ".").map { $0.trimmingCharacters(in: .whitespaces) }
        guard !parts.isEmpty, parts.allSatisfy({ !$0.isEmpty }) else { return nil }
        return parts.joined(separator: ".")
    }

    private static func appendingBlock(_ block: [String], to source: String) -> String {
        let base = source.trimmingCharacters(in: .newlines)
        return base + (base.isEmpty ? "" : "\n\n") + block.joined(separator: "\n") + "\n"
    }

    private static func normalized(_ lines: [String]) -> String {
        lines.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }

    private static func assignmentKey(_ line: String) -> String? {
        guard !line.hasPrefix("#"), let equals = line.firstIndex(of: "=") else { return nil }
        return String(line[..<equals]).trimmingCharacters(in: .whitespaces)
    }

    private static func decodedScalar(_ raw: String) -> String {
        let value = stripComment(raw).trimmingCharacters(in: .whitespaces)
        guard value.count >= 2, value.first == "\"", value.last == "\"" else { return value }
        let inner = String(value.dropFirst().dropLast())
        return inner.replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    private static func stripComment(_ value: String) -> String {
        var quoted = false
        var escaped = false
        for index in value.indices {
            let character = value[index]
            if escaped { escaped = false; continue }
            if character == "\\", quoted { escaped = true; continue }
            if character == "\"" { quoted.toggle(); continue }
            if character == "#", !quoted { return String(value[..<index]) }
        }
        return value
    }

    private static func quoted(_ value: String) -> String {
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
