# Codex 引擎切换器

完整版本变化见 [CHANGELOG.md](CHANGELOG.md)。

## 下载与安装

从 [GitHub Releases](https://github.com/stll24/codex-engine-switcher/releases/latest) 下载 `macOS-Universal.zip`：

1. 解压后把“Codex 双引擎切换器.app”拖入“应用程序”。
2. 首次启动时在 Finder 中右键应用，选择“打开”。
3. 在切换器内填写你自己的 DeepSeek API Key。

通用版本同时支持 Apple Silicon 与 Intel Mac，最低系统版本为 macOS 13。当前发布包使用临时签名；由于没有 Apple Developer ID 公证，首次打开时 macOS 会显示来源提示。

原生 macOS 小工具，在同一份最新 `config.toml` 上只更新引擎字段，让同一个官方 Codex 桌面端在 OpenAI/GPT、DeepSeek V4 Flash 与 DeepSeek V4 Pro 之间切换。

- OpenAI 的 `auth.json` 与任务历史保持不动。
- 插件、MCP、权限、项目和桌面设置始终沿用切换前的最新配置，不再加载旧的整份引擎快照。
- 只更新 `model`、`model_provider`、`model_reasoning_effort` 与 `model_catalog_json` 等引擎字段。
- 分别记住 OpenAI 与 DeepSeek 最后使用的模型、推理等级和自定义模型目录，切回时原样恢复。
- 每次切换以同一事务 ID 成对保存恢复点（`xxx-config.toml` 与 `xxx-global-state.json`）到 `~/.codex/engine-profiles/recovery/`。
- 界面可从最近 10 个恢复点中选择；恢复前会预检、备份并成对写回配置与项目状态，任何一步失败自动回滚。
- 自动保留最近 30 个恢复文件。
- 恢复文件按事务成组清理，`config.toml` 与 `global-state.json` 不会被拆散。
- DeepSeek API Key 保存在 `~/.codex/secrets/deepseek-api-key`，权限为 `600`。
- 切换时先完全退出 Codex，原子加载目标配置，再重新打开官方 Codex。
- 从 Codex 的本地项目清单选择一个“共享项目”，切换 GPT / DeepSeek 后继续打开同一个目录。
- 项目清单读取与项目状态写入均已抽到 `Core` 并覆盖顺序、失效引用、字段回退与选择保持测试。
- 引擎不变时通过官方 `codex://new?path=` 深链接直接打开项目，无需退出重启。
- 修改项目选择前会备份 `.codex-global-state.json`；项目状态编辑在 `Core/ProjectStateEditor` 中实现并有测试，只更新当前项目与工作区入口，不合并或改写会话数据库。
- GPT 与 DeepSeek 的任务历史仍按提供方分别显示，但源代码、文档和 Git 工作区完全共用。
- 不写入已经废弃的顶层 `profile = "..."`。
- DeepSeek Provider 表采用幂等补全，表头匹配兼容行尾注释与内部空格；检测到重复 TOML 表时停止切换，防止生成无法启动的配置。
- 通过 bundle ID 定位 ChatGPT / Codex，应用不在 `/Applications` 时也能重新打开。
- 构建产物明确以 macOS 13.0 为最低部署目标，与 `Info.plist` 保持一致。
- 操作日志写入 `~/.codex/engine-profiles/switcher.log`，自动脱敏 API Key、限制错误长度并按 1 MB 轮转保留 3 份。
- DeepSeek V4 Pro 已于 2026-08-13 正式开放 Codex 接入，三张引擎卡片全部可用。

构建（测试 → 编译 → 复制资源 → 签名 → 校验，一条命令）：

```sh
sh build.sh
```

产物在 `build/Codex 双引擎切换器.app`（adhoc 签名，仅供本机使用）。

构建并生成可发布的 Universal 2 ZIP 与 SHA-256：

```sh
sh package-release.sh
```

单独运行配置核心自测：

```sh
sh Tests/run-core-tests.sh
```
