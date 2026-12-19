import Foundation
import Testing
@testable import MacadeKit

@Suite struct MediaFoundationVideoTests {
    let fm = FileManager.default

    /// An Unreal Engine install: a bootstrap exe at the top and the shipping exe under `<Project>/Binaries/Win64`.
    func install() throws -> URL {
        let root = fm.temporaryDirectory.appendingPathComponent("mapc-mfvideo-\(UUID().uuidString)")
        let bin = root.appendingPathComponent("Goddess/Binaries/Win64")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data().write(to: root.appendingPathComponent("Goddess.exe"))
        try Data().write(to: bin.appendingPathComponent("Goddess-Win64-Shipping.exe"))
        try Data().write(to: bin.appendingPathComponent("Goddess-Win64-Shipping.pdb"))
        try fm.createDirectory(at: root.appendingPathComponent("Engine/Binaries/ThirdParty"), withIntermediateDirectories: true)
        return root
    }

    @Test func findsTheBootstrapAndShippingPrograms() throws {
        let root = try install()
        defer { try? fm.removeItem(at: root) }
        #expect(MediaFoundationVideo.programs(in: root) == ["Goddess-Win64-Shipping.exe", "Goddess.exe"])
    }

    @Test func turnsD3DAwareDecodingOffPerProgramForListedGames() throws {
        let root = try install()
        defer { try? fm.removeItem(at: root) }
        let game = Game(store: .steam, storeID: "4150720", title: "PUKEY GODDESS SHOT TRICK", isInstalled: true, installPath: root)
        #expect(MediaFoundationVideo.commands(for: game) == [
            ["reg", "add", #"HKCU\Software\Wine\AppDefaults\Goddess-Win64-Shipping.exe\MediaFoundation"#,
             "/v", "D3DAwareDecoders", "/t", "REG_DWORD", "/d", "0", "/f"],
            ["reg", "add", #"HKCU\Software\Wine\AppDefaults\Goddess.exe\MediaFoundation"#,
             "/v", "D3DAwareDecoders", "/t", "REG_DWORD", "/d", "0", "/f"],
        ])
    }

    @Test func leavesOtherGamesAlone() throws {
        let root = try install()
        defer { try? fm.removeItem(at: root) }
        let game = Game(store: .steam, storeID: "1259420", title: "Days Gone", isInstalled: true, installPath: root)
        #expect(MediaFoundationVideo.commands(for: game).isEmpty)
    }
}
