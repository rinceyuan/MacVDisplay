import Foundation
import CoreGraphics
import IOKit.pwr_mgt

let appVersion = "0.1.0"
let launchAgentLabel = "com.rinceyuan.MacVDisplay"

struct DisplayConfig: Codable {
    var width: UInt32 = 1920
    var height: UInt32 = 1080
    var refreshRate: Double = 60.0
    var hiDPI: Bool = false
    var name: String = "Virtual Display"
}

struct DaemonState: Codable {
    let pid: Int32
    let displayID: UInt32
    let config: DisplayConfig
    let startedAt: String
}

struct DisplayInfo: Codable {
    let id: UInt32
    let width: Int
    let height: Int
    let active: Bool
    let main: Bool
    let builtin: Bool
}

struct StatusOutput: Codable {
    let running: Bool
    let daemon: DaemonState?
    let screenLocked: Bool
    let onlineDisplays: [DisplayInfo]
    let activeDisplays: [DisplayInfo]
    let autostartEnabled: Bool
}

func isScreenLocked() -> Bool {
    guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else {
        return false
    }
    if let locked = dict["CGSSessionScreenIsLocked"] as? Bool {
        return locked
    }
    if let lockedNum = dict["CGSSessionScreenIsLocked"] as? NSNumber {
        return lockedNum.boolValue
    }
    return false
}

func wakeDisplaySubsystem() {
    var assertionID: IOPMAssertionID = 0
    _ = IOPMAssertionDeclareUserActivity(
        "MacVDisplay wake display" as CFString,
        kIOPMUserActiveLocal,
        &assertionID
    )
    if assertionID != 0 {
        IOPMAssertionRelease(assertionID)
    }
}

func configDirectory() -> URL {
    let home = FileManager.default.homeDirectoryForCurrentUser
    return home.appendingPathComponent(".config/MacVDisplay", isDirectory: true)
}

func stateFileURL() -> URL {
    configDirectory().appendingPathComponent("state.json")
}

func logFileURL() -> URL {
    configDirectory().appendingPathComponent("daemon.log")
}

func launchAgentURL() -> URL {
    FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
}

func ensureConfigDirectory() throws {
    try FileManager.default.createDirectory(at: configDirectory(), withIntermediateDirectories: true)
}

func isoNow() -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: Date())
}

func isProcessAlive(_ pid: Int32) -> Bool {
    guard pid > 0 else { return false }
    if kill(pid, 0) == 0 {
        return true
    }
    return errno == EPERM
}

func readState() -> DaemonState? {
    guard let data = try? Data(contentsOf: stateFileURL()),
          let state = try? JSONDecoder().decode(DaemonState.self, from: data) else {
        return nil
    }
    return state
}

func writeState(_ state: DaemonState) throws {
    try ensureConfigDirectory()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(state)
    try data.write(to: stateFileURL(), options: .atomic)
}

func removeState() {
    try? FileManager.default.removeItem(at: stateFileURL())
}

func listDisplays(activeOnly: Bool) -> [DisplayInfo] {
    var count: UInt32 = 0
    var ids = [CGDirectDisplayID](repeating: 0, count: 32)
    let err: CGError = activeOnly
        ? CGGetActiveDisplayList(32, &ids, &count)
        : CGGetOnlineDisplayList(32, &ids, &count)
    guard err == .success else { return [] }
    let mainID = CGMainDisplayID()
    return ids.prefix(Int(count)).map { id in
        DisplayInfo(
            id: id,
            width: CGDisplayPixelsWide(id),
            height: CGDisplayPixelsHigh(id),
            active: CGDisplayIsActive(id) != 0,
            main: id == mainID,
            builtin: CGDisplayIsBuiltin(id) != 0
        )
    }
}

func printUsage() {
    let text = """
    MacVDisplay (\(appVersion)) — Lightweight native macOS virtual display CLI (CGVirtualDisplay)

    Usage:
      vdisplay on [options]           Start virtual display daemon in background
      vdisplay off                    Stop running virtual display daemon
      vdisplay wake                   Wake display subsystem (useful when clamshell-closed)
      vdisplay status [--json]        Show daemon and macOS display status
      vdisplay autostart on [options] Install & enable LaunchAgent for login autostart
      vdisplay autostart off          Disable & remove LaunchAgent
      vdisplay --version              Print version
      vdisplay --help                 Show this help

    Options (for 'on' and 'autostart on'):
      --width <px>       Logical width in pixels (default: 1920)
      --height <px>      Logical height in pixels (default: 1080)
      --refresh <hz>     Refresh rate in Hz (default: 60)
      --hidpi            Enable 2x HiDPI backing scale (default: off)
      --name <title>     Display name shown in macOS (default: "Virtual Display")
      --foreground       Run daemon in foreground (for LaunchAgent or debugging)
      --restart          Restart if a daemon is already running (for 'on')
    """
    print(text)
}

func parseConfigArgs(_ args: [String]) -> (config: DisplayConfig, foreground: Bool, restart: Bool) {
    var config = DisplayConfig()
    var foreground = false
    var restart = false
    var i = 0
    while i < args.count {
        switch args[i] {
        case "--width":
            if i + 1 < args.count, let v = UInt32(args[i + 1]), v >= 320, v <= 7680 {
                config.width = v
                i += 1
            } else {
                fputs("Error: --width requires an integer between 320 and 7680\n", stderr)
                exit(2)
            }
        case "--height":
            if i + 1 < args.count, let v = UInt32(args[i + 1]), v >= 200, v <= 4320 {
                config.height = v
                i += 1
            } else {
                fputs("Error: --height requires an integer between 200 and 4320\n", stderr)
                exit(2)
            }
        case "--refresh":
            if i + 1 < args.count, let v = Double(args[i + 1]), v >= 24, v <= 120 {
                config.refreshRate = v
                i += 1
            } else {
                fputs("Error: --refresh requires a number between 24 and 120\n", stderr)
                exit(2)
            }
        case "--hidpi":
            config.hiDPI = true
        case "--name":
            if i + 1 < args.count, !args[i + 1].isEmpty {
                config.name = args[i + 1]
                i += 1
            } else {
                fputs("Error: --name requires a non-empty string\n", stderr)
                exit(2)
            }
        case "--foreground":
            foreground = true
        case "--restart":
            restart = true
        default:
            fputs("Error: unknown option '\(args[i])'\n", stderr)
            exit(2)
        }
        i += 1
    }
    return (config, foreground, restart)
}

func runDaemon(config: DisplayConfig) -> Never {
    let scale: UInt32 = config.hiDPI ? 2 : 1
    let maxW = config.width * scale
    let maxH = config.height * scale

    let descriptor = CGVirtualDisplayDescriptor()
    descriptor.queue = DispatchQueue.global(qos: .userInteractive)
    descriptor.name = config.name
    descriptor.maxPixelsWide = maxW
    descriptor.maxPixelsHigh = maxH
    // ~24-inch 16:9 physical size scaled proportionally to aspect ratio
    let aspect = Double(config.width) / Double(config.height)
    let heightMM = 300.0
    descriptor.sizeInMillimeters = CGSize(width: heightMM * aspect, height: heightMM)
    descriptor.vendorID = 0x1337
    descriptor.productID = 0x0001
    descriptor.serialNum = 0x0001
    descriptor.serialNumber = 0x0001
    // Standard sRGB CIE 1931 chromaticity coordinates
    descriptor.redPrimary = CGPoint(x: 0.6400, y: 0.3300)
    descriptor.greenPrimary = CGPoint(x: 0.3000, y: 0.6000)
    descriptor.bluePrimary = CGPoint(x: 0.1500, y: 0.0600)
    descriptor.whitePoint = CGPoint(x: 0.3127, y: 0.3290)

    var shouldExit = false
    descriptor.terminationHandler = { _, _ in
        shouldExit = true
        removeState()
        exit(0)
    }

    guard let display = CGVirtualDisplay(descriptor: descriptor) else {
        fputs("Error: failed to initialize CGVirtualDisplay\n", stderr)
        exit(1)
    }

    var modes: [CGVirtualDisplayMode] = []
    if config.hiDPI {
        modes.append(CGVirtualDisplayMode(width: maxW, height: maxH, refreshRate: config.refreshRate))
    }
    modes.append(CGVirtualDisplayMode(width: config.width, height: config.height, refreshRate: config.refreshRate))

    let settings = CGVirtualDisplaySettings()
    settings.hiDPI = config.hiDPI ? 1 : 0
    settings.rotation = 0
    settings.modes = modes

    guard display.apply(settings) else {
        fputs("Error: failed to apply CGVirtualDisplaySettings\n", stderr)
        exit(1)
    }

    wakeDisplaySubsystem()

    let state = DaemonState(
        pid: getpid(),
        displayID: display.displayID,
        config: config,
        startedAt: isoNow()
    )
    do {
        try writeState(state)
    } catch {
        fputs("Warning: failed to write state file: \(error)\n", stderr)
    }

    print("Virtual display active: id=\(display.displayID) \(config.width)x\(config.height)@\(Int(config.refreshRate))Hz hiDPI=\(config.hiDPI) name=\"\(config.name)\" pid=\(getpid())")
    fflush(stdout)

    signal(SIGTERM, SIG_IGN)
    signal(SIGINT, SIG_IGN)

    let sigTerm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    let sigInt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)

    let shutdown: () -> Void = {
        _ = display.displayID
        removeState()
        exit(0)
    }
    sigTerm.setEventHandler(handler: shutdown)
    sigInt.setEventHandler(handler: shutdown)
    sigTerm.resume()
    sigInt.resume()

    while !shouldExit {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 1.0))
    }
    _ = display
    removeState()
    exit(0)
}

func stopDaemon(quiet: Bool = false) -> Bool {
    guard let state = readState() else {
        if !quiet {
            print("Virtual display is not running.")
        }
        return false
    }

    if !isProcessAlive(state.pid) {
        removeState()
        if !quiet {
            print("Cleaned up stale state (pid \(state.pid) was not running).")
        }
        return false
    }

    kill(state.pid, SIGTERM)
    let deadline = Date().addingTimeInterval(5.0)
    while Date() < deadline && isProcessAlive(state.pid) {
        usleep(100_000)
    }
    if isProcessAlive(state.pid) {
        kill(state.pid, SIGKILL)
        usleep(200_000)
    }
    removeState()
    if !quiet {
        print("Stopped virtual display (id=\(state.displayID), pid=\(state.pid)).")
    }
    return true
}

func startBackground(config: DisplayConfig, restart: Bool) {
    if let existing = readState(), isProcessAlive(existing.pid) {
        if restart {
            _ = stopDaemon(quiet: true)
        } else {
            print("Virtual display is already running (id=\(existing.displayID), pid=\(existing.pid), \(existing.config.width)x\(existing.config.height)@\(Int(existing.config.refreshRate))Hz, hiDPI=\(existing.config.hiDPI)).")
            print("Use 'vdisplay off' or 'vdisplay on --restart' to reconfigure.")
            return
        }
    } else if readState() != nil {
        removeState()
    }

    do {
        try ensureConfigDirectory()
    } catch {
        fputs("Error: failed to create config directory: \(error)\n", stderr)
        exit(1)
    }

    let exePath = CommandLine.arguments[0]
    let resolvedExe: String
    if exePath.hasPrefix("/") {
        resolvedExe = exePath
    } else {
        resolvedExe = Bundle.main.executablePath ?? exePath
    }

    var childArgs = [
        "on", "--foreground",
        "--width", String(config.width),
        "--height", String(config.height),
        "--refresh", String(config.refreshRate),
        "--name", config.name
    ]
    if config.hiDPI {
        childArgs.append("--hidpi")
    }

    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: resolvedExe)
    proc.arguments = childArgs

    let logURL = logFileURL()
    FileManager.default.createFile(atPath: logURL.path, contents: nil)
    if let logHandle = try? FileHandle(forWritingTo: logURL) {
        logHandle.seekToEndOfFile()
        proc.standardOutput = logHandle
        proc.standardError = logHandle
    }
    proc.standardInput = FileHandle.nullDevice

    do {
        try proc.run()
    } catch {
        fputs("Error: failed to launch background daemon: \(error)\n", stderr)
        exit(1)
    }

    let deadline = Date().addingTimeInterval(5.0)
    while Date() < deadline {
        if let state = readState(), state.pid == proc.processIdentifier, isProcessAlive(state.pid) {
            // Wait briefly for WindowServer to activate the display
            usleep(300_000)
            let active = listDisplays(activeOnly: true)
            let isActive = active.contains(where: { $0.id == state.displayID })
            print("Started virtual display: id=\(state.displayID) \(config.width)x\(config.height)@\(Int(config.refreshRate))Hz hiDPI=\(config.hiDPI) active=\(isActive) pid=\(state.pid)")
            return
        }
        usleep(100_000)
    }

    fputs("Error: daemon did not become ready in time. Check \(logURL.path)\n", stderr)
    exit(1)
}

func showStatus(asJSON: Bool) {
    let rawState = readState()
    let aliveState: DaemonState? = (rawState != nil && isProcessAlive(rawState!.pid)) ? rawState : nil
    let online = listDisplays(activeOnly: false)
    let active = listDisplays(activeOnly: true)
    let autostart = FileManager.default.fileExists(atPath: launchAgentURL().path)
    let locked = isScreenLocked()

    let output = StatusOutput(
        running: aliveState != nil,
        daemon: aliveState,
        screenLocked: locked,
        onlineDisplays: online,
        activeDisplays: active,
        autostartEnabled: autostart
    )

    if asJSON {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(output), let str = String(data: data, encoding: .utf8) {
            print(str)
        }
        return
    }

    if let d = aliveState {
        print("Daemon:    running (pid=\(d.pid), displayID=\(d.displayID))")
        print("Config:    \(d.config.width)x\(d.config.height)@\(Int(d.config.refreshRate))Hz hiDPI=\(d.config.hiDPI) name=\"\(d.config.name)\"")
        print("Started:   \(d.startedAt)")
    } else {
        print("Daemon:    stopped")
    }
    print("Autostart: \(autostart ? "enabled" : "disabled")")
    print("Screen:    \(locked ? "locked" : "unlocked")")
    print("Online displays (\(online.count)):")
    for disp in online {
        print("  - id=\(disp.id) \(disp.width)x\(disp.height) active=\(disp.active) main=\(disp.main) builtin=\(disp.builtin)")
    }
    print("Active displays (\(active.count)):")
    for disp in active {
        print("  - id=\(disp.id) \(disp.width)x\(disp.height) main=\(disp.main) builtin=\(disp.builtin)")
    }
}

func runLaunchctl(_ args: [String]) -> Int32 {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    proc.arguments = args
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = FileHandle.nullDevice
    try? proc.run()
    proc.waitUntilExit()
    return proc.terminationStatus
}

func enableAutostart(config: DisplayConfig) {
    let resolvedExe = Bundle.main.executablePath ?? "/usr/local/bin/vdisplay"
    var programArgs = [
        resolvedExe, "on", "--foreground",
        "--width", String(config.width),
        "--height", String(config.height),
        "--refresh", String(config.refreshRate),
        "--name", config.name
    ]
    if config.hiDPI {
        programArgs.append("--hidpi")
    }

    let plist: [String: Any] = [
        "Label": launchAgentLabel,
        "ProgramArguments": programArgs,
        "RunAtLoad": true,
        "KeepAlive": true,
        "StandardOutPath": logFileURL().path,
        "StandardErrorPath": logFileURL().path
    ]

    do {
        try ensureConfigDirectory()
        let dir = launchAgentURL().deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Stop any manually started daemon first
        _ = stopDaemon(quiet: true)
        let uid = getuid()
        _ = runLaunchctl(["bootout", "gui/\(uid)/\(launchAgentLabel)"])

        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: launchAgentURL(), options: .atomic)

        let rc = runLaunchctl(["bootstrap", "gui/\(uid)", launchAgentURL().path])
        if rc != 0 {
            fputs("Warning: launchctl bootstrap exited with code \(rc)\n", stderr)
        }
        print("Autostart enabled via \(launchAgentURL().path)")
    } catch {
        fputs("Error: failed to enable autostart: \(error)\n", stderr)
        exit(1)
    }
}

func disableAutostart() {
    let uid = getuid()
    _ = runLaunchctl(["bootout", "gui/\(uid)/\(launchAgentLabel)"])
    if FileManager.default.fileExists(atPath: launchAgentURL().path) {
        try? FileManager.default.removeItem(at: launchAgentURL())
        print("Autostart disabled and removed \(launchAgentURL().path)")
    } else {
        print("Autostart is already disabled.")
    }
    _ = stopDaemon(quiet: true)
}

// MARK: - CLI Entry Point

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else {
    printUsage()
    exit(0)
}

switch cmd {
case "--help", "-h", "help":
    printUsage()
case "--version", "-v", "version":
    print("MacVDisplay \(appVersion)")
case "on":
    let parsed = parseConfigArgs(Array(args.dropFirst()))
    if parsed.foreground {
        runDaemon(config: parsed.config)
    } else {
        startBackground(config: parsed.config, restart: parsed.restart)
    }
case "off":
    _ = stopDaemon(quiet: false)
case "wake":
    wakeDisplaySubsystem()
    print("Sent display wake user-activity assertion.")
case "status":
    let asJSON = args.dropFirst().contains("--json")
    showStatus(asJSON: asJSON)
case "autostart":
    guard args.count >= 2 else {
        fputs("Usage: vdisplay autostart <on|off> [options]\n", stderr)
        exit(2)
    }
    switch args[1] {
    case "on":
        let parsed = parseConfigArgs(Array(args.dropFirst(2)))
        enableAutostart(config: parsed.config)
    case "off":
        disableAutostart()
    default:
        fputs("Usage: vdisplay autostart <on|off> [options]\n", stderr)
        exit(2)
    }
default:
    fputs("Error: unknown command '\(cmd)'\n\n", stderr)
    printUsage()
    exit(2)
}
