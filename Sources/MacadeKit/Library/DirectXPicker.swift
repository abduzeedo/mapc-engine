import Foundation

/// Games whose store starts a small picker program that asks for DirectX 11 or 12 and then starts the real game.
///
/// Control from Epic starts `Control.exe`, Remedy's .NET picker, which then starts `Control_DX11.exe` or
/// `Control_DX12.exe`. The CrossOver-based engine (D3DMetal, DXMT) ships no .NET runtime, so there the picker can't
/// load ("mscoree.dll not found, IL-only binary Control.exe cannot be loaded"): the game shows as running for a few
/// seconds and no window opens (Levent, MaPC 1.1.39, engine 2.0.2, 2026-12-10). MaPC starts the game's own program for
/// the graphics in use instead: DirectX 12 on D3DMetal, DirectX 11 otherwise. That also skips the picker's window.
public enum DirectXPicker {
    struct Programs: Sendable {
        let directX12: String
        let directX11: String
    }

    /// By `Game.id`. Only Epic: legendary takes `--override-exe`. Steam asks DirectX 11 or 12 itself.
    static let games: [String: Programs] = [
        "epic:Calluna": Programs(directX12: "Control_DX12.exe", directX11: "Control_DX11.exe"),   // Control
    ]

    static let option = "--override-exe"

    /// The program to start, relative to the game's folder: DirectX 12 only where it can run (D3DMetal).
    static func program(for game: Game, backend: GraphicsBackend) -> String? {
        guard let programs = games[game.id] else { return nil }
        return backend == .d3dMetal ? programs.directX12 : programs.directX11
    }

    /// legendary's arguments to start the game's own program, unless the user overrides the program themselves or
    /// the program isn't in the game's folder (a different build of the game).
    public static func legendaryArguments(for game: Game, backend: GraphicsBackend, userArguments: [String]) -> [String] {
        guard let program = program(for: game, backend: backend),
              !userArguments.contains(where: { $0.caseInsensitiveCompare(option) == .orderedSame }) else { return [] }
        if let dir = game.installPath,
           !FileManager.default.fileExists(atPath: dir.appendingPathComponent(program).path) { return [] }
        return [option, program]
    }
}
