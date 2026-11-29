# Agent 工具库：设计与交付记录

基线 82e51b3；独立 worktree，分支 codex/agent-tool-library。工具库回答「可以安装什么、装在哪里、怎样移除」；代理与调用分析分别保留路由和统计职能。

## 参考与取舍

- [Skills Manager](https://github.com/xingkongliang/skills-manager)：借鉴发现与按客户端部署、区分现有安装；本版不引入多机同步、预设或独立守护进程。
- [MCPHub](https://github.com/samanhappy/mcphub)：借鉴按来源浏览 MCP；不启动服务器或增加一跳网关。
- [cc-switch](https://github.com/farion1231/cc-switch)：借鉴统一条目、分别写入客户端。使用原生 SwiftUI 和独立的 SwiftPM 库，未移植参考项目代码。
- 协议依据：[Codex MCP](https://developers.openai.com/codex/mcp/)、[Codex Skills](https://developers.openai.com/codex/skills/)、[Claude MCP](https://code.claude.com/docs/en/mcp)、[Claude Skills](https://code.claude.com/docs/en/skills)、[OpenCode MCP](https://opencode.ai/docs/mcp-servers/)、[OpenCode Skills](https://opencode.ai/docs/skills/)。

## 首版范围与数据流

1. 全局工作区：可搜索离线精选、在线 MCP Registry / skills.sh、浏览本机已有项；支持本地 Skill 文件夹、自定义 MCP。一次操作针对一个明确的 CLI，不在后台同步。
2. 网络目录只返回候选；明确选择后准备安装预览。MCP 支持无需额外参数的 HTTPS 与手动 stdio 命令；不能直接安装的注册表条目要给出原因。Skill 下载锁定 GitHub commit 并检查文件清单，拒绝符号链接/越界/超大文件。安装时不运行包或脚本。
3. 目标适配：Claude JSON、Codex TOML、OpenCode 的现有 resolver + JSONCEditor。写前重新解析，保留无关配置、注释和权限；遇到代理接管或其他层冲突时停止。Skill 使用客户端发现目录；显示共享目录的影响。
4. 本机是安装状态的依据；收据记录来源、目标和内容指纹。相同名字的外部项不接管；预览后配置变化则重新预览。单次单目标，写入失败不得报告成功。
5. 展示与文件 I/O 分层。界面只显示所选条目的来源、安装内容、目标和操作结果，不回显现有配置中的凭据。

## 交互及视觉

沿用系统 SF 字体、系统页底/分隔线和项目明暗主题；Skill 紫罗兰 #7656B3，MCP 海蓝 #247A91，正文近黑 #22252B，辅助灰 #696D76，选中使用系统强调色。避免给每个结果套卡片：左对齐目录行快速扫描，右侧检查器集中呈现工具身份、来源和三套客户端安装位置。宽度不够时改为上下排列。主操作旁显示来源与确切路径。

    工具库        发现 / 已安装           添加…
    [搜索工具或发布者                  ] 搜索在线
    全部  MCP  Skill
    搜索结果列表       | 当前工具、来源与说明
    类型 / 名称        | Codex        安装…
                      | Claude Code  已安装
                      | OpenCode     外部管理
                            ↓
            预览来源 / 文件或命令 / 目标 → 确认 → 回读

## 实现清单（按依赖顺序）

- [ ] 独立模型、配置适配、带收据的安装/卸载与临时目录回归。
- [ ] 离线、在线和本地来源；限制包大小，校验来源和下载内容。
- [ ] 侧栏入口、搜索与筛选、安装预览和已安装管理，中英双语。
- [ ] 回归测试、原生应用构建、界面取样和交付记录。

## 边界

本版不管理项目级配置、外部项的强制删除、OAuth 凭据、自动升级或 MCP 进程。后续可在同一适配层扩展项目作用域、凭据与更新；不作为本次成功条件。验收看三个客户端的真实落盘格式、发现 → 预览 → 安装 → 刷新 → 卸载闭环和外部编辑保护。

## 验证记录

实施后填写实际执行的命令、结果和未覆盖条件。
