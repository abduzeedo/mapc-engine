import Foundation

public enum GraphicsBackend: String, Codable, Sendable, CaseIterable {
    case auto, d3dMetal, dxmt, dxvk, wined3d

    public var displayName: String {
        switch self {
        case .auto: "Automatic"
        case .d3dMetal: "D3DMetal"
        case .dxmt: "DXMT"
        case .dxvk: "DXVK"
        case .wined3d: "WineD3D"
        }
    }

    /// Resolves `.auto` for a game. DXVK (on DXVK-macOS 1.10.3) only reaches Direct3D 11 feature level 11.0
    /// and has no Direct3D 12, so DirectX 12 games go to Apple's D3DMetal whenever an engine provides it.
    /// 32-bit Direct3D 10/11 games go to DXMT, the only backend that can create their device (see `GraphicsProbe`).
    /// Games in `d3dMetalGames` go to D3DMetal and games in `dxmtGames` or with a program in `dxmtExecutables` go to DXMT. Games that start through
    /// Ubisoft Connect (`needsUbisoftConnect`) go to D3DMetal, else DXMT: only those come with the CrossOver-based
    /// engine, and Ubisoft Connect hangs at startup on the Wine Staging (DXVK) engine. Everything else stays on DXVK,
    /// which is what the games verified so far were tested with.
    public func resolved(for probe: GraphicsProbe? = nil, d3dMetalAvailable: Bool = false,
                         dxmtAvailable: Bool = false, gameID: String? = nil,
                         needsUbisoftConnect: Bool = false) -> GraphicsBackend {
        // Rockstar games start through the Rockstar Games Launcher, which inherits the game's graphics. It draws with
        // Direct2D, which needs `SwapDeviceContextState`, and DXMT doesn't have it: the launcher says "failed to
        // initialize" and the game never starts (GTA V from Epic on DXMT, 2026-11-19). On D3DMetal, `WineD3DFallback`
        // gives the launcher Wine's own Direct3D while the game keeps D3DMetal, so these games go there, even when
        // DXMT was picked by hand: on DXMT they can't start at all.
        if d3dMetalAvailable, probe?.startsThroughRockstarLauncher == true, self == .auto || self == .dxmt {
            return .d3dMetal
        }
        guard self == .auto else { return self }
        if d3dMetalAvailable && probe?.usesDirectX12 == true { return .d3dMetal }
        if needsUbisoftConnect && probe?.uses32BitDirect3D11 != true {
            if d3dMetalAvailable { return .d3dMetal }
            if dxmtAvailable { return .dxmt }
        }
        if d3dMetalAvailable, let gameID, Self.d3dMetalGames.contains(gameID) { return .d3dMetal }
        if dxmtAvailable && probe?.uses32BitDirect3D11 == true { return .dxmt }
        if dxmtAvailable, let gameID, Self.dxmtGames.contains(gameID) { return .dxmt }
        if dxmtAvailable && probe?.runsBetterOnDXMT == true { return .dxmt }
        return .dxvk
    }

    /// 64-bit DirectX 11 games that run on DXMT but not on DXVK, by `Game.id`. Batman: Arkham Knight: MoltenVK can't
    /// compile about a thousand of its pipelines (Metal rejects the translated shaders), so Batman has no cape.
    public static let dxmtGames: Set<String> = ["epic:Cowbird", "steam:208650"]

    /// 64-bit DirectX 11 games that crash on DXVK and run on DXMT, by program name (lowercased; `GraphicsProbe` finds
    /// them), for games sold in several stores under IDs that differ (the EA app's are content IDs from the install).
    /// Need for Speed Hot Pursuit Remastered: on DXVK it reads a null pointer at the same address (0x140C915AC) right
    /// after it sets up its fullscreen swap chain, every launch, with or without the EA overlay (user report, EA app,
    /// engine 1.0.1, Apple M3, 2026-12-23). AppleGamingWiki has it running from the EA app on DXMT (CrossOver 26.2).
    public static let dxmtExecutables: Set<String> = ["nfs11remastered.exe"]

    /// Games that go to D3DMetal on Automatic, by `Game.id`. Assassin's Creed Origins (DirectX 11) reaches the menu on
    /// DXMT and crashes a minute or two after entering the game world (user report, MaPC 1.1.13). Control (Epic): on
    /// DXVK about fifty of its pixel shaders fail to build (they read the sample mask, which MoltenVK turns into Metal
    /// that doesn't compile), so the menu draws and the game is black (MaPC 1.1.39, 2026-12-10); it starts its DirectX
    /// 12 program on D3DMetal (`DirectXPicker`). Days Gone (DirectX 11, Unreal Engine 4): on DXVK the world draws
    /// black and only the HUD shows (user report, MaPC 1.1.41, 2026-12-12); CrossOver rates it Runs Great on D3DMetal.
    /// Drunken Goddess Reflux (Unreal Engine): its character is a video, which only shows on the CrossOver-based engine
    /// (its decoder can be switched to system memory, `MediaFoundationVideo`); a community port runs it on D3DMetal 4.
    /// Marvel Rivals (Unreal Engine 5, DirectX 12; Epic and Steam): the probe most likely misses its DirectX 12, which sits deeper
    /// than it looks (`MarvelGame/Marvel/Binaries/Win64`), so it went to DXVK and its launcher drew only white panels,
    /// logging "Cannot create shader resource view" on a render-target-only texture thousands of times (MaPC 1.1.41,
    /// 2026-12-12). Runs on D3DMetal (owner test, 2026-12-18).
    public static let d3dMetalGames: Set<String> = ["steam:582160", "epic:Calluna", "steam:1259420", "steam:4150720",
                                                    "epic:575efd0b5dd54429b035ffc8fe2d36d0", "steam:2767030"]

    /// Extra `WINEDLLOVERRIDES` entries and environment for this backend.
    var overrides: [String] {
        switch self {
        case .dxvk: ["d3d11,d3d10core=n,b"]
        case .dxmt: ["dxgi,d3d11,d3d10core=n,b"]
        default: []
        }
    }

    var environment: [String: String] {
        switch self {
        case .dxvk: ["DXVK_ASYNC": "1", "MVK_CONFIG_RESUME_LOST_DEVICE": "1"]
        default: [:]
        }
    }
}
