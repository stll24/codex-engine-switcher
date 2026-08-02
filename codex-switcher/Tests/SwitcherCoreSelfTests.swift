import Foundation

private enum SelfTestError: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let message): return message
        }
    }
}

private func tableCount(_ source: String, _ path: String) -> Int {
    source.components(separatedBy: "\n").filter { line in
        let noComment = line.contains("#")
            ? String(line[..<line.firstIndex(of: "#")!])
            : line
        let stripped = noComment.trimmingCharacters(in: .whitespaces)
        guard stripped.hasPrefix("["), stripped.hasSuffix("]") else { return false }
        let parts = stripped.dropFirst().dropLast()
            .split(separator: ".").map { $0.trimmingCharacters(in: .whitespaces) }
        return parts.joined(separator: ".") == path
    }.count
}

@main
private enum SwitcherCoreSelfTests {
    private static var completed = 0

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw SelfTestError.failed(message) }
    }

    private static func test(_ name: String, _ body: () throws -> Void) throws {
        try body()
        completed += 1
        print("PASS \(name)")
    }

    static func main() throws {
        try test("OpenAI 设置恢复且无关字段不变") {
            let source = """
            model = "deepseek-v4-flash"
            model_provider = "deepseek"
            model_reasoning_effort = "high"
            model_catalog_json = "/tmp/deepseek.json"
            approval_policy = "never"

            [features]
            plugins = true
            """
            let preferences = EnginePreferences(
                model: "gpt-custom",
                reasoningEffort: "medium",
                modelCatalogJSON: "/tmp/openai.json"
            )
            let result = ConfigEditor.makeConfig(
                from: source,
                for: .openAI,
                preferences: preferences,
                deepSeekCatalogPath: "/tmp/deepseek.json"
            )
            try expect(result.contains("model = \"gpt-custom\""), "没有恢复 OpenAI 模型")
            try expect(result.contains("model_reasoning_effort = \"medium\""), "没有恢复推理等级")
            try expect(result.contains("model_catalog_json = \"/tmp/openai.json\""), "没有恢复 OpenAI 模型目录")
            try expect(result.contains("approval_policy = \"never\""), "意外改动了无关配置")
            try expect(result.contains("[features]\nplugins = true"), "意外改动了配置表")
        }

        try test("OpenAI 无自定义目录时移除 DeepSeek 目录") {
            let source = """
            model = "deepseek-v4-flash"
            model_provider = "deepseek"
            model_catalog_json = "/tmp/deepseek.json"
            """
            let preferences = EnginePreferences(model: "gpt-5", reasoningEffort: "low", modelCatalogJSON: nil)
            let result = ConfigEditor.makeConfig(
                from: source,
                for: .openAI,
                preferences: preferences,
                deepSeekCatalogPath: "/tmp/deepseek.json"
            )
            try expect(!result.contains("model_catalog_json"), "DeepSeek 模型目录没有移除")
        }

        try test("Provider 缺项补全且重复执行结果不变") {
            let source = """
            model = "gpt-5"

            [model_providers.deepseek]
            name = "My DeepSeek"
            base_url = "https://example.invalid/"
            """
            let once = try ConfigEditor.ensureDeepSeekProvider(in: source, keyPath: "/tmp/key")
            let twice = try ConfigEditor.ensureDeepSeekProvider(in: once, keyPath: "/tmp/key")
            try expect(once == twice, "Provider 补全不是幂等操作")
            try expect(once.components(separatedBy: "[model_providers.deepseek]").count - 1 == 1, "生成了重复 Provider 表")
            try expect(once.components(separatedBy: "[model_providers.deepseek.auth]").count - 1 == 1, "生成了重复 Auth 表")
            try expect(once.contains("name = \"My DeepSeek\""), "覆盖了已有名称")
            try expect(once.contains("base_url = \"https://example.invalid/\""), "覆盖了已有地址")
            try expect(once.contains("wire_api = \"responses\""), "没有补全 wire_api")
            try expect(once.contains("args = [\"/tmp/key\"]"), "没有补全密钥命令参数")
        }

        try test("缺失父表时插入到 Auth 表之前") {
            let source = """
            model = "gpt-5"

            [model_providers.deepseek.auth]
            command = "/bin/cat"
            """
            let result = try ConfigEditor.ensureDeepSeekProvider(in: source, keyPath: "/tmp/key")
            guard let parent = result.range(of: "[model_providers.deepseek]"),
                  let auth = result.range(of: "[model_providers.deepseek.auth]") else {
                throw SelfTestError.failed("缺少补全后的 Provider 表")
            }
            try expect(parent.lowerBound < auth.lowerBound, "父表没有放在子表之前")
        }

        try test("重复受管表会被拒绝") {
            let source = """
            [model_providers.deepseek]
            name = "One"
            [model_providers.deepseek]
            name = "Two"
            """
            do {
                _ = try ConfigEditor.ensureDeepSeekProvider(in: source, keyPath: "/tmp/key")
                throw SelfTestError.failed("重复表没有被拒绝")
            } catch is ConfigEditorError {
                // Expected.
            }
        }

        try test("行尾注释与表头空格不影响补全且幂等") {
            let source = """
            model = "gpt-5"

            [model_providers.deepseek] # provider
            name = "DeepSeek"
            base_url = "https://api.deepseek.com/"

            [ model_providers.deepseek.auth ] # auth
            command = "/bin/cat"
            """
            let once = try ConfigEditor.ensureDeepSeekProvider(in: source, keyPath: "/tmp/key")
            let twice = try ConfigEditor.ensureDeepSeekProvider(in: once, keyPath: "/tmp/key")
            try expect(once == twice, "带注释/空格的表头补全不是幂等操作")
            try expect(tableCount(once, "model_providers.deepseek") == 1, "生成了重复 Provider 表")
            try expect(tableCount(once, "model_providers.deepseek.auth") == 1, "生成了重复 Auth 表")
            try expect(once.contains("wire_api = \"responses\""), "没有补全 wire_api")
            try expect(once.contains("args = [\"/tmp/key\"]"), "没有补全密钥命令参数")
        }

        try test("注释与空格变体的重复表也会被拒绝") {
            let source = """
            [model_providers.deepseek] # one
            name = "One"

            [ model_providers.deepseek ]
            name = "Two"
            """
            do {
                _ = try ConfigEditor.ensureDeepSeekProvider(in: source, keyPath: "/tmp/key")
                throw SelfTestError.failed("注释/空格变体的重复表没有被拒绝")
            } catch is ConfigEditorError {
                // Expected.
            }
        }

        try test("行尾注释不会污染模型值") {
            let source = """
            model = "gpt-5" # selected in Codex
            model_provider = "openai"
            model_reasoning_effort = "medium"
            """
            try expect(ConfigEditor.preferences(in: source, for: .openAI).model == "gpt-5", "模型值包含了行尾注释")
            try expect(ConfigEditor.detectEngine(in: source) == .openAI, "引擎检测错误")
        }

        try test("项目深链接正确编码中文与空格路径") {
            let path = "/Users/example/中文 项目"
            guard let url = ProjectLinkBuilder.newChatURL(for: path),
                  let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw SelfTestError.failed("无法生成项目深链接")
            }
            try expect(components.scheme == "codex", "深链接 scheme 错误")
            try expect(components.host == "new", "深链接 host 错误")
            try expect(components.queryItems?.first(where: { $0.name == "path" })?.value == path, "项目路径编码后无法还原")
        }

        try test("引擎设置 JSON 可往返保存") {
            var settings = EngineSettingsFile()
            settings.engines[CodexEngine.openAI.rawValue] = EnginePreferences(
                model: "gpt-custom",
                reasoningEffort: "medium",
                modelCatalogJSON: "/tmp/catalog.json"
            )
            let data = try JSONEncoder().encode(settings)
            let decoded = try JSONDecoder().decode(EngineSettingsFile.self, from: data)
            try expect(decoded == settings, "引擎设置无法完整恢复")
        }

        try test("项目状态仅更新所选项目字段") {
            let state: [String: Any] = [
                "local-projects": [
                    "p1": ["id": "p1", "name": "Alpha", "rootPaths": ["/Users/me/alpha"]],
                    "p2": [
                        "id": "p2",
                        "name": "Beta",
                        "rootPaths": ["/Users/me/beta", "/Users/me/beta-shared"]
                    ]
                ],
                "project-order": ["p1", "p2"],
                "selected-project": ["type": "local", "projectId": "p1"],
                "active-workspace-roots": ["/Users/me/alpha"],
                "electron-saved-workspace-roots": ["/Users/me/alpha"]
            ]
            let data = try JSONSerialization.data(withJSONObject: state)
            let updated = try ProjectStateEditor.selectingProject(in: data, projectID: "p2")
            guard let decoded = try JSONSerialization.jsonObject(with: updated) as? [String: Any] else {
                throw SelfTestError.failed("更新后的项目状态无法解析")
            }
            try expect(
                (decoded["selected-project"] as? [String: Any])?["projectId"] as? String == "p2",
                "当前项目没有切换"
            )
            try expect(
                decoded["active-workspace-roots"] as? [String] == ["/Users/me/beta", "/Users/me/beta-shared"],
                "工作区入口没有更新"
            )
            try expect(
                decoded["electron-saved-workspace-roots"] as? [String]
                    == ["/Users/me/alpha", "/Users/me/beta", "/Users/me/beta-shared"],
                "已保存根目录没有追加去重"
            )
            try expect(decoded["project-order"] as? [String] == ["p1", "p2"], "无关字段被改动")
        }

        try test("项目不存在或根目录为空会被拒绝") {
            let valid: [String: Any] = [
                "local-projects": [
                    "p1": ["id": "p1", "name": "Alpha", "rootPaths": ["/Users/me/alpha"]],
                    "p2": ["id": "p2", "name": "Empty", "rootPaths": []]
                ]
            ]
            let data = try JSONSerialization.data(withJSONObject: valid)
            do {
                _ = try ProjectStateEditor.selectingProject(in: data, projectID: "missing")
                throw SelfTestError.failed("不存在的项目没有被拒绝")
            } catch ProjectStateError.projectNotFound(let id) {
                try expect(id == "missing", "项目错误信息不正确")
            }
            do {
                _ = try ProjectStateEditor.selectingProject(in: data, projectID: "p2")
                throw SelfTestError.failed("空 rootPaths 没有被拒绝")
            } catch ProjectStateError.invalidProject {
                // Expected.
            }
        }

        try test("无效 JSON 会被拒绝") {
            do {
                _ = try ProjectStateEditor.selectingProject(in: Data("not json".utf8), projectID: "p1")
                throw SelfTestError.failed("无效 JSON 没有被拒绝")
            } catch ProjectStateError.invalidJSON {
                // Expected.
            }
        }

        try test("恢复状态必须是 Codex 全局状态对象") {
            let invalidValues: [Any] = [
                ["not", "an", "object"],
                ["selected-project": ["type": "local", "projectId": "p1"]],
                ["local-projects": [], "active-workspace-roots": "not-an-array"]
            ]
            for value in invalidValues {
                let data = try JSONSerialization.data(withJSONObject: value)
                do {
                    try ProjectStateEditor.validateState(in: data)
                    throw SelfTestError.failed("错误结构的全局状态通过了校验")
                } catch ProjectStateError.invalidStateSchema {
                    // Expected.
                }
            }

            let valid: [String: Any] = [
                "local-projects": ["p1": ["id": "p1", "rootPaths": ["/tmp/p1"]]],
                "selected-project": ["type": "local", "projectId": "p1"],
                "active-workspace-roots": ["/tmp/p1"]
            ]
            try ProjectStateEditor.validateState(in: JSONSerialization.data(withJSONObject: valid))
        }

        try test("项目目录按 Codex 顺序读取并忽略失效项") {
            let state: [String: Any] = [
                "local-projects": [
                    "p1": ["id": "p1", "name": "Zulu", "rootPaths": ["/tmp/zulu"]],
                    "p2": ["id": "p2", "name": "Alpha", "rootPaths": ["/tmp/alpha"]],
                    "p3": ["id": "p3", "name": "Beta", "rootPaths": ["/tmp/beta"]]
                ],
                "project-order": ["missing", "p1", "p1"],
                "selected-project": ["type": "local", "projectId": "p3"]
            ]
            let catalog = try ProjectCatalogReader.read(
                from: JSONSerialization.data(withJSONObject: state)
            )
            try expect(catalog.projects.map(\.id) == ["p1", "p2", "p3"], "项目顺序或去重错误")
            try expect(catalog.selectedProjectID == "p3", "没有恢复 Codex 当前项目")
        }

        try test("项目目录补全名称和 ID 并跳过无效根目录") {
            let state: [String: Any] = [
                "local-projects": [
                    "fallback-id": ["id": "", "name": "", "rootPaths": ["/tmp/My Project"]],
                    "empty": ["name": "Empty", "rootPaths": ["", "   "]],
                    "broken": "not-a-project"
                ]
            ]
            let catalog = try ProjectCatalogReader.read(
                from: JSONSerialization.data(withJSONObject: state)
            )
            try expect(catalog.projects.count == 1, "无效项目没有被过滤")
            try expect(catalog.projects[0].id == "fallback-id", "没有使用字典键补全 ID")
            try expect(catalog.projects[0].name == "My Project", "没有从路径补全项目名称")
        }

        try test("刷新项目时优先保留用户当前选择") {
            let state: [String: Any] = [
                "local-projects": [
                    "p1": ["rootPaths": ["/tmp/p1"]],
                    "p2": ["rootPaths": ["/tmp/p2"]]
                ],
                "selected-project": ["type": "local", "projectId": "p1"]
            ]
            let data = try JSONSerialization.data(withJSONObject: state)
            let preferred = try ProjectCatalogReader.read(from: data, preferredProjectID: "p2")
            try expect(
                preferred.selectedProjectID == "p2",
                "刷新时覆盖了用户在切换器中的选择"
            )
            let fallback = try ProjectCatalogReader.read(from: data, preferredProjectID: "missing")
            try expect(
                fallback.selectedProjectID == "p1",
                "失效偏好没有回退到 Codex 当前项目"
            )
        }

        try test("项目目录拒绝无效 JSON 与错误结构") {
            do {
                _ = try ProjectCatalogReader.read(from: Data("not json".utf8))
                throw SelfTestError.failed("无效 JSON 没有被拒绝")
            } catch ProjectCatalogError.invalidJSON {
                // Expected.
            }
            let data = try JSONSerialization.data(withJSONObject: ["local-projects": []])
            do {
                _ = try ProjectCatalogReader.read(from: data)
                throw SelfTestError.failed("错误项目结构没有被拒绝")
            } catch ProjectCatalogError.invalidStateSchema {
                // Expected.
            }
        }

        try test("日志会脱敏 API Key 并限制错误长度") {
            let key = "sk-test_1234567890"
            let sanitized = LogSanitizer.sanitize("请求失败：\(key)")
            try expect(!sanitized.contains(key), "日志泄漏了 API Key")
            try expect(sanitized.contains("[REDACTED]"), "日志没有标记脱敏内容")
            let long = LogSanitizer.sanitize(String(repeating: "x", count: 700))
            try expect(long.count == 501 && long.hasSuffix("…"), "日志长度没有受限")
        }

        try test("恢复文件按事务成组清理") {
            let ordered = [
                "new-config.toml",
                "new-global-state.json",
                "middle-config.toml",
                "middle-global-state.json",
                "legacy-openai.toml"
            ]
            let removals = RecoveryFilePlanner.filesToRemove(
                orderedNewestFirst: ordered,
                keepingFileLimit: 3
            )
            try expect(!removals.contains("new-config.toml"), "误删了最新事务的 config")
            try expect(!removals.contains("new-global-state.json"), "误删了最新事务的 global-state")
            try expect(removals.contains("middle-config.toml"), "没有删除超限事务的 config")
            try expect(removals.contains("middle-global-state.json"), "没有成组删除超限事务")
            try expect(removals.contains("legacy-openai.toml"), "达到边界后仍保留了更旧文件")
        }

        try test("新旧恢复点使用统一事务 ID") {
            let modern = "20260803-015208-182-openai-config.toml"
            let legacy = "20260803-013116-575-deepseek-flash.toml"
            try expect(
                RecoveryNaming.transactionID(forConfigFileName: modern)
                    == "20260803-015208-182-openai",
                "新格式恢复点残留了 config 后缀"
            )
            try expect(
                RecoveryNaming.transactionID(forConfigFileName: legacy)
                    == "20260803-013116-575-deepseek-flash",
                "旧格式恢复点事务 ID 错误"
            )
            try expect(RecoveryNaming.isConfigFileName(modern), "没有识别新格式恢复点")
            try expect(RecoveryNaming.isConfigFileName(legacy), "没有识别旧格式恢复点")
            try expect(!RecoveryNaming.isConfigFileName("state.json"), "把非配置文件识别成恢复点")
            try expect(RecoveryNaming.usesPairedGlobalState(modern), "新格式没有配对项目状态")
            try expect(!RecoveryNaming.usesPairedGlobalState(legacy), "旧格式错误配对项目状态")
        }

        print("\(completed) core tests passed")
    }
}
