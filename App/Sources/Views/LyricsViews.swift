//
// Vespertine: the song's lyrics in Now Playing: plain, or synced lines that follow the song.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import VespertineLibrary
import SwiftUI

/// The lyrics button beside "Now Playing": shows or hides the lyrics under the song.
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

/// The lyrics of the song that is playing: from its tag (plain, or LRC text) or a .lrc beside its file.
struct LyricsPanel: View {
    @Environment(AppModel.self) private var model
    let track: Track
    @State private var lyrics: Lyrics?
    @State private var loadedFor: String?

    /// Tall enough for about ten lines; the cover above gives way for it.
    static let height: CGFloat = 260

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(text: String(localized: "Lyrics"))
            Group {
                if let lyrics, lyrics.isSynced {
                    SyncedLyricsView(lyrics: lyrics)
                } else if let lyrics {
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
                } else if loadedFor == request {
                    VStack(spacing: 6) {
                        Text("No lyrics for this song").font(Typeface.ui(12.5, weight: .medium)).foregroundStyle(Palette.text2)
                        Text("Lyrics come from the song’s file, or from a .lrc file with the same name next to it.")
                            .font(Typeface.ui(11)).foregroundStyle(Palette.text3)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityElement(children: .combine)
                } else {
                    Color.clear
                }
            }
            .frame(height: Self.height)
            .padding(.top, 8)
        }
        .task(id: request) {
            // The library's current row: a lyrics edit in the tag editor shows here at once.
            var latest = track
            if let id = track.id, let row = model.library.tracks(ids: [id]).first { latest = row }
            let found = await Lyrics.find(for: latest)
            guard !Task.isCancelled else { return }
            lyrics = found
            loadedFor = request
        }
    }

    /// What the lyrics are read again for: another song, or a change to the library (a tag edit).
    private var request: String { "\(track.location)\u{0}\(model.library.revision)" }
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
