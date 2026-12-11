//
// Vespertine: launch-argument hooks for reproducible visual QA and screenshots.
// None of these run unless the argument is passed, e.g.:
//   Vespertine.app/Contents/MacOS/Vespertine -VespertineDataDirectory /tmp/lib -VespertineAddSource ~/Demo \
//       -VespertineOpenAlbum "Horizon Line" -VespertinePlayAlbum "Horizon Line" -VespertinePlayTrack 2 -VespertinePauseAfter 4
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import Foundation
import VespertineAudio
import VespertineLibrary
import VespertineOpenSubsonic
import VespertineStreaming
import VespertineTidal
import VespertineUPnP
import SwiftUI

/// The launch arguments (`-Key value`) and nothing else. QA hooks read only these: UserDefaults also answers from
/// the app's saved settings, so a value left there by `defaults write` would apply at every launch, unseen (a test
/// library in place of the real one, or no software updates). Conversions follow UserDefaults (`YES`, `true`, `1`).
nonisolated struct LaunchArguments: Sendable {
    private let values: [String: String]

    init() {
        values = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            .compactMapValues { ($0 as? String) ?? ($0 as? NSNumber)?.stringValue }
    }

    func object(forKey key: String) -> String? { values[key] }
    func string(forKey key: String) -> String? { values[key] }
    func bool(forKey key: String) -> Bool { values[key].map { ($0 as NSString).boolValue } ?? false }
    func integer(forKey key: String) -> Int { values[key].map { ($0 as NSString).integerValue } ?? 0 }
    func double(forKey key: String) -> Double { values[key].map { ($0 as NSString).doubleValue } ?? 0 }
}

@MainActor
enum DeveloperHooks {
    /// The fake TIDAL a QA run started (`-VespertineTidalDemo`), kept for as long as the app runs.
    @MainActor static var tidalDemo: TidalDemoServer?

    static func run(_ model: AppModel, openWindow: OpenWindowAction?) async {
        let d = LaunchArguments()
        let open = d.string(forKey: "VespertineOpenAlbum")
        let play = d.string(forKey: "VespertinePlayAlbum")
        if let address = d.string(forKey: "VespertineAddShare") {
            // Adds a network share using the keychain's saved password (never one passed on the command line).
            Task {
                guard let share = NetworkShare(string: address) else { print("[qa] add share: invalid address"); return }
                do {
                    try await model.shares.add(share, password: nil, remember: false, name: d.string(forKey: "VespertineShareName"), writable: false)
                    print("[qa] add share: ok")
                } catch {
                    print("[qa] add share failed: \(error.localizedDescription)")
                }
            }
        }
        // `-VespertineEQPreset <ParametricEQ.txt>`: imports an AutoEQ / Equalizer APO file and turns it on for the
        // chosen output, as Import… and the output's switch in the Equalizer window do.
        if let path = d.string(forKey: "VespertineEQPreset") {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            do {
                var preset = try EQPreset.parse(String(contentsOf: url, encoding: .utf8), name: url.deletingPathExtension().lastPathComponent)
                if let i = model.settings.eqPresets.firstIndex(where: { $0.name == preset.name }) {   // imported before: refresh it
                    preset.id = model.settings.eqPresets[i].id
                    model.settings.eqPresets[i] = preset
                } else {
                    model.settings.eqPresets.append(preset)
                }
                if let uid = model.settings.selectedDeviceUID { model.settings.setEQPreset(preset.id, for: uid) }
                model.syncEngine()
                print("[qa] equalizer: \(preset.name), \(preset.bands.count) bands, on \(model.settings.selectedDeviceUID ?? "no output")")
            } catch {
                print("[qa] equalizer import failed: \(error.localizedDescription)")
            }
        }
        // `-VespertineRoomProfile <file>`: imports a room correction (room-profile.json, Equalizer APO text, or an
        // impulse response) for the output in use and turns it on, as Import in the Room Correction window does.
        if let path = d.string(forKey: "VespertineRoomProfile"), let device = model.activeDevice {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            let name = url.deletingPathExtension().lastPathComponent
            do {
                var profile: RoomProfile
                switch url.pathExtension.lowercased() {
                case "json": profile = try RoomProfileArchive.decode(try Data(contentsOf: url))
                case "txt": profile = try RoomAPO.profile(try String(contentsOf: url, encoding: .utf8), name: name, deviceUID: device.uid)
                default: profile = try RoomImpulseImport.profile(files: [url], name: name, deviceUID: device.uid)
                }
                profile.deviceUID = device.uid
                profile = model.settings.saveRoomProfile(profile)
                model.settings.setRoomProfile(profile.id, for: device.uid)
                model.syncEngine()
                print("[qa] room correction: \(profile.name), \(profile.layout.speakers.count) speakers")
            } catch {
                print("[qa] room correction import failed: \(error.localizedDescription)")
            }
        }
        // `-VespertineOpenWindow equalizer|mini|room-correction`: opens one of the app's other windows.
        // `-VespertineOpenSheet room-measure`: opens the measurement wizard at its first step, without starting it.
        // `-VespertineOpenSheet transitions`: the note shown the first time transitions are turned on (nothing is changed).
        if let id = d.string(forKey: "VespertineOpenWindow") { openWindow?(id: id) }
        if d.string(forKey: "VespertineOpenSheet")?.hasPrefix("loopback") == true { model.showLoopbackTest = true }   // loopback-run also starts it
        if d.string(forKey: "VespertineOpenSheet") == "transitions", model.settings.transitionsFeature { model.transitionsNote.show(in: .main) }
        // `-VespertineWindowSize 1440x900`: sizes the main window (in points), so every screenshot has one framing
        // whatever frame the window last saved.
        if let size = d.string(forKey: "VespertineWindowSize")?.split(separator: "x").compactMap({ Double($0) }), size.count == 2 {
            Task {
                try? await Task.sleep(for: .seconds(1))
                if let window = NSApp.windows.filter({ $0.isVisible && $0.styleMask.contains(.titled) })
                    .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
                    let visible = window.screen?.visibleFrame ?? window.frame
                    window.setFrame(NSRect(x: visible.minX + 40, y: visible.maxY - size[1] - 20, width: size[0], height: size[1]), display: true)
                }
            }
        }
        // `-VespertineVizScript "play,open,wait:3,probe,close,wait:1,next,wait:2,open,wait:1,probe,shot:reopened"`: drives the
        // visualizer window the way a person does (open it, close it, skip, open it again) and says what the analysis sees
        // after each step. `play` waits for a song playing; `probe` prints the feed's frames, the tap's position and the
        // loudness; `shot:<name>` prints the window's number for an outside `screencapture -l`.
        if let script = d.string(forKey: "VespertineVizScript") {
            Task { await runVisualizerScript(script, model: model, openWindow: openWindow) }
        }
        // `-VespertineQuitAfter 60`: quits after that many seconds (timed runs, such as the visualizer's measurements).
        if d.double(forKey: "VespertineQuitAfter") > 0 {
            Task {
                try? await Task.sleep(for: .seconds(d.double(forKey: "VespertineQuitAfter")))
                NSApp.terminate(nil)
            }
        }
        // QA ONLY: `-VespertineQAEnableTransitions <dir>` opens Settings, flips the Transitions toggle's model call, and
        // reports and shoots every window before and after.
        if let path = d.string(forKey: "VespertineQAEnableTransitions") {
            Task { @MainActor in
                @MainActor func note(_ line: String) {
                    print(line); fflush(stdout)
                }
                @MainActor func report(_ tag: String) {
                    for w in NSApp.windows where w.frame.width > 100 {
                        note("[qa-win] \(tag) title='\(w.title)' id=\(w.identifier?.rawValue ?? "-") visible=\(w.isVisible) key=\(w.isKeyWindow) main=\(w.isMainWindow) mini=\(w.isMiniaturized) sheet=\(w.attachedSheet != nil) order=\(NSApp.orderedWindows.firstIndex(of: w) ?? -1)")
                    }
                }
                @MainActor func shoot(_ tag: String) {
                    let dir = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
                    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    for (i, w) in NSApp.windows.enumerated() where w.isVisible && w.frame.width > 200 {
                        guard let v = w.contentView?.superview ?? w.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { continue }
                        v.cacheDisplay(in: v.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(tag)-\(i)-\(w.title.isEmpty ? "sheet" : w.title).png"))
                    }
                }
                try? await Task.sleep(for: .seconds(3))
                // The app menu's own Settings item, as a click on it does.
                if let item = NSApp.mainMenu?.items.first?.submenu?.items.first(where: { $0.keyEquivalent == "," }), let action = item.action {
                    NSApp.sendAction(action, to: item.target, from: item)
                }
                try? await Task.sleep(for: .seconds(2))
                report("before"); shoot("before")
                model.setTransitionsFeature(true)
                note("[qa-win] flag note main=\(model.transitionsNote.isShown(in: .main)) settings=\(model.transitionsNote.isShown(in: .settings))")
                try? await Task.sleep(for: .seconds(2))
                report("after"); shoot("after")
                NSApp.terminate(nil)
            }
        }
        // `-VespertineStreamingDemo http://127.0.0.1:4533`: turns Music Servers on and signs in to a test server at that address
        // (user "listener"), with the sign-in held in memory only. `-VespertineStreamingDemoName "Home Server"` names it.
        if let address = d.string(forKey: "VespertineStreamingDemo") {
            let id = OpenSubsonicProvider.providerID
            model.streaming.setOn(true, id)
            let failure = await model.streaming.signIn(id, source: model.streaming.accounts(id).first,
                                                       name: d.string(forKey: "VespertineStreamingDemoName") ?? "Home Server",
                                                       request: ProviderSignIn(server: address, user: "listener", secret: .password("demo")))
            print("[qa] streaming demo: \(failure ?? "signed in")")
        }
        // `-VespertineTidalPreview off|on|signedIn|code|codeOnly|waiting|failed|syncing|own|unavailable`: on a test library only, shows
        // Settings › Library's TIDAL section in that state, in a window of its own. `-VespertineTidalSignIn choosing|code|page|done|
        // failed|codeOnly|finishing` shows the TIDAL sign-in at that step. Sign-ins are held in memory, a made-up client is used when
        // the build has none, and nothing is sent to TIDAL.
        if d.string(forKey: "VespertineDataDirectory") != nil, let state = d.string(forKey: "VespertineTidalPreview") {
            await model.streaming.previewTidalForQA(state)
            showForQA(titled: "TIDAL Settings \(state)", width: 640, height: 860, model: model) {
                Form { TidalSettingsSection() }.formStyle(.grouped)
            }
            print("[qa] tidal preview: \(state)")
        }
        // `-VespertineTidalDemo <media dir>`: on a test library only, starts a fake TIDAL on 127.0.0.1 with a fictional catalogue and
        // the media `scripts/make-tidal-demo-media.sh` makes, signs in to it in memory and lists its collection, so TIDAL's pages
        // and a TIDAL song playing (its signal path) can be looked at. `-VespertineTidalAlbum <id>` / `-VespertineTidalArtist <id>`
        // open a catalogue page; `-VespertineTidalPlay <track id>` plays that song (88800001: 24/192, 88800002: 24/96, 88800003:
        // Lossless, 88800004: the Atmos stand-in, 88800005: High, 88800006: protected; a song's id is 999<album's last two
        // digits>0<number>). `-VespertineSearch` with `-VespertineSearchTidal YES` searches it.
        if d.string(forKey: "VespertineDataDirectory") != nil, let dir = d.string(forKey: "VespertineTidalDemo") {
            do {
                let server = try await TidalDemoServer(media: URL(fileURLWithPath: (dir as NSString).expandingTildeInPath))
                tidalDemo = server
                await model.streaming.startTidalDemoForQA(server)
                print("[qa] tidal demo on \(server.base)")
                for _ in 0..<60 where model.streaming.accounts(Tidal.providerID).first.map({ model.streaming.state($0).syncing || model.streaming.state($0).lastSync == nil }) ?? true {
                    try? await Task.sleep(for: .milliseconds(250))
                }
                if let source = model.streaming.accounts(Tidal.providerID).first {
                    let state = model.streaming.state(source)
                    print("[qa] tidal demo synced: \(state.lastSync.map { "\($0.added) added, \($0.playlists) playlists" } ?? "-") \(state.problem ?? "")")
                }
                if d.bool(forKey: "VespertineSearchTidal") {
                    model.searchTidal = true
                    if let query = d.string(forKey: "VespertineSearch") { model.searchText = query }
                }
                if let id = d.string(forKey: "VespertineTidalAlbum") { model.openTidalAlbum(id) }
                if let id = d.string(forKey: "VespertineTidalArtist") { model.openTidalArtist(id) }
                if let id = d.string(forKey: "VespertineTidalPlay"), let (_, provider) = model.streaming.tidalAccount() {
                    let albumID = "888000" + id.dropFirst(3).prefix(2)
                    if let page = try? await provider.albumPage(albumID), let index = page.songs.firstIndex(where: { $0.id == id }) {
                        model.playTidal(page.songs, startAt: index)
                        print("[qa] tidal play: \(page.songs[index].title) from \(page.album.title)")
                    } else {
                        print("[qa] tidal play: no song \(id)")
                    }
                }
            } catch {
                print("[qa] tidal demo: \(error)")
            }
        }
        // `-VespertineTidalLive <dir>`: the live pass against the real TIDAL (see `runTidalLive`), on a test library only.
        if d.string(forKey: "VespertineDataDirectory") != nil, d.string(forKey: "VespertineTidalDemo") == nil, let dir = d.string(forKey: "VespertineTidalLive") {
            Task { await runTidalLive(model, dir: dir) }
        }
        // `-VespertineTidalState off|on|signedIn|code|unavailable`: the same states, with no window of their own, for the screens
        // that show TIDAL elsewhere (Setup's "More ways to play" with `-VespertineSetup show -VespertineSetupStep more`).
        if d.string(forKey: "VespertineDataDirectory") != nil, let state = d.string(forKey: "VespertineTidalState") {
            await model.streaming.previewTidalForQA(state)
            print("[qa] tidal state: \(state)")
        }
        if d.string(forKey: "VespertineDataDirectory") != nil, let step = d.string(forKey: "VespertineTidalSignIn") {
            await model.streaming.previewTidalForQA(step == "codeOnly" ? "codeOnly" : "on")
            let flow = ServiceSignIn(Tidal.providerID, streaming: model.streaming)
            switch step {
            case "code":
                flow.previewForQA(.code(userCode: "VSPR-QRTT", url: URL(string: "https://link.tidal.com/VSPR-QRTT")!, expires: Date().addingTimeInterval(272)))
            case "page":
                let page = "<html><body style='background:#16161A;color:#A29B8F;font:14px -apple-system;display:flex;align-items:center;justify-content:center;height:90vh'>TIDAL’s own sign-in page appears here.</body></html>"
                flow.previewForQA(.page(url: URL(string: "data:text/html;charset=utf-8," + (page.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))!,
                                        redirectPrefix: TidalClientCredentials.defaultRedirectURI))
            case "done": flow.previewForQA(.done(user: "vesper.listener", limit: nil))
            case "failed": flow.previewForQA(.failed(StreamingError.signInExpired.localizedDescription, method: .deviceCode))
            case "finishing": flow.previewForQA(.finishing)
            default: flow.previewForQA(.choosing)
            }
            showForQA(titled: "TIDAL Sign-In \(step)", width: 440, height: step == "page" ? 604 : 420, model: model) {
                TidalSignInSheet(source: nil, preview: flow)
            }
            print("[qa] tidal sign-in: \(step)")
        }
        // `-VespertineSpeakerGroupsDemo quad|5.1|7.1.4`: on a test library only (`-VespertineDataDirectory`), turns Speaker Groups on
        // and saves a group of pretend DACs laid out that way, so its screens can be looked at with no DAC attached and nothing
        // played. `-VespertineSpeakerGroupsFill YES` has it fill the room, in a listening area. `-VespertineEditSpeakerGroup YES`
        // shows its editor and `-VespertineSpeakerGroupsSettings YES` the two Settings › Playback sections about groups, each in a
        // window of its own (in Settings they are far down a list, where a snapshot doesn't reach). `-VespertineRoomView
        // top|back|side` and `-VespertineRoomSelect FL` choose the room's view and a speaker there.
        if let layout = d.string(forKey: "VespertineSpeakerGroupsDemo"), d.string(forKey: "VespertineDataDirectory") != nil {
            model.setSpeakerGroupsFeature(true)
            var group = demoSpeakerGroup(layout, fillsRoom: d.bool(forKey: "VespertineSpeakerGroupsFill"))
            // `-VespertineSpeakerGroupsPreset surround714` (a `GroupPresets.Preset`): lays it out with that preset instead, on as many
            // pretend DACs as it takes.
            if let preset = d.string(forKey: "VespertineSpeakerGroupsPreset").flatMap(GroupPresets.Preset.init(rawValue:)) {
                let names = ["Fosi Audio ZD3", "FiiO K11", "Topping E30 II", "SMSL SU-1", "Schiit Modi", "iFi Zen DAC", "Cambridge DacMagic", "Topping D10s"]
                group.members = (0..<(preset.speakerCount + 1) / 2).map { SpeakerGroup.Member(deviceUID: "demo-dac-\($0)", name: names[$0 % names.count], channelCount: 2) }
                group = GroupPresets.apply(preset, to: group) ?? group
            }
            model.speakerGroups?.upsert(group)
            if let part = d.string(forKey: "VespertineEditSpeakerGroup"), part == "lower" || part == "policies", let groups = model.speakerGroups {
                // `-VespertineEditSpeakerGroup lower|policies`: the editor's sections below the room (outputs and channels, or volume and
                // policies), which a snapshot of the editor doesn't reach.
                showForQA(titled: "Speaker Group Editor", width: 820, height: 940, model: model) {
                    SpeakerGroupEditorLowerHalf(groups: groups, group: group, policies: part == "policies")
                }
            } else if d.bool(forKey: "VespertineEditSpeakerGroup"), let groups = model.speakerGroups {
                showForQA(titled: "Speaker Group Editor", width: 820, height: 940, model: model) { SpeakerGroupEditor(groups: groups, group: group) }
            }
            // `-VespertineSystemOutputPreview notInstalled|notLoaded|outdated|ready|playing|failed|approval`: draws Mac Sound Output as if
            // its driver and helper were in that state (nothing is installed or published on a test library).
            if let state = d.string(forKey: "VespertineSystemOutputPreview") {
                let driver: SystemOutputModel.DriverState = switch state {
                case "notInstalled": .notInstalled
                case "notLoaded": .notLoaded
                case "outdated": .outdated
                default: .ready
                }
                var status: SystemOutputStatus?
                if ["ready", "playing", "failed", "approval"].contains(state) {
                    model.systemOutput.setChoice(SystemOutputChoice(published: true, layout: .automatic, stereo: state == "playing" ? .upmix : .asGroup), for: group.id)
                    let row: [String: Any] = ["groupID": group.id.uuidString, "name": group.name, "state": state == "approval" ? "ready" : state, "isDefault": state == "playing",
                                              "sampleRate": 48_000, "latencyMs": 21, "message": "The FiiO K11 is not connected."]
                    let whole: [String: Any] = ["driverLoaded": true, "groups": [row], "menuBarItem": true, "updated": "2026-01-01T00:00:00Z"]
                    let decoder = JSONDecoder()
                    decoder.dateDecodingStrategy = .iso8601
                    status = (try? JSONSerialization.data(withJSONObject: whole)).flatMap { try? decoder.decode(SystemOutputStatus.self, from: $0) }
                }
                model.systemOutput.previewForQA(driver: driver, helper: state == "approval" ? .needsApproval : (driver == .ready ? .on : .off), status: status)
            }
            if d.bool(forKey: "VespertineSpeakerGroupsSettings") {
                showForQA(titled: "Speaker Groups Settings", width: 560, height: 760, model: model) {
                    Form {
                        SpeakerGroupsSettingsSection()
                        SystemOutputSettingsSection()
                    }
                    .formStyle(.grouped)
                }
            }
            print("[qa] speaker group demo: \(group.name), \(group.speakers.count) speakers, issues \(group.issues)")
        }
        // `-VespertineOpenSettings playback|library|network|online|remote`: opens Settings on that tab.
        if let tab = d.string(forKey: "VespertineOpenSettings") {
            switch tab {
            case "library": model.settingsTab = .library
            case "network": model.settingsTab = .network
            case "online": model.settingsTab = .online
            case "remote": model.settingsTab = .remote
            default: model.settingsTab = .playback
            }
            Task {
                try? await Task.sleep(for: .seconds(2))
                // The app menu's own Settings item, as a click on it does.
                if let item = NSApp.mainMenu?.items.first?.submenu?.items.first(where: { $0.keyEquivalent == "," }), let action = item.action {
                    NSApp.sendAction(action, to: item.target, from: item)
                }
            }
        }
        if let path = d.string(forKey: "VespertineSnapshot") {
            Task { await snapshotLoop(to: path, delay: d.double(forKey: "VespertineSnapshotDelay"), repeats: max(1, d.integer(forKey: "VespertineSnapshotCount"))) }
        }
        guard open != nil || play != nil || d.object(forKey: "VespertineInspectorTab") != nil || d.bool(forKey: "VespertineOpenMini")
                || d.string(forKey: "VespertineFormatFilter") != nil || d.string(forKey: "VespertineSidebar") != nil
                || d.string(forKey: "VespertineOpenSheet") != nil || d.string(forKey: "VespertineFilter") != nil
                || d.string(forKey: "VespertineOpenArtist") != nil || d.string(forKey: "VespertineOpenGenre") != nil
                || d.string(forKey: "VespertinePlaySong") != nil || d.string(forKey: "VespertineShowQueue") != nil
                || d.string(forKey: "VespertineReceiverDemo") != nil else { return }

        // Wait (bounded) for the library to contain the requested album.
        let wanted = play ?? open
        for _ in 0..<120 {
            // (a page by name needs the playlists and sources read too, which come with the first albums)
            if wanted == nil ? !model.library.albums.isEmpty : model.library.albums.contains(where: { $0.title == wanted }) { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        if let sidebar = d.string(forKey: "VespertineSidebar") {
            switch sidebar {
            case "albums": model.sidebar = .albums
            case "artists": model.sidebar = .artists
            case "songs": model.sidebar = .songs
            case "genres": model.sidebar = .genres
            case "recent": model.sidebar = .recentlyAdded
            case "favorites": model.sidebar = .favorites
            case "tidal-mixes": model.sidebar = .tidalExtra(.mixes)          // this fork's TIDAL pages
            case "tidal-releases": model.sidebar = .tidalExtra(.newReleases)
            case "tidal-downloads": model.sidebar = .tidalExtra(.downloads)
            default:
                // A playlist, a folder or a music server by name. A server's page and its playlists are listed a moment after the sign-in.
                // A full path is a folder in the sidebar's folder tree (listed a moment after the albums).
                for _ in 0..<40 {
                    if sidebar.hasPrefix("/"), let id = model.library.folderTrees.first(where: { $0.value.node(at: sidebar) != nil })?.key {
                        model.sidebar = .folder(id, sidebar)
                        break
                    }
                    if let id = model.library.playlists.first(where: { $0.name == sidebar })?.id { model.sidebar = .playlist(id); break }
                    if let id = (model.library.sources + model.library.streamedAccounts).first(where: { $0.displayName == sidebar })?.id {
                        model.sidebar = .source(id)
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
        }
        if d.object(forKey: "VespertineShowInspector") != nil { model.showInspector = d.bool(forKey: "VespertineShowInspector") }
        // QA: -VespertineShowQueue upNext|history opens Up Next on that tab.
        if let tab = d.string(forKey: "VespertineShowQueue").flatMap(QueueTab.init(rawValue:)) { model.queueTab = tab; model.showQueue = true }
        if let open, let album = model.library.albums.first(where: { $0.title == open }) {
            model.openAlbum(album.key)
        }
        // Filters and pages of one artist or genre: -VespertineFilter "genre=Jazz|Blues;decade=1970;sampleRate=96000;flags=bits24"
        // applies to the page on screen (after -VespertineSidebar), before -VespertineOpenArtist/-OpenGenre carry it on.
        if let spec = d.string(forKey: "VespertineFilter") { model.setFilter(filter(spec), for: model.visibleScope) }
        if let chips = d.string(forKey: "VespertineFormatFilter") {
            for chip in chips.split(separator: ",").compactMap({ QuickChip(rawValue: String($0)) }) {
                model.updateFilter(model.visibleScope) { if !chip.isOn($0) { chip.toggle(&$0) } }
            }
        }
        if let genre = d.string(forKey: "VespertineGenreFilter") { model.updateFilter(model.visibleScope) { $0[.genre].insert(Genres.key(genre)) } }
        if let artist = d.string(forKey: "VespertineOpenArtist") {
            model.path.append(.artist(model.library.artists.first { $0.name.localizedCaseInsensitiveCompare(artist) == .orderedSame }?.name ?? artist))
        }
        if let genre = d.string(forKey: "VespertineOpenGenre") { model.path.append(.genre(Genres.key(genre))) }
        if let facet = d.string(forKey: "VespertineOpenFilters") {
            Task {
                try? await Task.sleep(for: .seconds(1))
                model.filterPanelRequest = FilterPanelRequest(scope: model.visibleScope, facet: Facet(rawValue: facet))
            }
        }
        // `-VespertineShuffle YES`: shuffle the page on screen and list what's queued (use a silent output).
        if d.bool(forKey: "VespertineShuffle") {
            setvbuf(stdout, nil, _IOLBF, 0)
            for _ in 0..<120 where model.library.albums.isEmpty { try? await Task.sleep(for: .milliseconds(250)) }
            let scope = model.visibleScope
            let started = Date()
            model.play(scope, shuffled: true)
            print("[qa] shuffle \(scope): \(model.player.queue.count) queued in \(String(format: "%.2f", Date().timeIntervalSince(started))) s, shuffle \(model.player.shuffle)")
            for entry in model.player.queue.prefix(12) {
                let t = entry.track
                print("[qa]   \(t.displayAlbumArtist) — \(t.displayAlbum) — \(t.title) · \(t.formatSummary) · \(t.genre ?? "-") · \(t.year.map(String.init) ?? "-")")
            }
            if d.double(forKey: "VespertinePauseAfter") > 0 {
                try? await Task.sleep(for: .seconds(d.double(forKey: "VespertinePauseAfter")))
                model.player.engine.pause()
            }
        }
        // `-VespertineReceiverDemo mconnect`: shows how Receive from Other Apps looks while a control app of that name plays, without
        // a sound: the last album's first songs stand in for what the app sent, the first album's for the listener's own queue.
        if let name = d.string(forKey: "VespertineReceiverDemo"), let sent = model.library.albums.last, let own = model.library.albums.first {
            let songs = model.library.tracks(albumKey: sent.key)
            model.player.showReceiverDemo(from: ReceiverControlApp(name: name, address: "192.0.2.7"), songs: songs,
                                          kept: model.library.tracks(albumKey: own.key), artworkKey: model.artworkKey(songs.first))
            print("[qa] receiver demo: \(songs.first?.title ?? "-") from \(name)")
        }
        if d.bool(forKey: "VespertineOpenMini") { openWindow?(id: "mini") }
        if let play, let album = model.library.albums.first(where: { $0.title == play }) {
            let tracks = model.playableTracks(albumKey: album.key)
            model.player.play(tracks, startAt: d.integer(forKey: "VespertinePlayTrack"))
            if d.double(forKey: "VespertinePauseAfter") > 0 {
                try? await Task.sleep(for: .seconds(d.double(forKey: "VespertinePauseAfter")))
                model.player.engine.pause()
            }
        }
        // `-VespertinePlaySong "Title|Artist|DSD|.iso"`: opens and plays the album holding the first song whose title contains Title, from that song. Artist and
        // a format word (matched against the format summary, e.g. "5.1", "DSD128", "24/96") are optional and pick one
        // version where the library has several; a fourth part matches the file's path.
        if let spec = d.string(forKey: "VespertinePlaySong") {
            let parts = spec.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            let matches = { (t: Track) -> Bool in
                t.title.localizedCaseInsensitiveContains(parts[0])
                    && (parts.count < 2 || parts[1].isEmpty || t.displayAlbumArtist.localizedCaseInsensitiveContains(parts[1]))
                    && (parts.count < 3 || parts[2].isEmpty || t.formatSummary.localizedCaseInsensitiveContains(parts[2]))
                    && (parts.count < 4 || t.filePath.localizedCaseInsensitiveContains(parts[3]))   // e.g. ".iso"
            }
            if let song = model.library.allTracks().first(where: matches) {
                // The copy of the album the song is in, so the queue goes on in that copy.
                let tracks = model.library.albumCopies(albumKey: song.albumKey).copy(of: song)?.tracks ?? [song]
                if d.string(forKey: "VespertineSidebar") == nil { model.openAlbum(song.albumKey) }   // else stay on that page
                model.player.play(tracks, startAt: tracks.firstIndex { $0.id == song.id } ?? 0)
                print("[qa] play song: \(song.displayAlbumArtist) — \(song.displayAlbum) — \(song.title) · \(song.formatSummary)")
                if d.double(forKey: "VespertinePauseAfter") > 0 {
                    try? await Task.sleep(for: .seconds(d.double(forKey: "VespertinePauseAfter")))
                    model.player.engine.pause()
                }
            } else {
                print("[qa] play song: no match for \(spec)")
            }
        }
        if let select = d.string(forKey: "VespertineSelectTracks"), let album = model.library.albums.first(where: { $0.title == (open ?? play) }) {
            // "1,3,4" = track numbers within the album
            let numbers = Set(select.split(separator: ",").compactMap { Int($0) })
            let tracks = model.library.tracks(albumKey: album.key).filter { select == "all" || numbers.contains($0.trackNumber ?? -1) }
            model.selectedTrackIDs = Set(tracks.compactMap(\.id))
        }
        // `-VespertineSelectSong "<title>"`: select songs by title (shows their details or analysis without playing).
        if let title = d.string(forKey: "VespertineSelectSong") {
            model.selectedTrackIDs = Set(model.library.allTracks().filter { $0.title == title }.compactMap(\.id))
        }
        if let tab = d.string(forKey: "VespertineInspectorTab") {
            model.inspectorTab = InspectorTab.allCases.first { $0.rawValue.lowercased().hasPrefix(tab.lowercased()) } ?? .nowPlaying
        }
        if let query = d.string(forKey: "VespertineSearch") { model.searchText = query }
        // `-VespertineCycleDevices "FiiO|AirPods" -VespertineCycleEvery 6 -VespertineCycleCount 8`: switch outputs the way
        // the picker does, on a timer, to reproduce switching problems (see the org.szeremeta.vespertine.player log).
        if let names = d.string(forKey: "VespertineCycleDevices")?.split(separator: "|").map(String.init), !names.isEmpty {
            let every = max(1, d.double(forKey: "VespertineCycleEvery") == 0 ? 6 : d.double(forKey: "VespertineCycleEvery"))
            let count = d.integer(forKey: "VespertineCycleCount") == 0 ? 8 : d.integer(forKey: "VespertineCycleCount")
            Task {
                for i in 0..<max(0, count) {
                    try? await Task.sleep(for: .seconds(every))
                    let name = names[i % names.count]
                    let device = model.devices.devices.first { $0.name.localizedCaseInsensitiveContains(name) }
                    print("[qa] switch \(i + 1): \(name) → \(device?.name ?? "not listed") at \(Date())")
                    if let device { model.selectDevice(device.uid) }
                }
            }
        }
        // `-VespertineSkipBurst 8 -VespertineSkipEvery 0.15 -VespertineSkipAfter 4`: press Next quickly, the way you
        // skip through a shuffle, then report what plays (queue, engine and signal path should agree on the last one).
        if d.integer(forKey: "VespertineSkipBurst") > 0 {
            let count = d.integer(forKey: "VespertineSkipBurst")
            let every = d.double(forKey: "VespertineSkipEvery") == 0 ? 0.15 : d.double(forKey: "VespertineSkipEvery")
            let after = d.double(forKey: "VespertineSkipAfter") == 0 ? 4 : d.double(forKey: "VespertineSkipAfter")
            setvbuf(stdout, nil, _IOLBF, 0)   // lines reach a log file even if the run is killed
            Task {
                let player = model.player
                try? await Task.sleep(for: .seconds(after))
                let start = Date()
                for i in 0..<count {
                    player.next()
                    print("[qa] skip \(i + 1) at \(String(format: "%.2f", Date().timeIntervalSince(start))) s → \(player.current?.track.title ?? "-")")
                    try? await Task.sleep(for: .seconds(every))
                }
                for _ in 0..<24 {
                    try? await Task.sleep(for: .milliseconds(500))
                    let rate = player.signalPath.map { SampleRate.format($0.source.sampleRate) } ?? "-"
                    let playing = player.engine.snapshot.item.flatMap { item in player.queue.first { $0.id == item.id } }?.track.title ?? "-"
                    print("[qa] \(String(format: "%5.1f", Date().timeIntervalSince(start))) s: queue \(player.current?.track.title ?? "-") · engine \(playing) · path \(rate) kHz · \(player.state)")
                }
                player.stop()
                print("[qa] skip burst done")
            }
        }
        switch d.string(forKey: "VespertineOpenSheet") {
        case "findMusic": model.showFindMusic = true
        case "enrich": model.enrichAlbumKeys = []
        case "connectServer": model.showConnectServer = true
        case "outputs":
            // The output list, as the output chip opens it, in a window of its own (a popover isn't drawn by -VespertineSnapshot).
            showForQA(titled: "Outputs", width: 360, height: 1100, model: model) { ScrollView { DevicePicker() } }
            // What the list shows under it for a chosen network player (its notes), which a screen-high window cuts off.
            showForQA(titled: "Output Details", width: 360, height: 760, model: model) { QAChosenRendererDetails() }
        case "spatialExport":
            if let album = model.library.albums.first(where: { $0.title == (open ?? play) }) {
                model.spatialExportTracks = model.library.tracks(albumKey: album.key)
            }
        default: break
        }
    }

    private static var qaWindows: [NSWindow] = []

    /// A view of the app in a window of its own, for a snapshot. The window is kept for as long as the app runs.
    private static func showForQA(titled title: String, width: Double, height: Double, model: AppModel, @ViewBuilder content: () -> some View) {
        let window = NSWindow(contentViewController: NSHostingController(rootView: content().environment(model).preferredColorScheme(.dark)))
        window.title = title
        window.styleMask = [.titled, .closable, .resizable]
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: width, height: height))
        window.makeKeyAndOrderFront(nil)
        qaWindows.append(window)
    }

    /// A group of pretend two-channel DACs for `-VespertineSpeakerGroupsDemo`: a quad on two, a 5.1 on three, a 7.1.4 on six, in a
    /// 5.2 by 4.4 m room with a 2.5 m ceiling, the seat a little behind its middle.
    private static func demoSpeakerGroup(_ layout: String, fillsRoom: Bool) -> SpeakerGroup {
        // Role, degrees from straight ahead, metres from the seat across the floor, metres above the floor (nil: at the ears).
        let places: [(SpeakerRole, Double, Double, Double?)] = switch layout {
        case "7.1.4":
            [(.frontLeft, -30, 2.2, nil), (.frontRight, 30, 2.2, nil), (.center, 0, 2.1, 1.0), (.lfe, 18, 2.3, 0.2), (.sideLeft, -90, 1.9, nil),
             (.sideRight, 90, 1.9, nil), (.backLeft, -145, 1.9, nil), (.backRight, 145, 1.9, nil), (.topFrontLeft, -40, 1.5, 2.5),
             (.topFrontRight, 40, 1.5, 2.5), (.topBackLeft, -140, 1.4, 2.5), (.topBackRight, 140, 1.4, 2.5)]
        case "5.1":
            [(.frontLeft, -30, 2.2, nil), (.frontRight, 30, 2.2, nil), (.center, 0, 2.1, 1.0), (.lfe, 18, 2.3, 0.2), (.sideLeft, -110, 1.8, 1.5),
             (.sideRight, 110, 1.8, 1.5)]
        default:
            [(.frontLeft, -32, 2.2, nil), (.frontRight, 32, 2.2, nil), (.backLeft, -140, 1.8, 1.6), (.backRight, 140, 1.8, 1.6)]
        }
        let names = ["Fosi Audio ZD3", "FiiO K11", "Topping E30 II", "SMSL SU-1", "Schiit Modi", "iFi Zen DAC"]
        let members = (0..<(places.count + 1) / 2).map { SpeakerGroup.Member(deviceUID: "demo-dac-\($0)", name: names[$0 % names.count], channelCount: 2) }
        var group = SpeakerGroup(id: UUID(uuidString: "5EA4E700-0000-4000-8000-00000000D3A0")!, name: layout == "quad" || places.count == 4 ? "Living Room" : "Cinema",
                                 members: members, clockLeaderUID: members[0].deviceUID,
                                 listener: Listener(position: Point2D(x: 0, y: -0.4)), room: RoomOutline(width: 5.2, depth: 4.4, height: 2.5))
        for (index, place) in places.enumerated() {
            let bearing = place.1 * .pi / 180
            let speaker = SpeakerGroup.Speaker(role: place.0, deviceUID: members[index / 2].deviceUID, channel: index % 2,
                                               position: Point2D(x: group.listener.position.x + place.2 * sin(bearing), y: group.listener.position.y + place.2 * cos(bearing)))
            group.speakers.append(speaker)
            group = RoomCanvas.move(speaker: speaker.id, to: speaker.position, in: group)
            if let height = place.3 { group = RoomCanvas.setHeight(speaker: speaker.id, aboveFloor: height, in: group) }
        }
        if fillsRoom {
            group = GroupPolicies.setRoomRender(true, in: group)
            group = RoomCanvas.sizeListeningArea(width: 3.4, depth: 2.6, in: group)
            group = RoomCanvas.moveListeningArea(to: Point2D(x: 0, y: -0.5), in: group)
        }
        return group
    }

    /// The visualizer window, when there is one on screen.
    private static var visualizerWindow: NSWindow? { NSApp.windows.first { $0.title == "Visualizer" } }

    private static func metalView(in view: NSView?) -> VisualizerMTKView? {
        guard let view else { return nil }
        if let metal = view as? VisualizerMTKView { return metal }
        for sub in view.subviews { if let found = metalView(in: sub) { return found } }
        return nil
    }

    private static func menuItem(titled title: String, in menu: NSMenu?) -> NSMenuItem? {
        for item in menu?.items ?? [] {
            if item.title == title, item.action != nil || item.hasSubmenu == false { return item }
            if let found = menuItem(titled: title, in: item.submenu) { return found }
        }
        return nil
    }

    static func runVisualizerScript(_ script: String, model: AppModel, openWindow: OpenWindowAction?) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        model.settings.visualizerEnabled = true
        var left = [Float](repeating: 0, count: 2048), right = left
        for step in script.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            let name = step.split(separator: ":", maxSplits: 1).first.map(String.init) ?? step
            let arg = step.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init)
            switch name {
            case "play":
                for _ in 0..<240 where model.player.current == nil || !model.player.isPlaying { try? await Task.sleep(for: .milliseconds(250)) }
                print("[viz] \(step): playing \(model.player.current?.track.title ?? "nothing")")
            case "wait": try? await Task.sleep(for: .seconds(Double(arg ?? "1") ?? 1))
            case "open":
                // The Window menu's Visualizer item, as a click on it does (the hooks may not have an `openWindow`).
                if let openWindow { openWindow(id: "visualizer"); print("[viz] open requested") }
                else if let item = menuItem(titled: "Visualizer", in: NSApp.mainMenu), let menu = item.menu {
                    menu.performActionForItem(at: menu.index(of: item)); print("[viz] open requested (menu)")
                } else { print("[viz] open: no Visualizer menu item") }
            case "close":
                if let w = visualizerWindow { w.performClose(nil); print("[viz] close requested") } else { print("[viz] close: no window") }
            case "next": model.player.next(); print("[viz] next → \(model.player.current?.track.title ?? "-")")
            case "prev": model.player.previous(); print("[viz] previous → \(model.player.current?.track.title ?? "-")")
            case "probe":
                let frame = model.visualizer.feed.frame, stats = model.visualizer.feed.stats
                let read = model.player.engine.copyVisualizerTap(left: &left, right: &right)
                let window = visualizerWindow
                let metal = window.flatMap { metalView(in: $0.contentView) }
                print("[viz] view: isPaused \(metal.map { String($0.isPaused) } ?? "no view") · occlusion visible \(window.map { String($0.occlusionState.contains(.visible)) } ?? "-") · frames drawn \(metal?.drawCount ?? -1)")
                print(String(format: "[viz] probe %@: song %@ · showing %d · window %@ visible %@ · feed frames %d · frame.time %.3f · bands Σ %.3f · rms %.1f/%.1f dB · tap position %@ rate %.0f",
                             arg ?? "", model.player.current?.track.title ?? "-", model.visualizer.showing,
                             window.map { "#\($0.windowNumber)" } ?? "none", window.map { String($0.isVisible) } ?? "-", stats.frames, frame.time,
                             frame.bands.reduce(0, +), frame.rmsDB.x, frame.rmsDB.y,
                             read.map { String($0.position) } ?? "nil", read?.sampleRate ?? 0))
            case "shot":
                let window = visualizerWindow
                print("[viz] shot \(arg ?? "") window \(window.map { String($0.windowNumber) } ?? "none")")
                try? await Task.sleep(for: .seconds(1.5))   // time for an outside capture
            case "quit": NSApp.terminate(nil)
            default: print("[viz] unknown step \(step)")
            }
        }
        print("[viz] script done")
    }

    /// "genre=Jazz|Blues;decade=1970;sampleRate=96000;format=flac|dsd;flags=bits24,favorite" → a filter.
    static func filter(_ spec: String) -> LibraryFilter {
        var f = LibraryFilter()
        for part in spec.split(separator: ";") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2 else { continue }
            let values = pair[1].split(separator: "|").map(String.init)
            if pair[0] == "flags" {
                f.flags = Set(pair[1].split(separator: ",").compactMap { FilterFlag(rawValue: String($0)) })
            } else if let facet = Facet(rawValue: pair[0]) {
                f[facet] = Set(values.map { facet == .genre ? Genres.key($0) : facet == .artist ? $0.lowercased() : $0 })
            }
        }
        return f
    }

    /// Renders every visible window (including its title bar) to `<dir>/<n>-<title>.png`.
    /// Works while the screen is locked because it draws the view hierarchy itself.
    static func snapshotLoop(to directory: String, delay: Double, repeats: Int) async {
        let dir = URL(fileURLWithPath: (directory as NSString).expandingTildeInPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for n in 1...repeats {
            try? await Task.sleep(for: .seconds(delay > 0 ? delay : 4))
            for window in NSApp.windows where window.isVisible && window.frame.width > 200 {
                guard let view = window.contentView?.superview ?? window.contentView else { continue }
                guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: rep)
                let name = window.title.isEmpty ? "window" : window.title.replacingOccurrences(of: "/", with: "-")
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(n)-\(name).png"))
            }
        }
        print("[qa] snapshot done")
        guard LaunchArguments().bool(forKey: "VespertineQuitAfterSnapshot") else { return }
        // A window with a sheet up (the loopback test's) holds the quit off, so the sheets close first. Should the
        // app still be here a moment later, a QA run ends anyway.
        for window in NSApp.windows { if let sheet = window.attachedSheet { window.endSheet(sheet) } }
        NSApp.terminate(nil)
        try? await Task.sleep(for: .seconds(3))
        exit(0)
    }
}

/// QA only (`-VespertineEditSpeakerGroup lower|policies`): the speaker group editor's sections under the room, as the editor shows them.
private struct SpeakerGroupEditorLowerHalf: View {
    let groups: SpeakerGroupsModel
    @State var group: SpeakerGroup
    var policies = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if policies {
                    MemberVolumeView(group: group)
                    SpeakerPoliciesView(group: $group)
                } else {
                    GroupOutputsView(group: $group)
                    ChannelMapGrid(group: $group)
                }
            }
            .padding(20)
        }
        .onChange(of: group) { _, new in groups.upsert(new) }
    }
}

/// `-VespertineOpenSheet outputs`: the chosen network player's details, once it has been found.
private struct QAChosenRendererDetails: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            if let renderer = model.chosenRenderer { RendererDetails(renderer: renderer).padding(.vertical, 12) }
        }
    }
}

// MARK: - TIDAL live pass

/// `-VespertineTidalLive <dir>`: on a test library only, the live pass against the real TIDAL, with the build's or the listener's
/// client and the sign-in held in memory (a rebuilt test copy would otherwise be asked about the Keychain item it made). Turns
/// TIDAL on, then reads commands, one a line, as they are added to `<dir>/cmd`, and prints what happens (`[live]` lines):
///   signin page|code · status · quality max|lossless|high · search <text> · album <id> · artist <id> · collection ·
///   heart <albumID> · unheart <albumID> · play <albumID> <trackID> · seek <seconds> · pause · resume · next · stop ·
///   probe <label> · watch <seconds> · inspector on|off · settings · wait <seconds> · quit ·
///   adopt <credential file> (a sign-in made outside the app) · atmos on|off (the Dolby Atmos switch)
/// A sign-in shows the real sign-in sheet in a window. Its page address or code is written to `<dir>/challenge.txt`; for the
/// page, the address it ended on is read from `<dir>/redirect.txt` when someone who finished it there writes it (the file is
/// then emptied).
extension DeveloperHooks {
    static func runTidalLive(_ model: AppModel, dir: String) async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let folder = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
        let commands = folder.appending(path: "cmd")
        model.streaming.setOn(true, Tidal.providerID)
        print("[live] tidal on: available \(model.streaming.tidal.credentials != nil) · methods \(model.streaming.tidal.credentials?.methods ?? [])")
        var done = 0
        while true {
            try? await Task.sleep(for: .milliseconds(500))
            let lines = ((try? String(contentsOf: commands, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            let complete = lines.count - 1   // the last piece has no newline yet
            while done < complete {
                let line = lines[done]
                done += 1
                guard !line.isEmpty, !line.hasPrefix("#") else { continue }
                print("[live] > \(line)")
                await liveCommand(line, model: model, folder: folder)
            }
        }
    }

    private static func liveCommand(_ line: String, model: AppModel, folder: URL) async {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let name = parts[0], arg = parts.count > 1 ? parts[1] : ""
        let account = model.streaming.tidalAccount()
        do {
            switch name {
            case "signin":
                await liveSignIn(arg == "code" ? .deviceCode : .browser, model: model, folder: folder)
            case "status":
                for source in model.streaming.accounts(Tidal.providerID) {
                    let state = model.streaming.state(source)
                    print("[live] account \(source.displayName): session \(String(describing: state.session)) · limit \(String(describing: state.limit)) · syncing \(state.syncing) · last sync \(state.lastSync.map { "\($0.added) added, \($0.updated) updated, \($0.removed) removed, \($0.playlists) playlists" } ?? "-") · problem \(state.problem ?? "-")")
                }
                print("[live] ceiling \(String(describing: model.streaming.quality(Tidal.providerID)))")
            case "quality":
                let quality: StreamQuality = arg == "high" ? .high : arg == "lossless" ? .lossless : .max
                model.streaming.setQuality(quality, Tidal.providerID)
                print("[live] ceiling now \(String(describing: model.streaming.quality(Tidal.providerID)))")
            case "search":
                model.path = []
                model.searchTidal = true
                model.searchText = arg
                guard let (_, provider) = account else { print("[live] not signed in"); return }
                let page = try await provider.searchCatalogue(arg, limit: 12)
                for artist in page.artists.prefix(4) { print("[live] artist \(artist.id) \(artist.name)") }
                for album in page.albums.prefix(10) { print("[live] album \(album.id) \"\(album.title)\" · \(album.artist ?? "-") · \(album.quality) atmos \(album.hasAtmos) · \(album.songCount ?? 0) songs") }
                for song in page.songs.prefix(10) { print("[live] song \(song.id) \"\(song.title)\" · \(song.artist ?? "-") · album \(song.albumId ?? "-") · \(song.suffix ?? "-") \(song.bitDepth ?? 0)/\(Int(song.sampleRate ?? 0))") }
            case "album":
                guard let (_, provider) = account else { print("[live] not signed in"); return }
                let page = try await provider.albumPage(arg)
                print("[live] album \(page.album.id) \"\(page.album.title)\" · \(page.album.artist ?? "-") · \(page.album.quality) atmos \(page.album.hasAtmos) · in collection \(page.inCollection)")
                for song in page.songs { print("[live]   \(song.discNumber ?? 1)-\(song.trackNumber ?? 0) \(song.id) \"\(song.title)\" \(Int(song.duration)) s · \(song.suffix ?? "-") \(song.bitDepth ?? 0)/\(Int(song.sampleRate ?? 0))") }
                model.searchText = ""
                model.path = []
                model.openTidalAlbum(arg)
            case "artist":
                model.searchText = ""
                model.path = []
                model.openTidalArtist(arg)
            case "collection":
                guard let (source, _) = account, let id = source.id else { print("[live] not signed in"); return }
                model.searchText = ""
                model.sidebar = .source(id)
            case "heart", "unheart":
                guard let (source, provider) = account else { print("[live] not signed in"); return }
                try await provider.setStarred(name == "heart", albumID: arg)
                model.streaming.sync(source)
                for _ in 0..<240 {
                    try? await Task.sleep(for: .milliseconds(250))
                    if !model.streaming.state(source).syncing { break }
                }
                let state = model.streaming.state(source)
                print("[live] \(name) \(arg): done · last sync \(state.lastSync.map { "\($0.added) added, \($0.removed) removed" } ?? "-") · problem \(state.problem ?? "-")")
            case "play":
                guard let (_, provider) = account else { print("[live] not signed in"); return }
                let ids = arg.split(separator: " ").map(String.init)
                guard ids.count == 2 else { print("[live] play <albumID> <trackID>"); return }
                let page = try await provider.albumPage(ids[0])
                guard let index = page.songs.firstIndex(where: { $0.id == ids[1] }) else { print("[live] no song \(ids[1]) on \(ids[0])"); return }
                model.playTidal(page.songs, startAt: index)
                print("[live] playing \"\(page.songs[index].title)\" from \"\(page.album.title)\"")
            case "seek":
                model.player.seek(to: Double(arg) ?? 0)
            case "pause":
                model.player.pause()
            case "resume":
                if !model.player.isPlaying { model.player.togglePlayPause() }
            case "next":
                model.player.next()
            case "stop":
                model.player.stop()
            case "probe":
                print(liveProbe(model, arg))
            case "watch":
                await liveWatch(model, seconds: Double(arg) ?? 30)
            case "inspector":
                model.showInspector = arg != "off"
            case "settings":
                showForQA(titled: "TIDAL Settings live", width: 640, height: 860, model: model) {
                    Form { TidalSettingsSection() }.formStyle(.grouped)
                }
            case "adopt":
                let file = URL(fileURLWithPath: (arg as NSString).expandingTildeInPath)
                guard let data = try? Data(contentsOf: file) else { print("[live] adopt: can't read the file"); return }
                print("[live] adopt: \(model.streaming.adoptTidalCredentialForQA(data) ? "signed in" : "not a TIDAL credential")")
            case "atmos":
                model.streaming.setImmersive(arg != "off", Tidal.providerID)
                print("[live] atmos now \(model.streaming.immersive(Tidal.providerID) ? "on" : "off")")
            case "wait":
                try? await Task.sleep(for: .seconds(Double(arg) ?? 1))
            case "quit":
                NSApp.terminate(nil)
            default:
                print("[live] unknown command \(name)")
            }
        } catch {
            print("[live] \(name) failed: \(error.localizedDescription)")
        }
    }

    private static func liveSignIn(_ method: SignInMethod, model: AppModel, folder: URL) async {
        let challengeFile = folder.appending(path: "challenge.txt"), redirectFile = folder.appending(path: "redirect.txt")
        let flow = ServiceSignIn(Tidal.providerID, source: model.streaming.accounts(Tidal.providerID).first, streaming: model.streaming)
        showForQA(titled: "TIDAL Sign-In live", width: 440, height: method == .browser ? 604 : 420, model: model) {
            TidalSignInSheet(source: nil, preview: flow)
        }
        flow.start(method)
        var last: ServiceSignIn.Phase?
        while true {
            try? await Task.sleep(for: .milliseconds(500))
            let phase = flow.phase
            if phase != last {
                last = phase
                switch phase {
                case .page(let url, let prefix):
                    try? "page\n\(url.absoluteString)\n\(prefix)\n".write(to: challengeFile, atomically: true, encoding: .utf8)
                    print("[live] sign-in: page ready (challenge.txt)")
                case .code(let code, let url, let expires):
                    try? "code\n\(code)\n\(url.absoluteString)\n\(ISO8601DateFormatter().string(from: expires))\n".write(to: challengeFile, atomically: true, encoding: .utf8)
                    print("[live] sign-in: code ready (challenge.txt), expires \(expires)")
                case .done(let user, let limit):
                    print("[live] sign-in: done · \(user.isEmpty ? "-" : "signed in") · limit \(String(describing: limit))")
                    return
                case .failed(let message, _):
                    print("[live] sign-in: failed · \(message)")
                    return
                default:
                    print("[live] sign-in: \(phase)")
                }
            }
            if case .page = phase, let text = try? String(contentsOf: redirectFile, encoding: .utf8),
               let first = text.split(separator: "\n").first.map({ $0.trimmingCharacters(in: .whitespaces) }), !first.isEmpty {
                try? "".write(to: redirectFile, atomically: true, encoding: .utf8)
                if let url = URL(string: first) {
                    print("[live] sign-in: redirect read; caught \(flow.pageWent(to: url))")
                } else {
                    print("[live] sign-in: redirect.txt isn't an address")
                }
            }
        }
    }

    static func liveProbe(_ model: AppModel, _ label: String) -> String {
        let player = model.player
        var line = String(format: "[live] probe %@: \"%@\" %.1f/%.1f s · %@", label, player.current?.track.title ?? "-", player.position, player.duration,
                          String(describing: player.state))
        if let delivery = player.streamDelivery {
            line += " · delivery \"\(delivery.title)\" \"\(delivery.summary)\" note \(delivery.note ?? "-") · tier \(delivery.quality) asked \(delivery.asked) codec \(delivery.codec) \(delivery.bitDepth.map { "\($0)-bit" } ?? "-") \(delivery.sampleRate.map { "\($0) Hz" } ?? "-") atmos \(delivery.isAtmos) protected \(delivery.protected) atmosMix \(delivery.atmosMix.map { "\($0)" } ?? "-") rewrapped \(delivery.rewrapped) .\(delivery.fileExtension)"
        } else {
            line += " · delivery -"
        }
        if let path = player.signalPath {
            line += " · source \(path.source.codec) \(path.source.bitDepth.map { "\($0)-bit" } ?? "-") \(Int(path.source.sampleRate)) Hz \(path.source.channels) ch · decoder \(path.decoderName) · device \(path.deviceName) at \(Int(path.applied.sampleRate)) Hz \(path.applied.physicalBitDepth)-bit integer \(path.applied.physicalIsInteger) exclusive \(path.applied.exclusive) · bit-perfect \(path.isBitPerfect) · concealed \(path.concealedFrames) · converted \(path.convertedByServer) · next \(String(describing: path.transition?.next))"
        } else {
            line += " · path -"
        }
        if let rendering = player.systemRendering { line += " · macOS renders: \(rendering)" }
        line += " · underruns \(player.underruns) · buffering \(player.buffering)"
        return line
    }

    /// Prints each change of song (where the last one was when it changed), each new underrun, and the path every 5 s.
    private static func liveWatch(_ model: AppModel, seconds: Double) async {
        let player = model.player
        let end = Date().addingTimeInterval(seconds)
        var song = player.current?.id, title = player.current?.track.title ?? "-"
        var position = player.position, duration = player.duration, underruns = player.underruns, buffering = player.buffering
        var ticks = 0
        while Date() < end {
            try? await Task.sleep(for: .milliseconds(50))
            if player.current?.id != song {
                print(String(format: "[live] change: \"%@\" last seen at %.2f of %.2f s → \"%@\" at %.2f s · underruns %d → %d · buffering %@",
                             title, position, duration, player.current?.track.title ?? "-", player.position, underruns, player.underruns, String(player.buffering)))
                song = player.current?.id
                title = player.current?.track.title ?? "-"
            }
            if player.underruns != underruns { print(String(format: "[live] underruns %d at %.2f s", player.underruns, player.position)) }
            if player.buffering != buffering { print(String(format: "[live] buffering %@ at %.2f s", String(player.buffering), player.position)) }
            position = player.position
            duration = player.duration
            underruns = player.underruns
            buffering = player.buffering
            ticks += 1
            if ticks % 100 == 0 { print(liveProbe(model, "watch")) }
        }
        print(liveProbe(model, "watch end"))
    }
}
