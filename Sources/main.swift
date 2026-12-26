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
    let pixelWidth: Int
    let pixelHeight: Int
    let refreshRate: Double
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

func formatRefresh(_ hz: Double) -> String {
    if hz.rounded() == hz {
        return "\(Int(hz))Hz"
    }
    return String(format: "%.2fHz", hz)
}

func resolvedExecutablePath() -> String {
    var size: UInt32 = 0
    _ = _NSGetExecutablePath(nil, &size)
    if size > 0 {
        var buf = [CChar](repeating: 0, count: Int(size))
        if _NSGetExecutablePath(&buf, &size) == 0 {
            let raw = String(cString: buf)
            return URL(fileURLWithPath: raw).resolvingSymlinksInPath().path
        }
    }
    let arg0 = CommandLine.arguments[0]
    return URL(fileURLWithPath: arg0).resolvingSymlinksInPath().path
}

func processExecutablePath(_ pid: Int32) -> String? {
    guard pid > 0 else { return nil }
    var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
    let len = proc_pidpath(pid, &buf, UInt32(buf.count))
    guard len > 0 else { return nil }
    return String(cString: buf)
}

func isVDisplayProcess(_ pid: Int32) -> Bool {
    guard pid > 0 else { return false }
    if kill(pid, 0) != 0 && errno != EPERM {
        return false
    }
    guard let path = processExecutablePath(pid) else {
        return false
    }
    let actualName = URL(fileURLWithPath: path).lastPathComponent
    let expectedName = URL(fileURLWithPath: resolvedExecutablePath()).lastPathComponent
    return actualName == expectedName || actualName == "vdisplay"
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

@discardableResult
func wakeDisplaySubsystem() -> Bool {
    var assertionID: IOPMAssertionID = 0
    let ret = IOPMAssertionDeclareUserActivity(
        "MacVDisplay wake display" as CFString,
        kIOPMUserActiveLocal,
        &assertionID
    )
    guard ret == kIOReturnSuccess else {
        return false
    }
    if assertionID != 0 {
        usleep(100_000)
        IOPMAssertionRelease(assertionID)
    }
    return true
}

func configDirectory() -> URL {
    let home = FileManager.default.homeDirectoryForCurrentUser
    return home.appendingPathComponent(".config/MacVDisplay", isDirectory: true)
}

func stateFileURL() -> URL {
    configDirectory().appendingPathComponent("state.json")
}

func daemonLockURL() -> URL {
    configDirectory().appendingPathComponent("daemon.lock")
}

func controlLockURL() -> URL {
    configDirectory().appendingPathComponent("control.lock")
}

func logFileURL() -> URL {
    configDirectory().appendingPathComponent("daemon.log")
}

func acquireFileLock(at url: URL, nonBlocking: Bool) -> Int32? {
    do {
        try ensureConfigDirectory()
    } catch {
        return nil
    }
    let fd = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
    guard fd >= 0 else { return nil }
    let flags = nonBlocking ? (LOCK_EX | LOCK_NB) : LOCK_EX
    if flock(fd, flags) != 0 {
        close(fd)
        return nil
    }
    return fd
}

func releaseFileLock(_ fd: Int32) {
    if fd >= 0 {
        _ = flock(fd, LOCK_UN)
        close(fd)
    }
}

func writePIDToLockFD(_ fd: Int32, pid: Int32) {
    _ = ftruncate(fd, 0)
    _ = lseek(fd, 0, SEEK_SET)
    let text = "\(pid)\n"
    _ = text.withCString { ptr in
        write(fd, ptr, strlen(ptr))
    }
}

func readLockedDaemonPID() -> Int32? {
    let fd = open(daemonLockURL().path, O_RDWR | O_CLOEXEC)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    if flock(fd, LOCK_EX | LOCK_NB) == 0 {
        // Lock was NOT held by any running daemon
        _ = flock(fd, LOCK_UN)
        return nil
    }
    var buf = [CChar](repeating: 0, count: 64)
    let n = read(fd, &buf, buf.count - 1)
    guard n > 0 else { return nil }
    let raw = String(cString: buf).trimmingCharacters(in: .whitespacesAndNewlines)
    guard let pid = Int32(raw), isVDisplayProcess(pid) else { return nil }
    return pid
}

func findRunningDaemon() -> (pid: Int32, state: DaemonState?)? {
    if let state = readState(), isVDisplayProcess(state.pid) {
        return (state.pid, state)
    }
    if let lockPID = readLockedDaemonPID() {
        return (lockPID, nil)
    }
    return nil
}

func withControlLock<T>(_ body: () -> T) -> T {
    guard let fd = acquireFileLock(at: controlLockURL(), nonBlocking: false) else {
        fputs("Error: failed to acquire control lock at \(controlLockURL().path)\n", stderr)
        exit(1)
    }
    defer { releaseFileLock(fd) }
    return body()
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

func removeState(expectedPID: Int32? = nil) {
    if let pid = expectedPID, let existing = readState(), existing.pid != pid {
        return
    }
    try? FileManager.default.removeItem(at: stateFileURL())
}

func rotateLogIfNeeded(maxBytes: UInt64 = 1_048_576) {
    let url = logFileURL()
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
          let size = attrs[.size] as? UInt64,
          size > maxBytes else {
        return
    }
    try? Data().write(to: url, options: .atomic)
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
        let mode = CGDisplayCopyDisplayMode(id)
        let logicalW = mode?.width ?? CGDisplayPixelsWide(id)
        let logicalH = mode?.height ?? CGDisplayPixelsHigh(id)
        let pixelW = mode?.pixelWidth ?? logicalW
        let pixelH = mode?.pixelHeight ?? logicalH
        let refresh = mode?.refreshRate ?? 0.0
        return DisplayInfo(
            id: id,
            width: logicalW,
            height: logicalH,
            pixelWidth: pixelW,
            pixelHeight: pixelH,
            refreshRate: refresh,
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
      --width <px>       Logical width in pixels (default: 1920; max backing 7680)
      --height <px>      Logical height in pixels (default: 1080; max backing 4320)
      --refresh <hz>     Refresh rate in Hz (default: 60)
      --hidpi            Enable 2x HiDPI backing scale (default: off)
      --name <title>     Display name shown in macOS (default: "Virtual Display")
      --foreground       Run daemon in foreground (for LaunchAgent or debugging)
      --restart          Restart if a daemon is already running (for 'on')
    """
    print(text)
}

func parseConfigArgs(_ args: [String], allowDaemonFlags: Bool = true) -> (config: DisplayConfig, foreground: Bool, restart: Bool, detached: Bool) {
    var config = DisplayConfig()
    var foreground = false
    var restart = false
    var detached = false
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
            if i + 1 < args.count {
                let candidate = args[i + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                if !candidate.isEmpty && !candidate.hasPrefix("--") && !candidate.contains("\n") && !candidate.contains("\r") {
                    config.name = candidate
                    i += 1
                } else {
                    fputs("Error: --name requires a non-empty single-line value\n", stderr)
                    exit(2)
                }
            } else {
                fputs("Error: --name requires a non-empty single-line value\n", stderr)
                exit(2)
            }
        case "--foreground":
            guard allowDaemonFlags else {
                fputs("Error: '--foreground' is only valid with 'vdisplay on'\n", stderr)
                exit(2)
            }
            foreground = true
        case "--restart":
            guard allowDaemonFlags else {
                fputs("Error: '--restart' is only valid with 'vdisplay on'\n", stderr)
                exit(2)
            }
            restart = true
        case "--detached":
            guard allowDaemonFlags else {
                fputs("Error: '--detached' is an internal option for 'vdisplay on --foreground'\n", stderr)
                exit(2)
            }
            detached = true
        default:
            fputs("Error: unknown option '\(args[i])'\n", stderr)
            exit(2)
        }
        i += 1
    }

    if detached && !foreground {
        fputs("Error: '--detached' requires '--foreground'\n", stderr)
        exit(2)
    }

    let scale: UInt32 = config.hiDPI ? 2 : 1
    if config.width * scale > 7680 || config.height * scale > 4320 {
        fputs("Error: backing resolution \(config.width * scale)x\(config.height * scale) exceeds maximum 7680x4320 (note: --hidpi doubles backing pixels)\n", stderr)
        exit(2)
    }

    return (config, foreground, restart, detached)
}

func runDaemon(config: DisplayConfig, detached: Bool, restart: Bool) -> Never {
    // Detach from caller's terminal/SSH session and ignore SIGHUP so closing the shell never kills the display
    signal(SIGHUP, SIG_IGN)
    if detached {
        _ = setsid()
    }

    let daemonLockFD: Int32
    if restart {
        daemonLockFD = withControlLock {
            _ = stopDaemonUnlocked(quiet: true)
            guard let fd = acquireFileLock(at: daemonLockURL(), nonBlocking: true) else {
                fputs("Error: another vdisplay daemon is already running (lock held on \(daemonLockURL().path))\n", stderr)
                exit(1)
            }
            return fd
        }
    } else {
        guard let fd = acquireFileLock(at: daemonLockURL(), nonBlocking: true) else {
            fputs("Error: another vdisplay daemon is already running (lock held on \(daemonLockURL().path))\n", stderr)
            exit(1)
        }
        daemonLockFD = fd
    }

    let myPID = getpid()
    writePIDToLockFD(daemonLockFD, pid: myPID)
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

    var display: CGVirtualDisplay?
    var shuttingDown = false

    let performShutdown: (Int32) -> Void = { exitCode in
        guard !shuttingDown else { return }
        shuttingDown = true
        _ = display?.displayID
        display = nil
        removeState(expectedPID: myPID)
        releaseFileLock(daemonLockFD)
        exit(exitCode)
    }

    descriptor.terminationHandler = { _, error in
        DispatchQueue.main.async {
            if let err = error {
                fputs("Virtual display terminated by WindowServer (\(err)); exiting for recovery\n", stderr)
            } else {
                fputs("Virtual display terminated by WindowServer; exiting for recovery\n", stderr)
            }
            fflush(stderr)
            performShutdown(1)
        }
    }

    display = CGVirtualDisplay(descriptor: descriptor)
    guard let displayID = display?.displayID else {
        releaseFileLock(daemonLockFD)
        fputs("Error: failed to initialize CGVirtualDisplay\n", stderr)
        exit(1)
    }

    // Put the requested logical resolution first so CoreGraphics activates the intended HiDPI scaled mode by default
    let modes: [CGVirtualDisplayMode] = [
        CGVirtualDisplayMode(width: config.width, height: config.height, refreshRate: config.refreshRate)
    ]

    let settings = CGVirtualDisplaySettings()
    settings.hiDPI = config.hiDPI ? 1 : 0
    settings.rotation = 0
    settings.modes = modes

    guard display?.apply(settings) == true else {
        display = nil
        releaseFileLock(daemonLockFD)
        fputs("Error: failed to apply CGVirtualDisplaySettings\n", stderr)
        exit(1)
    }

    wakeDisplaySubsystem()

    let state = DaemonState(
        pid: myPID,
        displayID: displayID,
        config: config,
        startedAt: isoNow()
    )
    do {
        try writeState(state)
    } catch {
        fputs("Warning: failed to write state file: \(error)\n", stderr)
    }

    print("Virtual display active: id=\(displayID) \(config.width)x\(config.height)@\(formatRefresh(config.refreshRate)) hiDPI=\(config.hiDPI) name=\"\(config.name)\" pid=\(myPID)")
    fflush(stdout)

    signal(SIGTERM, SIG_IGN)
    signal(SIGINT, SIG_IGN)

    let sigTerm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
    let sigInt = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)

    sigTerm.setEventHandler { performShutdown(0) }
    sigInt.setEventHandler { performShutdown(0) }
    sigTerm.resume()
    sigInt.resume()

    withExtendedLifetime((sigTerm, sigInt)) {
        dispatchMain()
    }
}

func stopDaemonUnlocked(quiet: Bool = false) -> Bool {
    guard let running = findRunningDaemon() else {
        if let stale = readState() {
            removeState(expectedPID: stale.pid)
            if !quiet {
                print("Cleaned up stale state (pid \(stale.pid) is no longer a vdisplay process).")
            }
        } else if FileManager.default.fileExists(atPath: stateFileURL().path) {
            removeState()
            if !quiet {
                print("Cleaned up corrupt state file (virtual display is not running).")
            }
        } else if !quiet {
            print("Virtual display is not running.")
        }
        return false
    }

    let pid = running.pid
    kill(pid, SIGTERM)
    let deadline = Date().addingTimeInterval(5.0)
    while Date() < deadline && isVDisplayProcess(pid) {
        usleep(100_000)
    }
    if isVDisplayProcess(pid) {
        kill(pid, SIGKILL)
        usleep(200_000)
    }
    removeState(expectedPID: pid)
    if !quiet {
        if let state = running.state {
            print("Stopped virtual display (id=\(state.displayID), pid=\(pid)).")
        } else {
            print("Stopped virtual display daemon (pid=\(pid), recovered via lock file).")
        }
    }
    return true
}

func stopDaemon(quiet: Bool = false) -> Bool {
    withControlLock {
        stopDaemonUnlocked(quiet: quiet)
    }
}

func waitForDisplayActive(_ displayID: UInt32, config: DisplayConfig, timeout: TimeInterval = 5.0) -> Bool {
    let scale = config.hiDPI ? 2 : 1
    let expectedW = Int(config.width)
    let expectedH = Int(config.height)
    let expectedPixelW = expectedW * scale
    let expectedPixelH = expectedH * scale

    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if let disp = listDisplays(activeOnly: true).first(where: { $0.id == displayID }),
           disp.width == expectedW,
           disp.height == expectedH,
           disp.pixelWidth == expectedPixelW,
           disp.pixelHeight == expectedPixelH {
            return true
        }
        usleep(100_000)
    }
    if let disp = listDisplays(activeOnly: true).first(where: { $0.id == displayID }) {
        return disp.width > 1 && disp.height > 1
    }
    return false
}

func startBackground(config: DisplayConfig, restart: Bool) {
    withControlLock {
        if let running = findRunningDaemon() {
            if restart {
                _ = stopDaemonUnlocked(quiet: true)
            } else {
                if let existing = running.state {
                    print("Virtual display is already running (id=\(existing.displayID), pid=\(existing.pid), \(existing.config.width)x\(existing.config.height)@\(formatRefresh(existing.config.refreshRate)), hiDPI=\(existing.config.hiDPI)).")
                } else {
                    print("Virtual display daemon is already running (pid=\(running.pid), state file missing).")
                }
                print("Use 'vdisplay off' or 'vdisplay on --restart' to reconfigure.")
                return
            }
        } else if let stale = readState() {
            removeState(expectedPID: stale.pid)
        }

        do {
            try ensureConfigDirectory()
        } catch {
            fputs("Error: failed to create config directory: \(error)\n", stderr)
            exit(1)
        }

        rotateLogIfNeeded()

        let resolvedExe = resolvedExecutablePath()
        var childArgs = [
            "on", "--foreground", "--detached",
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
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        var logHandle: FileHandle?
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            proc.standardOutput = handle
            proc.standardError = handle
            logHandle = handle
        }
        proc.standardInput = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            try? logHandle?.close()
            fputs("Error: failed to launch background daemon: \(error)\n", stderr)
            exit(1)
        }
        try? logHandle?.close()

        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            if !proc.isRunning {
                fputs("Error: daemon exited early (status \(proc.terminationStatus)). Check \(logURL.path)\n", stderr)
                exit(1)
            }
            if let state = readState(), state.pid == proc.processIdentifier, isVDisplayProcess(state.pid) {
                let isActive = waitForDisplayActive(state.displayID, config: config, timeout: 5.0)
                print("Started virtual display: id=\(state.displayID) \(config.width)x\(config.height)@\(formatRefresh(config.refreshRate)) hiDPI=\(config.hiDPI) active=\(isActive) pid=\(state.pid)")
                return
            }
            usleep(100_000)
        }

        fputs("Error: daemon did not become ready in time. Check \(logURL.path)\n", stderr)
        exit(1)
    }
}

func showStatus(asJSON: Bool) {
    let running = findRunningDaemon()
    let aliveState: DaemonState? = running?.state
    let online = listDisplays(activeOnly: false)
    let active = listDisplays(activeOnly: true)
    let autostart = FileManager.default.fileExists(atPath: launchAgentURL().path)
    let locked = isScreenLocked()

    let output = StatusOutput(
        running: running != nil,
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
        print("Config:    \(d.config.width)x\(d.config.height)@\(formatRefresh(d.config.refreshRate)) hiDPI=\(d.config.hiDPI) name=\"\(d.config.name)\"")
        print("Started:   \(d.startedAt)")
    } else if let r = running {
        print("Daemon:    running (pid=\(r.pid), state file missing)")
    } else {
        print("Daemon:    stopped")
    }
    print("Autostart: \(autostart ? "enabled" : "disabled")")
    print("Screen:    \(locked ? "locked" : "unlocked")")
    print("Online displays (\(online.count)):")
    for disp in online {
        let backing = (disp.pixelWidth != disp.width || disp.pixelHeight != disp.height)
            ? " (pixels: \(disp.pixelWidth)x\(disp.pixelHeight))"
            : ""
        let hz = disp.refreshRate > 0 ? " @\(formatRefresh(disp.refreshRate))" : ""
        print("  - id=\(disp.id) \(disp.width)x\(disp.height)\(backing)\(hz) active=\(disp.active) main=\(disp.main) builtin=\(disp.builtin)")
    }
    print("Active displays (\(active.count)):")
    for disp in active {
        let backing = (disp.pixelWidth != disp.width || disp.pixelHeight != disp.height)
            ? " (pixels: \(disp.pixelWidth)x\(disp.pixelHeight))"
            : ""
        let hz = disp.refreshRate > 0 ? " @\(formatRefresh(disp.refreshRate))" : ""
        print("  - id=\(disp.id) \(disp.width)x\(disp.height)\(backing)\(hz) main=\(disp.main) builtin=\(disp.builtin)")
    }
}

func runLaunchctl(_ args: [String]) -> (status: Int32, stderr: String) {
    let proc = Process()
    let errPipe = Pipe()
    proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
    proc.arguments = args
    proc.standardOutput = FileHandle.nullDevice
    proc.standardError = errPipe
    do {
        try proc.run()
    } catch {
        return (1, error.localizedDescription)
    }
    // Drain stderr before waitUntilExit to avoid pipe-buffer deadlocks
    let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
    proc.waitUntilExit()
    let errStr = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return (proc.terminationStatus, errStr)
}

func waitForLaunchAgentUnloaded(uid: uid_t, timeout: TimeInterval = 3.0) {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
        if runLaunchctl(["print", "gui/\(uid)/\(launchAgentLabel)"]).status != 0 {
            return
        }
        usleep(100_000)
    }
}

func enableAutostart(config: DisplayConfig) {
    withControlLock {
        let resolvedExe = resolvedExecutablePath()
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

        // Restart only on crash (non-zero exit), so 'vdisplay off' is honored without launchd respawning it
        let plist: [String: Any] = [
            "Label": launchAgentLabel,
            "ProgramArguments": programArgs,
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "StandardOutPath": logFileURL().path,
            "StandardErrorPath": logFileURL().path
        ]

        do {
            try ensureConfigDirectory()
            let dir = launchAgentURL().deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            let oldPID = findRunningDaemon()?.pid
            let uid = getuid()
            _ = runLaunchctl(["bootout", "gui/\(uid)/\(launchAgentLabel)"])
            waitForLaunchAgentUnloaded(uid: uid)
            _ = stopDaemonUnlocked(quiet: true)

            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: launchAgentURL(), options: .atomic)

            let res = runLaunchctl(["bootstrap", "gui/\(uid)", launchAgentURL().path])
            if res.status != 0 {
                try? FileManager.default.removeItem(at: launchAgentURL())
                let detail = res.stderr.isEmpty ? "" : ": \(res.stderr)"
                fputs("Error: launchctl bootstrap exited with code \(res.status)\(detail)\n", stderr)
                exit(1)
            }

            let deadline = Date().addingTimeInterval(5.0)
            while Date() < deadline {
                if let state = readState(), state.pid != oldPID, isVDisplayProcess(state.pid) {
                    let isActive = waitForDisplayActive(state.displayID, config: config, timeout: 5.0)
                    print("Autostart enabled via \(launchAgentURL().path) (id=\(state.displayID), active=\(isActive), pid=\(state.pid))")
                    return
                }
                usleep(100_000)
            }
            print("Autostart enabled via \(launchAgentURL().path)")
        } catch {
            fputs("Error: failed to enable autostart: \(error)\n", stderr)
            exit(1)
        }
    }
}

func disableAutostart() {
    withControlLock {
        let uid = getuid()
        _ = runLaunchctl(["bootout", "gui/\(uid)/\(launchAgentLabel)"])
        waitForLaunchAgentUnloaded(uid: uid)
        if FileManager.default.fileExists(atPath: launchAgentURL().path) {
            try? FileManager.default.removeItem(at: launchAgentURL())
            print("Autostart disabled and removed \(launchAgentURL().path)")
        } else {
            print("Autostart is already disabled.")
        }
        _ = stopDaemonUnlocked(quiet: true)
    }
}

func rejectExtraArgs(_ extra: ArraySlice<String>, for command: String) {
    if let bad = extra.first {
        fputs("Error: unexpected argument '\(bad)' for '\(command)'\n", stderr)
        exit(2)
    }
}

// MARK: - CLI Entry Point

let args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else {
    printUsage()
    exit(0)
}

switch cmd {
case "--help", "-h", "help":
    rejectExtraArgs(args.dropFirst(), for: cmd)
    printUsage()
case "--version", "-v", "version":
    rejectExtraArgs(args.dropFirst(), for: cmd)
    print("MacVDisplay \(appVersion)")
case "on":
    let parsed = parseConfigArgs(Array(args.dropFirst()), allowDaemonFlags: true)
    if parsed.foreground {
        runDaemon(config: parsed.config, detached: parsed.detached, restart: parsed.restart)
    } else {
        startBackground(config: parsed.config, restart: parsed.restart)
    }
case "off":
    rejectExtraArgs(args.dropFirst(), for: "off")
    _ = stopDaemon(quiet: false)
case "wake":
    rejectExtraArgs(args.dropFirst(), for: "wake")
    if wakeDisplaySubsystem() {
        print("Sent display wake user-activity assertion.")
    } else {
        fputs("Error: failed to declare IOKit display wake assertion\n", stderr)
        exit(1)
    }
case "status":
    let rest = Array(args.dropFirst())
    var asJSON = false
    for arg in rest {
        if arg == "--json" {
            asJSON = true
        } else {
            fputs("Error: unknown option '\(arg)' for 'status'\n", stderr)
            exit(2)
        }
    }
    showStatus(asJSON: asJSON)
case "autostart":
    guard args.count >= 2 else {
        fputs("Usage: vdisplay autostart <on|off> [options]\n", stderr)
        exit(2)
    }
    switch args[1] {
    case "on":
        let parsed = parseConfigArgs(Array(args.dropFirst(2)), allowDaemonFlags: false)
        enableAutostart(config: parsed.config)
    case "off":
        rejectExtraArgs(args.dropFirst(2), for: "autostart off")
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
