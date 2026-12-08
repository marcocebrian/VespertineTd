//
// Vespertine Remote: the remote for one Mac: Now Playing, the library, the queue and the outputs.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI
import VespertineRemoteClient
import VespertineRemoteProtocol
import VespertineShare

struct RemoteView: View {
    @Environment(RemoteAppModel.self) private var model
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    let session: RemoteSession
    @State private var destination: RemoteDestination = .nowPlaying
    @State private var visibility: NavigationSplitViewVisibility = .all
    @State private var showingSettings = false
    @State private var feedback = CommandFeedback()
    /// The library's counts and sources, for the sidebar.
    @State private var overview: LibraryOverview?

    var body: some View {
        GeometryReader { geometry in
            if RemoteLayout.usesSidebar(regularWidth: sizeClass == .regular, width: geometry.size.width) {
                splitView.accessibilityIdentifier("regular-layout")
            } else {
                VStack(spacing: 0) {
                    ConnectionBanner(session: session)
                    tabs
                }
                .accessibilityIdentifier("compact-layout")
            }
        }
        .background(Palette.base.ignoresSafeArea())
        .sheet(isPresented: $showingSettings) { SettingsView() }
        .feedback(feedback)
        .handOff()
        // Play On, from Now Playing or the mini player, over whatever is showing.
        .sheet(isPresented: Binding(get: { model.showingPlayOn }, set: { model.showingPlayOn = $0 })) {
            PlayOnView(session: session).withoutMiniPlayer()
        }
        .onAppear {
            destination = .starting(at: model.startScreen)
            // A launch straight to Play On, on a phone: it opens over Now Playing.
            if destination == .output, sizeClass != .regular {
                model.showingPlayOn = true
            }
        }
        // A banner's or Settings' "Sources" button.
        .onChange(of: model.sourcesAsked) { destination = .sources }
        // Again whenever a page is chosen: a heart or a scan since then shows in the counts.
        .task(id: "\(session.isConnected)#\(destination.id)#\(model.libraryRevision)") {
            if case .library(let loaded) = await session.send(.library) { overview = loaded }
        }
    }

    private var splitView: some View {
        let sidebar = RemoteLayout.sidebarWidth(accessibilityText: typeSize.isAccessibilitySize)
        return NavigationSplitView(columnVisibility: $visibility) {
            List(selection: Binding<RemoteDestination?>(get: { destination }, set: {
                if let selected = $0 { destination = selected }
            })) {
                Section {
                    sidebarLink(.nowPlaying)
                    sidebarLink(.queue)
                }
                // With several sources: all of them, or one.
                if !model.sourceChips.isEmpty {
                    Section { SourceChips() }
                        .listRowBackground(Color.clear)
                }
                // The Mac's sidebar: its Library pages in its order, then the playlists and the sources.
                Section("Library") {
                    sidebarLink(.library, count: overview?.albums)
                    sidebarLink(.artists, count: overview?.artists)
                    sidebarLink(.songs, count: overview?.songs)
                    sidebarLink(.genres, count: overview?.genres)
                    sidebarLink(.recentlyAdded)
                    sidebarLink(.favorites, count: overview?.favorites)
                    // Playlists are the Mac's: a share has none, and is its own only source.
                    if !session.isShare { sidebarLink(.playlists, count: overview?.playlists) }
                    if !session.isDemo { sidebarLink(.kept) }
                }
                // The Mac's own folders, under its name: "Sources" is this app's Macs, shares and folders.
                if !session.isShare, let sources = overview?.sources, !sources.isEmpty {
                    Section(header: Text(verbatim: model.macInUse?.name ?? session.pairing.name)) {
                        ForEach(sources) { source in
                            NavigationLink(value: RemoteDestination.source(source.id)) { SourceLabel(source: source, selected: destination == .source(source.id)) }
                                .accessibilityIdentifier("sidebar-source")
                                .hoverEffect(.highlight)
                        }
                    }
                }
                Section {
                    sidebarLink(.output)
                    // The Macs, shares and folders the library is made of, and adding more.
                    sidebarLink(.sources)
                }
            }
            .listStyle(.sidebar)
            .obsidianList()
            .navigationTitle(session.pairing.name)
            .navigationSplitViewColumnWidth(min: sidebar.min, ideal: sidebar.ideal, max: sidebar.max)
        } detail: {
            VStack(spacing: 0) {
                ConnectionBanner(session: session)
                regularDetail.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(Palette.base)
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    navigationMenu
                    Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                        .accessibilityLabel("Settings")
                        .keyboardShortcut(",", modifiers: .command)
                }
            }
        }
        .navigationSplitViewStyle(.balanced)
    }

    private func sidebarLink(_ place: RemoteDestination, count: Int? = nil) -> some View {
        NavigationLink(value: place) { CountedLabel(title: place.title, symbol: place.symbol, count: count, selected: destination == place) }
            .accessibilityIdentifier("sidebar-" + place.id)
            .hoverEffect(.highlight)
    }

    @ViewBuilder private var regularDetail: some View {
        switch destination {
        case .nowPlaying:
            NavigationStack {
                NowPlayingView(session: session).navigationTitle("Now Playing")
                    .navigationBarTitleDisplayMode(.inline)
            }
        case .queue:
            QueueView(session: session).readablePane()
                .miniPlayer(session: session) { destination = .nowPlaying }
        case .output:
            PlayOnView(session: session, sheet: false).readablePane()
                .miniPlayer(session: session) { destination = .nowPlaying }
        case .sources:
            SourcesView()
                .miniPlayer(session: session) { destination = .nowPlaying }
        case .library, .artists, .songs, .genres, .recentlyAdded, .favorites, .playlists, .kept, .source:
            LibraryView(session: session, section: destination)
                .id("\(destination.id)#\(model.libraryRevision)")
                .miniPlayer(session: session) { destination = .nowPlaying }
        }
    }

    private var tabs: some View {
        TabView(selection: Binding(get: { destination.compactTab }, set: { destination = $0 })) {
            NowPlayingView(session: session)
                .tabItem { Label("Now Playing", systemImage: "play.circle") }
                .tag(RemoteDestination.nowPlaying)
            LibraryView(session: session, section: destination.isLibrary && destination != .library ? destination : nil)
                // A share's scan found new or changed songs: the lists are loaded again.
                .id(model.libraryRevision)
                .miniPlayer(session: session) { destination = .nowPlaying }
                .tabItem { Label("Library", systemImage: "square.stack") }
                .tag(RemoteDestination.library)
            QueueView(session: session)
                .miniPlayer(session: session) { destination = .nowPlaying }
                .tabItem { Label("Queue", systemImage: "list.bullet") }
                .tag(RemoteDestination.queue)
            SourcesView()
                .miniPlayer(session: session) { destination = .nowPlaying }
                .tabItem { Label("Sources", systemImage: RemoteDestination.sources.symbol) }
                .tag(RemoteDestination.sources)
        }
    }

    private var navigationMenu: some View {
        Menu {
            Button("Now Playing") { destination = .nowPlaying }.keyboardShortcut("1")
            Button("Library") { destination = .library }.keyboardShortcut("2")
            Button("Queue") { destination = .queue }.keyboardShortcut("3")
            Button("Play On") { destination = .output }.keyboardShortcut("4")
            Button("Sources") { destination = .sources }.keyboardShortcut("5")
            Divider()
            Button("Play / Pause") { feedback.run(session, .playPause) }.keyboardShortcut("p")
                .disabled(!session.canControl)
            Button("Next") { feedback.run(session, .next) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                .disabled(!session.canControl)
            Button("Previous") { feedback.run(session, .previous) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                .disabled(!session.canControl)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("Navigation and Playback")
    }
}

/// What's playing, in one line above the tab bar; a tap opens Now Playing.
struct MiniPlayer: View {
    let session: RemoteSession
    let open: () -> Void
    @State private var feedback = CommandFeedback()

    var body: some View {
        if let track = session.shownPlayer?.nowPlaying?.track {
            HStack(spacing: 12) {
                Button(action: open) {
                    HStack(spacing: 12) {
                        ArtworkView(key: track.artworkKey, size: 160, cornerRadius: 5).frame(width: 40, height: 40)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(track.title).font(.serif(.subheadline, weight: .medium)).foregroundStyle(Palette.text).lineLimit(1)
                            if let converting = session.phone?.playback.preparing {
                                Text(PlayTarget.preparing(converting.kind, progress: converting.progress, share: session.isShare)).font(.caption).foregroundStyle(Palette.brass).lineLimit(1)
                            } else {
                                Text(track.artist).font(.caption).foregroundStyle(Palette.text2).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Now Playing: \(track.title), \(track.artist)"))
                .accessibilityHint(Text("Opens Now Playing"))
                HStack(spacing: 12) {
                    // Where it plays, a tap from changing it.
                    PlayOnButton(session: session, symbolOnly: true).foregroundStyle(Palette.text2)
                    Button { feedback.run(session, .playPause) } label: {
                        Image(systemName: session.shownPlayer?.playback == .playing ? "pause.fill" : "play.fill")
                            .font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(session.shownPlayer?.playback == .playing ? Text("Pause") : Text("Play"))
                    Button { feedback.run(session, .next) } label: {
                        Image(systemName: "forward.fill").font(.body).frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text("Next"))
                }
                .playbackDirection()
            }
            .buttonStyle(.plain)
            .foregroundStyle(Palette.text)
            .disabled(!session.canControl)
            .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 7)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(alignment: .bottom) { MiniProgress(session: session).padding(.horizontal, 14).playbackDirection() }
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairlineStrong, lineWidth: 0.5))
            .frame(maxWidth: 760)
            .padding(.horizontal, 10).padding(.bottom, 6)
            .frame(maxWidth: .infinity)
            .sensoryFeedback(.impact(weight: .light), trigger: session.shownPlayer?.playback)
            .dynamicTypeSize(...RemoteLayout.miniPlayerLargestText)
        }
    }
}

private struct MiniProgress: View {
    let session: RemoteSession

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let played = RemoteLayout.played(position: session.shownPlayer?.expectedPosition(at: context.date) ?? 0,
                                             duration: session.shownPlayer?.duration ?? 0)
            GeometryReader { geometry in
                Capsule().fill(Palette.brass)
                    .frame(width: max(0, geometry.size.width) * played, height: 1.5)
            }
            .frame(height: 1.5)
        }
        .accessibilityHidden(true)
    }
}

extension View {
    /// Keeps the mini player above the tab bar on this tab, and tells every list inside how much room it takes
    /// (`clearsMiniPlayer`), so their last rows scroll clear of it.
    func miniPlayer(session: RemoteSession, open: @escaping () -> Void) -> some View {
        modifier(MiniPlayerHost(session: session, open: open))
    }

    /// On a list or a scrolling page: its end stops above the mini player rather than under it. A safe-area inset set
    /// outside a navigation stack doesn't reach the lists inside it, which left the last row of Output under the player.
    func clearsMiniPlayer() -> some View { modifier(ClearsMiniPlayer()) }

    /// For a sheet shown from a screen that has the mini player: the sheet covers it, so nothing needs clearing.
    func withoutMiniPlayer() -> some View { environment(\.miniPlayerClearance, 0) }
}

extension EnvironmentValues {
    /// The height the mini player takes at the bottom of this screen (0 when it isn't showing).
    @Entry var miniPlayerClearance: CGFloat = 0
}

private struct MiniPlayerHost: ViewModifier {
    let session: RemoteSession
    let open: () -> Void
    @State private var height: CGFloat = 0

    /// How far above the mini player (or the tab bar, with none) the ground fades in.
    static let fade: CGFloat = 24

    func body(content: Content) -> some View {
        content
            // The last row stops above the fade, not in it.
            .environment(\.miniPlayerClearance, height + Self.fade)
            // The tab bar floats, and the mini player above it: the rows that scrolled under them showed in the gap
            // between the two and below the tab bar, and read as clutter. The ground fades in behind both instead.
            .overlay {
                GeometryReader { geometry in
                    LinearGradient(stops: [.init(color: Palette.base.opacity(0), location: 0),
                                           .init(color: Palette.base.opacity(0.94), location: min(0.5, Self.fade * 2 / max(1, height + Self.fade))),
                                           .init(color: Palette.base, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: height + Self.fade + geometry.safeAreaInsets.bottom)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .ignoresSafeArea(edges: .bottom)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
            .overlay(alignment: .bottom) {
                MiniPlayer(session: session, open: open)
                    // One container named "mini-player", its buttons keeping their own names (Play On's among them).
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("mini-player")
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
    }
}

private struct ClearsMiniPlayer: ViewModifier {
    @Environment(\.miniPlayerClearance) private var clearance

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: clearance).accessibilityHidden(true) }
    }
}

/// Says when the Mac isn't connected, or a share or folder can't be used, and why: one line, whatever the number of
/// troubles, with at most one button. A tap on the line shows every trouble in full and what can be done about each.
struct ConnectionBanner: View {
    @Environment(RemoteAppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let session: RemoteSession
    @State private var sheet: BannerSheet?
    /// Still within the first seconds of the Mac not answering.
    @State private var patient = true
    /// At the accessibility text sizes: whether the demo's bar shows all of its words.
    @State private var demoNoticeOpen = false

    enum BannerSheet: String, Identifiable {
        /// Every notice, each in full, with its buttons.
        case details
        /// The ways to the Mac (the banner's Connection or Away From Home? button).
        case connection
        var id: String { rawValue }
    }

    var body: some View {
        Group {
            if let banner = ConnectionBanners.shown(notices, songHere: model.songHere(session)).first {
                if banner.notice.kind == .demo {
                    demoNotice
                } else {
                    line(banner)
                }
            }
        }
        .sheet(item: $sheet) { shown in
            switch shown {
            case .details:
                ConnectionDetails(session: session, mac: mac, notices: ConnectionBanners.shown(notices, songHere: model.songHere(session)).first)
            case .connection:
                MacConnectionView(serverID: mac.pairing.serverID)
            }
        }
        // One clock for connecting and waiting: a Mac whose every address stays silent (a first connection, too) is
        // named as such once `patience` is up, however the time was split between the two.
        .task(id: mac.isConnected) {
            guard !mac.isConnected else { patient = true; return }
            try? await Task.sleep(for: Self.patience)
            if !Task.isCancelled { patient = false }
        }
    }

    /// The Mac's own connection: the session itself, or the Mac among several libraries open as one.
    private var mac: RemoteSession { model.macSession ?? session }

    /// What the Mac, each open folder and each open share have to say, in no order: `ConnectionBanners` picks.
    private var notices: [ConnectionNotice] {
        var all: [ConnectionNotice] = []
        if !session.isShare, let notice = macNotice { all.append(notice) }
        for folder in model.openFolders {
            if let status = model.statuses[folder.id], let notice = ConnectionNotice.source(id: folder.id, name: folder.name, status: status) { all.append(notice) }
        }
        for share in model.openShares {
            if let status = model.statuses[share.id], let notice = ConnectionNotice.source(id: share.id, name: share.name, status: status) { all.append(notice) }
        }
        return all
    }

    private var macNotice: ConnectionNotice? {
        let id = mac.pairing.serverID, name = mac.pairing.name
        switch mac.phase {
        case .connected where session.isDemo && model.showsDemoNotice:
            return .demo(words: demoWords)
        case .connected, .closed:
            return nil
        case .connecting, .unreachable:
            let trouble = model.trouble(reaching: id)
            return .reaching(Self.reachingLine(connecting: mac.phase == .connecting, trouble: trouble, patient: patient), trouble: trouble, mac: id, name: name)
        case .unpaired:
            return .unpaired(mac: id, name: name)
        case .incompatible:
            return .incompatible(mac: id)
        }
    }

    /// The banner: its line (a tap shows the details) beside its one button; at the accessibility text sizes the
    /// button goes under the line, which may then take two lines.
    private func line(_ banner: ConnectionBanners.Banner) -> some View {
        let notice = banner.notice
        let stacked = RemoteLayout.bannerStacks(accessibilityText: typeSize.isAccessibilitySize)
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button { sheet = .details } label: {
                HStack(spacing: 8) {
                    if notice.busy { ProgressView().controlSize(.small) }
                    Text(notice.line).font(.footnote)
                        .lineLimit(stacked ? 2 : 1)
                    // Others are behind the tap too.
                    if !banner.others.isEmpty {
                        Text(verbatim: "+" + banner.others.count.formatted())
                            .font(.caption2.weight(.semibold)).monospacedDigit()
                            .foregroundStyle(Palette.text2)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .overlay(Capsule().strokeBorder(Palette.hairlineStrong, lineWidth: 1))
                    }
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold)).foregroundStyle(Palette.text3)
                        .flipsForRightToLeftLayoutDirection(true)
                    Spacer(minLength: 0)
                }
                .frame(minHeight: 28)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // VoiceOver reads every trouble in full, not the short line.
            .accessibilityLabel(Text(([notice] + banner.others).map(\.words).joined(separator: " ")))
            .accessibilityHint(Text("Shows what’s wrong and what to do", comment: "VoiceOver hint on the one-line connection banner on the iPhone or iPad: a tap opens the details of every connection trouble and their buttons."))
            .accessibilityIdentifier("connection-banner")
            action(for: notice)
                .font(.footnote.weight(.medium))
                .fixedSize()
        }
        .padding(.horizontal).padding(.vertical, 6)
        .background(Palette.surface)
        // A notice, not the page: it stops growing where it would crowd out what it is a notice about.
        .dynamicTypeSize(...RemoteLayout.bannerLargestText)
    }

    /// The one button the banner offers for what it shows, if any. Sources isn't one of them: it is a tab of its own,
    /// and in the details.
    @ViewBuilder private func action(for notice: ConnectionNotice) -> some View {
        switch notice.kind {
        case .mac(.notOnThisNetwork):
            Button("Away From Home?") { sheet = .connection }
        case .mac:
            Button("Connection") { sheet = .connection }
        case .unpaired:
            Button("Pair Again") { model.forget(mac.pairing) }
        case .trouble:
            Button("Try Again") { model.rescan(notice.id) }
                .disabled(model.statuses[notice.id]?.scan.isRunning ?? false)
        case .demo, .connecting, .waiting, .incompatible, .firstScan:
            EmptyView()
        }
    }

    private var demoWords: String {
        session.phone == nil ? String(localized: "Demo: a made-up library. To hear it, choose this device in Play On.")
                             : String(localized: "Demo: a made-up library, with sound the app makes itself.")
    }

    /// The demo's bar. At the accessibility text sizes its words, squeezed beside the button, ran to ten lines and took
    /// half the screen. There the words get the full width and one line, opened and closed by a tap, and the button
    /// goes below them. VoiceOver reads all of the words either way.
    @ViewBuilder private var demoNotice: some View {
        let words = Text(session.phone == nil ? "Demo: a made-up library. To hear it, choose this device in Play On." : "Demo: a made-up library, with sound the app makes itself.").font(.footnote)
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    demoNoticeOpen.toggle()
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        words.lineLimit(RemoteLayout.demoNoticeLines(accessibilityText: true, open: demoNoticeOpen))
                            .multilineTextAlignment(.leading)
                            // Opened, every line shows: the screens below give up the room.
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Image(systemName: demoNoticeOpen ? "chevron.up" : "chevron.down")
                            .font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Button("Leave Demo") { model.leave() }.font(.footnote.weight(.medium))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal).padding(.vertical, 8)
            .background(Palette.surface)
        } else {
            HStack(spacing: 10) {
                words
                Spacer(minLength: 0)
                Button("Leave Demo") { model.leave() }.font(.footnote.weight(.medium))
            }
            .padding(.horizontal).padding(.vertical, 8)
            .background(Palette.surface)
        }
    }

    enum ReachingLine: Equatable { case connecting, waiting, trouble }

    /// What the banner says while the Mac isn't connected. A connection that never opens (a paired Mac whose addresses
    /// don't answer) said "Connecting…" for good; past `patience` it says why, as a Mac that stopped answering does.
    static func reachingLine(connecting: Bool, trouble: ReachTrouble, patient: Bool) -> ReachingLine {
        guard waitsQuietly(trouble, patient: patient) else { return .trouble }
        return connecting ? .connecting : .waiting
    }

    /// How long a Mac that stopped answering is simply waited for before the banner says what may be wrong.
    static let patience: Duration = .seconds(10)

    /// A Mac that just stopped answering is usually restarting or changing networks: for the first seconds, wait without
    /// alarm. Not when this device itself is offline: that is known at once, and worth saying.
    static func waitsQuietly(_ trouble: ReachTrouble, patient: Bool) -> Bool { patient && trouble != .offline }

    /// Why the Mac can't be reached, and what would fix it. Vespertine keeps trying meanwhile.
    static func words(_ trouble: ReachTrouble, mac name: String) -> String {
        switch trouble {
        case .offline:
            String(localized: "This device is offline. Vespertine connects again when the network is back.")
        case .notOnThisNetwork:
            String(localized: "Can’t find “\(name)” on this network. At home, check that the Mac is awake with Vespertine open. To reach it from away, turn on Tailscale on the Mac and on this device.", comment: "Connection banner on the iPhone: %@ is the Mac's name. Tailscale is a product name.")
        case .tailscaleOff:
            String(localized: "“\(name)” isn’t on this network, and Tailscale is off on this device. Turn Tailscale on to reach the Mac from here.", comment: "Connection banner on the iPhone: %@ is the Mac's name. Tailscale is a product name.")
        case .notAnswering:
            String(localized: "“\(name)” isn’t answering. It may be asleep, or Vespertine may not be open on it. Trying again…", comment: "Connection banner on the iPhone: %@ is the Mac's name.")
        }
    }
}

/// The banner's details: every trouble in full, the one shown first, each with what can be done about it, and Sources once.
private struct ConnectionDetails: View {
    @Environment(RemoteAppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: RemoteSession
    let mac: RemoteSession
    let notices: ConnectionBanners.Banner?
    @State private var editing = false

    var body: some View {
        NavigationStack {
            List {
                if let notices {
                    ForEach([notices.notice] + notices.others) { notice in
                        Section {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                if notice.busy { ProgressView().controlSize(.small) }
                                Text(notice.words).font(.callout).fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
                            buttons(for: notice)
                        }
                    }
                }
                Section {
                    Button("Sources") {
                        dismiss()
                        model.showSources()
                    }
                }
            }
            .obsidianList()
            .navigationTitle("Connection")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .sheet(isPresented: $editing) { MacConnectionView(serverID: mac.pairing.serverID) }
        // Everything was put right while the details were open: nothing is left to show.
        .onChange(of: notices == nil) { if notices == nil { dismiss() } }
    }

    @ViewBuilder private func buttons(for notice: ConnectionNotice) -> some View {
        switch notice.kind {
        case .mac(let trouble):
            Button(trouble == .notOnThisNetwork ? "Away From Home?" : "Connection") { editing = true }
        case .unpaired:
            Button("Pair Again") {
                dismiss()
                model.forget(mac.pairing)
            }
        case .trouble(let folder, _):
            Button("Try Again") { model.rescan(notice.id) }
                .disabled(model.statuses[notice.id]?.scan.isRunning ?? false)
            if folder, let saved = model.openFolders.first(where: { $0.id == notice.id }), !saved.isOwn {
                ChooseFolderAgainButton(folder: saved)
            }
        case .demo, .connecting, .waiting, .incompatible, .firstScan:
            EmptyView()
        }
    }
}

/// Shows a command's failure for a moment.
@Observable
final class CommandFeedback {
    var message: String?

    /// Says something for a few seconds, the way a refusal is said.
    func show(_ words: String) {
        message = words
        Task {
            try? await Task.sleep(for: .seconds(4))
            if message == words { message = nil }
        }
    }

    func run(_ session: RemoteSession, _ command: RemoteCommand) {
        Task {
            if case .failed(let reason) = await session.run(command), !reason.isEmpty {
                // The Mac plays, and only this device has the song: playing it here is offered instead of a refusal.
                if HandOff.offers(reason: reason, canPlayHere: PlayTarget.shared.canPlayHere(session)) {
                    HandOff.shared.offer = .init(session: session, command: command)
                    return
                }
                message = reason
                try? await Task.sleep(for: .seconds(4))
                if message == reason { message = nil }
            }
        }
    }
}

/// Something chosen while the Mac plays that only this device can play (a song on a share or in a folder): offered to play
/// here. One for the whole app, asked from the screen that holds the tabs, so only one question is ever showing.
@Observable
final class HandOff {
    static let shared = HandOff()

    struct Offer {
        let session: RemoteSession
        let command: RemoteCommand
    }

    var offer: Offer?

    /// Whether a refusal is the Mac's "that isn't in my library", and this device could play it instead.
    static func offers(reason: String, canPlayHere: Bool) -> Bool { canPlayHere && reason == LibraryWording.sayings.notOnTheMac }

    /// Plays the offer here. The Mac is paused first: the music moves to this device, it doesn't play in two places.
    func playHere() {
        guard let offer else { return }
        self.offer = nil
        Task {
            _ = await offer.session.send(.pause)
            PlayTarget.shared.choose(thisDevice: true)
            _ = await offer.session.run(offer.command)
        }
    }
}

extension View {
    /// Asks, once for the whole app, whether to play here what only this device can play.
    func handOff() -> some View {
        confirmationDialog(Text("Only this device can play this. It isn’t in the Mac’s library."),
                           isPresented: Binding(get: { HandOff.shared.offer != nil }, set: { if !$0 { HandOff.shared.offer = nil } }),
                           titleVisibility: .visible) {
            Button(UIDevice.current.userInterfaceIdiom == .pad ? String(localized: "Play on This iPad") : String(localized: "Play on This iPhone")) {
                HandOff.shared.playHere()
            }
                .accessibilityIdentifier("play-here")
            Button("Cancel", role: .cancel) { HandOff.shared.offer = nil }
        }
    }

    func feedback(_ feedback: CommandFeedback) -> some View {
        overlay(alignment: .bottom) {
            if let message = feedback.message {
                Text(message)
                    .font(.callout).multilineTextAlignment(.center)
                    .padding(12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .padding()
                    .accessibilityAddTraits(.isStaticText)
                    .transition(.opacity)
            }
        }
        .animation(.default, value: feedback.message)
    }
}
