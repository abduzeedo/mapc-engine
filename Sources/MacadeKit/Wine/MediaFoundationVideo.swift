import Foundation

/// Games whose videos must come out of Wine's Media Foundation decoder in system memory, not as D3D11 textures.
///
/// Wine's H.264/WMV decoder says it is D3D-aware, so an Unreal Engine game (WmfMedia) hands it a D3D11 device and
/// gets NV12 textures back. On a Mac those stay empty. In Drunken Goddess Reflux (PUKEY GODDESS SHOT TRICK, Steam
/// 4150720) the playable character is drawn from a video, so she is invisible during play (user report, MaPC 1.1.42,
/// 2026-12-18; the same fix was confirmed by a community port of the game to another Wine wrapper). With the decoder's
/// D3D awareness off, the game gets frames in system memory and uploads them itself.
///
/// Engines built with `engine/patches/winegstreamer-d3d-aware.py` (2.x from 2.0.3) read the per-program DWORD
/// `HKCU\Software\Wine\AppDefaults\<program>\MediaFoundation\D3DAwareDecoders`; 0 turns it off. Other engines ignore
/// the value, so writing it is harmless there. Videos still need GStreamer (`GStreamerRuntime`).
public enum MediaFoundationVideo {
    /// By `Game.id`.
    public static let systemMemoryGames: Set<String> = [
        "steam:4150720",   // Drunken Goddess Reflux / PUKEY GODDESS SHOT TRICK (Unreal Engine)
    ]

    static let valueName = "D3DAwareDecoders"

    static func key(for program: String) -> String {
        #"HKCU\Software\Wine\AppDefaults\"# + program + #"\MediaFoundation"#
    }

    /// The game's programs: the `.exe` files in its install folder and, for Unreal Engine games, in every
    /// `<Project>/Binaries/Win64` (where the `-Win64-Shipping.exe` that plays the videos lives).
    static func programs(in installPath: URL) -> [String] {
        let fm = FileManager.default
        func exes(_ folder: URL) -> [String] {
            ((try? fm.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.lowercased().hasSuffix(".exe") }
        }
        var names = exes(installPath)
        for sub in (try? fm.contentsOfDirectory(atPath: installPath.path)) ?? [] {
            names += exes(installPath.appendingPathComponent(sub).appendingPathComponent("Binaries/Win64"))
        }
        return Array(Set(names)).sorted()
    }

    /// The `wine reg add` argument lists that turn D3D-aware decoding off for `game`'s programs; empty for other games.
    static func commands(for game: Game) -> [[String]] {
        guard systemMemoryGames.contains(game.id), let installPath = game.installPath else { return [] }
        return programs(in: installPath).map {
            ["reg", "add", key(for: $0), "/v", valueName, "/t", "REG_DWORD", "/d", "0", "/f"]
        }
    }

    /// Writes the setting into `game`'s bottle before it starts. Does nothing for other games.
    public static func apply(to game: Game, engine: Engine, paths: Paths) async {
        let commands = commands(for: game)
        guard !commands.isEmpty else { return }
        let bottle = Bottle(kind: game.store.bottleKind, paths: paths)
        guard bottle.exists else { return }
        let env = WineRunner.environment(bottle: bottle, profile: LaunchProfile())
        for args in commands {
            _ = try? await ProcessRunner.run(engine.wine, args, environment: env)
        }
    }
}
