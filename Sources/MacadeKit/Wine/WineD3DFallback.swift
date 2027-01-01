import Foundation

/// Wine's own Direct3D for the Rockstar Games Launcher in bottles that run D3DMetal.
///
/// D3DMetal replaces `d3d10`, `d3d11` and `dxgi` but ships no `d3d10_1`/`d3d10core`, so the launcher's
/// Direct3D 10.1 device (it draws its UI with Direct2D on top) lands on Wine's d3d10core talking to Apple's
/// dxgi, fails, and the launcher shows "failed to initialize". Giving the launcher Wine's complete stack fixes it.
///
/// The launcher only searches System32 for these DLLs, so Wine's copies go there as *native* DLLs (builtin
/// marker cleared, which also stops `wineboot` from overwriting them), and only `Launcher.exe` is told to
/// prefer native. Every other program keeps the builtin load order and so keeps D3DMetal. The launcher's
/// Direct3D 12 probe is switched off too: Apple's d3d12 on Wine's dxgi crashes it, and it only reads GPU info.
/// So is NVAPI: the launcher loads D3DMetal's `nvapi64`, asks `nvapi_QueryInterface` for a function it doesn't
/// implement and calls the NULL it gets back. It crashed that way right after "Retrieving apps and packages list"
/// on every launch, so RDR2 never started (launcher 1.0.110.3150, 2026-11-17); with nvapi off it signs in, gets its
/// title list and starts the game. The game itself keeps D3DMetal's nvapi.
///
/// Wine keys those overrides on the program's file name only, so every `Launcher.exe` in the bottle gets them.
/// Warframe's launcher (`Tools/Launcher.exe`) is one: on Wine's Direct3D (OpenGL 4.1 on a Mac, no feature level
/// 11_0) its check "Checking for D3D11 support on adapter 0" fails with E_FAIL, it shows Quit instead of Play and
/// never starts `Warframe.x64.exe` (user report, MaPC 1.1.42, 2026-12-19). So the overrides are lifted while one of
/// `sharesLauncherName`'s games starts, and that launcher gets D3DMetal like the game.
///
/// The overrides are checked against the registry on every launch, not trusted to a marker. A bottle's marker said
/// r3 while `nvapi64` was missing from its `Launcher.exe` overrides (`nvapi` was there), so the launcher loaded
/// D3DMetal's nvapi64 and crashed right after "Retrieving apps and packages list" three times in a row (GTA V
/// Enhanced from Steam, MaPC 1.1.50, engine 2.0.3, D3DMetal 4.0b4, 2026-12-31). The writes weren't checked and the
/// marker went down anyway, so nothing ever put the value back.
public struct WineD3DFallback: Sendable {
    static let modules = ["d3d10", "d3d11", "dxgi"]
    static let apps = ["Launcher.exe"]
    /// Turned off for those apps (the launcher only probes them).
    static let disabled = ["d3d12", "d3d12core", "nvapi", "nvapi64"]
    /// Lists what we installed, so we only ever remove our own files.
    static let marker = ".macade-wine-d3d"
    /// Bump when the overrides change, so bottles set up earlier get them again.
    static let revision = 3

    /// Games with a launcher of their own named `Launcher.exe`, by `Game.id`.
    static let ownLauncherGames: Set<String> = ["steam:230410"]   // Warframe

    /// Whether `game` starts through a `Launcher.exe` of its own that must keep the bottle's D3DMetal: Warframe from
    /// Steam, or any copy whose folder has Warframe's launcher (`Tools/Launcher.exe` beside `Warframe.x64.exe`).
    public static func sharesLauncherName(_ game: Game) -> Bool {
        if ownLauncherGames.contains(game.id) { return true }
        guard let path = game.installPath else { return false }
        let fm = FileManager.default
        return fm.fileExists(atPath: path.appendingPathComponent("Warframe.x64.exe").path)
            && fm.fileExists(atPath: path.appendingPathComponent("Tools/Launcher.exe").path)
    }

    /// Marker contents: engine and revision, and whether the `Launcher.exe` overrides are lifted.
    static func markerValue(engine: Engine, launcherOverrides: Bool) -> String {
        "\(engine.version) r\(revision)" + (launcherOverrides ? "" : " launcher-off")
    }

    public let paths: Paths
    public init(paths: Paths) { self.paths = paths }

    /// Where an engine keeps Wine's DLLs that D3DMetal replaced (outside Wine's DLL search path).
    static func stash(in engine: Engine) -> URL {
        engine.wineRoot.appendingPathComponent("lib/wine-d3d/x86_64-windows", isDirectory: true)
    }

    /// Saves Wine's `d3d10`/`d3d11`/`dxgi` before D3DMetal overwrites them. Skips anything already
    /// stashed or that isn't Wine's build.
    static func stashOriginals(of engine: Engine) throws {
        let fm = FileManager.default
        let windows = engine.wineRoot.appendingPathComponent("lib/wine/x86_64-windows")
        let stash = stash(in: engine)
        for module in modules {
            let source = windows.appendingPathComponent("\(module).dll")
            let saved = stash.appendingPathComponent("\(module).dll")
            guard !fm.fileExists(atPath: saved.path), let data = fm.contents(atPath: source.path),
                  isWineBuild(data) else { continue }
            try fm.createDirectory(at: stash, withIntermediateDirectories: true)
            try data.write(to: saved)
        }
    }

    /// Wine-built PE with the builtin marker, and not one of D3DMetal's (which carry the same marker).
    static func isWineBuild(_ dll: Data) -> Bool {
        dll.count > 0x50 && dll[0x40..<0x50].elementsEqual("Wine builtin DLL".utf8)
            && dll.range(of: Data("D3DMetalDLLs".utf8)) == nil
    }

    /// The same DLL marked native: Wine then loads it as an ordinary Windows DLL.
    static func nativeCopy(of dll: Data) -> Data {
        var copy = dll
        copy.replaceSubrange(0x40..<0x50, with: Data(count: 16))
        return copy
    }

    /// Installs the fallback when `engine` runs D3DMetal and has Wine's originals; otherwise removes it and puts
    /// `engine`'s own DLLs back (a DXVK engine needs System32 free for its own DLLs). Call before starting anything in the bottle,
    /// with `game` when starting one: for `sharesLauncherName` games the `Launcher.exe` overrides are taken off until
    /// something else starts.
    public func update(_ kind: BottleKind, engine: Engine, launching game: Game? = nil) async {
        let bottle = Bottle(kind: kind, paths: paths)
        guard bottle.exists else { return }
        let fm = FileManager.default
        let system32 = bottle.driveC.appendingPathComponent("windows/system32")
        let markerFile = system32.appendingPathComponent(Self.marker)
        let launcherOverrides = !(game.map(Self.sharesLauncherName) ?? false)
        let markerValue = Self.markerValue(engine: engine, launcherOverrides: launcherOverrides)
        let stash = Self.stash(in: engine)
        let wanted = engine.supports(.d3dMetal)
            && Self.modules.allSatisfy { fm.fileExists(atPath: stash.appendingPathComponent("\($0).dll").path) }

        if wanted {
            var changed = false
            for module in Self.modules {
                guard let data = fm.contents(atPath: stash.appendingPathComponent("\(module).dll").path) else { return }
                let native = Self.nativeCopy(of: data)
                let target = system32.appendingPathComponent("\(module).dll")
                if fm.contents(atPath: target.path) == native { continue }
                do { try native.write(to: target, options: .atomic) } catch { return }
                changed = true
            }
            let markerCurrent = (try? String(contentsOf: markerFile, encoding: .utf8)) == markerValue
            if launcherOverrides {
                // Writes only what the registry lacks; the marker goes down once every value is there.
                guard await syncOverrides(engine: engine, bottle: bottle) else { return }
            } else {
                guard changed || !markerCurrent else { return }
                await removeOverrides(engine: engine, bottle: bottle)
            }
            if !markerCurrent { try? markerValue.write(to: markerFile, atomically: true, encoding: .utf8) }
        } else {
            let installed = fm.fileExists(atPath: markerFile.path)
            Self.restoreBuiltins(in: system32, engine: engine, replacingFallback: installed)
            guard installed else { return }
            await removeOverrides(engine: engine, bottle: bottle)
            try? fm.removeItem(at: markerFile)
        }
    }

    /// Puts `engine`'s own builtin copies where the fallback's native copies are (when `replacingFallback`) and
    /// where they are missing. Waiting for Wine's prefix update isn't enough: by the time this runs, the new engine
    /// has usually updated the prefix already, so nothing puts them back, and Steam's helper then fails to load
    /// `dxgi.dll`. Earlier versions removed them that way, hence missing files are restored on every call.
    /// Files someone else changed, and copies `NativeBackendDLLs` put there, are left alone.
    static func restoreBuiltins(in system32: URL, engine: Engine, replacingFallback: Bool) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: system32.path) else { return }
        let windows = engine.wineRoot.appendingPathComponent("lib/wine/x86_64-windows")
        let nativeBackend = (try? JSONDecoder().decode([String: String].self, from:
            Data(contentsOf: system32.appendingPathComponent(NativeBackendDLLs.record)))) ?? [:]
        for module in modules {
            let target = system32.appendingPathComponent("\(module).dll")
            if let current = fm.contents(atPath: target.path) {
                guard replacingFallback, isFallbackCopy(current),
                      nativeBackend[module] != NativeBackendDLLs.sha256(current) else { continue }
            }
            if let builtin = fm.contents(atPath: windows.appendingPathComponent("\(module).dll").path) {
                try? builtin.write(to: target, options: .atomic)
            } else if fm.fileExists(atPath: target.path) {
                try? fm.removeItem(at: target)
            }
        }
    }

    /// What `update` installs: a Wine build with its builtin marker cleared.
    static func isFallbackCopy(_ dll: Data) -> Bool {
        guard dll.count > 0x50, dll[dll.startIndex + 0x40..<dll.startIndex + 0x50].allSatisfy({ $0 == 0 }) else { return false }
        var marked = dll
        marked.replaceSubrange(marked.startIndex + 0x40..<marked.startIndex + 0x50, with: Data("Wine builtin DLL".utf8))
        return isWineBuild(Data(marked))
    }

    /// The `DllOverrides` values each of `apps` gets: Wine's Direct3D preferred, the probes turned off ("").
    static let overrideValues: [String: String] = Dictionary(uniqueKeysWithValues:
        (modules + ["d3d10_1", "d3d10core"]).map { ($0, "native,builtin") } + disabled.map { ($0, "") })

    static func registryKey(_ app: String) -> String { #"HKCU\Software\Wine\AppDefaults\"# + app + #"\DllOverrides"# }
    /// The same key as `user.reg` names it: relative to HKCU, backslashes escaped.
    static func userRegSection(_ app: String) -> String { #"[Software\\Wine\\AppDefaults\\"# + app + #"\\DllOverrides]"# }

    /// The values to write: those `registry` doesn't hold with the same setting (names are case-insensitive, as in
    /// Wine). All of them when the registry couldn't be read (nil): writing a value it already has changes nothing.
    static func missingOverrides(in registry: [String: String]?) -> [String: String] {
        guard let registry else { return overrideValues }
        let current = Dictionary(registry.map { ($0.key.lowercased(), $0.value) }) { a, _ in a }
        return overrideValues.filter { current[$0.key.lowercased()] != $0.value }
    }

    /// One app's overrides now, or nil when they can't be read. A running wineserver holds the registry in memory
    /// and saves `user.reg` only every few seconds, so it's asked (`reg query`); otherwise `user.reg` is read.
    private func currentOverrides(_ app: String, engine: Engine, bottle: Bottle, active: Bool) async -> [String: String]? {
        if active {
            let env = WineRunner.environment(bottle: bottle, profile: LaunchProfile())
            guard let r = try? await ProcessRunner.run(engine.wine, ["reg", "query", Self.registryKey(app)], environment: env)
            else { return nil }
            // Status 1 is also a missing key (nothing set yet) and a client the wineserver refused: write everything.
            return r.succeeded ? MacDriver.parse(regQuery: r.output) : nil
        }
        guard let data = try? Data(contentsOf: bottle.url.appendingPathComponent("user.reg"), options: .mappedIfSafe) else { return nil }
        return MacDriver.parse(userReg: String(decoding: data, as: UTF8.self), section: Self.userRegSection(app))
    }

    /// Makes each app's overrides match `overrideValues`, writing only what's missing and checking each write.
    /// True when every value is in place.
    private func syncOverrides(engine: Engine, bottle: Bottle) async -> Bool {
        let env = WineRunner.environment(bottle: bottle, profile: LaunchProfile())
        let active = await WineRunner(paths: paths).isBottleActive(engine: engine, bottle: bottle)
        var ok = true
        for app in Self.apps {
            let current = await currentOverrides(app, engine: engine, bottle: bottle, active: active)
            for (module, order) in Self.missingOverrides(in: current).sorted(by: { $0.key < $1.key }) {
                let r = try? await ProcessRunner.run(engine.wine, ["reg", "add", Self.registryKey(app), "/v", module, "/d", order, "/f"],
                                                     environment: env)
                if r?.succeeded != true { ok = false }
            }
        }
        return ok
    }

    private func removeOverrides(engine: Engine, bottle: Bottle) async {
        let env = WineRunner.environment(bottle: bottle, profile: LaunchProfile())
        for app in Self.apps {
            _ = try? await ProcessRunner.run(engine.wine, ["reg", "delete", Self.registryKey(app), "/f"], environment: env)
        }
    }
}
