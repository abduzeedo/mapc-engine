import Foundation
import Testing
@testable import MacadeKit

/// Log lines below are taken from real MaPC reports and test runs (paths shortened).
@Suite struct LogDiagnosisTests {
    func ids(_ d: LogDiagnosis) -> [String] { d.findings.map(\.id) }

    @Test func thirtyTwoBitDirect3D11OnDXVK() {
        let log = """
        [MaPC] Launch 2026-10-19T11:03:21Z engine=1.0.0 wine=11.18 (Staging) environment=epic backend=dxvk
        [mvk-error] VK_ERROR_FEATURE_NOT_PRESENT: vkCreateBuffer(): Only external memory handle type VK_EXTERNAL_MEMORY_HANDLE_TYPE_MTLBUFFER_BIT_EXT and VK_EXTERNAL_MEMORY_HANDLE_TYPE_MTLHEAP_BIT_EXT are supported.
        err:   D3D11CoreCreateDevice: Failed to create D3D11 device
        [MaPC] Exit 2026-10-19T11:03:42Z pid=7957 status=0 reason=exit
        """
        let d = LogDiagnosis(log: log, probe: GraphicsProbe(uses32BitDirect3D11: true))
        #expect(ids(d) == ["vulkan-32bit"])
        #expect(d.findings[0].action == .installExtendedEngine)
        #expect(LogDiagnosis(log: log, dxmtAvailable: true).findings[0].action == .useBackend(.dxmt))
        #expect(d.launch?.engine == "1.0.0")
        #expect(d.launch?.backend == "dxvk")
        #expect(d.launch?.seconds == 21)
    }

    /// Need for Speed Hot Pursuit Remastered from the EA app on engine 1.0.1 (user report, 2026-12-23, shortened). The
    /// EA overlay's 32-bit helper fails to create its DXVK device in every EA log; that isn't the game's problem.
    static let nfsHotPursuitLog = """
    [MaPC] Launch 2026-12-24T04:50:38Z engine=1.0.1 wine=11.18 (Staging) environment=ea backend=dxvk
    info:  Game: EADesktop.exe
    info:  D3D11CoreCreateDevice: Using feature level D3D_FEATURE_LEVEL_11_0
    info:  Game: IGOProxy32.exe
    info:  D3D11CoreCreateDevice: Using feature level D3D_FEATURE_LEVEL_11_0
    [mvk-error] VK_ERROR_FEATURE_NOT_PRESENT: vkCreateBuffer(): Only external memory handle type VK_EXTERNAL_MEMORY_HANDLE_TYPE_MTLBUFFER_BIT_EXT and VK_EXTERNAL_MEMORY_HANDLE_TYPE_MTLHEAP_BIT_EXT are supported.
    err:   D3D11CoreCreateDevice: Failed to create D3D11 device
    [MaPC] Exit 2026-12-24T05:13:05Z pid=42818 status=0 reason=exit
    info:  Game: NFS11Remastered.exe
    info:  D3D11CoreCreateDevice: Using feature level D3D_FEATURE_LEVEL_11_0
    info:  Setting display mode: 1920x1080@50
    wine: Unhandled page fault on read access to 0000000000000000 at address 0000000140C915AC (thread 02d0), starting debugger...
    10e8:err:dbghelp_msc:codeview_process_info Unknown CODEVIEW signature 6e694273 in module L"nfs11remastered"
    """

    @Test func gameThatCrashesOnDXVKGoesToDXMT() {
        let d = LogDiagnosis(log: Self.nfsHotPursuitLog, dxmtAvailable: true)
        #expect(ids(d) == ["dxmt-game"])
        #expect(d.findings[0].action == .useBackend(.dxmt))
        #expect(LogDiagnosis(log: Self.nfsHotPursuitLog).findings[0].action == .installExtendedEngine)
        // On DXMT the same crash is just a crash.
        let onDXMT = Self.nfsHotPursuitLog.replacingOccurrences(of: "backend=dxvk", with: "backend=dxmt")
        #expect(ids(LogDiagnosis(log: onDXMT, dxmtAvailable: true)) == ["crash"])
    }

    @Test func eaOverlayHelperDeviceErrorsAreNotTheGames() {
        let log = """
        [MaPC] Launch 2026-12-24T04:33:12Z engine=1.0.1 wine=11.18 (Staging) environment=ea backend=dxvk
        info:  Game: IGOProxy32.exe
        [mvk-error] VK_ERROR_FEATURE_NOT_PRESENT: vkCreateBuffer(): Only external memory handle type VK_EXTERNAL_MEMORY_HANDLE_TYPE_MTLBUFFER_BIT_EXT and VK_EXTERNAL_MEMORY_HANDLE_TYPE_MTLHEAP_BIT_EXT are supported.
        err:   D3D11CoreCreateDevice: Failed to create D3D11 device
        info:  Game: Game.exe
        err:   D3D11CoreCreateDevice: Failed to create D3D11 device
        """
        #expect(ids(LogDiagnosis(log: log)) == ["no-device"])
        let overlayOnly = log.split(separator: "\n").dropLast(2).joined(separator: "\n")
        #expect(ids(LogDiagnosis(log: overlayOnly)).isEmpty)
        #expect(LogDiagnosis.overlayHelperLines(log.split(separator: "\n").map(String.init)) == [1, 2, 3])
    }

    @Test func direct3D9SharedVideoSurface() {
        // The Lion's Song on DXMT with GStreamer installed: the video decodes, then the shared surface can't be opened.
        let log = """
        [MaPC] Launch 2026-10-19T19:26:13Z engine=2.0.4-test wine=11.0 (CrossOver 26.3.0) environment=steam backend=dxmt
        info:  Using feature level D3D_FEATURE_LEVEL_10_0
        warn:  ImportSharedTexture: Invalid shared handle type
        0940:0944:err:seh:NtRaiseException Unhandled exception code c0000005 flags 0 addr 0x656410
        """
        let d = LogDiagnosis(log: log)
        #expect(ids(d) == ["d3d9-shared-video"])
        #expect(d.findings[0].action == LogDiagnosis.Action.none)
    }

    @Test func engineCrashingAtStart() {
        // Engine 2.0.1 on macOS 26: every launch, including Steam itself.
        let log = """
        [MaPC] Launch 2026-10-19T09:45:25Z engine=2.0.1 wine=11.0 (CrossOver 26.3.0) environment=steam backend=d3dMetal
        msync: bootstrapped mach port on wine-48ffa31-msync.
        msync: up and running.

        [MaPC] Exit 2026-10-19T09:45:25Z pid=92143 status=11 reason=signal
        """
        let d = LogDiagnosis(log: log)
        #expect(ids(d) == ["engine-crash"])
        #expect(d.launch?.bySignal == true)
    }

    @Test func crashOnReplacedEnginePointsToTheUpdate() {
        // The MaPC 1.1.5 report on macOS 26.7.1: Steam's environment on 2.0.1, every launch killed by signal 11 at once.
        let log = """
        [MaPC] Launch 2026-10-20T18:02:11Z engine=2.0.1 wine=11.0 (CrossOver 26.3.0) environment=steam backend=d3dMetal
        [MaPC] Exit 2026-10-20T18:02:12Z pid=4410 status=11 reason=signal
        """
        let entry = EngineManifest.Entry(version: "2.0.2", url: URL(string: "https://x/c")!, sha256: "cc", size: 1,
                                         minAppVersion: "1.0.1", backends: ["d3dMetal", "dxmt"])
        let d = LogDiagnosis(log: log, engineUpdates: [.init(installed: "2.0.1", replacement: entry)])
        #expect(ids(d) == ["engine-superseded"])
        #expect(d.findings[0].action == .updateEngine(from: "2.0.1", to: "2.0.2"))
        #expect(d.findings[0].detail.contains("2.0.2"))
        // Without a known replacement it stays the generic engine crash.
        #expect(ids(LogDiagnosis(log: log)) == ["engine-crash"])
        // A replacement for another engine doesn't apply.
        #expect(ids(LogDiagnosis(log: log, engineUpdates: [.init(installed: "1.0.0", replacement: entry)])) == ["engine-crash"])
        // A replaced engine that ran for a while and quit normally isn't blamed.
        let fine = """
        [MaPC] Launch 2026-10-20T18:02:11Z engine=2.0.1 wine=11.0 (CrossOver 26.3.0) environment=steam backend=d3dMetal
        [MaPC] Exit 2026-10-20T18:40:12Z pid=4410 status=0 reason=exit
        """
        #expect(LogDiagnosis(log: fine, engineUpdates: [.init(installed: "2.0.1", replacement: entry)]).findings.isEmpty)
    }

    @Test func wineD3DFeatureLevel() {
        let log = "009c:err:d3d:wined3d_select_feature_level None of the requested D3D feature levels is supported on this GPU with the current shader backend."
        #expect(LogDiagnosis(log: log).findings.first?.action == .useBackend(.dxvk))
        #expect(LogDiagnosis(log: log, probe: GraphicsProbe(uses32BitDirect3D11: true), dxmtAvailable: true).findings.first?.action == .useBackend(.dxmt))
    }

    @Test func directX12Needed() {
        let log = "GPU does not meet minimal requirements. Support for DirectX 12 is required."
        #expect(LogDiagnosis(log: log).findings.first?.action == .setUpDirectX12)
        #expect(LogDiagnosis(log: log, d3dMetalAvailable: true).findings.first?.action == .useBackend(.d3dMetal))
        #expect(ids(LogDiagnosis(log: "", probe: GraphicsProbe(usesDirectX12: true))) == ["needs-dx12"])
    }

    /// Alan Wake 2 after Epic released 1.2.11: legendary stopped before starting Wine.
    @Test func outOfDateEpicGameAsksForTheUpdate() {
        let log = """
        [MaPC] Launch 2026-10-23T20:41:45Z engine=2.0.2 wine=11.0, from CrossOver 26.3.0 source environment=epic backend=d3dMetal
        [cli] INFO: Checking for updates...
        [cli] ERROR: Game is out of date, please update or launch with update check skipping!

        [MaPC] Exit 2026-10-23T20:41:53Z pid=77674 status=1 reason=exit
        """
        let d = LogDiagnosis(log: log)
        #expect(ids(d) == ["game-update"])
        #expect(d.findings[0].action == .updateGame)
        #expect(EpicProvider.needsUpdate(launchOutput: log))
        #expect(!EpicProvider.needsUpdate(launchOutput: "[cli] INFO: Launching 63a6..."))
    }

    /// Mafia II: Definitive Edition on Epic: its launcher is .NET and the environment had no Wine Mono.
    @Test func dotNetLauncherAsksForMono() {
        let log = """
        [MaPC] Launch 2026-10-23T23:14:01Z engine=1.0.1 wine=11.18 (Staging) environment=epic backend=dxvk
        [MaPC] Exit 2026-10-23T23:14:05Z pid=23524 status=0 reason=exit
        0024:err:module:fixup_imports_ilonly mscoree.dll not found, IL-only binary L"Launcher.exe" cannot be loaded
        0024:err:module:loader_init Importing dlls for L"Z:\\Games\\MafiaIIDE\\pc\\Mafia2Launcher\\Launcher.exe" failed, status c0000135
        """
        let d = LogDiagnosis(log: log)
        #expect(ids(d) == ["needs-dotnet"])
        #expect(d.findings[0].action == .installDotNet)
    }

    /// Resident Evil Requiem: GStreamer without an H.264 decoder; the intro MP4 can't open and the game quits.
    @Test func missingVideoDecoderIsNamed() {
        let log = """
        [MaPC] Launch 2026-10-28T16:53:05Z engine=2.0.2 wine=11.0, from CrossOver 26.3.0 source environment=steam backend=d3dMetal
        03a4:err:winediag:h264_decoder_create GStreamer doesn't support H.264 decoding, please install appropriate plugins
        0874:warn:mfplat:mpeg4_byte_stream_plugin_factory_CreateInstance Unsupported demuxer, status 0xc000007a.
        095c:warn:mfplat:media_source_create Failed to construct MFMediaSource, hr 0x8007000e.
        [MaPC] Exit 2026-10-28T16:59:31Z pid=31747 status=0 reason=exit
        """
        let d = LogDiagnosis(log: log)
        #expect(ids(d) == ["video-codec"])
        #expect(d.findings[0].action == LogDiagnosis.Action.none)
    }

    /// Resident Evil Requiem Demo runs fine; Capcom's .NET installer helper failing isn't a reason to install Mono.
    @Test func capcomInstallerMessageIsNotDotNet() {
        let log = """
        [MaPC] Launch 2026-10-28T15:38:53Z engine=2.0.2 wine=11.0, from CrossOver 26.3.0 source environment=steam backend=d3dMetal
        04f0:err:module:fixup_imports_ilonly mscoree.dll not found, IL-only binary L"InstallerMessage.exe" cannot be loaded
        04f0:err:module:loader_init Importing dlls for L"C:\\Program Files (x86)\\Steam\\steamapps\\common\\RESIDENT EVIL requiem BIOHAZARD requiem - Demo\\InstallerMessage.exe" failed, status c0000135
        """
        #expect(!ids(LogDiagnosis(log: log)).contains("needs-dotnet"))
    }
    /// Batman: Arkham Knight on DXVK: no cape.
    @Test func untranslatableShadersPointToDXMT() {
        let log = """
        [MaPC] Launch 2026-10-23T23:00:17Z engine=1.0.1 wine=11.18 (Staging) environment=epic backend=dxvk
        [mvk-error] VK_ERROR_INITIALIZATION_FAILED: Shader library compile failed (Error code 3):
        program_source:134:35: error: as_type cast from 'uint[1]' (aka 'unsigned int[1]') to 'float' is not allowed
        """
        #expect(LogDiagnosis(log: log, dxmtAvailable: true).findings.map(\.action) == [.useBackend(.dxmt)])
        #expect(LogDiagnosis(log: log).findings.map(\.action) == [.installExtendedEngine])
        #expect(ids(LogDiagnosis(log: log.replacingOccurrences(of: "backend=dxvk", with: "backend=dxmt"))).isEmpty)
    }

    @Test func arkhamKnightResolvesToDXMT() {
        #expect(GraphicsBackend.auto.resolved(dxmtAvailable: true, gameID: "epic:Cowbird") == .dxmt)
        #expect(GraphicsBackend.auto.resolved(dxmtAvailable: false, gameID: "epic:Cowbird") == .dxvk)
        #expect(GraphicsBackend.auto.resolved(dxmtAvailable: true, gameID: "epic:Other") == .dxvk)
        #expect(GraphicsBackend.dxvk.resolved(dxmtAvailable: true, gameID: "steam:208650") == .dxvk)
    }

    @Test func assassinsCreedOriginsResolvesToD3DMetal() {
        #expect(GraphicsBackend.auto.resolved(d3dMetalAvailable: true, dxmtAvailable: true, gameID: "steam:582160") == .d3dMetal)
        #expect(GraphicsBackend.auto.resolved(d3dMetalAvailable: false, dxmtAvailable: true, gameID: "steam:582160") == .dxvk)
        #expect(GraphicsBackend.dxmt.resolved(d3dMetalAvailable: true, gameID: "steam:582160") == .dxmt)
    }

    @Test func daysGoneResolvesToD3DMetal() {
        #expect(GraphicsBackend.auto.resolved(d3dMetalAvailable: true, dxmtAvailable: true, gameID: "steam:1259420") == .d3dMetal)
        #expect(GraphicsBackend.auto.resolved(d3dMetalAvailable: false, gameID: "steam:1259420") == .dxvk)
        #expect(GraphicsBackend.auto.resolved(d3dMetalAvailable: true, dxmtAvailable: true, gameID: "steam:4150720") == .d3dMetal)
    }

    @Test func marvelRivalsResolvesToD3DMetal() {
        for id in ["epic:575efd0b5dd54429b035ffc8fe2d36d0", "steam:2767030"] {
            #expect(GraphicsBackend.auto.resolved(d3dMetalAvailable: true, dxmtAvailable: true, gameID: id) == .d3dMetal)
            #expect(GraphicsBackend.dxvk.resolved(d3dMetalAvailable: true, gameID: id) == .dxvk)
        }
    }

    @Test func missingDLLIsNamed() {
        let log = "0124:err:module:import_dll Library d3dx9_43.dll (which is needed by L\"C:\\\\Game\\\\game.exe\") not found"
        let d = LogDiagnosis(log: log)
        #expect(ids(d) == ["missing-dll"])
        #expect(d.findings[0].detail.contains("d3dx9_43.dll"))
    }

    /// Default logs now keep `err:module`, and a game started in a fresh Steam writes into Steam's log.
    @Test func steamClientMissingDLLIsNotTheGames() {
        let helper = "0130:err:module:import_dll Library dwmapi.dll (which is needed by L\"C:\\\\Program Files (x86)\\\\Steam\\\\bin\\\\cef\\\\cef.win64\\\\steamwebhelper_real.exe\") not found"
        #expect(ids(LogDiagnosis(log: helper)).isEmpty)
        let game = "0124:err:module:import_dll Library d3dx9_43.dll (which is needed by L\"C:\\\\Program Files (x86)\\\\Steam\\\\steamapps\\\\common\\\\Game\\\\game.exe\") not found"
        #expect(ids(LogDiagnosis(log: helper + "\n" + game)) == ["missing-dll"])
    }

    @Test func galaxyMissingFromSteamAPIIsNotAMissingFile() {
        let shim = "00d4:err:module:import_dll Library Galaxy64.dll (which is needed by L\"Z:\\\\Games\\\\Caravan SandWitch\\\\Engine\\\\Binaries\\\\ThirdParty\\\\Steamworks\\\\Steamv157\\\\Win64\\\\steam_api64.dll\") not found"
        #expect(ids(LogDiagnosis(log: shim)).isEmpty)
        // The same failure, when the game can't start without steam_api.
        let game = "00d4:err:module:import_dll Library steam_api64.dll (which is needed by L\"Z:\\\\Games\\\\Game\\\\game.exe\") not found"
        #expect(ids(LogDiagnosis(log: shim + "\n" + game)) == ["missing-dll"])
        // Galaxy missing for the game itself is still a missing file.
        let direct = "00d4:err:module:import_dll Library Galaxy64.dll (which is needed by L\"Z:\\\\Games\\\\Game\\\\game.exe\") not found"
        #expect(ids(LogDiagnosis(log: direct)) == ["missing-dll"])
    }

    @Test func antiCheatAndGenericCrash() {
        #expect(ids(LogDiagnosis(log: "Loading EasyAntiCheat_EOS.sys")) == ["anti-cheat"])
        let crash = "wine: Unhandled page fault on write access to 0000000000000006 at address 000000014004EC2F (thread 0598)"
        #expect(ids(LogDiagnosis(log: crash)) == ["crash"])
    }

    @Test func rockstarLauncherOnDXMT() {
        // GTA V from Epic on DXMT, 2026-11-18: the launcher said "failed to initialize".
        let log = #"""
        [MaPC] Launch 2026-11-18T08:02:21Z engine=2.0.2 wine=11.0 (CrossOver 26.3.0) environment=epic backend=dxmt
        0024:warn:module:find_builtin_dll cannot find builtin library for L"\\??\\C:\\Program Files\\Rockstar Games\\Launcher\\Launcher.exe"
        012c:warn:module:load_dll Failed to load module L"D3D12.DLL"; status=c0000135
        err:   src/d3d11/d3d11_context_impl.cpp:SwapDeviceContextState: "SwapDeviceContextState".
        """#
        let d = LogDiagnosis(log: log, d3dMetalAvailable: true)
        #expect(ids(d) == ["rockstar-launcher-graphics"])
        #expect(d.findings[0].action == .useBackend(.d3dMetal))
        #expect(LogDiagnosis(log: log).findings.first?.action == .setUpDirectX12)
        // The same DXMT line from another game isn't about the launcher.
        #expect(!ids(LogDiagnosis(log: #"err:   src/d3d11/d3d11_context_impl.cpp:SwapDeviceContextState: "SwapDeviceContextState"."#))
            .contains("rockstar-launcher-graphics"))
    }

    @Test func gtaVBattlEyeBlocksOnlyOnline() {
        // BattlEye's service lives in Common Files, so the line doesn't name the game; the title does.
        let log = #"0140:err:module:process_init L"C:\\Program Files (x86)\\Common Files\\BattlEye\\BEService_x64.exe" failed"#
        for title in ["Grand Theft Auto V", "Grand Theft Auto V Enhanced", "Grand Theft Auto V Legacy", "GTA V"] {
            let d = LogDiagnosis(log: log, title: title)
            #expect(ids(d) == ["anti-cheat-online"], "\(title)")
            #expect(d.findings[0].title.contains("Story Mode"))
            #expect(d.findings[0].action == LogDiagnosis.Action.none)
        }
        // Without a title, GTA V's own programs in the log are enough.
        #expect(ids(LogDiagnosis(log: log + "\nStarting PlayGTAV.exe")) == ["anti-cheat-online"])
        #expect(ids(LogDiagnosis(log: log + "\n" + #"0130:fixme:ver:GetCurrentPackageId C:\\GTAV\\GTA5_Enhanced_BE.exe"#)) == ["anti-cheat-online"])
        // Other BattlEye games, other GTAs and other anti-cheats keep the general finding.
        for title in [nil, "PUBG: BATTLEGROUNDS", "Grand Theft Auto IV", "Grand Theft Auto: Vice City", "Grand Theft Auto Vice City"] {
            #expect(ids(LogDiagnosis(log: log, title: title)) == ["anti-cheat"], "\(title ?? "no title")")
        }
        #expect(ids(LogDiagnosis(log: "Loading EasyAntiCheat_EOS.sys", title: "Grand Theft Auto V")) == ["anti-cheat"])
    }

    /// PUBG's log never names BattlEye: eight launches in one report each closed after a minute with no finding.
    @Test func antiCheatFoundInTheGamesFolder() {
        let log = """
        [MaPC] Launch 2026-11-01T12:18:49Z engine=1.0.1 wine=11.18 (Staging) environment=steam backend=wined3d
        [MaPC] Exit 2026-11-01T12:19:52Z pid=1951 status=0 reason=exit
        """
        let d = LogDiagnosis(log: log, probe: GraphicsProbe(has64BitExecutable: true, antiCheat: "BattlEye"))
        #expect(ids(d) == ["anti-cheat"])
        #expect(d.findings[0].title.contains("BattlEye"))
        #expect(d.findings[0].evidence == "BattlEye found in the game's folder")
        #expect(d.findings[0].action == LogDiagnosis.Action.none)
        // GTA V's BattlEye still points to Story Mode, and a name in the log wins over the folder.
        #expect(ids(LogDiagnosis(log: log, probe: GraphicsProbe(antiCheat: "BattlEye"), title: "Grand Theft Auto V")) == ["anti-cheat-online"])
        let named = LogDiagnosis(log: log + "\nLoading EasyAntiCheat_EOS.sys", probe: GraphicsProbe(antiCheat: "BattlEye"))
        #expect(named.findings.first?.evidence == "Loading EasyAntiCheat_EOS.sys")
    }

    /// Oct 30 report: engine 1.0.1 had lost ntdll.so after it was installed; Steam failed three times silently.
    @Test func damagedEngine() {
        let log = """
        [MaPC] Launch 2026-10-30T08:44:13Z engine=1.0.1 wine=11.18 (Staging) environment=steam backend=dxvk
        wine: could not load ntdll.so:
          dlopen(~/Library/Application Support/MaPC/Engines/1.0.1/Wine Staging.app/Contents/Resources/wine/bin/../lib/wine/x86_64-unix/ntdll.so, 0x0002): tried: '…' (no such file)

        [MaPC] Exit 2026-10-30T08:44:13Z pid=10873 status=1 reason=exit
        """
        let d = LogDiagnosis(log: log)
        #expect(ids(d) == ["engine-damaged"])
        #expect(d.findings[0].action == .reinstallEngine("1.0.1"))
        #expect(d.findings[0].detail.contains("engine 1.0.1"))
        // The same, caught by MaPC before Wine starts.
        let caught = """
        [MaPC] Launch 2026-11-02T09:00:00Z engine=1.0.1 wine=11.18 (Staging) environment=steam backend=dxvk
        \(WineRunnerError.engineDamaged(version: "1.0.1", missing: ["lib/wine/x86_64-unix/ntdll.so"]).logLine)
        """
        #expect(ids(LogDiagnosis(log: caught)) == ["engine-damaged"])
    }

    /// Dec 19 report (macOS 27.3): engines 2.0.2 and 2.0.3 stopped at once; ntdll.so was there, the Windows half wasn't usable.
    @Test func windowsNtdllUnusable() {
        let log = """
        [MaPC] Launch 2026-12-19T14:29:17Z engine=2.0.3 wine=11.0, from CrossOver 26.3.0 source environment=steam backend=d3dMetal
        msync: up and running.
        wine: failed to load ~/Library/Application Support/MaPC/Engines/2.0.3/wine/lib/wine/x86_64-unix/ntdll.dll error c0000135

        [MaPC] Exit 2026-12-19T14:29:17Z pid=15923 status=1 reason=exit
        """
        let d = LogDiagnosis(log: log)
        #expect(ids(d) == ["engine-damaged"])
        #expect(d.findings[0].action == .reinstallEngine("2.0.3"))
    }

    /// Dec 28 report (MaPC 1.1.22, engine 1.0.1): ntdll.so loaded but the real loader beside it couldn't be started.
    @Test func wineLoaderMissing() {
        let log = """
        [MaPC] Launch 2026-12-28T08:38:15Z engine=1.0.1 wine=11.18 (Staging) environment=steam backend=dxvk
        wine: could not exec the wine loader

        [MaPC] Exit 2026-12-28T08:38:16Z pid=96865 status=1 reason=exit
        """
        let d = LogDiagnosis(log: log)
        #expect(ids(d) == ["engine-damaged"])
        #expect(d.findings[0].action == .reinstallEngine("1.0.1"))
    }

    /// Oct 30 report: Rosetta gone from a Mac where games ran days before; each log held only the Launch line.
    @Test func rosettaMissing() {
        let log = """
        [MaPC] Launch 2026-10-30T16:55:15Z engine=1.0.1 wine=11.18 (Staging) environment=steam backend=dxvk
        \(WineRunnerError.rosettaMissing.logLine)
        """
        let d = LogDiagnosis(log: log)
        #expect(ids(d) == ["no-rosetta"])
        #expect(d.findings[0].action == .installRosetta)
        #expect(d.launch?.engine == "1.0.1")      // the launch line is still the one read
        #expect(ids(LogDiagnosis(log: "[MaPC] Couldn't start: Bad CPU type in executable")) == ["no-rosetta"])
    }

    @Test func cleanRunHasNoFindingsAndAShortExcerpt() {
        let log = (["[MaPC] Launch 2026-10-19T14:40:17Z engine=2.0.1-dxmt-test wine=11.0 environment=steam backend=dxmt"]
                   + Array(repeating: "\tVK_KHR_maintenance1 v2", count: 500)
                   + ["info:  Using feature level D3D_FEATURE_LEVEL_11_1", "[MaPC] Exit 2026-10-19T14:42:17Z pid=1 status=0 reason=exit"])
            .joined(separator: "\n")
        let d = LogDiagnosis(log: log)
        #expect(d.findings.isEmpty)
        #expect(d.excerpt.count == 2)                   // the two [MaPC] lines; feature lists are left out
        #expect(d.launch?.seconds == 120)
    }
}
