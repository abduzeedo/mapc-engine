import Foundation

/// Moves a Steam game into a Steam library folder of its own inside `YourGames` (`YourGames/Steam`), the way Steam
/// itself does when you press "Move install folder": the game's files, its `appmanifest`, Steam's list of library
/// folders, and the paths the game wrote in the bottle's registry (Rockstar's RDR2 does).
///
/// Steam must not be running: it rewrites `libraryfolders.vdf` and the registry when it quits.
public struct SteamRelocation: Sendable {
    public let bottle: Bottle
    public init(bottle: Bottle) { self.bottle = bottle }

    /// Where the Steam library folder is, inside `yourGames`.
    public static func libraryFolder(in yourGames: URL) -> URL {
        yourGames.appendingPathComponent("Steam", isDirectory: true)
    }

    /// The path as Wine sees it. `Z:` is the Mac's root, wherever the folder is.
    static func zPath(_ url: URL) -> String {
        "Z:\\" + EnvironmentMover.canonical(url).pathComponents.dropFirst().joined(separator: "\\")
    }

    /// Every spelling of `url` this bottle might have stored: through `C:`, through each lettered drive, and through `Z:`.
    func windowsPaths(of url: URL) -> [String] {
        let target = EnvironmentMover.canonical(url).path
        var spellings = [Self.zPath(url)]
        var roots: [(drive: String, root: URL)] = [("C:", bottle.driveC)]
        let devices = bottle.url.appendingPathComponent("dosdevices")
        for name in (try? FileManager.default.contentsOfDirectory(atPath: devices.path)) ?? [] where name.count == 2 && name.hasSuffix(":") {
            let link = devices.appendingPathComponent(name)
            if let dest = try? FileManager.default.destinationOfSymbolicLink(atPath: link.path) {
                roots.append((name.uppercased(), URL(fileURLWithPath: dest, relativeTo: devices).standardizedFileURL))
            }
        }
        for (drive, root) in roots {
            let base = EnvironmentMover.canonical(root).path
            guard target == base || target.hasPrefix(base == "/" ? "/" : base + "/") else { continue }
            let rest = target.dropFirst(base.count).split(separator: "/").map(String.init)
            spellings.append(drive + "\\" + rest.joined(separator: "\\"))
        }
        return Array(Set(spellings))
    }

    // MARK: Planning

    /// Why this game can't be moved right now, or nil. Steam moves only games that are fully installed.
    public static func blocker(for game: Game) -> String? {
        guard let folder = game.installPath else { return "Its folder isn't known." }
        let steamapps = folder.deletingLastPathComponent().deletingLastPathComponent()
        guard folder.deletingLastPathComponent().lastPathComponent.lowercased() == "common",
              steamapps.lastPathComponent.lowercased() == "steamapps" else { return "It isn't in a Steam library folder." }
        let manifest = steamapps.appendingPathComponent("appmanifest_\(game.storeID).acf")
        guard let text = try? String(contentsOf: manifest, encoding: .utf8), let root = try? VDFParser.parse(text),
              let flags = root.value(at: "AppState", "StateFlags")?.string else { return "Steam's record of it is missing." }
        return flags == "4" ? nil : "Steam is installing or updating it. Let Steam finish first."
    }

    // MARK: Relocating

    /// Points Steam at the game that now sits at `new`. `old` is where it was; both are `…/steamapps/common/<folder>`.
    /// Moves the game's other Steam files with it. Throws without leaving anything half-done.
    public func relocate(appID: String, from old: URL, to new: URL) throws {
        let fm = FileManager.default
        let oldSteamapps = old.deletingLastPathComponent().deletingLastPathComponent()
        let newSteamapps = new.deletingLastPathComponent().deletingLastPathComponent()
        let library = newSteamapps.deletingLastPathComponent()
        let mainVDF = bottle.steamDirectory.appendingPathComponent("steamapps/libraryfolders.vdf")

        // Work out every change first, so nothing is touched when something can't be read.
        let oldVDF = try String(contentsOf: mainVDF, encoding: .utf8)
        let manifestText = try String(contentsOf: oldSteamapps.appendingPathComponent("appmanifest_\(appID).acf"), encoding: .utf8)
        let manifestSize = (try? VDFParser.parse(manifestText))?.value(at: "AppState", "SizeOnDisk")?.string
        let contentID = Self.existingContentID(in: newSteamapps) ?? String(UInt64.random(in: 1..<(1 << 62)))
        let newVDF = try Self.libraryFolders(oldVDF, moving: appID, size: manifestSize, toLibrary: Self.zPath(library), contentID: contentID)

        let from = windowsPaths(of: old), to = Self.zPath(new)
        var registry: [(url: URL, old: String, new: String)] = []
        for name in ["system.reg", "user.reg"] {
            let url = bottle.url.appendingPathComponent(name)
            guard fm.fileExists(atPath: url.path) else { continue }
            guard let text = try? String(contentsOf: url, encoding: .utf8) else {
                throw GamesMoveError.copyFailed("the bottle's registry (\(name)) isn't readable text")
            }
            let rewritten = Self.rewriting(registry: text, from: from, to: to)
            if rewritten != text { registry.append((url, text, rewritten)) }
        }

        var undo: [() -> Void] = [], commit: [() -> Void] = []
        func rollback() { for step in undo.reversed() { step() } }
        do {
            // The library folder, with the marker file Steam puts in every one.
            try fm.createDirectory(at: newSteamapps.appendingPathComponent("common"), withIntermediateDirectories: true)
            let marker = newSteamapps.appendingPathComponent("libraryfolder.vdf")
            if !fm.fileExists(atPath: marker.path) {
                let body = "\"libraryfolder\"\n{\n\t\"contentid\"\t\t\"\(contentID)\"\n\t\"label\"\t\t\"\"\n}\n"
                try body.write(to: marker, atomically: true, encoding: .utf8)
                undo.append { try? fm.removeItem(at: marker) }
            }

            // The game's own Steam files.
            for relative in ["appmanifest_\(appID).acf", "shadercache/\(appID)", "workshop/appworkshop_\(appID).acf", "workshop/content/\(appID)"] {
                let source = oldSteamapps.appendingPathComponent(relative), target = newSteamapps.appendingPathComponent(relative)
                guard fm.fileExists(atPath: source.path), !fm.fileExists(atPath: target.path) else { continue }
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let (undoStep, commitStep) = try Self.transfer(source, to: target)
                undo.append(undoStep); commit.append(commitStep)
            }

            // Steam's list of library folders, and the paths in the registry. Backed up once, beside the originals.
            try Self.backUpOnce(mainVDF)
            try newVDF.write(to: mainVDF, atomically: true, encoding: .utf8)
            undo.append { try? oldVDF.write(to: mainVDF, atomically: true, encoding: .utf8) }
            for file in registry {
                try Self.backUpOnce(file.url)
                try file.new.write(to: file.url, atomically: true, encoding: .utf8)
                undo.append { try? file.old.write(to: file.url, atomically: true, encoding: .utf8) }
            }
        } catch {
            rollback()
            throw error
        }
        for step in commit { step() }                     // the originals are deleted only now that everything is in place
    }

    // MARK: Pieces

    static func existingContentID(in steamapps: URL) -> String? {
        guard let text = try? String(contentsOf: steamapps.appendingPathComponent("libraryfolder.vdf"), encoding: .utf8) else { return nil }
        return (try? VDFParser.parse(text))?.value(at: "libraryfolder", "contentid")?.string
    }

    /// `libraryfolders.vdf` with `appID` listed under the library at `path` (added when it isn't there yet), and no
    /// longer under the one that had it. Everything else is kept.
    static func libraryFolders(_ text: String, moving appID: String, size: String?, toLibrary path: String, contentID: String) throws -> String {
        guard let top = try VDFParser.parse(text).entries,
              let index = top.firstIndex(where: { $0.key.caseInsensitiveCompare("libraryfolders") == .orderedSame }),
              var libraries = top[index].value.entries else { throw GamesMoveError.copyFailed("Steam's list of library folders isn't readable") }

        var recorded = size
        for i in libraries.indices {
            guard var fields = libraries[i].value.entries,
                  let a = fields.firstIndex(where: { $0.key.lowercased() == "apps" }), var apps = fields[a].value.entries,
                  let hit = apps.firstIndex(where: { $0.key == appID }) else { continue }
            if let value = apps[hit].value.string { recorded = value }
            apps.remove(at: hit)
            fields[a] = (fields[a].key, .object(apps))
            libraries[i] = (libraries[i].key, .object(fields))
        }

        if let i = libraries.firstIndex(where: { $0.value["path"]?.string?.caseInsensitiveCompare(path) == .orderedSame }),
           var fields = libraries[i].value.entries {
            if let a = fields.firstIndex(where: { $0.key.lowercased() == "apps" }), var apps = fields[a].value.entries {
                apps.append((appID, .string(recorded ?? "0")))
                fields[a] = (fields[a].key, .object(apps))
            } else {
                fields.append(("apps", .object([(appID, .string(recorded ?? "0"))])))
            }
            libraries[i] = (libraries[i].key, .object(fields))
        } else {
            let key = String((libraries.compactMap { Int($0.key) }.max() ?? -1) + 1)
            libraries.append((key, .object([
                ("path", .string(path)), ("label", .string("")), ("contentid", .string(contentID)), ("totalsize", .string("0")),
                ("apps", .object([(appID, .string(recorded ?? "0"))])),
            ])))
        }
        var out = top
        out[index] = (top[index].key, .object(libraries))
        return VDFWriter.serialize(.object(out))
    }

    /// The registry text with each of `from` (a game folder, in any spelling, with any capitalisation) replaced by `to`.
    /// Only whole folder names match: "Game" doesn't match "Game 2". Wine stores each backslash doubled.
    static func rewriting(registry text: String, from: [String], to: String) -> String {
        func doubled(_ s: String) -> String { s.replacingOccurrences(of: "\\", with: "\\\\") }
        var result = text
        for spelling in from.sorted(by: { $0.count > $1.count }) {
            let pattern = NSRegularExpression.escapedPattern(for: doubled(spelling)) + #"(?=\\\\|"|;|\s|$)"#
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines]) else { continue }
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range,
                                                    withTemplate: NSRegularExpression.escapedTemplate(for: doubled(to)))
        }
        return result
    }

    /// Moves a file or folder: a rename on the same drive; otherwise a checked copy, with the original deleted at `commit`.
    private static func transfer(_ source: URL, to target: URL) throws -> (undo: () -> Void, commit: () -> Void) {
        let fm = FileManager.default
        let a = (try? source.resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        let b = (try? target.deletingLastPathComponent().resourceValues(forKeys: [.volumeIdentifierKey]))?.volumeIdentifier as? NSObject
        if let a, let b, a == b {
            try fm.moveItem(at: source, to: target)
            return ({ try? fm.moveItem(at: target, to: source) }, {})
        }
        let r = try ProcessRunnerSync.run("/usr/bin/ditto", [source.path, target.path])
        guard r else { throw GamesMoveError.copyFailed("couldn't copy \(source.lastPathComponent)") }
        try GamesMover.verify(copy: target, of: source)
        return ({ try? fm.removeItem(at: target) }, { try? fm.removeItem(at: source) })
    }

    private static func backUpOnce(_ file: URL) throws {
        let fm = FileManager.default
        let backup = file.deletingLastPathComponent().appendingPathComponent(file.lastPathComponent + ".mapc-backup-yourgames")
        if fm.fileExists(atPath: file.path), !fm.fileExists(atPath: backup.path) { try fm.copyItem(at: file, to: backup) }
    }
}

/// A blocking `Process` run, for the few small copies that happen inside a synchronous step.
enum ProcessRunnerSync {
    static func run(_ executable: String, _ arguments: [String]) throws -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = arguments
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
}
