import Foundation
import Testing
@testable import MacadeKit

@Suite struct DirectXPickerTests {
    let control = Game(store: .epic, storeID: "Calluna", title: "Control", isInstalled: true)
    let other = Game(store: .epic, storeID: "Heather", title: "Red Dead Redemption 2", isInstalled: true)

    @Test func controlSkipsRemedysPicker() {
        #expect(DirectXPicker.legendaryArguments(for: control, backend: .d3dMetal, userArguments: []) == ["--override-exe", "Control_DX12.exe"])
        #expect(DirectXPicker.legendaryArguments(for: control, backend: .dxmt, userArguments: []) == ["--override-exe", "Control_DX11.exe"])
        #expect(DirectXPicker.legendaryArguments(for: control, backend: .dxvk, userArguments: ["-windowed"]) == ["--override-exe", "Control_DX11.exe"])
    }

    @Test func leftAloneWhenUserPicksOrOtherGame() {
        #expect(DirectXPicker.legendaryArguments(for: control, backend: .d3dMetal, userArguments: ["--override-exe", "Control.exe"]).isEmpty)
        #expect(DirectXPicker.legendaryArguments(for: other, backend: .d3dMetal, userArguments: []).isEmpty)
    }

    @Test func onlyWhenTheProgramIsThere() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var game = control
        game.installPath = dir
        #expect(DirectXPicker.legendaryArguments(for: game, backend: .d3dMetal, userArguments: []).isEmpty)
        FileManager.default.createFile(atPath: dir.appendingPathComponent("Control_DX12.exe").path, contents: Data())
        #expect(DirectXPicker.legendaryArguments(for: game, backend: .d3dMetal, userArguments: []) == ["--override-exe", "Control_DX12.exe"])
    }

    @Test func automaticPutsControlOnD3DMetal() {
        #expect(GraphicsBackend.auto.resolved(d3dMetalAvailable: true, gameID: control.id) == .d3dMetal)
        #expect(GraphicsBackend.auto.resolved(d3dMetalAvailable: false, gameID: control.id) == .dxvk)
    }
}
