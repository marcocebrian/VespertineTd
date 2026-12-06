//
// Vespertine Remote: the song's lyrics, big, over a soft blur of its cover: the Mac's Lyrics window on the phone. The words
// are the Mac's (its tag, a .lrc or .txt beside the song, or LRCLIB when that is switched on there), asked for by
// `RemoteCommand.lyrics`. Synced lines follow the song and play from a tap; plain ones scroll along with it.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI
import UIKit
import VespertineRemoteClient
import VespertineRemoteProtocol

// MARK: - The lyrics of the song playing

/// The lyrics of the song playing, asked of the Mac once a song and shared by Now Playing's Lyrics button and the Lyrics
/// view. A Mac from before lyrics answers that it doesn't know the command: that is no lyrics, never an error.
@MainActor
@Observable
final class NowPlayingLyrics {
    enum State: Equatable {
        /// Not answered yet: nothing is shown, so a song with lyrics doesn't flash its stand-in first.
        case reading
        case none
        case found(RemoteLyrics)
    }

    private struct Request: Equatable {
        var server: String
        var id: Int64
        var connected: Bool
    }

    /// The song answered last, and what it has.
    private var readID: Int64?
    private var lyrics: RemoteLyrics?
    @ObservationIgnored private var requested: Request?
    @ObservationIgnored private var task: Task<Void, Never>?

    /// What `track` has. A file played without being in the library has none (the Mac knows lyrics by library number).
    func state(for track: TrackSummary) -> State {
        guard let id = track.id else { return .none }
        guard readID == id else { return .reading }
        return lyrics.map(State.found) ?? .none
    }

    func hasLyrics(_ track: TrackSummary) -> Bool {
        if case .found = state(for: track) { return true }
        return false
    }

    /// Asks the Mac for the lyrics of `track`, unless it was asked already on this connection. Without a connection a
    /// song keeps what it was given, and one never asked has none until the Mac answers again.
    func read(_ track: TrackSummary, session: RemoteSession) {
        guard let id = track.id else { return }
        let want = Request(server: session.pairing.serverID, id: id, connected: session.isConnected)
        guard want != requested else { return }
        requested = want
        task?.cancel()
        guard session.isConnected else {
            if readID != id { show(nil, for: id) }
            return
        }
        task = Task { [weak self] in
            let reply = await session.send(.lyrics(id: id))
            guard !Task.isCancelled, let self else { return }
            show(Self.lyrics(from: reply), for: id)
        }
    }

    private func show(_ found: RemoteLyrics?, for id: Int64) {
        if readID != id || lyrics != found {
            readID = id
            lyrics = found
        }
    }

    /// The lyrics in the Mac's answer: none for a song without, and none for a refusal (a Mac from before lyrics).
    nonisolated static func lyrics(from reply: RemoteReply) -> RemoteLyrics? {
        if case .lyrics(let lyrics) = reply { return lyrics }
        return nil
    }
}

extension View {
    /// Keeps the lyrics of the song playing asked for while this view is on screen.
    func readsNowPlayingLyrics(_ model: RemoteAppModel, session: RemoteSession) -> some View {
        let track = session.shownPlayer?.nowPlaying?.track
        let key = "\(session.pairing.serverID)#\(track?.id.map(String.init) ?? "-")#\(session.isConnected)"
        return onChange(of: key, initial: true) {
            if let track { model.lyrics.read(track, session: session) }
        }
    }
}

// MARK: - The Mac's sizes and shades

/// The Mac's Lyrics window's measures (LyricsViews.swift there), kept here so the two look alike.
enum LyricsLook {
    /// Room left clear above the words and, for the controls, below them.
    static let top: CGFloat = 40
    static let bottom: CGFloat = 80

    /// About eighteen characters across the column, within what the height allows.
    static func fontSize(width: CGFloat, height: CGFloat) -> CGFloat {
        min(max(width / 18, 20), 46, max(height / 9, 18))
    }

    /// The line being sung is bright; the ones around it fade with distance from it.
    static func opacity(on: Bool, distance: Int) -> Double {
        on ? 1 : max(0.14, 0.42 - 0.07 * Double(distance - 1))
    }

    /// Wide enough for the cover beside the words rather than the song above them.
    static func wide(width: CGFloat, height: CGFloat) -> Bool { width >= 820 && height >= 420 }
}

// MARK: - The Lyrics view

/// The lyrics of the song playing, big, over a soft blur of its cover: Now Playing's Lyrics button. The same words as the
/// Mac's Lyrics window: synced lines follow the song and play from a tap, plain ones scroll along with it. The controls
/// fade a few seconds after the last touch (not while VoiceOver is on). Reads only what's playing; it never touches the
/// sound.
struct LyricsScreen: View {
    @Environment(RemoteAppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    let session: RemoteSession
    @State private var feedback = CommandFeedback()
    @State private var controlsShown = true
    @State private var hide: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .bottom) {
            LyricsBackdrop(key: session.shownPlayer?.nowPlaying?.track.artworkKey)
            LyricsStage(session: session, feedback: feedback)
            if controlsShown || voiceOver {
                LyricsControls(session: session, feedback: feedback) { dismiss() }
                    .padding(.bottom, 22)
                    .transition(.opacity)
            }
        }
        .background(Color.black)
        // A touch anywhere shows the controls, as the pointer moving does on the Mac.
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { showControls() })
        .onAppear { scheduleHide() }
        .animation(.easeInOut(duration: 0.25), value: controlsShown)
        .environment(\.colorScheme, .dark)
        .feedback(feedback)
        .readsNowPlayingLyrics(model, session: session)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("lyrics-view")
    }

    private func showControls() {
        if !controlsShown { controlsShown = true }
        scheduleHide()
    }

    /// The controls fade out a few seconds after the last touch.
    private func scheduleHide() {
        hide?.cancel()
        hide = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            controlsShown = false
        }
    }
}

/// The song's cover, filling the screen and blurred until only its colours are left, darkened so white words read on any
/// cover. Without a cover, plain black.
struct LyricsBackdrop: View {
    @Environment(RemoteAppModel.self) private var model
    let key: String?
    /// How soft the blur is, as a share of the screen's longer side.
    var blur: CGFloat = 0.09
    /// How much darker than the cover.
    var dim: Double = 0.45
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Color.black
                if let image {
                    Image(uiImage: image)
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
        .ignoresSafeArea()
        .accessibilityHidden(true)
        .task(id: key) {
            // A small picture: blurred this much, more pixels would only cost time.
            guard let key else { image = nil; return }
            if let cached = model.artwork.cached(key, size: 160) { image = cached; return }
            let loaded = await model.artwork.image(key, size: 160)
            guard !Task.isCancelled else { return }
            image = loaded
        }
    }
}

/// The words of the song playing over its cover. A song without lyrics shows its cover, title and progress instead, so the
/// view is never empty.
private struct LyricsStage: View {
    @Environment(RemoteAppModel.self) private var model
    let session: RemoteSession
    let feedback: CommandFeedback

    var body: some View {
        let player = session.shownPlayer
        GeometryReader { geo in
            TimelineView(.periodic(from: .now, by: 0.25)) { context in
                let clock = LyricsClock(player: player, at: context.date)
                Group {
                    if let track = player?.nowPlaying?.track {
                        switch model.lyrics.state(for: track) {
                        case .reading:
                            Color.clear
                        case .none:
                            SongStage(track: track, clock: clock, size: geo.size)
                        case .found(let lyrics):
                            lyricsLayout(lyrics, track: track, clock: clock, size: geo.size)
                        }
                    } else {
                        Text("Nothing playing")
                            .font(.system(size: 28, design: .serif))
                            .foregroundStyle(.white.opacity(0.55))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .animation(.easeInOut(duration: 0.3), value: player?.nowPlaying?.track.id)
        }
    }

    @ViewBuilder
    private func lyricsLayout(_ lyrics: RemoteLyrics, track: TrackSummary, clock: LyricsClock, size: CGSize) -> some View {
        let top = LyricsLook.top, bottom = LyricsLook.bottom
        if LyricsLook.wide(width: size.width, height: size.height) {
            let card = min(size.width * 0.3, size.height - top - bottom - 150, 440)
            HStack(alignment: .center, spacing: max(40, size.width * 0.05)) {
                SongCard(track: track, clock: clock, side: max(card, 120))
                lyricsColumn(lyrics, clock: clock, width: size.width * 0.55, height: size.height - top - bottom)
            }
            .padding(.horizontal, max(48, size.width * 0.06))
            .padding(.top, top).padding(.bottom, bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 18) {
                SongHeader(track: track)
                lyricsColumn(lyrics, clock: clock, width: size.width - 64, height: size.height - top - bottom - 74)
            }
            .padding(.horizontal, 32)
            .padding(.top, top).padding(.bottom, bottom)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func lyricsColumn(_ lyrics: RemoteLyrics, clock: LyricsClock, width: CGFloat, height: CGFloat) -> some View {
        let size = LyricsLook.fontSize(width: width, height: height)
        return Group {
            if lyrics.isSynced {
                SyncedLyricsStage(lyrics: lyrics, clock: clock, fontSize: size, canSeek: session.canControl) { time in
                    feedback.run(session, .seek(seconds: time))
                }
            } else {
                PlainLyricsStage(lyrics: lyrics, clock: clock, fontSize: size * 0.78)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .bottomLeading) {
            if lyrics.online {
                Text("Lyrics from LRCLIB")
                    .lineLimit(1)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.45))
            }
        }
    }
}

/// Where the song is, worked out from the player's last word on it.
private struct LyricsClock {
    var position: Double
    var duration: Double

    init(player: PlayerState?, at date: Date) {
        let duration = player.map { $0.duration > 0 ? $0.duration : $0.nowPlaying?.track.duration ?? 0 } ?? 0
        self.duration = duration
        position = max(0, player?.expectedPosition(at: date) ?? 0)
    }
}

/// The cover, title, artist and progress beside the words.
private struct SongCard: View {
    let track: TrackSummary
    let clock: LyricsClock
    let side: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ArtworkView(key: track.artworkKey, size: 600, cornerRadius: 10)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.5), radius: 30, y: 18)
            Text(verbatim: track.title)
                .font(.system(size: min(30, max(20, side / 14)), design: .serif))
                .foregroundStyle(.white)
                .lineLimit(2)
                .padding(.top, 22)
            Text(verbatim: track.artist)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .padding(.top, 6)
            SongProgress(clock: clock).padding(.top, 16)
        }
        .frame(width: side, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// A small cover with the title and artist, above the words on a narrow screen.
private struct SongHeader: View {
    let track: TrackSummary

    var body: some View {
        HStack(spacing: 14) {
            ArtworkView(key: track.artworkKey, size: 160, cornerRadius: 5)
                .frame(width: 56, height: 56)
                .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: track.title).font(.system(size: 19, design: .serif)).foregroundStyle(.white).lineLimit(1)
                Text(verbatim: track.artist).font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white.opacity(0.65)).lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// How far into the song: a thin bar, with the time gone and the time left.
private struct SongProgress: View {
    let clock: LyricsClock

    var body: some View {
        let duration = max(clock.duration, 0.001)
        let position = min(max(clock.position, 0), duration)
        VStack(spacing: 6) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.18))
                    Capsule().fill(.white.opacity(0.75)).frame(width: geo.size.width * position / duration)
                }
            }
            .frame(height: 3)
            HStack {
                Text(formatTime(position))
                Spacer()
                Text("\u{2066}−" + formatTime(max(0, duration - position)) + "\u{2069}")
            }
            .font(.system(size: 10.5, design: .monospaced))
            .foregroundStyle(.white.opacity(0.5))
        }
        .playbackDirection()
        .accessibilityHidden(true)
    }
}

/// A song without lyrics: its cover, title, artist, album and progress, in the middle.
private struct SongStage: View {
    let track: TrackSummary
    let clock: LyricsClock
    let size: CGSize

    var body: some View {
        let side = max(120, min(size.height * 0.5, size.width * 0.42, 520))
        VStack(spacing: 0) {
            ArtworkView(key: track.artworkKey, size: 600, cornerRadius: 10)
                .frame(width: side, height: side)
                .shadow(color: .black.opacity(0.5), radius: 36, y: 22)
            Text(verbatim: track.title)
                .font(.system(size: min(34, max(22, side / 13)), design: .serif))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.top, 28)
            Text(verbatim: track.artist)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
                .padding(.top, 8)
            Text(verbatim: track.album)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.5))
                .lineLimit(1)
                .padding(.top, 4)
            SongProgress(clock: clock).frame(width: side).padding(.top, 20)
        }
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

/// Synced lyrics, big: the line being sung bright, the ones around it fading with distance, the pauses between lines
/// counted out by dots. A tap on a line plays from it.
private struct SyncedLyricsStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let lyrics: RemoteLyrics
    let clock: LyricsClock
    let fontSize: CGFloat
    let canSeek: Bool
    let seek: (Double) -> Void
    /// The row before the first line: the dots that count down to the singing.
    private static let intro = -1

    var body: some View {
        let position = clock.position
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
                                      pause: lyrics.pauseProgress(of: i, at: position, duration: clock.duration)) {
                                if let time = line.time { seek(time) }
                            }
                            .disabled(!canSeek)
                            .accessibilityIdentifier("lyrics-line-\(i)")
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

/// One line of synced lyrics.
private struct LyricLine: View {
    let text: String
    let on: Bool
    /// Lines from the one being sung.
    let distance: Int
    let fontSize: CGFloat
    /// For a pause: how far through it the song is.
    let pause: Double?
    let play: () -> Void

    var body: some View {
        Button(action: play) {
            Group {
                if let pause {
                    PauseDots(progress: on ? pause : 0, active: on, size: fontSize)
                } else {
                    Text(verbatim: text)
                        .font(.system(size: fontSize, weight: .bold))
                        .foregroundStyle(.white.opacity(LyricsLook.opacity(on: on, distance: distance)))
                        .shadow(color: .white.opacity(on ? 0.35 : 0), radius: on ? fontSize * 0.4 : 0)
                        .scaleEffect(on ? 1 : 0.94, anchor: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: text.isEmpty ? Self.pauseMark : text))
        .accessibilityHint(Text("Plays the song from this line"))
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// What VoiceOver reads for a pause.
    private static let pauseMark = "♪"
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

/// Plain lyrics, big. Without times, the words scroll along with the song (the line as far down the lyrics as the song is
/// through), and stay put for a while after a touch so they can be read and scrolled by hand (the Mac's pointer over them).
private struct PlainLyricsStage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let lyrics: RemoteLyrics
    let clock: LyricsClock
    let fontSize: CGFloat
    @State private var held = false
    @State private var release: Task<Void, Never>?

    /// A blank line between verses keeps its height.
    private func shown(_ line: RemoteLyrics.Line) -> String { line.text.isEmpty ? Self.blank : line.text }
    private static let blank = " "

    var body: some View {
        let target = lyrics.plainLine(at: clock.position, duration: clock.duration)
        ScrollViewReader { scroller in
            ScrollView {
                VStack(alignment: .leading, spacing: fontSize * 0.42) {
                    ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { i, line in
                        Text(verbatim: shown(line))
                            .font(.system(size: fontSize, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.82))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("lyrics-line-\(i)")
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
            .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in hold() }.onEnded { _ in letGo() })
            .onAppear { scroller.scrollTo(target, anchor: .center) }
            .onChange(of: target) { _, line in
                guard !held else { return }
                if reduceMotion {
                    scroller.scrollTo(line, anchor: .center)
                } else {
                    withAnimation(.easeInOut(duration: 1.2)) { scroller.scrollTo(line, anchor: .center) }
                }
            }
        }
    }

    private func hold() {
        release?.cancel()
        held = true
    }

    private func letGo() {
        release?.cancel()
        release = Task {
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            held = false
        }
    }
}

/// Previous, play or pause, next, and back to Now Playing, along the bottom of the Lyrics view: the Mac's window controls,
/// with the one that leaves full screen closing the view.
private struct LyricsControls: View {
    let session: RemoteSession
    let feedback: CommandFeedback
    var close: () -> Void

    var body: some View {
        let player = session.shownPlayer
        let playing = player?.playback == .playing
        HStack(spacing: 6) {
            Group {
                Button { feedback.run(session, .previous) } label: { Image(systemName: "backward.fill") }
                    .accessibilityLabel(Text("Previous"))
                    .accessibilityIdentifier("lyrics-previous")
                Button { feedback.run(session, .playPause) } label: {
                    Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 17)).frame(width: 22)
                }
                .accessibilityLabel(playing ? Text("Pause") : Text("Play"))
                .accessibilityIdentifier("lyrics-play-pause")
                Button { feedback.run(session, .next) } label: { Image(systemName: "forward.fill") }
                    .accessibilityLabel(Text("Next"))
                    .accessibilityIdentifier("lyrics-next")
            }
            .disabled(player?.nowPlaying == nil || !session.canControl)
            Divider().frame(height: 16)
            Button(action: close) { Image(systemName: "arrow.down.right.and.arrow.up.left") }
                .accessibilityLabel(Text("Done"))
                .accessibilityIdentifier("lyrics-close")
        }
        .buttonStyle(LyricsControlStyle())
        .font(.system(size: 14))
        .foregroundStyle(.white.opacity(0.9))
        .padding(.horizontal, 10)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
        .playbackDirection()
    }
}

/// A borderless control big enough for a finger.
private struct LyricsControlStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.5 : 1) : 0.35)
    }
}
