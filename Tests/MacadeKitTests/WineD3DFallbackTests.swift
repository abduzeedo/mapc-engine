import Foundation
import Testing
@testable import MacadeKit

/// A minimal PE-looking file: "MZ", padding, then the 16 bytes at 0x40 Wine uses to mark builtins.
private func dll(marker: String = "Wine builtin DLL", body: String = "wine d3d") -> Data {
    var d = Data("MZ".utf8) + Data(count: 0x3E)
    d += Data(marker.utf8.prefix(16)) + Data(count: 16 - min(16, marker.utf8.count))
    d += Data(body.utf8) + Data(count: 32)
    return d
}

@Suite struct WineD3DFallbackTests {
    @Test func recognisesWineBuildsOnly() {
        #expect(WineD3DFallback.isWineBuild(dll()))
        #expect(!WineD3DFallback.isWineBuild(dll(body: "/Sources/D3DMetalDLLsBase/d3d11.c")))  // Apple's, same marker
        #expect(!WineD3DFallback.isWineBuild(dll(marker: "")))                                  // already native
    }

    @Test func nativeCopyClearsOnlyTheMarker() {
        let original = dll()
        let native = WineD3DFallback.nativeCopy(of: original)
        #expect(native.count == original.count)
        #expect(native[0x40..<0x50].allSatisfy { $0 == 0 })
        #expect(native[..<0x40] == original[..<0x40])
        #expect(native[0x50...] == original[0x50...])
        #expect(!WineD3DFallback.isWineBuild(native))
    }

    @Test func stashKeepsWineOriginalsOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macade-stash-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let windows = dir.appendingPathComponent("wine/lib/wine/x86_64-windows")
        try FileManager.default.createDirectory(at: windows, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("wine/bin"), withIntermediateDirectories: true)
        try #"{"version":"2.0.0","wineVersion":"11","backends":["d3dMetal"],"minMacOS":"14.0"}"#
            .write(to: dir.appendingPathComponent("ENGINE.json"), atomically: true, encoding: .utf8)
        for m in ["d3d10", "d3d11", "dxgi"] { try dll(body: "wine \(m)").write(to: windows.appendingPathComponent("\(m).dll")) }
        let engine = try #require(Engine(directory: dir))

        try WineD3DFallback.stashOriginals(of: engine)
        let stash = WineD3DFallback.stash(in: engine)
        #expect(FileManager.default.contents(atPath: stash.appendingPathComponent("d3d11.dll").path) == dll(body: "wine d3d11"))

        // After D3DMetal is linked, a second call must not replace the saved originals.
        try dll(body: "D3DMetalDLLsBase").write(to: windows.appendingPathComponent("d3d11.dll"))
        try FileManager.default.removeItem(at: stash.appendingPathComponent("dxgi.dll"))
        try dll(body: "D3DMetalDLLsBase").write(to: windows.appendingPathComponent("dxgi.dll"))
        try WineD3DFallback.stashOriginals(of: engine)
        #expect(FileManager.default.contents(atPath: stash.appendingPathComponent("d3d11.dll").path) == dll(body: "wine d3d11"))
        #expect(!FileManager.default.fileExists(atPath: stash.appendingPathComponent("dxgi.dll").path))
    }

    /// A DXVK engine with Wine's d3d10/d3d11/dxgi as builtins, and an empty System32.
    private func restoreFixture() throws -> (dir: URL, engine: Engine, system32: URL) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("macade-restore-\(UUID().uuidString)")
        let windows = dir.appendingPathComponent("engine/wine/lib/wine/x86_64-windows")
        let system32 = dir.appendingPathComponent("bottle/drive_c/windows/system32")
        for folder in [windows, system32, dir.appendingPathComponent("engine/wine/bin")] {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try #"{"version":"1.0.1","wineVersion":"11.18","backends":["dxvk"],"minMacOS":"14.0"}"#
            .write(to: dir.appendingPathComponent("engine/ENGINE.json"), atomically: true, encoding: .utf8)
        for m in WineD3DFallback.modules { try dll(body: "engine \(m)").write(to: windows.appendingPathComponent("\(m).dll")) }
        return (dir, try #require(Engine(directory: dir.appendingPathComponent("engine"))), system32)
    }

    @Test func leavingD3DMetalPutsTheEnginesDLLsBack() throws {
        let (dir, engine, system32) = try restoreFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        for m in WineD3DFallback.modules {
            try WineD3DFallback.nativeCopy(of: dll(body: "2.x wine \(m)")).write(to: system32.appendingPathComponent("\(m).dll"))
        }
        WineD3DFallback.restoreBuiltins(in: system32, engine: engine, replacingFallback: true)
        for m in WineD3DFallback.modules {
            #expect(FileManager.default.contents(atPath: system32.appendingPathComponent("\(m).dll").path) == dll(body: "engine \(m)"))
        }
    }

    @Test func bottlesMissingTheDLLsGetThemBack() throws {
        let (dir, engine, system32) = try restoreFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        // What earlier versions left: d3d10 and d3d11 deleted, and a dxgi that isn't the fallback's.
        let other = dll(body: "D3DMetalDLLsBase dxgi")
        try other.write(to: system32.appendingPathComponent("dxgi.dll"))
        WineD3DFallback.restoreBuiltins(in: system32, engine: engine, replacingFallback: false)
        #expect(FileManager.default.contents(atPath: system32.appendingPathComponent("d3d11.dll").path) == dll(body: "engine d3d11"))
        #expect(FileManager.default.contents(atPath: system32.appendingPathComponent("d3d10.dll").path) == dll(body: "engine d3d10"))
        #expect(FileManager.default.contents(atPath: system32.appendingPathComponent("dxgi.dll").path) == other)
    }

    @Test func restoreLeavesOtherFilesAlone() throws {
        let (dir, engine, system32) = try restoreFixture()
        defer { try? FileManager.default.removeItem(at: dir) }
        let apple = dll(body: "D3DMetalDLLsBase d3d11")                                     // not ours
        let dxmt = WineD3DFallback.nativeCopy(of: dll(body: "dxmt dxgi"))                  // NativeBackendDLLs' copy
        try apple.write(to: system32.appendingPathComponent("d3d11.dll"))
        try dxmt.write(to: system32.appendingPathComponent("dxgi.dll"))
        try JSONEncoder().encode(["dxgi": NativeBackendDLLs.sha256(dxmt)])
            .write(to: system32.appendingPathComponent(NativeBackendDLLs.record))
        WineD3DFallback.restoreBuiltins(in: system32, engine: engine, replacingFallback: true)
        #expect(FileManager.default.contents(atPath: system32.appendingPathComponent("d3d11.dll").path) == apple)
        #expect(FileManager.default.contents(atPath: system32.appendingPathComponent("dxgi.dll").path) == dxmt)
        #expect(FileManager.default.contents(atPath: system32.appendingPathComponent("d3d10.dll").path) == dll(body: "engine d3d10"))
    }

    @Test func noDXVKOverridesOnAnEngineWithoutDXVK() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("macade-eng-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try #"{"version":"2.0.0","wineVersion":"11","backends":["d3dMetal"],"minMacOS":"14.0"}"#
            .write(to: dir.appendingPathComponent("ENGINE.json"), atomically: true, encoding: .utf8)
        let engine = try #require(Engine(directory: dir))
        let bottle = Bottle(kind: .steam, paths: Paths(home: URL(fileURLWithPath: "/tmp/m")))
        let env = WineRunner.environment(bottle: bottle, profile: LaunchProfile(), engine: engine, base: [:])
        #expect(env["WINEDLLOVERRIDES"] == "mscoree,mshtml=;winemenubuilder.exe=d;msvcp140,msvcp140_1,msvcp140_2,msvcp140_atomic_wait,vcruntime140,vcruntime140_1,concrt140,vcomp140=n,b")
    }

    /// Warframe's own `Launcher.exe` must not get the Rockstar launcher's Wine Direct3D (2026-12-19 report).
    @Test func warframeKeepsItsLauncherOnD3DMetal() throws {
        #expect(WineD3DFallback.sharesLauncherName(Game(store: .steam, storeID: "230410", title: "Warframe", isInstalled: true)))
        #expect(!WineD3DFallback.sharesLauncherName(Game(store: .steam, storeID: "1174180", title: "Red Dead Redemption 2", isInstalled: true)))

        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("macade-warframe-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir.appendingPathComponent("Tools"), withIntermediateDirectories: true)
        try Data().write(to: dir.appendingPathComponent("Tools/Launcher.exe"))
        let epic = Game(store: .epic, storeID: "unknown", title: "Warframe", isInstalled: true, installPath: dir)
        #expect(!WineD3DFallback.sharesLauncherName(epic))   // a Launcher.exe alone isn't Warframe
        try Data().write(to: dir.appendingPathComponent("Warframe.x64.exe"))
        #expect(WineD3DFallback.sharesLauncherName(epic))
    }

    /// A bottle whose marker said r3 but whose registry had lost `nvapi64` (GTA V Enhanced, 2026-12-31): the
    /// launcher crashed on D3DMetal's nvapi64 after "Retrieving apps and packages list". Only that value is rewritten.
    @Test func rewritesOnlyMissingOverrides() {
        let userReg = #"""
        WINE REGISTRY Version 2

        [Software\\Wine\\AppDefaults\\Launcher.exe\\DllOverrides] 1798000000
        #time=1db5b7e3c0a1f20
        "d3d10"="native,builtin"
        "d3d10_1"="native,builtin"
        "d3d10core"="native,builtin"
        "d3d11"="native,builtin"
        "d3d12"=""
        "d3d12core"=""
        "dxgi"="native,builtin"
        "nvapi"=""

        [Software\\Wine\\Mac Driver] 1798000000
        "nvapi64"=""
        """#
        let current = MacDriver.parse(userReg: userReg, section: WineD3DFallback.userRegSection("Launcher.exe"))
        #expect(current.count == 8)
        #expect(WineD3DFallback.missingOverrides(in: current) == ["nvapi64": ""])
    }

    @Test func overridesFromRegQuery() {
        let output = """
        HKEY_CURRENT_USER\\Software\\Wine\\AppDefaults\\Launcher.exe\\DllOverrides
            d3d10    REG_SZ    native,builtin
            D3D11    REG_SZ    native,builtin
            dxgi    REG_SZ    builtin
            d3d12    REG_SZ    
            nvapi64    REG_SZ    

        """
        let missing = WineD3DFallback.missingOverrides(in: MacDriver.parse(regQuery: output))
        #expect(missing["d3d10"] == nil && missing["d3d11"] == nil && missing["d3d12"] == nil && missing["nvapi64"] == nil)
        #expect(missing["dxgi"] == "native,builtin")   // wrong order is rewritten
        #expect(Set(missing.keys) == ["dxgi", "d3d10_1", "d3d10core", "d3d12core", "nvapi"])
    }

    @Test func unreadableRegistryWritesEverything() {
        #expect(WineD3DFallback.missingOverrides(in: nil) == WineD3DFallback.overrideValues)
        #expect(WineD3DFallback.overrideValues["nvapi64"] == "")
        #expect(WineD3DFallback.overrideValues.count == 9)
        #expect(WineD3DFallback.userRegSection("Launcher.exe") == #"[Software\\Wine\\AppDefaults\\Launcher.exe\\DllOverrides]"#)
    }
}
