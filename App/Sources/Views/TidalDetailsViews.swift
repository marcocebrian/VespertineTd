//
// Vespertine (this fork): the inspector's TIDAL group for a song TIDAL has (a TIDAL song, or a file with a TIDAL copy): its
// ids, the quality TIDAL lists, release facts, ReplayGain, credits and lyrics, asked of TIDAL when the group opens.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import SwiftUI
import VespertineLibrary
import VespertineTidal

struct TidalDetailsSection: View {
    @Environment(AppModel.self) private var model
    let track: Track
    @State private var details: TidalSongDetails?
    @State private var problem: String?

    private var songID: String? { TidalRadioMenuItem.tidalID(track, model: model) }

    var body: some View {
        if model.streaming.tidalShown, let songID {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(text: Tidal.name)
                if let details {
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                        copyable(String(localized: "Track ID", comment: "TIDAL details: TIDAL's id of the song."), details.trackID)
                        if let album = details.albumID { copyable(String(localized: "Album ID", comment: "TIDAL details: TIDAL's id of the album."), album) }
                        if let quality = details.audioQuality {
                            row(String(localized: "Listed", comment: "TIDAL details: the best quality TIDAL lists for the song."), Self.listed(quality, tags: details.mediaTags))
                        }
                        if let isrc = details.isrc { copyable("ISRC", isrc) }
                        if let upc = details.upc { copyable("UPC", upc) }
                        if let date = details.releaseDate { row(String(localized: "Released", comment: "TIDAL details: release date."), String(date.prefix(10))) }
                        if let copyright = details.copyright { row(String(localized: "Copyright", comment: "TIDAL details."), copyright) }
                        if details.explicit { row(String(localized: "Explicit", comment: "TIDAL details: the song is marked explicit."), String(localized: "Yes")) }
                        if let gain = details.replayGain {
                            row("ReplayGain", gain.formatted(.number.precision(.fractionLength(2)).sign(strategy: .always())) + " dB")
                        }
                    }
                    Button(String(localized: "Show on TIDAL", comment: "TIDAL details: open the song on tidal.com.")) {
                        if let url = URL(string: "https://tidal.com/browse/track/\(details.trackID)") { NSWorkspace.shared.open(url) }
                    }
                    .buttonStyle(.link).font(Typeface.ui(11.5)).padding(.top, 4)
                    if !details.credits.isEmpty {
                        SectionLabel(text: String(localized: "Credits", comment: "TIDAL details: who made the song.")).padding(.top, 10)
                        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                            ForEach(details.credits, id: \.type) { credit in
                                GridRow {
                                    Text(verbatim: credit.type).font(Typeface.ui(11.5)).foregroundStyle(Palette.text3)
                                    Text(verbatim: credit.contributors.map(\.name).joined(separator: ", "))
                                        .font(Typeface.ui(11.5)).foregroundStyle(Palette.text2).textSelection(.enabled)
                                }
                            }
                        }
                    }
                    if let lyrics = details.lyrics {
                        SectionLabel(text: String(localized: "Lyrics on TIDAL", comment: "TIDAL details: the song's lyrics as TIDAL has them.")).padding(.top, 10)
                        ScrollView {
                            Text(verbatim: lyrics).font(Typeface.ui(12)).foregroundStyle(Palette.text2).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 180)
                        .padding(6)
                        .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6))
                    }
                } else if let problem {
                    Text(problem).font(Typeface.ui(11.5)).foregroundStyle(Palette.text3)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.top, 16)
            .task(id: songID) {
                details = nil; problem = nil
                guard let (_, provider) = model.streaming.tidalAccount() else { problem = TidalWords.signIn; return }
                do { details = try await provider.details(songID) } catch { problem = error.localizedDescription }
            }
        }
    }

    /// "Hi-Res Lossless · Dolby Atmos".
    static func listed(_ quality: String, tags: [String]) -> String {
        func name(_ value: String) -> String {
            switch value {
            case "HI_RES_LOSSLESS", "HI_RES", "HIRES_LOSSLESS": String(localized: "Hi-Res Lossless")
            case "LOSSLESS": String(localized: "Lossless")
            case "HIGH": String(localized: "High (AAC 320)")
            case "LOW": String(localized: "Low (AAC 96)")
            case "DOLBY_ATMOS": "Dolby Atmos"
            case "SONY_360RA": "360 Reality Audio"
            default: value
            }
        }
        var names = [name(quality)]
        for tag in tags.map(name) where !names.contains(tag) { names.append(tag) }
        return names.joined(separator: " · ")
    }

    private func row(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(key).font(Typeface.ui(11.5)).foregroundStyle(Palette.text3)
            Text(verbatim: value).font(Typeface.mono(11)).foregroundStyle(Palette.text2).textSelection(.enabled)
        }
    }

    private func copyable(_ key: String, _ value: String) -> some View {
        GridRow {
            Text(key).font(Typeface.ui(11.5)).foregroundStyle(Palette.text3)
            Text(verbatim: value).font(Typeface.mono(11)).foregroundStyle(Palette.text2).textSelection(.enabled)
                .contextMenu {
                    Button(String(localized: "Copy")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(value, forType: .string)
                    }
                }
        }
    }
}

/// The Analysis tab's button for a TIDAL song: what it does, Analyze (or Re-analyze), and why the last try didn't finish.
struct TidalAnalysisControls: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let analyzedAt: Date?

    var body: some View {
        let busy = track.id.map(model.tidalAnalysis.busy.contains) ?? false
        VStack(alignment: .leading, spacing: 8) {
            if analyzedAt == nil {
                Text("Reads the song from TIDAL at your quality setting into a temporary file, decodes it at its native rate and checks for zero-padded bits, upsampling, lossy origins and synthesized high frequencies. The file is deleted afterwards.",
                     comment: "Analysis tab, for a TIDAL song (this fork).")
                    .font(Typeface.ui(11.5)).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                if let analyzedAt {
                    Text("Analyzed \(analyzedAt.formatted(.relative(presentation: .named)))").font(Typeface.ui(10.5)).foregroundStyle(Palette.text3)
                    Spacer()
                }
                Button(busy ? String(localized: "Analyzing…") : analyzedAt == nil ? String(localized: "Analyze") : String(localized: "Re-analyze")) {
                    model.tidalAnalysis.analyze(track, model: model)
                }
                .buttonStyle(QuietButtonStyle(compact: analyzedAt != nil))
                .disabled(busy)
                if busy { ProgressView().controlSize(.small).tint(Palette.brass) }
            }
            if let id = track.id, let problem = model.tidalAnalysis.problems[id] {
                Text(problem).font(Typeface.ui(11)).foregroundStyle(Palette.copper).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: track.id) {
            // QA (`-VespertineRunAnalysis`), as for files: analyze what the tab shows when it has no result.
            if LaunchArguments().bool(forKey: "VespertineRunAnalysis"), analyzedAt == nil { model.tidalAnalysis.analyze(track, model: model) }
        }
    }
}
