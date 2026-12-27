# 工具库：支持的路径、格式与规则

工具库管理本机的 MCP 服务和技能（Skill），支持 Codex、Claude Code、OpenCode、DeepSeek Harness、Pi、OpenClaw 和 Hermes。后三个只在本机有它们的数据时列出。早期的问题和修复过程见[审查记录](AGENT_TOOL_LIBRARY_REVIEW.md)。

## 装在哪里

| 客户端 | MCP 配置 | 新技能的位置 |
|---|---|---|
| Codex | `$CODEX_HOME/config.toml`，默认 `~/.codex/config.toml` | `~/.agents/skills/<name>`；`$CODEX_HOME/skills` 里已有的也会列出 |
| Claude Code | `~/.claude.json`；设置了 `CLAUDE_CONFIG_DIR`，或目录里已有 `.claude.json` 时用那一份 | `$CLAUDE_CONFIG_DIR/skills/<name>`，默认 `~/.claude/skills/<name>` |
| OpenCode | 由 `OpenCodeConfigResolver` 决定，识别 XDG、JSONC、叠加层和 v2 结构 | XDG 配置目录的 `opencode/skills/<name>` |
| DeepSeek Harness | `$DSH_HOME/profiles/<profile>/cordis.patch.yml`，默认 `~/.dsh`；优先用 Web 配置档，其次桌面版 | `$DSH_HOME/skills/<name>` |
| Pi | `$PI_CODING_AGENT_DIR/mcp.json`，默认 `~/.pi/agent` | `~/.pi/agent/skills/<name>` |
| OpenClaw | `$OPENCLAW_STATE_DIR/openclaw.json` 的 `mcp.servers`，默认 `~/.openclaw`；也识别 `OPENCLAW_CONFIG_PATH` | `~/.openclaw/skills/<name>` |
| Hermes | `$HERMES_HOME/config.yaml` 的 `mcp_servers`，默认 `~/.hermes` | `~/.hermes/skills/<name>` |

技能目录可能被多个客户端读取：

- `~/.agents/skills`：Codex、OpenCode、DeepSeek Harness、Pi，以及使用默认数据目录的 OpenClaw。
- `~/.claude/skills`：Claude Code、OpenCode。

是否共用按目录实体（设备号与 inode）判断，所以 `~/.claude/skills -> ~/.agents/skills` 这类软链接也算同一个位置。安装和移除前，确认窗会列出受影响的客户端。

DeepSeek Harness 的每个配置档各有一份 MCP。工具库只改写默认的那一份，其余配置档里的服务只列出。Harness 需要先打开过一次，配置档才存在。

OpenClaw 和 Hermes 需要先完成一次初始设置，AIUsage 不替它们从零建配置文件。Hermes 自带的技能（登记在 `skills/.bundled_manifest`）不列出；Hermes 与 OpenClaw 放在分类子目录里的技能只列出，请在它们自己那里管理。

## 每个客户端一个开关

同一个工具只占一行，右侧列出每个客户端各自的开关。

- **打开**：先显示来源、写入位置和内容，确认后才写入。已经装在别处的工具可以直接在另一个客户端打开，内容从现有的那份复制。带有环境变量或请求头的 MCP 不会自动复制，因为那里通常是密钥，需要手动添加。
- **关闭**：不论是不是 AIUsage 装的，都会先留一份副本再移除。可以立即撤销，也可以之后在「最近卸载」里恢复。
- **只读**：项目级配置、软链接配置和被代理接管的配置只列出，并说明原因。

新会话才会加载改动后的工具。

## 来源

- **发现**：离线精选、[MCP Registry](https://registry.modelcontextprotocol.io) 和 [skills.sh](https://skills.sh)。
- **MCP**：无需自定义请求头的 HTTPS 地址、固定版本且不需要额外参数的 npm 包，以及手动填写的命令。不能直接安装的条目会写明原因。
- **技能**：按 GitHub commit 下载并校验 Git blob 哈希，只取技能所在的目录；也可以选择本地文件夹。必须包含 `SKILL.md`。单个文件不超过 4 MiB，总共不超过 24 MiB、256 个文件，不接受符号链接和越界路径。

安装时不运行任何包或脚本。npm 类的 MCP 由客户端在加载时用 `npx` 启动。

## 写入时的保护

- 写入前重新读取文件，只改目标条目，保留其他配置、注释和权限。目标条目在预览之后变了，就停止并要求重新预览。
- 同名工具不覆盖。任何读取该目录的客户端已有同名技能时，也会停止。
- 新增 Harness 服务时单独写一条，不使用会整份替换服务表的 `config.servers`。
- 配置摘要只显示连接方式、主机或命令名，以及环境变量和请求头的个数，不显示具体的值。
- 不对同时写入的其他程序提供跨进程事务保证。

收据存放在 `~/.config/aiusage/tool-library/receipts/`，移除的副本在 `~/.config/aiusage/tool-library/Removed/<操作 ID>/`。MCP 副本的文件权限为 0600。

## 用了多少

工具旁的调用次数来自[调用分析](CALL_ANALYTICS_DESIGN.md)。60 天没有调用过的工具会列为「可以清理」。两周内新装的技能不算，调用记录不足 30 天时也不下结论。Codex 没有单独的技能调用事件，次数按读取 `SKILL.md` 估算。

## 代码位置

`QuotaBackend/Sources/AgentTools/`：`ToolCatalog` 读取来源，`SkillBundle` 核对文件，`MCPDocument` 与 `HarnessServers` 处理各种配置格式，`YAMLPatch` 只改 YAML 文件里的一个键并保留注释，`ToolLibrary` 依次执行预览、写入和回读。界面在 `AIUsage/Views/AgentToolLibraryView.swift`、`AgentToolDetail.swift` 和 `AgentToolSheets.swift`。

测试：`swift test --package-path QuotaBackend --filter AgentToolsTests`。
