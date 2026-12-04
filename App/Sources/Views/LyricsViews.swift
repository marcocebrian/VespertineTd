//
// Vespertine: the song's lyrics: in Now Playing (when switched on and the song has some), big in the Lyrics window, and
// as the Lyrics visualizer.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import VespertineLibrary
import VespertineVisualizer
import SwiftUI

// MARK: - The lyrics of the song playing

/// The lyrics of the song that is playing, read once a song (and again after a tag edit) and shared by Now Playing, the
/// Lyrics window and the Lyrics visualizer: from its tag (plain, or LRC text), a .lrc or .txt beside its file, or, when
/// switched on, LRCLIB.
@MainActor
@Observable
final class NowPlayingLyrics {
    enum State: Equatable {
        /// Not read yet: nothing is shown, so a song with lyrics doesn't flash its stand-in first.
        case reading
        case none
        case found(Lyrics)
    }

    private struct Request: Equatable {
        var location: String
        var revision: Int
        var fetchOnline: Bool
    }

    /// The song read last, and what it has.
    private var readLocation: String?
    private var lyrics: Lyrics?
    @ObservationIgnored private var requested: Request?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// What `track` has. A tag edit is read again behind what's shown, so the lyrics don't blink.
    func state(for track: Track) -> State {
        guard readLocation == track.location else { return .reading }
        return lyrics.map(State.found) ?? .none
    }

    /// The lyrics of `track` when it has some (nil while they're read, and when it has none).
    func lyrics(for track: Track) -> Lyrics? {
        if case .found(let lyrics) = state(for: track) { return lyrics }
        return nil
    }

    /// Reads the lyrics of `track`, unless they were read for it and neither the library nor the LRCLIB switch has
    /// changed since. The song's own lyrics are shown as soon as they're read; LRCLIB is asked only for a song without
    /// any, and only with `fetchOnline`, and a song without lyrics shows as having none while it answers.
    func read(_ track: Track, library: LibraryStore, online: LRCLIBClient, fetchOnline: Bool) {
        let want = Request(location: track.location, revision: library.revision, fetchOnline: fetchOnline)
        guard want != requested else { return }
        requested = want
        task?.cancel()
        task = Task { [weak self] in
            // The library's current row: a lyrics edit in the tag editor shows at once.
            var latest = track
            if let id = track.id, let row = library.tracks(ids: [id]).first { latest = row }
            let own = await Lyrics.find(for: latest)
            guard !Task.isCancelled, let self else { return }
            show(own, for: want.location)
            guard own == nil, fetchOnline else { return }
            let fetched = await Lyrics.find(for: latest, online: online, fetchOnline: fetchOnline)
            guard !Task.isCancelled else { return }
            show(fetched, for: want.location)
        }
    }

    private func show(_ found: Lyrics?, for location: String) {
        if readLocation != location || lyrics != found {
            readLocation = location
            lyrics = found
        }
    }
}

extension View {
    /// Keeps the lyrics of the song playing read while this view is on screen.
    func readsNowPlayingLyrics(_ model: AppModel) -> some View {
        let track = model.player.current?.track
        let fetchOnline = model.settings.fetchLyricsOnline
        let key = track.map { "\($0.location)\u{0}\(model.library.revision)\u{0}\(fetchOnline)" }
        return onChange(of: key, initial: true) {
            if let track { model.nowPlayingLyrics.read(track, library: model.library, online: model.lrclib, fetchOnline: fetchOnline) }
        }
    }
}

// MARK: - In Now Playing

/// The lyrics button beside "Now Playing", shown for a song with lyrics: shows or hides them under the song.
struct LyricsButton: View {
    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        let isOn = model.settings.showLyrics
        Button { model.toggleLyrics() } label: {
            Image(systemName: isOn ? "quote.bubble.fill" : "quote.bubble")
                .font(.system(size: 12))
                .foregroundStyle(isOn ? Palette.brass : hovering ? Palette.text2 : Palette.text3)
                .frame(width: 22, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Lyrics (⌥⌘L)")
        .accessibilityLabel("Lyrics")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The song's lyrics under it in Now Playing. Only a song that has lyrics has the panel: one without takes no room.
struct LyricsPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    let lyrics: Lyrics

    /// Tall enough for about ten lines; the cover above gives way for it.
    static let height: CGFloat = 260

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SectionLabel(text: String(localized: "Lyrics"))
                Spacer()
                // The same words, big, in the Lyrics window.
                Button { openWindow(id: "lyrics") } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(Palette.text3)
                        .frame(width: 22, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Lyrics Window")
                .accessibilityLabel(Text("Lyrics Window"))
            }
            Group {
                if lyrics.isSynced {
                    SyncedLyricsView(lyrics: lyrics)
                } else {
                    ScrollView {
                        Text(verbatim: lyrics.lines.map(\.text).joined(separator: "\n"))
                            .font(Typeface.ui(13))
                            .lineSpacing(4)
                            .foregroundStyle(Palette.text2)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                    }
                    .scrollIndicators(.automatic)
                }
            }
            .frame(height: Self.height)
            .padding(.top, 8)
            if lyrics.source == .online {
                LRCLIBCredit().font(Typeface.ui(10.5)).foregroundStyle(Palette.text3).padding(.top, 6)
            }
        }
    }
}

/// Says where lyrics from LRCLIB came from, under them.
struct LRCLIBCredit: View {
    var body: some View {
        Text("Lyrics from LRCLIB")
            .lineLimit(1)
            .help(Text(verbatim: "lrclib.net"))
    }
}

/// Synced lyrics: the line being sung is lit and kept in the middle; a click on a line plays from it.
struct SyncedLyricsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let lyrics: Lyrics
    /// Stands for a stamped line without words: a pause, an instrumental part.
    private static let pause = "♪"

    var body: some View {
        let current = lyrics.lineIndex(at: model.player.position)
        let currentTime = current.map { lyrics.lines[$0].time }
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { i, line in
                        let lit = currentTime != nil && line.time == currentTime
                        Button { if let time = line.time { model.player.seek(to: time) } } label: {
                            Text(verbatim: line.text.isEmpty ? Self.pause : line.text)
                                .font(Typeface.ui(lit ? 14 : 13, weight: lit ? .semibold : .regular))
                                .foregroundStyle(lit ? Palette.text : Palette.text3)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .fixedSize(horizontal: false, vertical: true)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.player.current == nil)
                        .accessibilityHint("Plays the song from this line")
                        .accessibilityAddTraits(lit ? .isSelected : [])
                        .id(i)
                    }
                }
                .padding(.vertical, LyricsPanel.height / 2 - 12)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: currentTime)
            }
            .scrollIndicators(.never)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                         .init(color: .black, location: 0.88), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .onAppear { scroll(scroller, to: current, animated: false) }
            .onChange(of: current) { _, line in scroll(scroller, to: line, animated: !reduceMotion) }
        }
    }

    /// Centres the first line of the ones being sung (or the top, before the first line).
    private func scroll(_ scroller: ScrollViewProxy, to line: Int?, animated: Bool) {
        let target = line.map(lyrics.groupStart(of:)) ?? 0
        if animated {
            withAnimation(.easeInOut(duration: 0.35)) { scroller.scrollTo(target, anchor: .center) }
        } else {
            scroller.scrollTo(target, anchor: .center)
        }
    }
}

// MARK: - The Lyrics visualizer

extension VisualizerLyricsSize {
    var label: String {
        switch self {
        case .small: String(localized: "Small", comment: "Visualizer Lyrics option: the size of the words.")
        case .medium: String(localized: "Medium", comment: "Visualizer Lyrics option: the size of the words.")
        case .large: String(localized: "Large", comment: "Visualizer Lyrics option: the size of the words.")
        }
    }
}

/// The Lyrics visualizer: the words of the song playing, big, over its cover's colours (which the renderer draws
/// behind). Synced lines follow the song and play from a click; plain lyrics scroll along with it. A song without
/// lyrics shows its cover, title and progress instead, so the style never leaves the window empty.
struct LyricsStage: View {
    @Environment(AppModel.self) private var model
    /// The cover, title and artist beside (or above) the words.
    var showsTrackInfo = true
    var lyricsSize: VisualizerLyricsSize = .medium

    var body: some View {
        GeometryReader { geo in
            Group {
                if let track = model.player.current?.track {
                    switch model.nowPlayingLyrics.state(for: track) {
                    case .reading:
                        Color.clear
                    case .none:
                        SongStage(track: track, size: geo.size)
                    case .found(let lyrics):
                        lyricsLayout(lyrics, track: track, size: geo.size)
                    }
                } else {
                    Text("Nothing playing")
                        .font(Typeface.serif(28))
                        .foregroundStyle(.white.opacity(0.55))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .animation(.easeInOut(duration: 0.3), value: model.player.current?.track.location)
        }
        .readsNowPlayingLyrics(model)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder
    private func lyricsLayout(_ lyrics: Lyrics, track: Track, size: CGSize) -> some View {
        // Clear of the title bar's buttons above and the controls below.
        let top: CGFloat = 40, bottom: CGFloat = 80
        let wide = showsTrackInfo && size.width >= 820 && size.height >= 420
        if wide {
            let card = min(size.width * 0.3, size.height - top - bottom - 150, 440)
            HStack(alignment: .center, spacing: max(40, size.width * 0.05)) {
                SongCard(track: track, side: max(card, 120))
                lyricsColumn(lyrics, width: size.width * 0.55, height: size.height - top - bottom)
            }
            .padding(.horizontal, max(48, size.width * 0.06))
            .padding(.top, top).padding(.bottom, bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 18) {
                if showsTrackInfo { SongHeader(track: track) }
                lyricsColumn(lyrics, width: size.width - 64, height: size.height - top - bottom - (showsTrackInfo ? 74 : 0))
            }
            .padding(.horizontal, 32)
            .padding(.top, top).padding(.bottom, bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func lyricsColumn(_ lyrics: Lyrics, width: CGFloat, height: CGFloat) -> some View {
        // About eighteen characters across the column, within what the window's height allows.
        let size = min(max(width / 18, 20), 46, max(height / 9, 18)) * lyricsSize.scale
        return Group {
            if lyrics.isSynced {
                SyncedLyricsStage(lyrics: lyrics, fontSize: size)
            } else {
                PlainLyricsStage(lyrics: lyrics, fontSize: size * 0.78)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomLeading) {
            if lyrics.source == .online {
                LRCLIBCredit().font(Typeface.ui(11, weight: .medium)).foregroundStyle(.white.opacity(0.45))
            }
        }
    }
}

/// The cover, title, artist and album beside the words.
private struct SongCard: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let side: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ArtworkView(key: model.artworkKey(track), size: 600, cornerRadius: 10)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.5), radius: 30, y: 18)
            Text(verbatim: track.title)
                .font(Typeface.serif(min(30, max(20, side / 14))))
                .foregroundStyle(.white)
                .lineLimit(2)
                .padding(.top, 22)
            Text(verbatim: track.displayArtist.libraryDisplayName)
                .font(Typeface.ui(15, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .padding(.top, 6)
            SongProgress().padding(.top, 16)
        }
        .frame(width: side, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A small cover with the title and artist, above the words in a narrow window.
private struct SongHeader: View {
    @Environment(AppModel.self) private var model
    let track: Track

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(key: model.artworkKey(track), size: 120, cornerRadius: 5)
                .frame(width: 56, height: 56)
                .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: track.title).font(Typeface.serif(19)).foregroundStyle(.white).lineLimit(1)
                Text(verbatim: track.displayArtist.libraryDisplayName).font(Typeface.ui(13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// How far into the song: a thin bar, with the time gone and the time left.
private struct SongProgress: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let player = model.player
        let duration = max(player.duration > 0 ? player.duration : player.current?.track.duration ?? 0, 0.001)
        let position = min(max(player.position, 0), duration)
        VStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    Capsule().fill(.white.opacity(0.75)).frame(width: geo.size.width * position / duration)
                }
            }
            .frame(height: 3)
            HStack {
                Text(position.clock)
                Spacer()
                Text("\u{2066}−" + max(0, duration - position).clock + "\u{2069}")
            }
            .font(Typeface.mono(10.5))
            .foregroundStyle(.white.opacity(0.5))
        }
        .accessibilityHidden(true)
    }
}

/// A song without lyrics in the Lyrics style: its cover, title, artist, album and progress, in the middle.
private struct SongStage: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let size: CGSize

    var body: some View {
        let side = max(120, min(size.height * 0.5, size.width * 0.42, 520))
        VStack(spacing: 0) {
            ArtworkView(key: model.artworkKey(track), size: 600, cornerRadius: 10)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.5), radius: 36, y: 22)
            Text(verbatim: track.title)
                .font(Typeface.serif(min(34, max(22, side / 13))))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.top, 28)
            Text(verbatim: track.displayArtist.libraryDisplayName)
                .font(Typeface.ui(16, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
                .padding(.top, 8)
            Text(verbatim: [track.displayAlbum.libraryDisplayName, track.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                .font(Typeface.ui(13))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
                .padding(.top, 4)
            SongProgress().frame(width: side).padding(.top, 20)
        }
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Synced lyrics, big: the line being sung bright, the ones around it fading with distance, the pauses between lines
/// counted out by dots. A click on a line plays from it.
private struct SyncedLyricsStage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let lyrics: Lyrics
    let fontSize: CGFloat
    /// The row before the first line: the dots that count down to the singing.
    private static let intro = -1

    var body: some View {
        let position = model.player.position
        let current = lyrics.lineIndex(at: position)
        let lit = current.map(lyrics.groupStart(of:))
        let currentTime = current.map { lyrics.lines[$0].time }
        let firstTime = lyrics.lines.first?.time ?? 0
        GeometryReader { geo in
            ScrollViewReader { scroller in
                ScrollView {
                    VStack(alignment: .leading, spacing: fontSize * 0.55) {
                        if firstTime > 2 {
                            PauseDots(progress: current == nil ? position / firstTime : 1, active: current == nil, size: fontSize)
                                .id(Self.intro)
                        }
                        ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { i, line in
                            let on = currentTime != nil && line.time == currentTime
                            let distance = lit.map { abs(i - $0) } ?? i + 1
                            LyricLine(text: line.text, on: on, distance: distance, fontSize: fontSize,
                                      pause: pauseProgress(i, at: position)) {
                                if let time = line.time { model.player.seek(to: time) }
                            }
                            .id(i)
                        }
                    }
                    .padding(.top, geo.size.height * 0.36)
                    .padding(.bottom, geo.size.height * 0.64)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .animation(reduceMotion ? nil : .spring(duration: 0.45, bounce: 0.12), value: currentTime)
                }
                .scrollIndicators(.never)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.14),
                                             .init(color: .black, location: 0.84), .init(color: .clear, location: 1)],
                                     startPoint: .top, endPoint: .bottom))
                .onAppear { scroll(scroller, to: lit, animated: false) }
                .onChange(of: lit) { _, line in scroll(scroller, to: line, animated: !reduceMotion) }
                .onChange(of: fontSize) { scroll(scroller, to: lit, animated: false) }
            }
        }
    }

    /// For a line without words (a pause), how far through the pause the song is.
    private func pauseProgress(_ i: Int, at position: TimeInterval) -> Double? {
        guard lyrics.lines[i].text.isEmpty, let start = lyrics.lines[i].time else { return nil }
        let end = lyrics.lines[(i + 1)...].first { ($0.time ?? 0) > start }?.time ?? model.player.duration
        guard end > start else { return 0 }
        return min(max((position - start) / (end - start), 0), 1)
    }

    private func scroll(_ scroller: ScrollViewProxy, to line: Int?, animated: Bool) {
        let target = line ?? ((lyrics.lines.first?.time ?? 0) > 2 ? Self.intro : 0)
        let anchor = UnitPoint(x: 0, y: 0.36)
        if animated {
            withAnimation(.spring(duration: 0.6, bounce: 0.1)) { scroller.scrollTo(target, anchor: anchor) }
        } else {
            scroller.scrollTo(target, anchor: anchor)
        }
    }
}

/// One line of synced lyrics in the Lyrics style.
private struct LyricLine: View {
    let text: String
    let on: Bool
    /// Lines from the one being sung.
    let distance: Int
    let fontSize: CGFloat
    /// For a pause: how far through it the song is.
    let pause: Double?
    let play: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: play) {
            Group {
                if let pause {
                    PauseDots(progress: on ? pause : 0, active: on, size: fontSize)
                } else {
                    Text(verbatim: text)
                        .font(.system(size: fontSize, weight: .bold))
                        .foregroundStyle(.white.opacity(opacity))
                        .shadow(color: .white.opacity(on ? 0.35 : 0), radius: on ? fontSize * 0.4 : 0)
                        .scaleEffect(on ? 1 : 0.94, anchor: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(Text(verbatim: spoken))
        .accessibilityHint("Plays the song from this line")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// What VoiceOver reads: the words, or a note for a pause.
    private var spoken: String { text.isEmpty ? Self.pauseMark : text }
    private static let pauseMark = "♪"

    private var opacity: Double {
        if on { return 1 }
        let base = max(0.14, 0.42 - 0.07 * Double(distance - 1))
        return hovering ? min(1, base + 0.3) : base
    }
}

/// Three dots that light one after the other through a pause in the singing (or before it starts).
private struct PauseDots: View {
    let progress: Double
    let active: Bool
    let size: CGFloat

    var body: some View {
        HStack(spacing: size * 0.28) {
            ForEach(0..<3, id: \.self) { i in
                let lit = min(max(progress * 3 - Double(i), 0), 1)
                Circle()
                    .fill(.white.opacity(active ? 0.25 + 0.75 * lit : 0.18))
                    .frame(width: size * 0.32, height: size * 0.32)
                    .scaleEffect(active ? 0.85 + 0.25 * lit : 0.8)
            }
        }
        .frame(height: size * 0.9, alignment: .leading)
        .accessibilityHidden(true)
    }
}

/// Plain lyrics, big. Without times, the words scroll along with the song (the line as far down the lyrics as the song
/// is through), and stay put while the pointer is over them so they can be read and scrolled by hand.
private struct PlainLyricsStage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let lyrics: Lyrics
    let fontSize: CGFloat
    @State private var hovering = false

    /// A blank line between verses keeps its height.
    private func shown(_ line: Lyrics.Line) -> String { line.text.isEmpty ? Self.blank : line.text }
    private static let blank = " "

    var body: some View {
        let player = model.player
        let duration = player.duration > 0 ? player.duration : player.current?.track.duration ?? 0
        let along = duration > 0 ? min(max(player.position / duration, 0), 1) : 0
        let target = Int((along * Double(max(lyrics.lines.count - 1, 0))).rounded())
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: fontSize * 0.42) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { i, line in
                        Text(verbatim: shown(line))
                            .font(.system(size: fontSize, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.82))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .id(i)
                    }
                }
                .textSelection(.enabled)
                .padding(.vertical, fontSize * 4)
            }
            .scrollIndicators(.automatic)
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12),
                                         .init(color: .black, location: 0.86), .init(color: .clear, location: 1)],
                                 startPoint: .top, endPoint: .bottom))
            .onHover { hovering = $0 }
            .onAppear { scroller.scrollTo(target, anchor: .center) }
            .onChange(of: target) { _, line in
                guard !hovering else { return }
                if reduceMotion {
                    scroller.scrollTo(line, anchor: .center)
                } else {
                    withAnimation(.easeInOut(duration: 1.2)) { scroller.scrollTo(line, anchor: .center) }
                }
            }
        }
    }
}

// MARK: - The Lyrics window

/// The lyrics of the song playing, big, over a soft blur of its cover: Window > Lyrics, or the button beside Lyrics in
/// Now Playing. The same words as the Lyrics visualizer, without the visualizer (which can stay switched off): synced
/// lines follow the song and play from a click, plain ones scroll along with it. A few controls show while the pointer
/// moves. Reads only what's playing; it never touches the sound.
struct LyricsWindow: View {
    @Environment(AppModel.self) private var model
    @State private var controlsShown = true
    @State private var hovering = false
    @State private var hide: Task<Void, Never>?
    @State private var window: NSWindow?
    @State private var fullScreen = false

    var body: some View {
        let track = model.player.current?.track
        ZStack(alignment: .bottom) {
            LyricsBackdrop(key: track.flatMap { model.artworkKey($0) })
            LyricsStage()
            if controlsShown {
                LyricsWindowControls(fullScreen: fullScreen) {
                    if let window { VisualizerWindowAccessor.allowFullScreen(window); window.toggleFullScreen(nil) }
                }
                .padding(.bottom, 22)
                .onHover { hovering = $0; if !$0 { scheduleHide() } }
                .transition(.opacity)
            }
        }
        .frame(minWidth: 520, minHeight: 400)
        .background(Color.black)
        .ignoresSafeArea()
        .background(LyricsWindowProbe(window: $window, fullScreen: $fullScreen))
        .onContinuousHover { phase in
            if case .active = phase { showControls() }
        }
        .onAppear { scheduleHide() }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) { model.player.togglePlayPause(); return .handled }
        .animation(.easeInOut(duration: 0.25), value: controlsShown)
        .environment(\.colorScheme, .dark)
    }

    private func showControls() {
        if !controlsShown { controlsShown = true }
        scheduleHide()
    }

    /// The controls fade out after a few seconds without the pointer moving (and, in full screen, so does the pointer).
    private func scheduleHide() {
        hide?.cancel()
        hide = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, !hovering else { return }
            controlsShown = false
            if fullScreen { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }
}

/// The song's cover, filling the window and blurred until only its colours are left, darkened so white words read on
/// any cover. Without a cover, plain black.
struct LyricsBackdrop: View {
    let key: String?
    /// How soft the blur is, as a share of the window's longer side.
    var blur: CGFloat = 0.09
    /// How much darker than the cover.
    var dim: Double = 0.45
    @State private var image: NSImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .interpolation(.medium)
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .saturation(1.25)
                        .blur(radius: max(geo.size.width, geo.size.height) * blur, opaque: true)
                        .clipped()
                        .transition(.opacity)
                    // Darker towards the bottom, where the controls are.
                    LinearGradient(colors: [.black.opacity(dim * 0.8), .black.opacity(dim), .black.opacity(min(1, dim * 1.4))],
                                   startPoint: .top, endPoint: .bottom)
                }
            }
            .animation(.easeInOut(duration: 0.6), value: image)
        }
        .accessibilityHidden(true)
        .task(id: key) {
            // A small picture: blurred this much, more pixels would only cost time.
            guard let key else { image = nil; return }
            if let cached = ArtworkCache.shared.cached(key, size: 200) { image = cached; return }
            let loaded = await ArtworkCache.shared.image(key, size: 200)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

/// Previous, play or pause, next, and full screen, along the bottom of the Lyrics window.
private struct LyricsWindowControls: View {
    @Environment(AppModel.self) private var model
    var fullScreen: Bool
    var toggleFullScreen: () -> Void

    var body: some View {
        let player = model.player
        HStack(spacing: 18) {
            Button { player.previous() } label: { Image(systemName: "backward.fill") }
                .help("Previous").accessibilityLabel(Text("Previous"))
            Button { player.togglePlayPause() } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 17)).frame(width: 22)
            }
            .help(player.isPlaying ? String(localized: "Pause") : String(localized: "Play", comment: "Verb: start playback"))
            .accessibilityLabel(player.isPlaying ? Text("Pause") : Text("Play", comment: "Verb: start playback"))
            Button { player.next() } label: { Image(systemName: "forward.fill") }
                .help("Next").accessibilityLabel(Text("Next"))
            Divider().frame(height: 16)
            Button(action: toggleFullScreen) {
                Image(systemName: fullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .help(fullScreen ? String(localized: "Exit Full Screen") : String(localized: "Enter Full Screen"))
            .accessibilityLabel(fullScreen ? Text("Exit Full Screen") : Text("Enter Full Screen"))
        }
        .buttonStyle(.borderless)
        .font(.system(size: 14))
        .foregroundStyle(.white.opacity(0.9))
        .disabled(player.current == nil)
        .padding(.horizontal, 18)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
    }
}

/// The Lyrics window's NSWindow, and whether it is full screen.
private struct LyricsWindowProbe: NSViewRepresentable {
    @Binding var window: NSWindow?
    @Binding var fullScreen: Bool

    final class Probe: NSView {
        var found: ((NSWindow?) -> Void)?
        var changed: ((Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            found?(window)
            guard let window else { return }
            window.appearance = NSAppearance(named: .darkAqua)
            changed?(window.styleMask.contains(.fullScreen))
            for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, let window = self.window else { return }
                        self.changed?(window.styleMask.contains(.fullScreen))
                    }
                })
            }
        }
    }

    func makeNSView(context: Context) -> Probe {
        let probe = Probe()
        probe.found = { window in DispatchQueue.main.async { self.window = window } }
        probe.changed = { on in DispatchQueue.main.async { self.fullScreen = on } }
        return probe
    }

    func updateNSView(_ view: Probe, context: Context) {}
}
