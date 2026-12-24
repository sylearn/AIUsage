import Darwin
import Foundation

// MARK: - OpenCode Schema Detection
// 探测 opencode 是 v1 还是 v2，决定用量/节点/调用分析走哪套读取路径。
// 依据：OpenCode 1 和 2 都用 `opencode` 命令且默认不共存（v2 安装替换 v1 二进制，
// 见官方 migrate-v1 文档），故 `opencode --version` 的主版本号是唯一权威的版本信号：
//   1.x → v1（`message` 表 + data JSON 顶层 providerID/modelID + 独立 `part` 表）
//   2.x → v2（`session_message` 表 + data JSON 嵌套 model 对象 + tool 调用在 data.content 内）
// 探测失败（opencode 未安装/不在 PATH/执行失败）回退 v1——v1 是当前唯一正式版。

public enum OpenCodeSchema: Sendable, Equatable {
    case v1
    case v2
}

func detectOpenCodeSchema() -> OpenCodeSchema {
    guard let version = opencodeVersion() else { return .v1 }
    return isV2(version) ? .v2 : .v1
}

/// 执行 `opencode --version` 拿版本号；三层探测，失败返回 nil。
/// GUI App 从 Finder/Dock 启动时进程 PATH 是 launchd 的最小值（不含 Homebrew 等用户路径），
/// 仅靠 `/usr/bin/env opencode` 会找不到二进制导致误判 v1。故分层兜底：
///   1. 当前进程 PATH（Xcode/终端场景最快命中）
///   2. login shell 动态解析 `command -v opencode`（覆盖 PATH 持久化在 shell 配置里的标准用户）
///   3. 固定安装路径枚举（覆盖终端模拟器/mise 运行时注入 PATH、未落盘的边缘环境）
private func opencodeVersion() -> String? {
    // 各种安装路径共用一次探测预算，避免慢命令反复拖住启动。
    let deadline = DispatchTime.now() + 4
    // 1. 当前进程 PATH。
    if let version = runOpenCodeVersion(
        executable: "/usr/bin/env", arguments: ["opencode", "--version"], deadline: deadline
    ) {
        return version
    }
    // 2. login shell 动态解析（标准 Homebrew 用户把 PATH 写在 ~/.zprofile，login shell 能加载到）。
    if let path = runOpenCodeVersion(
        executable: "/bin/zsh", arguments: ["-l", "-c", "command -v opencode"], deadline: deadline
    ), path.hasPrefix("/"),
       let version = runOpenCodeVersion(executable: path, arguments: ["--version"], deadline: deadline) {
        return version
    }
    // 3. 固定路径枚举兜底（覆盖 PATH 未持久化到任何 shell 配置的环境）。
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    let candidates = [
        "/opt/homebrew/bin/opencode",
        "/usr/local/bin/opencode",
        (home as NSString).appendingPathComponent(".opencode/bin/opencode"),
        (home as NSString).appendingPathComponent(".local/bin/opencode"),
    ]
    for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
        if let version = runOpenCodeVersion(executable: path, arguments: ["--version"], deadline: deadline) {
            return version
        }
    }
    return nil
}

/// 版本和登录 shell 路径探测共用。初始化单例时不能用 waitUntilExit()：
/// 它会在等待期间处理界面刷新，导致 SwiftUI 再次读取正在初始化的 OpenCodeNodeStore.shared。
func runOpenCodeVersion(executable: String, arguments: [String], deadline: DispatchTime) -> String? {
    guard DispatchTime.now() < deadline else { return nil }
    let process = Process()
    let pipe = Pipe()
    defer { try? pipe.fileHandleForReading.close() }
    let finished = DispatchSemaphore(value: 0)
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    process.terminationHandler = { _ in finished.signal() }
    do { try process.run() } catch { return nil }
    guard finished.wait(timeout: deadline) == .success else {
        if process.isRunning { process.terminate() }
        return nil
    }
    guard process.terminationStatus == 0 else { return nil }

    // 版本号和命令路径都很短。后台子进程可能继承 stdout，不能无限等 EOF。
    let fd = pipe.fileHandleForReading.fileDescriptor
    guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { return nil }
    var buffer = [UInt8](repeating: 0, count: 4096)
    let count = Darwin.read(fd, &buffer, buffer.count)
    guard count > 0, count < buffer.count,
          let output = String(bytes: buffer.prefix(count), encoding: .utf8) else { return nil }
    let value = output.trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
}

/// 主版本号 >= 2 → v2；否则 v1。兼容 "opencode v2.0.11" / "2.0.11" / "v2.0.11" 等输出。
func isV2(_ version: String) -> Bool {
    // 提取第一个连续数字序列作为主版本号（跳过命令名前缀与 v 前缀）。
    var digits = ""
    for char in version {
        if char.isNumber {
            digits.append(char)
        } else if !digits.isEmpty {
            break
        }
    }
    return (Int(digits) ?? 0) >= 2
}
