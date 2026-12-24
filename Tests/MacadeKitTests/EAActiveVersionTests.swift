import Foundation
import Testing
@testable import MacadeKit

/// MaPC starts the EA app version that `EA Desktop\EA Desktop` links to, not a newer one the EA app has downloaded
/// but not switched to yet (its background service runs the linked version; see `LauncherStore.eaExecutable`).
@Suite struct EAActiveVersionTests {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("mapc-ea-\(UUID().uuidString)")

    func bottle() -> Bottle { Bottle(kind: .ea, paths: Paths(home: root, environmentsFolder: nil)) }
    var eaRoot: URL { bottle().driveC.appendingPathComponent("Program Files/Electronic Arts/EA Desktop") }

    func addVersion(_ v: String) throws {
        let dir = eaRoot.appendingPathComponent("\(v)/EA Desktop")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: dir.appendingPathComponent("EADesktop.exe"))
    }

    /// Wine's reparse data for a relative symbolic link, as found in a real environment (2026-12-24).
    static func symlinkData(_ target: String) -> Data {
        let name = Array(target.utf16).flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
        var d: [UInt8] = [0x0C, 0x00, 0x00, 0xA0]              // IO_REPARSE_TAG_SYMLINK
        d += le16(12 + 2 * name.count) + [0, 0]                 // data length, reserved
        d += le16(0) + le16(name.count)                         // substitute name
        d += le16(name.count + 2) + le16(name.count)            // print name
        d += [1, 0, 0, 0]                                       // SYMLINK_FLAG_RELATIVE
        d += name + [0, 0] + name
        return Data(d)
    }

    func link(to target: String) throws {
        let folder = eaRoot.appendingPathComponent("EA Desktop?")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = Self.symlinkData(target)
        let result = data.withUnsafeBytes { setxattr(folder.path, "user.WINEREPARSE", $0.baseAddress, data.count, 0, 0) }
        #expect(result == 0)
    }

    @Test func readsTheLinkTarget() {
        #expect(LauncherStore.reparseTarget(Self.symlinkData(#"13.827.2.6342-1794864401\EA Desktop"#))
                == #"13.827.2.6342-1794864401\EA Desktop"#)
        #expect(LauncherStore.reparseTarget(Data([1, 2, 3])) == nil)
    }

    @Test func startsTheLinkedVersionWhileAnUpdateWaits() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try addVersion("13.827.2.6342-1794864401")
        try addVersion("13.847.2.6362-1798047568")
        try link(to: #"13.827.2.6342-1794864401\EA Desktop"#)
        #expect(LauncherStore.eaExecutable(in: bottle()).path.contains("/13.827.2.6342-1794864401/EA Desktop/EADesktop.exe"))
    }

    @Test func newestVersionWithoutALink() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try addVersion("13.827.2.6342-1794864401")
        try addVersion("13.847.2.6362-1798047568")
        #expect(LauncherStore.eaExecutable(in: bottle()).path.contains("/13.847.2.6362-1798047568/"))
    }

    @Test func newestVersionWhenTheLinkedFolderIsGone() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        try addVersion("13.847.2.6362-1798047568")
        try link(to: #"13.827.2.6342-1794864401\EA Desktop"#)
        #expect(LauncherStore.eaExecutable(in: bottle()).path.contains("/13.847.2.6362-1798047568/"))
    }
}
