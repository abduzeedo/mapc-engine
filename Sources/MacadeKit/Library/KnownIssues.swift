import Foundation

/// Plain-language compatibility notes (plan §5 error UX). The remote manifest can add or override entries.
public enum KnownIssues {
    public static let builtIn: [String: String] = [
        "epic:Fortnite": "Fortnite uses kernel-level anti-cheat that doesn't run on macOS.",
        "steam:4150720": "The main character is a video, so she only appears when game videos play: install the free GStreamer runtime (see Settings › Game videos). Keep Graphics on Automatic or D3DMetal, which needs Apple's D3DMetal 4 or newer.",
        "epic:Calluna": "Keep Graphics on Automatic or D3DMetal: MaPC then starts Control's DirectX 12 version. With DXVK the menu shows but the game itself stays black, because some of its shaders can't be translated to Metal.",
    ]

    /// Vulkan games whose shaders MoltenVK can't turn into Metal, by `Game.id`. Detroit: Become Human draws with Vulkan
    /// and its vertex shaders read `DrawIndex`, which SPIR-V to Metal translation doesn't support ("DrawIndex is not
    /// supported in MSL"). The pipelines fail to build and the game exits with code 3 about ten seconds after it starts
    /// (user report on the demo, MaPC 1.1.38, 10 tries across DXVK, DXMT and WineD3D, 2026-11-24). Graphics doesn't
    /// matter: it only changes how DirectX reaches Metal. CrossOver users report the same.
    static let vulkanShaderGames: Set<String> = [
        "steam:1222140",   // Detroit: Become Human
        "steam:1224230",   // Detroit: Become Human Demo
    ]

    static let vulkanShaderNote =
        "This game draws with Vulkan, and some of its shaders can't be translated to Metal on a Mac yet, so it closes a few seconds after it starts. Changing Graphics doesn't help: it only affects DirectX games."

    /// Shown for DirectX 12 games (found by `GraphicsProbe`) while no D3DMetal engine is installed.
    public static let needsDirectX12Engine =
        "This game uses DirectX 12. DirectX 12 compatibility is an advanced option that needs Apple's D3DMetal, which you install yourself under Apple's license."

    /// Shown for 32-bit Direct3D 10/11 games (found by `GraphicsProbe`) while no engine runs them (DXMT).
    public static let needs32BitDirect3D11Engine =
        "This is a 32-bit DirectX 10/11 game. It needs MaPC's extended engine, a free download; without it the game closes right after it starts."

    /// Shown for games that crash on DXVK and run on DXMT (`GraphicsProbe.runsBetterOnDXMT`) while no engine has DXMT.
    public static let needsDXMTEngine =
        "This game crashes as it starts with DXVK, MaPC's standard graphics. It runs with DXMT, which comes with MaPC's extended engine, a free download."

    /// Shown for games that ship kernel-level anti-cheat (found by `GraphicsProbe`). Not "can't run": some games
    /// use it only for online modes (GTA V's Story Mode runs without its BattlEye).
    public static func antiCheatNote(_ antiCheat: String) -> String {
        "This game includes \(antiCheat) anti-cheat, which needs Windows itself and doesn't run on a Mac. If the game needs it to play, it closes soon after it starts. Some games use it only for online play."
    }

    /// Shown for Ubisoft games bought on Epic (`Game.requiredLauncher`). MaPC installs Ubisoft Connect for them on the
    /// first Play and run it on the D3DMetal or DXMT engine (see `GraphicsBackend.resolved`); DXVK's engine hangs it.
    public static let needsUbisoftConnect =
        "This game needs Ubisoft Connect, which MaPC installs the first time you press Play. Ubisoft Connect opens first and starts the game; the first time, it may ask you to sign in. Keep graphics on Automatic, D3DMetal or DXMT: Ubisoft Connect doesn't start with DXVK. Your Epic account also needs to be linked to a Ubisoft account."

    /// Shown for EA games bought on Epic (`Game.installsThroughEAApp`).
    public static let installsThroughEAApp =
        "Epic sells this game, but the EA app installs and runs it. Install opens the EA app (MaPC sets it up first if needed): sign in, link your Epic account in the EA app's settings if asked, and install it from the EA app's library, where it has an Epic badge. Once installed it shows under EA app in MaPC."

    /// Shown for EA games bought on Steam (`game.store == .steam && game.requiredLauncher == .ea`). Steam's own
    /// install script runs EA's installer, which fails with error 1603 without Wine Mono, leaving `steam2ea://`
    /// unregistered. MaPC installs Wine Mono and the EA app into Steam's environment on the first Play.
    public static let needsSteamEAApp =
        "This game starts through the EA app, which MaPC installs in Steam's environment the first time you press Play. The first time, sign in to the EA app and link your EA and Steam accounts if asked."

    public static func note(for game: Game, remote: [String: String]? = nil, probe: GraphicsProbe? = nil,
                            d3dMetalAvailable: Bool = false, dxmtAvailable: Bool = false) -> String? {
        if let note = remote?[game.id] ?? builtIn[game.id] { return note }
        if vulkanShaderGames.contains(game.id) { return vulkanShaderNote }
        if game.requiredLauncher == .ubisoft { return needsUbisoftConnect }
        if game.installsThroughEAApp { return installsThroughEAApp }
        if let note = PlayStationLinking.note(for: game) { return note }
        if let antiCheat = probe?.antiCheat { return antiCheatNote(antiCheat) }
        if probe?.usesDirectX12 == true && !d3dMetalAvailable { return needsDirectX12Engine }
        if probe?.uses32BitDirect3D11 == true && !dxmtAvailable { return needs32BitDirect3D11Engine }
        if probe?.runsBetterOnDXMT == true && !dxmtAvailable { return needsDXMTEngine }
        if game.store == .steam && game.requiredLauncher == .ea { return needsSteamEAApp }
        return nil
    }
}
