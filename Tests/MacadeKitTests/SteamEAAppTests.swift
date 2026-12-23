import Foundation
import Testing
@testable import MacadeKit

@Suite struct SteamEAAppTests {
    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macade-steamea-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func detectsSteamEAGameFromManifestInstallScripts() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let acf = #"""
        "AppState"
        {
            "appid" "1774580"
            "name" "STAR WARS Jedi: Survivor™"
            "StateFlags" "4"
            "installdir" "Jedi Survivor"
            "InstallScripts"
            {
                "1774581" "installscript.vdf"
                "3340993" "EAappInstaller_installScript.vdf"
            }
        }
        """#
        let game = try #require(SteamLibrary.parseManifest(acf, steamapps: root))
        #expect(game.requiredLauncher == .ea)
        #expect(game.installsThroughEAApp == false)
        #expect(KnownIssues.note(for: game) == KnownIssues.needsSteamEAApp)
        // Blocking notes (anti-cheat, missing DirectX 12 support) still win over the EA app note.
        #expect(KnownIssues.note(for: game, probe: GraphicsProbe(antiCheat: "EAAntiCheat")) == KnownIssues.antiCheatNote("EAAntiCheat"))
        #expect(KnownIssues.note(for: game, probe: GraphicsProbe(usesDirectX12: true), d3dMetalAvailable: false) == KnownIssues.needsDirectX12Engine)
        #expect(KnownIssues.note(for: game, probe: GraphicsProbe(usesDirectX12: true), d3dMetalAvailable: true) == KnownIssues.needsSteamEAApp)
    }

    @Test func detectsSteamEAGameFromFolderFiles() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let gameDir = root.appendingPathComponent("common/Jedi Survivor")
        let installerDir = gameDir.appendingPathComponent("Origin/redist/internal")
        try FileManager.default.createDirectory(at: installerDir, withIntermediateDirectories: true)
        try Data().write(to: installerDir.appendingPathComponent("EAappInstaller.exe"))

        let acf = #"""
        "AppState"
        {
            "appid" "1774580"
            "name" "STAR WARS Jedi: Survivor™"
            "StateFlags" "4"
            "installdir" "Jedi Survivor"
        }
        """#
        let game = try #require(SteamLibrary.parseManifest(acf, steamapps: root))
        #expect(game.requiredLauncher == .ea)

        let plainDir = root.appendingPathComponent("common/Plain Game")
        try FileManager.default.createDirectory(at: plainDir, withIntermediateDirectories: true)
        let plainACF = #"""
        "AppState"
        {
            "appid" "12345"
            "name" "Plain Game"
            "StateFlags" "4"
            "installdir" "Plain Game"
        }
        """#
        let plain = try #require(SteamLibrary.parseManifest(plainACF, steamapps: root))
        #expect(plain.requiredLauncher == nil)
        #expect(KnownIssues.note(for: plain) == nil)
    }

    @Test func detectsSteamEAGameFromEAStoreIni() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        try "[General]\r\nStoreName=Steam\r\nManagementMode=ReadOnly\r\n"
            .write(to: root.appendingPathComponent("EAStore.ini"), atomically: true, encoding: .utf8)
        #expect(SteamLibrary.requiresEAApp(installPath: root))
    }

    @Test func needsEAAppInstallTracksPresenceAndBundledInstaller() throws {
        let home = try tempDir()
        defer { try? FileManager.default.removeItem(at: home) }
        let steam = SteamProvider(paths: Paths(home: home))
        let gameDir = home.appendingPathComponent("Games/Jedi Survivor")
        let installerDir = gameDir.appendingPathComponent("Origin/redist/internal")
        try FileManager.default.createDirectory(at: installerDir, withIntermediateDirectories: true)
        let bundled = installerDir.appendingPathComponent("EAappInstaller.exe")
        try Data().write(to: bundled)

        // Works even when cached Game.requiredLauncher is nil (before library rescan).
        let cachedGame = Game(store: .steam, storeID: "1774580", title: "Jedi Survivor",
                              isInstalled: true, installPath: gameDir)
        #expect(steam.requiresEAApp(for: cachedGame))
        #expect(steam.needsEAAppInstall(for: cachedGame))
        #expect(steam.eaAppInstaller(for: cachedGame) == bundled)

        // Plain Steam game doesn't trigger EA app setup.
        let plain = Game(store: .steam, storeID: "292030", title: "The Witcher 3", isInstalled: true)
        #expect(!steam.requiresEAApp(for: plain))
        #expect(!steam.needsEAAppInstall(for: plain))
        #expect(steam.eaAppInstaller(for: plain) == nil)

        // Once EA Desktop is installed in its versioned folder inside the steam bottle, no install is needed.
        let eaExe = steam.bottle.driveC.appendingPathComponent(
            "Program Files/Electronic Arts/EA Desktop/13.827.2.6342-1/EA Desktop/EADesktop.exe")
        try FileManager.default.createDirectory(at: eaExe.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: eaExe)
        #expect(steam.hasEAApp)
        #expect(steam.eaAppExecutable == eaExe)
        #expect(!steam.needsEAAppInstall(for: cachedGame))
    }
}
