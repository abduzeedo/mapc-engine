import Foundation

/// EA games bought on Steam (e.g. STAR WARS Jedi: Survivor) start through Steam's `steam2ea://` protocol, which
/// runs the EA app inside Steam's own Windows environment. Steam's first-run install script runs `EAappInstaller.exe`,
/// whose MSI runs a .NET custom action: without Wine Mono in Steam's environment it fails with error 1603
/// (`INST-14-1603`), `steam2ea://` is never registered, and Steam fails with OS Error 2 / `AppError_28`
/// (2026-12-23 report, AppID 1774580).
///
/// MaPC installs Wine Mono, EA's signing roots and the EA app into Steam's environment before the first Play
/// (using the game's bundled installer when present, else EA's official download), and starts `EADesktop.exe` with
/// software rendering flags before Steam launches the game. Starting `EADesktop.exe` directly avoids wrapping the
/// signed binary (which `EASteamLauncher.exe` verifies) and keeps the game's Direct3D overrides intact.
extension SteamProvider {
    /// Where EA's installer puts the EA app inside Steam's environment.
    public var eaAppExecutable: URL { LauncherStore.eaExecutable(in: bottle) }

    public var hasEAApp: Bool { FileManager.default.fileExists(atPath: eaAppExecutable.path) }

    /// Whether this Steam game starts through the EA app. Falls back to the game's folder so a library cached
    /// before this check was added still works on the very first Play.
    public func requiresEAApp(for game: Game) -> Bool {
        game.store == .steam && (game.requiredLauncher == .ea || SteamLibrary.requiresEAApp(installPath: game.installPath))
    }

    /// Whether Play has to install the EA app into Steam's environment before it starts this game.
    public func needsEAAppInstall(for game: Game) -> Bool {
        requiresEAApp(for: game) && !hasEAApp
    }

    /// The offline EA app installer Steam already downloaded with the game, when present.
    public func eaAppInstaller(for game: Game?) -> URL? {
        guard let installer = game?.installPath?.appendingPathComponent("Origin/redist/internal/EAappInstaller.exe"),
              FileManager.default.fileExists(atPath: installer.path) else { return nil }
        return installer
    }

    /// Installs Wine Mono, EA's signing roots and the EA app into Steam's environment, which must already exist.
    /// Does nothing when the EA app is already there. Call with an engine 2.x (EA's installer fails on 1.x).
    /// Failures are recorded in `Logs/steam-setup/`.
    public func installEAApp(for game: Game? = nil, engine: Engine) async throws {
        guard !hasEAApp else { return }
        let manager = BottleManager(paths: paths)
        func failed(_ step: String, _ error: Error, output: String = "") -> Error {
            manager.recordSetupFailure(.steam, engine: engine, detail: "EA app, \(step): \(error.localizedDescription)",
                                       output: output)
            return error
        }
        do { try await WineMono(paths: paths).ensureInstalled(in: bottle, engine: engine) }
        catch { throw failed("installing Wine Mono", error) }
        await EASigningRoots.ensure(in: bottle, engine: engine)

        let installer: URL
        var removeAfter = false
        if let bundled = eaAppInstaller(for: game) {
            installer = bundled
        } else {
            let ea = LauncherStore(kind: .ea, paths: paths)
            let tmp: URL
            do {
                let (file, response) = try await URLSession.shared.download(from: ea.installerURL)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard status == 200 else {
                    throw WineRunnerError.launchFailed("couldn't download the EA app installer (HTTP \(status))")
                }
                tmp = file
            } catch { throw failed("downloading the installer", error) }
            let target = paths.home.appendingPathComponent("steam-ea-setup.exe")
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: tmp, to: target)
            installer = target
            removeAfter = true
        }
        defer { if removeAfter { try? FileManager.default.removeItem(at: installer) } }

        let env = WineRunner.environment(bottle: bottle, profile: LaunchProfile(), engine: engine)
        let result: ProcessResult
        do {
            result = try await ProcessRunner.run(engine.wine, [installer.path, "/quiet", "EAX_LAUNCH_CLIENT=0", "IGNORE_INSTALLED=1"],
                                                 environment: env)
        } catch { throw failed("starting the installer", error) }
        guard hasEAApp else {
            let error = WineRunnerError.launchFailed("the EA app, which this game needs, didn't install")
            throw failed("installer exited with status \(result.status) and EADesktop.exe is missing", error,
                         output: result.output)
        }
    }

    /// Starts the EA app inside Steam's environment with software rendering for Qt Quick and CEF.
    /// Because the EA app is single-instance, `EASteamLauncher.exe` (invoked by Steam's `steam2ea://` link)
    /// hands off to this running copy instead of opening an unreadable dark-blue/black window.
    @discardableResult
    public func launchEAApp(engine: Engine, profile: LaunchProfile = LaunchProfile(),
                            onExit: (@Sendable (Int32) -> Void)? = nil) throws -> RunningProcess {
        guard hasEAApp else { throw WineRunnerError.launchFailed("the EA app isn't installed in Steam's environment") }
        var profile = profile
        profile.extraEnvironment = Self.webEngineEnvironment
            .merging(LauncherStore.eaLauncherEnvironment) { _, ea in ea }
            .merging(profile.extraEnvironment) { _, user in user }
        return try runner.run(engine: engine, bottle: bottle, executable: eaAppExecutable.path,
                              arguments: LauncherStore.eaLauncherArguments,
                              workingDirectory: eaAppExecutable.deletingLastPathComponent(),
                              profile: profile, logID: "steam-ea", onExit: onExit)
    }
}
