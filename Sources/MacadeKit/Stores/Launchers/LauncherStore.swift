import Foundation

/// A store whose own Windows launcher runs inside its environment, like Steam: Ubisoft Connect and
/// the EA app. Macade downloads the official installer from the store, installs the launcher, finds
/// the games it installed, and starts them through it (the launchers handle accounts and DRM).
public struct LauncherStore: StoreProvider, Sendable {
    public let kind: StoreKind
    public let paths: Paths
    let runner: WineRunner

    public init(kind: StoreKind, paths: Paths) {
        precondition(kind == .ubisoft || kind == .ea, "LauncherStore is for Ubisoft and EA")
        self.kind = kind
        self.paths = paths
        self.runner = WineRunner(paths: paths)
    }

    public var bottle: Bottle { Bottle(kind: kind.bottleKind, paths: paths) }

    /// Official installers, downloaded over HTTPS from each publisher's CDN at setup time.
    public var installerURL: URL {
        switch kind {
        case .ubisoft: URL(string: "https://static3.cdn.ubi.com/orbit/launcher_installer/UbisoftConnectInstaller.exe")!
        default: URL(string: "https://origin-a.akamaihd.net/EA-Desktop-Client-Download/installer-releases/EAappInstaller.exe")!
        }
    }

    /// Ubisoft's installer runs silently; EA's shows its own setup window, so the user can follow it. EA's would
    /// then open the EA app itself, without `launcherArguments` and `launcherEnvironment`, and the app lets one
    /// copy run: Open would only bring up that broken window. `EAX_LAUNCH_CLIENT` is the installer's own switch.
    var installerArguments: [String] { kind == .ubisoft ? ["/S"] : ["EAX_LAUNCH_CLIENT=0"] }

    /// The EA app is a Qt Quick window with CEF in child windows (not Qt WebEngine, so the `QTWEBENGINE_*`
    /// variables don't reach it). CEF reads these switches from the app's own command line: it renders in
    /// software, and in-process, since Wine on the Mac doesn't show what CEF's GPU process draws into the app's
    /// window (the page stayed black, though it took clicks). Tested 2026-10-30 on EA app 13.813.
    static let eaLauncherArguments = ["--disable-gpu", "--disable-gpu-compositing", "--in-process-gpu"]

    var launcherArguments: [String] {
        kind == .ea ? Self.eaLauncherArguments : []
    }

    /// Qt Quick draws the EA app's window through Direct3D, which on the Mac is a Metal layer over the whole
    /// window, CEF's child windows included: the window stayed dark blue. Drawn in software, Qt and CEF share
    /// the window. Qt reads the older `QMLSCENE_DEVICE` first: with only `QT_QUICK_BACKEND`, the app still drew
    /// through Direct3D on the D3DMetal engine (2026-10-30). Games the EA app starts inherit both; they only
    /// change Qt Quick programs.
    static let eaLauncherEnvironment = ["QT_QUICK_BACKEND": "software", "QMLSCENE_DEVICE": "softwarecontext"]

    var launcherEnvironment: [String: String] {
        kind == .ea ? Self.eaLauncherEnvironment : [:]
    }

    /// The launcher's own executable inside the environment.
    public var launcherExecutable: URL {
        switch kind {
        case .ubisoft: bottle.driveC.appendingPathComponent("Program Files (x86)/Ubisoft/Ubisoft Game Launcher/UbisoftConnect.exe")
        default: Self.eaExecutable(in: bottle)
        }
    }

    /// The EA app keeps each version in its own folder, `EA Desktop\<version>\EA Desktop\EADesktop.exe`, and
    /// links `EA Desktop\EA Desktop` to the active one. Wine keeps that link as reparse data in the folder's
    /// `user.WINEREPARSE` attribute; on the Mac side it's an empty folder. Start the version the link names: its
    /// background service (EABackgroundService, registered through the link) runs that version. The EA app
    /// downloads an update into a new folder before it switches the link, and EADesktop.exe from that newer
    /// folder can't talk to the older service: it stops the service, which restarts, again and again, and the
    /// window never appears. The EA app showed only a Dock icon (2026-12-24, update 13.827 → 13.847). Started
    /// from the active folder, the EA app opens and switches the link itself. Without a readable link (older
    /// Wine left none), the newest version folder.
    static func eaExecutable(in bottle: Bottle) -> URL {
        let root = bottle.driveC.appendingPathComponent("Program Files/Electronic Arts/EA Desktop")
        let fm = FileManager.default
        func exe(_ folder: String) -> URL { root.appendingPathComponent("\(folder)/EA Desktop/EADesktop.exe") }
        if let active = activeEAVersion(root: root), fm.fileExists(atPath: exe(active).path) { return exe(active) }
        let newest = ((try? fm.contentsOfDirectory(atPath: root.path)) ?? [])
            .filter { fm.fileExists(atPath: exe($0).path) }
            .max { $0.compare($1, options: .numeric) == .orderedAscending }
        return exe(newest ?? "EA Desktop")
    }

    /// The version folder the `EA Desktop\EA Desktop` link points to, from Wine's reparse data, if any.
    static func activeEAVersion(root: URL) -> String? {
        // Wine names the link's folder `EA Desktop?` on the Mac side (2026-12, CrossOver 26 Wine), so match by prefix.
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in names where name.hasPrefix("EA Desktop") {
            let path = root.appendingPathComponent(name).path
            let size = getxattr(path, "user.WINEREPARSE", nil, 0, 0, 0)
            guard size > 0 else { continue }
            var data = Data(count: size)
            let read = data.withUnsafeMutableBytes { getxattr(path, "user.WINEREPARSE", $0.baseAddress, size, 0, 0) }
            guard read == size, let target = reparseTarget(data) else { continue }
            // "13.847.2.6362-1798047568\EA Desktop", relative, or an absolute path ending the same way.
            let parts = target.split(whereSeparator: { $0 == "\\" || $0 == "/" }).map(String.init)
            if parts.count >= 2, parts.last == "EA Desktop" { return parts[parts.count - 2] }
        }
        return nil
    }

    /// The target of a Windows symbolic link or junction, from its REPARSE_DATA_BUFFER.
    static func reparseTarget(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        func u16(_ at: Int) -> Int { at + 1 < bytes.count ? Int(bytes[at]) | Int(bytes[at + 1]) << 8 : 0 }
        guard bytes.count >= 16 else { return nil }
        let tag = UInt32(u16(0)) | UInt32(u16(2)) << 16
        let buffer: Int
        switch tag {
        case 0xA000_000C: buffer = 20   // IO_REPARSE_TAG_SYMLINK: a Flags field comes before the names
        case 0xA000_0003: buffer = 16   // IO_REPARSE_TAG_MOUNT_POINT (junction)
        default: return nil
        }
        // Print name first (what Windows shows), then the substitute name.
        for (offset, length) in [(u16(12), u16(14)), (u16(8), u16(10))] where length > 0 {
            let start = buffer + offset, end = start + length
            guard end <= bytes.count else { continue }
            if let s = String(bytes: bytes[start..<end], encoding: .utf16LittleEndian), !s.isEmpty {
                return s.hasPrefix(#"\??\"#) ? String(s.dropFirst(4)) : s
            }
        }
        return nil
    }

    public var isLauncherInstalled: Bool { FileManager.default.fileExists(atPath: launcherExecutable.path) }

    // MARK: Setup

    /// Creates the environment, downloads the official installer and runs it. Returns when the
    /// installer exits; the launcher may still finish its own first-run update afterwards.
    /// Every step that fails writes why to `Logs/<store>-setup/`, with the installer's exit status and the end of
    /// its output: a 2026-11-16 report of the EA app failing to set up had nothing to read.
    public func installLauncher(engine: Engine) async throws {
        let manager = BottleManager(paths: paths)
        func failed(_ step: String, _ error: Error, output: String = "") -> Error {
            manager.recordSetupFailure(kind.bottleKind, engine: engine, detail: "\(step): \(error.localizedDescription)", output: output)
            return error
        }
        try await manager.ensure(kind.bottleKind, engine: engine)
        // The EA app's installer has a .NET custom action; without Wine Mono it fails with error 1603.
        do { try await WineMono(paths: paths).ensureInstalled(in: bottle, engine: engine) }
        catch { throw failed("installing Wine Mono", error) }
        await prepare(engine: engine)
        let tmp: URL
        do {
            let (file, response) = try await URLSession.shared.download(from: installerURL)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                throw WineRunnerError.launchFailed("couldn't download the \(kind.displayName) installer (HTTP \(status))")
            }
            tmp = file
        } catch { throw failed("downloading the installer", error) }
        let installer = paths.home.appendingPathComponent("\(kind.rawValue)-setup.exe")
        try? FileManager.default.removeItem(at: installer)
        try FileManager.default.moveItem(at: tmp, to: installer)
        defer { try? FileManager.default.removeItem(at: installer) }
        let env = WineRunner.environment(bottle: bottle, profile: LaunchProfile())
        let result: ProcessResult
        do { result = try await ProcessRunner.run(engine.wine, [installer.path] + installerArguments, environment: env) }
        catch { throw failed("starting the installer", error) }
        guard isLauncherInstalled else {
            let error = WineRunnerError.launchFailed("\(kind.displayName) did not install")
            throw failed("installer exited with status \(result.status) and \(launcherExecutable.lastPathComponent) is missing",
                         error, output: result.output)
        }
        // Ubisoft Connect draws only with upc.exe wrapped and SwiftShader's manifest in place (`ChromiumHelperWrapper`).
        ChromiumHelperWrapper.apply(to: bottle, engine: engine)
    }

    // MARK: Library

    public func refresh() async throws -> [Game] {
        switch kind {
        case .ubisoft: Self.ubisoftGames(systemReg: (try? String(contentsOf: bottle.url.appendingPathComponent("system.reg"), encoding: .utf8)) ?? "",
                                         bottle: bottle)
        default: Self.eaGames(in: bottle)
        }
    }

    /// Ubisoft Connect records installs under `HKLM\Software\Wow6432Node\Ubisoft\Launcher\Installs\<id>`, and each
    /// game's name in its uninstall entry, `...\CurrentVersion\Uninstall\Uplay Install <id>` ("DisplayName"). The
    /// folder name is the fallback: it can be shortened or lack the game's symbols, and the full name finds artwork.
    static func ubisoftGames(systemReg: String, bottle: Bottle) -> [Game] {
        let names = ubisoftDisplayNames(systemReg: systemReg)
        var games: [Game] = []
        var currentID: String?
        let header = #"[Software\\Wow6432Node\\Ubisoft\\Launcher\\Installs\\"#
        for raw in systemReg.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("[") {
                currentID = nil
                if line.lowercased().hasPrefix(header.lowercased()) {
                    let rest = line.dropFirst(header.count)
                    let id = rest.prefix { $0 != "]" }
                    if !id.isEmpty, !id.contains("\\") { currentID = String(id) }
                }
            } else if let id = currentID, line.lowercased().hasPrefix(#""installdir"=""#) {
                let value = line.split(separator: "=", maxSplits: 1).last.map(String.init) ?? ""
                let windowsPath = value.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    .replacingOccurrences(of: #"\\"#, with: "/")
                guard let dir = bottle.unixURL(forWindowsPath: windowsPath) else { continue }
                let title = names[id] ?? dir.lastPathComponent
                guard !title.isEmpty, FileManager.default.fileExists(atPath: dir.path) else { continue }
                games.append(Game(store: .ubisoft, storeID: id, title: title, isInstalled: true,
                                  installPath: dir, sizeOnDisk: GOGProvider.folderSize(dir)))
            }
        }
        return games.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Game names by Ubisoft ID, from the uninstall entries Ubisoft Connect writes for each game it installs.
    static func ubisoftDisplayNames(systemReg: String) -> [String: String] {
        var names: [String: String] = [:]
        var currentID: String?
        let header = #"[software\\wow6432node\\microsoft\\windows\\currentversion\\uninstall\\uplay install "#
        let key = #""displayname"=""#
        for raw in systemReg.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            if line.hasPrefix("[") {
                currentID = nil
                guard line.lowercased().hasPrefix(header) else { continue }
                let id = line.dropFirst(header.count).prefix { $0 != "]" }
                if !id.isEmpty, id.allSatisfy(\.isNumber) { currentID = String(id) }
            } else if let id = currentID, line.lowercased().hasPrefix(key), line.hasSuffix("\"") {
                let name = registryString(String(line.dropFirst(key.count).dropLast())).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { names[id] = name }
            }
        }
        return names
    }

    /// A string value as Wine writes it in a `.reg` file: `\\`, `\"`, and `\x2122` for characters outside ASCII.
    static func registryString(_ escaped: String) -> String {
        var out = ""
        var chars = escaped[...]
        while let c = chars.popFirst() {
            guard c == "\\", let next = chars.popFirst() else { out.append(c); continue }
            switch next {
            case "x":
                let hex = chars.prefix { $0.isHexDigit }.prefix(4)
                if let code = UInt32(hex, radix: 16), let scalar = Unicode.Scalar(code) {
                    out.unicodeScalars.append(scalar)
                } else if hex.isEmpty { out.append("x") }
                chars = chars.dropFirst(hex.count)
            case "n": out.append("\n")
            default: out.append(next)
            }
        }
        return out
    }

    /// The EA app installs into `C:\Program Files\EA Games\<Game>`, with `__Installer\installerdata.xml`.
    static func eaGames(in bottle: Bottle) -> [Game] {
        let root = bottle.driveC.appendingPathComponent("Program Files/EA Games")
        let fm = FileManager.default
        return ((try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
            .filter { fm.fileExists(atPath: $0.appendingPathComponent("__Installer").path) }
            .map { dir in
                let xml = (try? String(contentsOf: dir.appendingPathComponent("__Installer/installerdata.xml"), encoding: .utf8)) ?? ""
                let id = eaContentID(installerXML: xml) ?? dir.lastPathComponent
                return Game(store: .ea, storeID: id, title: eaTitle(installerXML: xml) ?? dir.lastPathComponent, isInstalled: true,
                            installPath: dir, sizeOnDisk: GOGProvider.folderSize(dir))
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// The game's name in its installer data, US English first: the folder name is shortened ("Jedi Fallen Order"
    /// for "STAR WARS Jedi - Fallen Order™"), and the full one is what finds the game's artwork on Steam.
    static func eaTitle(installerXML: String) -> String? {
        let pattern = #"<gameTitle\b([^>]*)>([^<]*)</gameTitle>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let text = installerXML as NSString
        let titles: [(attributes: String, title: String)] = regex
            .matches(in: installerXML, range: NSRange(location: 0, length: text.length))
            .map { (text.substring(with: $0.range(at: 1)), text.substring(with: $0.range(at: 2))) }
            .map { ($0.0, $0.1.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
                        .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                        .replacingOccurrences(of: "&amp;", with: "&").trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.1.isEmpty }
        return (titles.first { $0.attributes.contains(#"locale="en_US""#) } ?? titles.first)?.title
    }

    /// First `<contentID>` in the game's installer data, which the EA app accepts in launch links.
    static func eaContentID(installerXML: String) -> String? {
        guard let start = installerXML.range(of: "<contentID>"),
              let end = installerXML.range(of: "</contentID>", range: start.upperBound..<installerXML.endIndex) else { return nil }
        let id = installerXML[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return id.isEmpty ? nil : id
    }

    // MARK: Launching

    /// What the environment needs before the launcher starts: for EA, the roots its game installers are signed under
    /// (`EASigningRoots`). Call it before `launchLauncher` and `play`; it does nothing once they're there.
    public func prepare(engine: Engine) async {
        guard kind == .ea, bottle.exists else { return }
        await EASigningRoots.ensure(in: bottle, engine: engine)
    }

    /// Opens the launcher window.
    @discardableResult
    public func launchLauncher(engine: Engine, profile: LaunchProfile = LaunchProfile(),
                               onExit: (@Sendable (Int32) -> Void)? = nil) throws -> RunningProcess {
        try start([], engine: engine, profile: profile, logID: kind.rawValue, onExit: onExit)
    }

    /// Starts the game. An EA game with a program named in its installer data runs that program directly, with the
    /// game's own profile: it asks the running EA app for its license, which finds the offer itself, and goes on
    /// (2026-10-30, EA app 13.813). The EA app must already be running (`launchLauncher`), or the game starts it
    /// without `launcherArguments`. Launch links are the fallback: this EA app takes only offer IDs in them
    /// ("There are no valid keys in the launchGameRequest" for a content ID), and nothing on disk names the offer.
    @discardableResult
    public func play(_ game: Game, engine: Engine, profile: LaunchProfile,
                     onExit: (@Sendable (Int32) -> Void)? = nil) throws -> RunningProcess {
        if let program = gameProgram(game) {
            return try runner.run(engine: engine, bottle: bottle, executable: program.path, arguments: profile.extraArguments,
                                  workingDirectory: program.deletingLastPathComponent(), profile: profile,
                                  logID: game.id, onExit: onExit)
        }
        let link = kind == .ubisoft
            ? "uplay://launch/\(game.storeID)/0"
            : "link2ea://launchgame/\(game.storeID)?platform=PCWIN"
        return try start([link] + profile.extraArguments, engine: engine, profile: profile, logID: game.id, onExit: onExit)
    }

    /// The program an installed EA game runs, from its installer data, when it's there.
    public func gameProgram(_ game: Game) -> URL? {
        guard kind == .ea, let folder = game.installPath,
              let xml = try? String(contentsOf: folder.appendingPathComponent("__Installer/installerdata.xml"), encoding: .utf8)
        else { return nil }
        return Self.eaPrograms(installerXML: xml).lazy
            .map { folder.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The game's programs in its installer data (`<runtime><launcher><filePath>`), as paths inside the game's
    /// folder, 64-bit first and trials left out. The path starts with the registry value holding the install folder,
    /// `[HKEY_LOCAL_MACHINE\SOFTWARE\Respawn\Jedi Fallen Order\Install Dir]SwGame\...`: what follows is relative to it.
    static func eaPrograms(installerXML: String) -> [String] {
        let pattern = #"<launcher\b[^>]*>(.*?)</launcher>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .dotMatchesLineSeparators) else { return [] }
        let text = installerXML as NSString
        func value(_ tag: String, in block: String) -> String? {
            guard let open = block.range(of: "<\(tag)>"), let close = block.range(of: "</\(tag)>", range: open.upperBound..<block.endIndex)
            else { return nil }
            return block[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let launchers = regex.matches(in: installerXML, range: NSRange(location: 0, length: text.length))
            .map { text.substring(with: $0.range(at: 1)) }
            .filter { value("trial", in: $0) != "1" }
        let ordered = launchers.filter { value("requires64BitOS", in: $0) == "1" } + launchers.filter { value("requires64BitOS", in: $0) != "1" }
        return ordered.compactMap { block -> String? in
            guard var path = value("filePath", in: block) else { return nil }
            if path.hasPrefix("["), let end = path.firstIndex(of: "]") { path = String(path[path.index(after: end)...]) }
            path = path.replacingOccurrences(of: "\\", with: "/")
            guard !path.isEmpty, !path.hasPrefix("/"), !path.contains(":"), !path.split(separator: "/").contains("..") else { return nil }
            return path
        }
    }

    private func start(_ arguments: [String], engine: Engine, profile: LaunchProfile, logID: String,
                       onExit: (@Sendable (Int32) -> Void)?) throws -> RunningProcess {
        guard isLauncherInstalled else { throw WineRunnerError.launchFailed("\(kind.displayName) isn't installed") }
        // Both launchers embed Chromium, which needs the same no-GPU flags as Steam's web helper.
        var profile = profile
        profile.extraEnvironment = SteamProvider.webEngineEnvironment.merging(launcherEnvironment) { _, own in own }
            .merging(profile.extraEnvironment) { _, user in user }
        return try runner.run(engine: engine, bottle: bottle, executable: launcherExecutable.path,
                              arguments: launcherArguments + arguments,
                              workingDirectory: launcherExecutable.deletingLastPathComponent(), profile: profile,
                              logID: logID, onExit: onExit)
    }
}
