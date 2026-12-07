//
// Vespertine Remote: Playback. What this device can do to the sound of what plays on it, every part off until asked for,
// each with its own Reset: speed so far. Reached from Output > This iPhone, and from the speed chip on Now Playing.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import SwiftUI
import VespertinePhonePlayer

struct PlaybackView: View {
    var body: some View {
        List {
            SpeedSection()
        }
        .obsidianList()
        .navigationTitle(Text("Playback")).navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("playback")
    }
}

/// What the row in Output says about Playback: what is on, or Off.
nonisolated enum PlaybackSummary {
    static func value(_ effects: PhoneEffects) -> String {
        effects.isNeutral ? String(localized: "Off") : PlaybackWords.speed(effects.speed)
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
                        .foregroundStyle(effects.isNeutral ? Color.secondary : Palette.copper)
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
            if effects != PhoneEffects() {
                Button("Reset", role: .destructive) { target.effects = PhoneEffects() }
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
