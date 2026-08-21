# 更新记录

本文件记录 Codex 引擎切换器从首个可用桌面版本开始的主要变化。3.0.2–3.4.0 根据归档 App、旧版源码和本地开发记录整理；3.4.1 起同时有完整测试与构建记录。

## 3.7.0（build 15）— 2026-08-21

- DeepSeek V4 Pro 已正式开放 Codex 接入，启用 V4 Pro 切换按钮，移除“暂未开放”禁用状态。
- 三张引擎卡片（OpenAI/GPT、DeepSeek V4 Flash、DeepSeek V4 Pro）全部可用，V4 Pro 默认模型 `deepseek-v4-pro` 已包含在模型目录中。
- 更新 README 中 V4 Pro 可用性说明。

## 3.6.0（build 14）— 2026-08-03

- 构建同时生成 Apple Silicon `arm64` 与 Intel `x86_64` 可执行文件，并合并为 Universal 2 App。
- 增加 `package-release.sh`，一条命令完成测试、双架构构建、签名、ZIP 打包和 SHA-256 校验。
- 增加 GitHub Actions，每次 push 和 Pull Request 都在 macOS 上自动运行核心测试与 Universal 2 构建。
- 以 `Info.plist` 作为版本号、构建号与可执行文件名的唯一来源，构建和发布脚本不再重复硬编码。
- README 增加 GitHub Releases 下载、首次打开和每位用户独立配置 API Key 的说明。
- 最低系统版本保持 macOS 13；无 Developer ID 的公开包继续使用临时签名。

## 3.5.1（build 13）— 2026-08-03

- 恢复列表同时显示新版 `*-config.toml` 与旧版 `*.toml`，旧恢复点不再从界面消失。
- 新旧恢复点统一生成事务 ID，恢复日志不再额外带 `-config` 后缀。
- 抽出 `RecoveryNaming` 纯逻辑，覆盖新格式、旧格式、非配置文件和项目状态配对测试。
- 新增本更新记录，保留各版本的主要变化和回退依据。

## 3.5.0（build 12）— 2026-08-03

- 将项目列表解析完整移入 `Core/ProjectCatalogReader`，界面层只负责读文件和更新状态。
- 项目解析支持空白裁剪、无效根目录过滤、ID/名称回退、稳定排序与用户选择保持。
- 新增 JSON Lines 操作日志 `~/.codex/engine-profiles/switcher.log`，权限为 `600`。
- 日志自动脱敏 `sk-` API Key、限制错误长度为 500 字符，并按 1 MB 轮转保留 3 份。
- 界面新增“打开日志”。
- 恢复入口由“最近一次”升级为最近 10 个恢复事务的选择列表。
- 恢复前校验恢复文件必须位于 recovery 目录内，防止错误路径被写入。
- 图标源文件移入 `Assets/`；忽略 `.build/`、`build/`、`.DS_Store` 和日志文件。
- 归档两代旧源码和旧 App；SwiftPM 临时缓存移入废纸篓。
- 核心自测增至 20 项，完成 macOS 13 构建、签名和桌面安装验证。

## 3.4.1（build 11）— 2026-08-03

- 按引擎分别记住模型、推理强度和自定义模型目录，切回 GPT 时恢复原设置。
- 同一引擎打开项目改用 `codex://new?path=`，无需退出并重启 Codex。
- DeepSeek Provider 表支持幂等补全、带注释/空格的合法表头以及重复表拒绝。
- DeepSeek 密钥增加 `missing`、`checking`、`valid`、`invalid`、`unreachable` 状态，明确区分无效密钥和网络失败。
- 项目状态编辑移入 Core，并验证项目存在、根目录有效和 JSON 结构正确。
- 配置与 `.codex-global-state.json` 使用同一事务 ID 成对备份、恢复和回滚。
- 恢复点按事务成组清理，避免只留下 config 或 global-state 的一半。
- 通过 bundle ID 查找官方 Codex，不再依赖固定安装路径。
- 增加“重新检测”和恢复入口；构建目标明确为 macOS 13。
- 核心自测增至 15 项。

## 3.4.0（build 10）— 2026-08-03

- 将切换方式稳定为“基于退出后最新 `config.toml` 修改必要引擎字段”，不再加载整份过期配置快照。
- 保留 OpenAI 登录、插件、MCP、权限和任务历史数据。
- 增加恢复点目录与最近配置恢复能力。
- 增加共享项目选择，切换引擎时同步当前项目和工作区根目录。
- DeepSeek V4 Pro 在服务端未开放时显示但禁用，避免误切换。

## 3.3.0（build 9）— 2026-08-03

- 形成三张引擎卡片的主界面：OpenAI/GPT、DeepSeek V4 Flash、DeepSeek V4 Pro。
- 增加当前引擎检测和连接状态展示。
- 增加“设置/更换 API Key”“验证 DeepSeek”“打开密钥页”等日常操作。
- 明确提示 GPT 与 DeepSeek 会话分组显示，但登录与本地文件保持不丢失。
- 精简界面说明，移除“备份当前配置，加载目标配置，再重启官方 Codex”等冗长副标题。

## 3.2.0（build 8）— 2026-08-03

- 放弃已被新版 Codex 移除的顶层 `profile = "..."` 写法。
- 改为切换 `model`、`model_provider`、`model_reasoning_effort` 和模型目录字段。
- 统一使用官方 Codex 桌面端运行 GPT 与 DeepSeek，避免维护两套独立 Codex 安装。
- 切换时备份当前配置、写入目标配置并重新打开官方 Codex。

## 3.1.0（build 7）— 2026-08-03

- 增加完整退出检测：先正常退出 Codex，超时后才结束残留进程，避免旧进程继续使用旧配置。
- 增加自动重新打开官方 Codex 的流程。
- DeepSeek API Key 保存到 `~/.codex/secrets/deepseek-api-key`，目录权限 `700`、文件权限 `600`。
- 增加在线密钥验证和错误状态提示。
- 增加配置备份目录，为后续恢复功能打基础。

## 3.0.2（build 6）— 2026-08-03

- 首个可用的原生 macOS 桌面版本。
- 提供 OpenAI/GPT、DeepSeek V4 Flash、DeepSeek V4 Pro 的切换入口。
- 支持设置 DeepSeek API Key、打开密钥管理页和显示连接状态。
- 保留原 ChatGPT 登录与任务历史，切换仅作用于 Codex 引擎配置。
- 提供手动重启/打开官方 Codex 的基础流程。
