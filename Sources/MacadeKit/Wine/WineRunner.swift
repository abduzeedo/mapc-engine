import Foundation

public enum WineRunnerError: Error, LocalizedError {
    case noEngine
    case bottleMissing(BottleKind)
    case launchFailed(String)
    /// Wine is Intel code, and Rosetta 2 isn't installed (anymore) to translate it.
    case rosettaMissing
    /// Files the engine needs are gone (see `Engine.missingCoreFiles`); reinstalling the engine brings them back.
    case engineDamaged(version: String, missing: [String])
    /// The environments are in a folder the user picked on a drive that isn't connected (`Paths.environmentsAvailable`).
    case environmentsDriveMissing(String?)

    public var errorDescription: String? {
        switch self {
        case .noEngine: "The game engine isn't installed yet."
        case .bottleMissing(let k): "The \(k.rawValue) environment hasn't been set up yet."
        case .launchFailed(let m): "Couldn't start the program: \(m)"
        case .rosettaMissing:
            "Rosetta 2 isn't installed on this Mac. Windows programs are built for Intel chips, and Rosetta translates them, so nothing can start without it."
        case .engineDamaged(let version, _):
            "Engine \(version) is missing files it needs, so nothing can start with it. Reinstall the engine; your games and their environments stay as they are."
        case .environmentsDriveMissing(let name):
            "MaPC keeps its Windows environments on \(name.map { "“\($0)”" } ?? "a drive"), which isn't connected. Connect it and try again."
        }
    }

    /// The line `WineRunner` writes into the launch log when a launch stops before Wine starts. Not a
    /// `[MaPC] Launch` line, so `LogDiagnosis` still reads the launch line above it.
    public static let logPrefix = "[MaPC] Couldn't start:"

    var logLine: String {
        switch self {
        case .rosettaMissing: "\(Self.logPrefix) Rosetta 2 isn't installed"
        case .engineDamaged(let version, let missing): "\(Self.logPrefix) engine \(version) is missing \(missing.joined(separator: ", "))"
        case .launchFailed(let m): "\(Self.logPrefix) \(m)"
        default: "\(Self.logPrefix) \(errorDescription ?? "unknown error")"
        }
    }
}

/// A process started by `WineRunner`. Lifetime is tracked through the termination handler (no polling).
public final class RunningProcess: @unchecked Sendable {
    private let process: Process
    public let logURL: URL
    public var pid: Int32 { process.processIdentifier }
    public var isRunning: Bool { process.isRunning }

    init(process: Process, logURL: URL) {
        self.process = process
        self.logURL = logURL
    }

    public func terminate() { if process.isRunning { process.terminate() } }
}

/// Every Windows program Macade starts goes through here (plan §4.3).
public struct WineRunner: Sendable {
    public let paths: Paths
    public let logs: LogStore

    public init(paths: Paths) {
        self.paths = paths
        self.logs = LogStore(paths: paths)
    }

    // MARK: Environment (pure, unit-tested)

    /// The variables inherited from the app. Everything else is dropped so the host
    /// environment can't leak into Wine (we saw tool variables show up in Steam's command line).
    static let inheritedKeys = ["HOME", "USER", "LOGNAME", "TMPDIR", "PATH", "LANG", "LC_ALL", "SHELL"]

    /// `profile.backend` should already be resolved for the game (`.auto` falls back to DXVK here).
    /// The Microsoft Visual C++ runtime DLLs a game or its Steam redistributable installed prefer the real ones over
    /// Wine's builtins, and Wine's builtins take over where none is installed. Without this the builtin answers
    /// every version query: Wine's msvcp140_2.dll says 14.42 while the installed runtime is 14.51, so Unreal Engine 5
    /// launchers (Final Fantasy Resonance Demo, 2026-11-21) decide the runtime is too old, show "Microsoft Visual
    /// C++ 2015-2022 Redistributable (x64) is required" and exit with code 9001.
    static let nativeRuntimeOverride = "msvcp140,msvcp140_1,msvcp140_2,msvcp140_atomic_wait,vcruntime140,vcruntime140_1,concrt140,vcomp140=n,b"

    public static func environment(
        bottle: Bottle,
        profile: LaunchProfile,
        engine: Engine? = nil,
        base: [String: String] = ProcessInfo.processInfo.environment,
        extraOverrides: [String] = []
    ) -> [String: String] {
        var env = base.filter { inheritedKeys.contains($0.key) }
        let backend = profile.backend.resolved()

        env["WINEPREFIX"] = bottle.url.path
        // Default logs keep Wine's DLL-loading errors (what `LogDiagnosis` reads for a missing DLL) and MoltenVK's
        // errors only. Its info level prints its whole extension list for every Vulkan instance (95-100% of the
        // logs in user reports), and its warning level repeats "VkDescriptorPool exhausted" every frame in some
        // games: single logs of 1.1-6.4 GB. DXVK still logs device loss itself.
        env["WINEDEBUG"] = profile.verboseLogs ? "err+all,warn+module" : "-all,err+module"
        if !profile.verboseLogs { env["MVK_CONFIG_LOG_LEVEL"] = "1" }
        env["WINEESYNC"] = "1"
        env["WINEMSYNC"] = "1"
        env["ROSETTA_ADVERTISE_AVX"] = "1"

        // No Mono/Gecko prompts, no Launchpad stubs. A bottle that has Wine Mono, or an engine that ships it, keeps it enabled.
        // DXVK/DXMT overrides only on an engine that ships them. On a D3DMetal engine they would do nothing but
        // let a game pick up the native Direct3D DLLs that `WineD3DFallback` puts in System32 for one launcher.
        let shipsBackend = engine.map { $0.info.backends.contains(backend.rawValue) } ?? true
        let backendOverrides = shipsBackend ? backend.overrides : []
        let overrides = [bottle.hasMono || engine?.shipsMono == true ? "mshtml=" : "mscoree,mshtml=", "winemenubuilder.exe=d", Self.nativeRuntimeOverride] + backendOverrides + extraOverrides
        env["WINEDLLOVERRIDES"] = overrides.joined(separator: ";")

        for (k, v) in backend.environment { env[k] = v }
        if backend == .d3dMetal, let d3dshared = engine?.d3dMetalLibrary {
            env["CX_APPLEGPTK_LIBD3DSHARED_PATH"] = d3dshared.path
            env["CX_ACTIVE_GRAPHICS_BACKEND"] = "d3dmetal"   // CrossOver then reports GPU scheduling to DX12 games
        }
        if backend == .d3dMetal {
            env["D3DM_SUPPORT_DXR"] = profile.rayTracing ? "1" : "0"
            if profile.metalFX { env["D3DM_ENABLE_METALFX"] = "1" }
        }
        if profile.performanceHUD { env["MTL_HUD_ENABLED"] = "1" }
        // Wine's DPAPI keys on GetUserName, which CrossOver hard-codes to "crossover" (Hack 12735) while other
        // engines report the Mac user. Without this, data one engine encrypts (Steam's saved login) can't be read
        // after an engine switch. Only CrossOver-based engines read it.
        env["CX_REPORT_REAL_USERNAME"] = "1"
        // Extra SDL controller mappings for winebus (see `ControllerSupport.sdlMappings`). A missing file is ignored.
        env["SDL_GAMECONTROLLERCONFIG_FILE"] = ControllerSupport.mappingsFile(in: bottle).path
        for (k, v) in profile.extraEnvironment { env[k] = v }   // user settings win
        return env
    }

    // MARK: Launching

    /// Starts `executable` (a Windows path or program name) in the bottle. Returns immediately.
    @discardableResult
    public func run(
        engine: Engine,
        bottle: Bottle,
        executable: String,
        arguments: [String] = [],
        workingDirectory: URL? = nil,
        profile: LaunchProfile = LaunchProfile(),
        extraOverrides: [String] = [],
        logID: String,
        onExit: (@Sendable (Int32) -> Void)? = nil
    ) throws -> RunningProcess {
        try launch(program: engine.wine, arguments: [executable] + arguments, engine: engine, bottle: bottle,
                   workingDirectory: workingDirectory, profile: profile, extraOverrides: extraOverrides,
                   logID: logID, onExit: onExit)
    }

    /// Starts any native program (e.g. legendary) with Wine's environment for `bottle`.
    @discardableResult
    public func launch(
        program: URL,
        arguments: [String],
        engine: Engine,
        bottle: Bottle,
        workingDirectory: URL? = nil,
        profile: LaunchProfile = LaunchProfile(),
        extraOverrides: [String] = [],
        extraEnvironment: [String: String] = [:],
        logID: String,
        onExit: (@Sendable (Int32) -> Void)? = nil
    ) throws -> RunningProcess {
        guard paths.environmentsAvailable else { throw WineRunnerError.environmentsDriveMissing(paths.environmentsDriveName) }
        guard bottle.exists else { throw WineRunnerError.bottleMissing(bottle.kind) }
        try paths.createDirectories()
        // External drives get their own letter (D: …), so launchers see their real free space (ExternalDrives).
        ExternalDrives.link(in: bottle.url)
        let logURL = try logs.newLog(for: logID)
        guard let handle = try? FileHandle(forWritingTo: logURL) else {
            throw WineRunnerError.launchFailed("can't open log file")
        }

        let backend = profile.backend.resolved()
        let context = "[MaPC] Launch \(ISO8601DateFormatter().string(from: Date())) engine=\(engine.version) wine=\(engine.info.wineVersion) environment=\(bottle.kind.rawValue) backend=\(backend.rawValue)\n"
        try handle.write(contentsOf: Data(context.utf8))
        // A launch that stops here says why in its log too, so Check Last Launch and problem reports show it.
        // Before, the log held only the line above and nothing told the user what was wrong.
        func stop(_ error: WineRunnerError) -> WineRunnerError {
            try? handle.write(contentsOf: Data((error.logLine + "\n").utf8))
            try? handle.close()
            return error
        }
        let missing = engine.missingCoreFiles
        if !missing.isEmpty { throw stop(.engineDamaged(version: engine.version, missing: missing)) }
        // Wine is Intel code. Programs MaPC runs itself (legendary, nile) may be native, so only the engine's own.
        if program.standardizedFileURL.path.hasPrefix(engine.directory.standardizedFileURL.path + "/"),
           !SystemCheck.rosettaIsInstalled() {
            throw stop(.rosettaMissing)
        }
        do { try NativeBackendDLLs.prepare(backend, engine: engine, bottle: bottle) }
        catch {
            throw stop(.launchFailed("couldn't set up \(backend.displayName): \(error.localizedDescription)"))
        }
        if backend == .d3dMetal { D3DMetalStore.placeDLSSStandIn(engine: engine, bottle: bottle) }
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        var env = Self.environment(bottle: bottle, profile: profile, engine: engine, extraOverrides: extraOverrides)
        for (k, v) in extraEnvironment { env[k] = v }
        process.environment = env
        process.standardOutput = handle
        process.standardError = handle
        process.terminationHandler = { p in
            let event = "\n[MaPC] Exit \(ISO8601DateFormatter().string(from: Date())) pid=\(p.processIdentifier) status=\(p.terminationStatus) reason=\(p.terminationReason == .uncaughtSignal ? "signal" : "exit")\n"
            try? handle.write(contentsOf: Data(event.utf8))
            try? handle.close()
            onExit?(p.terminationStatus)
        }
        do { try process.run() }
        catch {
            throw stop(.launchFailed(error.localizedDescription))
        }
        return RunningProcess(process: process, logURL: logURL)
    }

    /// `wineserver -k` for the bottle: stops everything running in it.
    public func killAll(engine: Engine, bottle: Bottle) async {
        let env = Self.environment(bottle: bottle, profile: LaunchProfile())
        _ = try? await ProcessRunner.run(engine.wineserver, ["-k"], environment: env)
    }

    /// True if a wineserver for this bottle is alive (used to re-attach after the app restarts).
    public func isBottleActive(engine: Engine, bottle: Bottle) async -> Bool {
        let env = Self.environment(bottle: bottle, profile: LaunchProfile())
        let r = try? await ProcessRunner.run(engine.wineserver, ["-k0"], environment: env)
        return r?.succeeded == true
    }
}
