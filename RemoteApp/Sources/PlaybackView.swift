//
// Vespertine Remote: Playback. What this device can do to the sound of what plays on it, every part off until asked for,
// each with its own Reset: speed so far. Reached from Output > This iPhone, and from the speed chip on Now Playing.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI
import UniformTypeIdentifiers
import VespertinePhonePlayer
import VespertineRemoteClient

struct PlaybackView: View {
    let session: RemoteSession

    var body: some View {
        List {
            SpeedSection()
            BalanceSection(session: session)
            EqualizerSection(session: session)
            CrossfadeSection()
            SleepSection(session: session)
        }
        .obsidianList()
        .navigationTitle(Text("Playback")).navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("playback")
    }
}

/// What the row in Output says about Playback: what is on, or Off.
nonisolated enum PlaybackSummary {
    static func value(_ effects: PhoneEffects, equalizer: PhoneEQPreset? = nil, crossfade: Double = 0) -> String {
        var parts: [String] = []
        if let equalizer, !equalizer.isFlat { parts.append(PlaybackWords.name(equalizer)) }
        if crossfade > 0 { parts.append(String(localized: "Crossfade")) }
        if !effects.speedIsNeutral { parts.append(PlaybackWords.speed(effects.speed)) }
        if effects.balance != 0 { parts.append(MacSoundSection.caption(effects.balance)) }
        return parts.isEmpty ? String(localized: "Off") : parts.joined(separator: ", ")
    }
}

/// Speed: a slider in the Mac's steps, the Mac's presets, Slower and Faster, Keep Pitch, and Reset.
struct SpeedSection: View {
    private var target: PlayTarget { PlayTarget.shared }

    var body: some View {
        let effects = target.effects
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Speed")
                    Spacer()
                    Text(verbatim: PlaybackWords.speed(effects.speed))
                        .monospacedDigit()
                        .foregroundStyle(effects.speedIsNeutral ? Color.secondary : Palette.copper)
                }
                .accessibilityHidden(true)
                HStack(spacing: 8) {
                    stepButton("minus.circle", label: Text("Slower"), action: .slower, id: "speed-slower")
                    Slider(value: Binding(get: { PhoneSpeed.position(of: effects.speed) },
                                          set: { target.effects.speed = PhoneSpeed.quantized(PhoneSpeed.speed(atPosition: $0)) }), in: 0...1)
                        .tint(Palette.brass)
                        .accessibilityLabel(Text("Speed"))
                        .accessibilityValue(Text(verbatim: PlaybackWords.spokenSpeed(effects.speed)))
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: target.effects.speed = PhoneSpeed.apply(.faster, to: target.effects.speed)
                            case .decrement: target.effects.speed = PhoneSpeed.apply(.slower, to: target.effects.speed)
                            @unknown default: break
                            }
                        }
                        .accessibilityIdentifier("speed-slider")
                    stepButton("plus.circle", label: Text("Faster"), action: .faster, id: "speed-faster")
                }
                // Left is slower in every language: this row never mirrors, like a balance.
                .environment(\.layoutDirection, .leftToRight)
                FlowLayout(spacing: 8, lineSpacing: 8) {
                    ForEach(PhoneSpeed.Preset.allCases) { preset in
                        Button { target.effects.speed = preset.speed } label: {
                            Chip(text: PlaybackWords.name(preset), highlighted: PhoneSpeed.rounded(preset.speed) == effects.speed)
                                .frame(minHeight: 32)
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(PhoneSpeed.rounded(preset.speed) == effects.speed ? .isSelected : [])
                    }
                }
            }
            .padding(.vertical, 4)
            Toggle("Keep Pitch", isOn: Binding(get: { effects.keepsPitch }, set: { target.effects.keepsPitch = $0 }))
                .tint(Palette.brass)
                .accessibilityIdentifier("speed-keep-pitch")
            if !effects.speedIsNeutral || effects.keepsPitch {
                Button("Reset", role: .destructive) {
                    target.effects.speed = PhoneSpeed.normal
                    target.effects.keepsPitch = false
                }
                    .accessibilityIdentifier("speed-reset")
            }
        } header: {
            Text("Speed")
        } footer: {
            Text("Songs play faster or slower. The pitch follows the speed, as on a turntable; Keep Pitch changes only the tempo. At 1.00× nothing is changed. DSD sent to a DAC as DoP, and surround handed whole to iOS or to a multichannel output, always play at normal speed.")
        }
    }

    private func stepButton(_ symbol: String, label: Text, action: PhoneSpeed.Action, id: String) -> some View {
        Button { target.effects.speed = PhoneSpeed.apply(action, to: target.effects.speed) } label: {
            Image(systemName: symbol).font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.text2)
        .accessibilityLabel(label)
        .accessibilityIdentifier(id)
    }
}

/// Balance: a slider from the left speaker to the right, in steps of 5, and Center Balance. Each output keeps its own.
struct BalanceSection: View {
    let session: RemoteSession
    private var target: PlayTarget { PlayTarget.shared }

    var body: some View {
        let balance = target.effects.balance
        let player = session.phone?.playback.player
        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Balance")
                    Spacer()
                    Text(verbatim: MacSoundSection.caption(balance))
                        .monospacedDigit()
                        .foregroundStyle(balance == 0 ? Color.secondary : Palette.copper)
                }
                .accessibilityHidden(true)
                // Left is the left speaker in every language: this row never mirrors.
                HStack(spacing: 10) {
                    Text("Left").font(.caption).foregroundStyle(Color.secondary).accessibilityHidden(true)
                    Slider(value: Binding(get: { balance }, set: { target.effects.balance = PhoneBalance.settled(PhoneBalance.quantized($0)) }), in: -1...1)
                        // Neither side of the knob is "filled": this is a position, not a level.
                        .tint(Color(uiColor: .systemGray4))
                        .accessibilityLabel(Text("Balance"))
                        .accessibilityValue(Text(verbatim: MacSoundSection.caption(balance)))
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: target.effects.balance = PhoneBalance.apply(.right, to: target.effects.balance)
                            case .decrement: target.effects.balance = PhoneBalance.apply(.left, to: target.effects.balance)
                            @unknown default: break
                            }
                        }
                        .accessibilityIdentifier("balance-slider")
                    Text("Right").font(.caption).foregroundStyle(Color.secondary).accessibilityHidden(true)
                }
                .environment(\.layoutDirection, .leftToRight)
                if balance != 0, let player, player.state != .idle, !player.balanceApplies {
                    Text("Not applied to the song playing now").font(.caption).foregroundStyle(Color.secondary)
                        .accessibilityIdentifier("balance-not-applied")
                }
            }
            .padding(.vertical, 4)
            if balance != 0 {
                Button("Center Balance", role: .destructive) { target.effects.balance = 0 }
                    .accessibilityIdentifier("balance-center")
            }
        } header: {
            Text("Balance")
        } footer: {
            Text("Turns one side down and never the other one up; centered, nothing is changed. Each output, a speaker, headphones or a DAC, keeps its own balance. It applies to stereo songs, not to mono, surround or DoP.")
        }
    }
}

/// Equalizer: a preset for this output (off, the ten graphic bands, or one imported from AutoEQ or Equalizer APO).
struct EqualizerSection: View {
    let session: RemoteSession
    private var target: PlayTarget { PlayTarget.shared }
    @State private var importing = false
    @State private var importFailed = false

    var body: some View {
        let book = target.eqBook
        let route = session.phone?.route
        let chosen = target.chosenEqualizerID(route)
        Section {
            Picker("Equalizer", selection: Binding(get: { chosen }, set: { id in target.updateEqualizer { $0.choose(id, for: route) } })) {
                Text("Off").tag(String?.none)
                Text(verbatim: PlaybackWords.name(book.graphic)).tag(String?.some(PhoneEQPreset.graphicID))
                ForEach(book.presets) { Text(verbatim: $0.name).tag(String?.some($0.id)) }
            }
            .accessibilityIdentifier("equalizer-picker")
            NavigationLink("Graphic Bands") { GraphicEqualizerView() }
                .accessibilityIdentifier("equalizer-bands")
            Button("Import an AutoEQ or Equalizer APO file") { importing = true }
                .accessibilityIdentifier("equalizer-import")
            if importFailed {
                Text("The file has no filters. Choose an AutoEQ “ParametricEQ.txt” or an Equalizer APO configuration.")
                    .font(.caption).foregroundStyle(Color.red)
            }
            if let chosen, chosen != PhoneEQPreset.graphicID {
                Button("Remove", role: .destructive) { target.updateEqualizer { $0.remove(chosen) } }
                    .accessibilityIdentifier("equalizer-remove")
            }
        } header: {
            Text("Equalizer")
        } footer: {
            Text("Shapes the sound with up to 20 filters. Import an AutoEQ or Equalizer APO file, or use the ten graphic bands. Each output keeps its own choice. It is not applied to DoP, nor to surround handed whole to iOS.")
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .text, .data]) { result in
            guard case .success(let url) = result else { return }
            importFailed = !Self.add(url, route: route)
        }
    }

    /// Reads a preset from a text file, adds it and chooses it for `route`. False: the file has no filters.
    @discardableResult
    static func add(_ url: URL, route: PhoneRoute?) -> Bool {
        let opened = url.startAccessingSecurityScopedResource()
        defer { if opened { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return false }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) ?? ""
        guard let preset = PhoneEQPreset(parsing: text, name: url.deletingPathExtension().lastPathComponent) else { return false }
        PlayTarget.shared.updateEqualizer { book in
            let id = book.add(preset)
            book.choose(id, for: route)
        }
        return true
    }
}

/// The ten graphic bands and the preamp, to edit by hand.
struct GraphicEqualizerView: View {
    private var target: PlayTarget { PlayTarget.shared }

    var body: some View {
        let graphic = target.eqBook.graphic
        List {
            Section {
                ForEach(graphic.bands.indices, id: \.self) { index in
                    HStack(spacing: 10) {
                        Text(verbatim: PlaybackWords.frequency(graphic.bands[index].frequency))
                            .font(.caption).monospacedDigit().frame(width: 58, alignment: .leading)
                        Slider(value: Binding(get: { graphic.bands[index].gain }, set: { value in change { $0.bands[index].gain = value } }), in: -12...12, step: 0.5)
                            .tint(Palette.brass)
                            .accessibilityLabel(Text(verbatim: PlaybackWords.frequency(graphic.bands[index].frequency)))
                            .accessibilityValue(Text(verbatim: PlaybackWords.gain(graphic.bands[index].gain)))
                        Text(verbatim: PlaybackWords.gain(graphic.bands[index].gain))
                            .font(.caption).monospacedDigit().foregroundStyle(graphic.bands[index].gain == 0 ? Color.secondary : Palette.copper)
                            .frame(width: 64, alignment: .trailing)
                    }
                    .environment(\.layoutDirection, .leftToRight)
                }
            }
            Section {
                HStack(spacing: 10) {
                    Text("Preamp").font(.caption).frame(width: 58, alignment: .leading)
                    Slider(value: Binding(get: { graphic.preamp }, set: { value in change { $0.preamp = value } }), in: -12...6, step: 0.5)
                        .tint(Palette.brass)
                        .accessibilityLabel(Text("Preamp"))
                        .accessibilityValue(Text(verbatim: PlaybackWords.gain(graphic.preamp)))
                    Text(verbatim: PlaybackWords.gain(graphic.preamp)).font(.caption).monospacedDigit().frame(width: 64, alignment: .trailing)
                }
                .environment(\.layoutDirection, .leftToRight)
                if graphic.clippingRisk > 0 {
                    Text("Peaks can clip by up to \(PlaybackWords.gain(graphic.clippingRisk)). Lower the preamp.")
                        .font(.caption).foregroundStyle(Palette.copper)
                }
                if !graphic.isFlat {
                    Button("Reset", role: .destructive) { target.updateEqualizer { $0.setGraphic(.graphic()) } }
                        .accessibilityIdentifier("graphic-reset")
                }
            }
        }
        .obsidianList()
        .navigationTitle(Text("Graphic Bands")).navigationBarTitleDisplayMode(.inline)
    }

    private func change(_ edit: (inout PhoneEQPreset) -> Void) {
        target.updateEqualizer { book in
            var graphic = book.graphic
            edit(&graphic)
            book.setGraphic(graphic)
        }
    }
}

/// Sleep Timer: pause after 15 to 90 minutes (the last ten seconds fade) or at the end of the song. Off until set.
struct SleepSection: View {
    let session: RemoteSession

    var body: some View {
        if let playback = session.phone?.playback {
            Section {
                Picker("Sleep Timer", selection: Binding(get: { playback.sleepMode }, set: { playback.setSleep($0) })) {
                    Text("Off").tag(PhoneSleep.off)
                    ForEach(SleepClock.minuteChoices, id: \.self) { minutes in
                        Text(verbatim: Self.length(minutes)).tag(PhoneSleep.after(minutes: minutes))
                    }
                    Text("End of Song").tag(PhoneSleep.endOfSong)
                }
                .accessibilityIdentifier("sleep-picker")
                if let deadline = playback.sleepDeadline {
                    Text(deadline, style: .timer).font(.caption.monospacedDigit()).foregroundStyle(Palette.copper)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityIdentifier("sleep-countdown")
                }
            } header: {
                Text("Sleep Timer")
            } footer: {
                Text("Pauses the music after a time, or when the song ends. The last ten seconds fade out. Off until you set it, and off again once it has paused the music.")
            }
        }
    }

    /// "15 minutes", in the person's language.
    static func length(_ minutes: Int) -> String {
        Duration.seconds(minutes * 60).formatted(.units(allowed: [.minutes], width: .wide))
    }
}

/// Crossfade: songs blend into the next over 1 to 12 seconds (an album's own order stays gapless). Off until switched on.
struct CrossfadeSection: View {
    private var target: PlayTarget { PlayTarget.shared }

    var body: some View {
        let seconds = target.crossfade
        Section {
            Toggle("Crossfade", isOn: Binding(get: { seconds > 0 }, set: { on in
                // Back to the length last chosen (6 seconds the first time).
                target.crossfade = on ? max(PhoneCrossfade.range.lowerBound, PlayTarget.lastCrossfade) : 0
            }))
            .tint(Palette.brass)
            .accessibilityIdentifier("crossfade-toggle")
            if seconds > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Length")
                        Spacer()
                        Text(verbatim: Self.length(seconds)).monospacedDigit().foregroundStyle(Palette.copper)
                    }
                    .accessibilityHidden(true)
                    Slider(value: Binding(get: { seconds }, set: { target.crossfade = PhoneCrossfade.clamped($0.rounded()); PlayTarget.lastCrossfade = target.crossfade }),
                           in: PhoneCrossfade.range, step: 1)
                        .tint(Palette.brass)
                        .accessibilityLabel(Text("Length"))
                        .accessibilityValue(Text(verbatim: Self.length(seconds)))
                        .accessibilityIdentifier("crossfade-length")
                }
            }
        } header: {
            Text("Crossfade")
        } footer: {
            Text("Blends the end of a song into the start of the next with equal power. An album’s songs in their own order stay gapless, and so do songs at another sample rate, and DoP. While two songs overlap, their samples are mixed.")
        }
    }

    /// "6 seconds", in the person's language.
    static func length(_ seconds: Double) -> String {
        Duration.seconds(Int(seconds.rounded())).formatted(.units(allowed: [.seconds], width: .wide))
    }
}
