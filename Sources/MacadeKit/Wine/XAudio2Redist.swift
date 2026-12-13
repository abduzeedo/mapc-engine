import Foundation

/// Games whose own copy of Microsoft's XAudio2 redistributable (`xaudio2_9redist.dll`) leaves speech silent under
/// Wine get Wine's `xaudio2_9` in its place.
///
/// The Witcher 3 (5.x, Wwise 2023 with Opus-encoded speech) imports `XAudio2_9Redist.dll` and loads the copy in
/// `bin/x64_dx12`. With it, music and effects play but no dialogue or narration does, on engines 1.0.1 and 2.0.2
/// (two reports, MaPC 1.1.41, 2026-12-12). Wine has no builtin by that name, so a DLL override can't reach it;
/// putting the engine's `xaudio2_9.dll` there under that name brought the voices back (tested on the owner's Mac).
///
/// `apply` runs before every launch. The game's file is kept beside it as `<name>.mapc-orig`, and a game update or
/// "Verify integrity" that puts Microsoft's file back is handled on the next launch. `restore` undoes it.
public enum XAudio2Redist {
    static let dllName = "xaudio2_9redist.dll"
    static let backupSuffix = ".mapc-orig"
    /// The game's program, relative to its install folder, next to the redistributable that has to be replaced.
    static let programs = ["bin/x64_dx12/witcher3.exe", "bin/x64/witcher3.exe"]

    /// The folders of `installPath` that hold an affected program and its `xaudio2_9redist.dll`.
    static func folders(in installPath: URL) -> [URL] {
        let fm = FileManager.default
        return programs.compactMap { relative in
            let exe = installPath.appendingPathComponent(relative)
            let folder = Self.folder(of: relative, in: installPath)
            guard fm.fileExists(atPath: exe.path), fm.fileExists(atPath: folder.appendingPathComponent(dllName).path)
            else { return nil }
            return folder
        }
    }

    /// The program's folder, built without a trailing slash so it compares equal to other folder URLs.
    static func folder(of relative: String, in installPath: URL) -> URL {
        installPath.appendingPathComponent((relative as NSString).deletingLastPathComponent, isDirectory: false)
    }

    /// The engine's own 64-bit `xaudio2_9.dll`.
    static func replacement(in engine: Engine) -> URL {
        engine.wineRoot.appendingPathComponent("lib/wine/x86_64-windows/xaudio2_9.dll")
    }

    /// Puts the engine's XAudio2 in place of the game's redistributable when `game` needs it. Returns the folders
    /// changed. Does nothing for other games or when the engine lacks `xaudio2_9.dll`.
    @discardableResult
    public static func apply(to game: Game, engine: Engine) -> [URL] {
        guard let installPath = game.installPath,
              let wine = FileManager.default.contents(atPath: replacement(in: engine).path), !wine.isEmpty else { return [] }
        return folders(in: installPath).filter { (try? replace(in: $0, with: wine)) == true }
    }

    /// True when the file was changed. The game's own file is moved to the backup first; a file that already is the
    /// engine's (same bytes) is left alone, and one from another engine version is replaced without touching the backup.
    static func replace(in folder: URL, with wine: Data) throws -> Bool {
        let fm = FileManager.default
        let dll = folder.appendingPathComponent(dllName)
        let backup = folder.appendingPathComponent(dllName + backupSuffix)
        guard let current = fm.contents(atPath: dll.path) else { return false }
        if current == wine { return false }
        if !isWineBuiltin(current) {
            // Microsoft's file (first time, or put back by an update or a verify): it becomes the backup.
            try? fm.removeItem(at: backup)
            try fm.moveItem(at: dll, to: backup)
        } else {
            try fm.removeItem(at: dll)
        }
        try wine.write(to: dll)
        return true
    }

    /// Puts the game's own file back. Returns the folders restored.
    @discardableResult
    public static func restore(_ game: Game) -> [URL] {
        guard let installPath = game.installPath else { return [] }
        let fm = FileManager.default
        return programs.compactMap { relative -> URL? in
            let folder = Self.folder(of: relative, in: installPath)
            let dll = folder.appendingPathComponent(dllName), backup = folder.appendingPathComponent(dllName + backupSuffix)
            guard fm.fileExists(atPath: backup.path) else { return nil }
            try? fm.removeItem(at: dll)
            return (try? fm.moveItem(at: backup, to: dll)) != nil ? folder : nil
        }
    }

    /// Wine marks its own PE DLLs with "Wine builtin DLL" right after the DOS header.
    static func isWineBuiltin(_ dll: Data) -> Bool {
        dll.count > 0x50 && dll[dll.startIndex + 0x40..<dll.startIndex + 0x50].elementsEqual(NativeBackendDLLs.builtinMarker)
    }
}
