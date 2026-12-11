//
// Vespertine: TIDAL (unofficial, beta) in Settings › Library, and its sign-in. Off by default; off, nothing is sent to TIDAL.
// Without a client to sign in with, it says so and offers to add the listener's own client file. On, it shows the account,
// the quality ceiling (Max until lowered), the separate play-report switch with what it does and why one might want it on or
// off, where the sign-in is kept, and what "unofficial" means.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VespertineLibrary
import VespertineStreaming
import VespertineTidal

enum TidalSwitch {
    static var title: String {
        String(localized: "TIDAL (unofficial, beta)", comment: "Settings and Setup: the switch that lets Vespertine play the listener’s TIDAL subscription. “TIDAL” is a brand name and stays as it is; “unofficial” and “beta” are translated.")
    }

    static var explanation: String {
        String(localized: "Plays TIDAL with your own subscription, through Vespertine’s own sound path. Not made or approved by TIDAL. Off, nothing is sent to TIDAL.", comment: "Settings and Setup: the caption under the TIDAL (unofficial, beta) switch.")
    }

    static var notAvailable: String {
        String(localized: "This copy of Vespertine has no TIDAL client to sign in with. If you have a TIDAL client file of your own, add it here.", comment: "Settings: TIDAL can’t be used in this build of the app unless the listener adds their own client file (a small JSON file naming a TIDAL client id).")
    }

    static var reportsTitle: String {
        String(localized: "Tell TIDAL what I play", comment: "Settings: a switch, off by default, that reports each played song to TIDAL.")
    }

    static var reportsExplanation: String {
        String(localized: "Off, TIDAL is not told which songs you play here. On, each song that counts as played is reported to TIDAL, as TIDAL’s own apps do, so the play can count toward the artist’s payout. Leave it off to send TIDAL less through an interface it hasn’t approved for Vespertine.", comment: "Settings: the caption under “Tell TIDAL what I play”: what it does, and why someone might turn it on (artists are paid per play) or off (less use of TIDAL’s unofficial interface).")
    }

    static var reportsBeta: String {
        String(localized: "In this beta nothing is sent yet, even with this on: the way TIDAL’s apps report plays is still being checked.", comment: "Settings: under the TIDAL play-report switch. The feature is not active yet in this beta.")
    }

    static var keychain: String {
        String(localized: "You sign in on TIDAL’s own page or with a code, so Vespertine never sees your password. Your sign-in is kept in the macOS Keychain and nowhere else, and signing out deletes it. Songs are only streamed, never kept.", comment: "Settings: where the TIDAL sign-in is kept, and that nothing is downloaded.")
    }

    static var disclaimer: String {
        String(localized: "Vespertine uses the interface TIDAL’s own apps use, without TIDAL’s approval. It may stop working when TIDAL changes it, and TIDAL could limit an account that uses it. TIDAL is a trademark of its owner.", comment: "Settings: what “unofficial” means for TIDAL in Vespertine.")
    }

    static let about = URL(string: "https://github.com/vespertineapp/Vespertine/blob/main/docs/STREAMING.md")!

    /// "Max", "Lossless", "High" and what each is.
    static var atmosTitle: String {
        String(localized: "Dolby Atmos when TIDAL has it", comment: "Settings, TIDAL: play a song’s Dolby Atmos mix when TIDAL has one.")
    }

    static var copiesTitle: String {
        String(localized: "Treat local and TIDAL copies as one", comment: "Settings, TIDAL: a song the listener has as a file and on TIDAL is one song.")
    }

    static var copiesExplanation: String {
        String(localized: "A song you have as a file and on TIDAL (the same ISRC, or the same artist, album, title and length) is listed once in Songs, Favorites and search, and plays from the file wherever you start it, TIDAL’s playlists included. TIDAL’s copy plays when the file can’t: it is gone, or its drive or share isn’t there. If two songs are joined by mistake, choose Not the Same Song on either.", comment: "Settings, TIDAL: what the switch that treats local and TIDAL copies as one does. “Not the Same Song” is a menu item.")
    }

    static var notSame: String {
        String(localized: "Not the Same Song", comment: "Menu item and button: a song the library has as a file and on TIDAL was taken for one song by mistake; they become two songs.")
    }

    static var notSameHelp: String {
        String(localized: "Taken for the same song as your file. If it isn’t, this makes them two songs again, for good.", comment: "Help tag of the Not the Same Song button beside TIDAL’s copy of a song the listener also has as a file.")
    }

    static var atmosExplanation: String {
        String(localized: "TIDAL sends its Dolby Atmos mixes protected (FairPlay), so macOS’s own player plays them, as TIDAL’s app does: Spatial Audio on headphones, the speakers of a multichannel output. Vespertine never sees those samples: no meters, never bit-perfect. Off, the stereo version plays.", comment: "Settings, TIDAL: what the Dolby Atmos switch does.")
    }

    static func qualityDetail(_ quality: StreamQuality) -> String {
        switch quality {
        case .max: String(localized: "Up to 24-bit/192 kHz FLAC where TIDAL has it.", comment: "Settings: what TIDAL’s Max quality is.")
        case .lossless: String(localized: "CD quality: 16-bit/44.1 kHz FLAC.", comment: "Settings: what TIDAL’s Lossless quality is.")
        case .high: String(localized: "AAC at 320 kb/s. Uses the least data, and is never bit-perfect.", comment: "Settings: what TIDAL’s High quality is.")
        }
    }
}

/// TIDAL's section of Settings › Library, under Music Servers.
struct TidalSettingsSection: View {
    @Environment(AppModel.self) private var model
    @State private var signingIn: SignInTarget?
    @State private var removing: LibrarySource?
    @State private var importing = false
    @State private var clientProblem: String?

    struct SignInTarget: Identifiable {
        var source: LibrarySource?
        var id: String { source?.path ?? "new" }
    }

    private let id = Tidal.providerID

    var body: some View {
        let streaming = model.streaming
        Section {
            if streaming.isAvailable(id) {
                Toggle(TidalSwitch.title, isOn: Binding(get: { streaming.isOn(id) }, set: {
                    streaming.setOn($0, id)
                    model.library.linksStreamedCopies = model.settings.treatTidalCopiesAsOne   // follows the switch until chosen
                }))
                    .accessibilityLabel(TidalSwitch.title)
                Text(TidalSwitch.explanation).font(.caption).foregroundStyle(.secondary)
                if streaming.isOn(id) { onRows(streaming) }
            } else {
                LabeledContent(TidalSwitch.title) {
                    Text(StreamingError.notAvailableInThisBuild.localizedDescription).foregroundStyle(.secondary)
                }
                Text(TidalSwitch.notAvailable).font(.caption).foregroundStyle(.secondary)
                clientButtons(streaming)
            }
        } header: {
            Text(verbatim: Tidal.name)
        }
        .sheet(item: $signingIn) { target in TidalSignInSheet(source: target.source) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            clientProblem = (try? Data(contentsOf: url)).map { streaming.installTidalClient($0) } ?? TidalConfigError.unreadable.localizedDescription
        }
        .alert(removing.map { String(localized: "Remove “\($0.displayName)” from the library?", comment: "%@ is the name of a music server’s account.") } ?? "",
               isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { source in
            Button("Remove", role: .destructive) { streaming.remove(source) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its songs and playlists leave Vespertine, and its sign-in is deleted from the Keychain. Nothing changes on TIDAL.", comment: "Settings: removing the TIDAL account from Vespertine.")
        }
    }

    @ViewBuilder private func onRows(_ streaming: StreamingModel) -> some View {
        let accounts = streaming.accounts(id)
        ForEach(accounts, id: \.path) { source in
            TidalAccountRow(source: source, signIn: { signingIn = SignInTarget(source: source) }, remove: { removing = source })
        }
        if accounts.isEmpty {
            Button(String(localized: "Sign In to TIDAL…", comment: "Settings: opens the TIDAL sign-in.")) { signingIn = SignInTarget() }
        }
        qualityPicker(streaming, limit: accounts.first.flatMap { streaming.state($0).limit })
        TidalDownloadsSettingsRows()
        TidalSyncStatusRows()
        Toggle(TidalSwitch.atmosTitle, isOn: Binding(get: { streaming.immersive(id) }, set: { streaming.setImmersive($0, id) }))
            .accessibilityLabel(TidalSwitch.atmosTitle)
        Text(TidalSwitch.atmosExplanation).font(.caption).foregroundStyle(.secondary)
        Toggle(TidalSwitch.copiesTitle, isOn: Binding(get: { model.settings.treatTidalCopiesAsOne }, set: {
            model.settings.treatTidalCopiesAsOne = $0
            model.library.linksStreamedCopies = $0
            model.player.resolveVersions()
        }))
        .accessibilityLabel(TidalSwitch.copiesTitle)
        Text(TidalSwitch.copiesExplanation).font(.caption).foregroundStyle(.secondary)
        Toggle(TidalSwitch.reportsTitle, isOn: Binding(get: { streaming.reports(id) }, set: { streaming.setReports($0, id) }))
            .accessibilityLabel(TidalSwitch.reportsTitle)
        Text(TidalSwitch.reportsExplanation).font(.caption).foregroundStyle(.secondary)
        Text(TidalSwitch.reportsBeta).font(.caption).foregroundStyle(.secondary)
        Text(TidalSwitch.keychain).font(.caption).foregroundStyle(.secondary)
        VStack(alignment: .leading, spacing: 4) {
            Text(TidalSwitch.disclaimer).font(.caption).foregroundStyle(.secondary)
            Link(String(localized: "About streaming in Vespertine", comment: "Settings: a link to the documentation of Vespertine's streaming rules."), destination: TidalSwitch.about)
                .font(.caption)
        }
        clientButtons(streaming)
    }

    @ViewBuilder private func qualityPicker(_ streaming: StreamingModel, limit: StreamQuality?) -> some View {
        let best = streaming.descriptor(id)?.qualityCeiling ?? .lossless
        let choices = StreamQuality.allCases.filter { $0 <= best }.reversed()
        let _ = streaming.qualityVersion
        let chosen = streaming.quality(id) ?? best
        Picker(String(localized: "Quality", comment: "Settings: the most TIDAL may send (Max, Lossless, High)."),
               selection: Binding(get: { streaming.quality(id) ?? best }, set: { streaming.setQuality($0, id) })) {
            ForEach(Array(choices), id: \.self) { quality in
                Text(verbatim: StreamDelivery.name(quality)).tag(quality)
            }
        }
        .accessibilityLabel(String(localized: "Quality"))
        Text(TidalSwitch.qualityDetail(chosen)).font(.caption).foregroundStyle(.secondary)
        if let limit, limit < chosen {
            Text(String(localized: "Your sign-in with a code gets \(StreamDelivery.name(limit)) at most. Sign in on TIDAL’s page for \(StreamDelivery.name(chosen)).", comment: "Settings: the TIDAL account was signed in with a device code, which TIDAL limits. First %@ is the tier it gets (Lossless), second the one chosen (Max)."))
                .font(.caption).foregroundStyle(Palette.copper)
        } else if best < .max {
            Text("This copy’s TIDAL client can only sign in with a code, which TIDAL sends at CD quality at most.", comment: "Settings: the TIDAL client available has no page sign-in, so Max is not offered.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The listener's own client file: added, replaced or removed.
    @ViewBuilder private func clientButtons(_ streaming: StreamingModel) -> some View {
        let own = { if case .available(_, .listener) = streaming.tidal { true } else { false } }()
        HStack {
            Button(own ? String(localized: "Replace Client File…", comment: "Settings, TIDAL: choose another client file of the listener’s own.")
                       : String(localized: "Use Your Own Client File…", comment: "Settings, TIDAL: choose a client file of the listener’s own (JSON).")) { importing = true }
            Button(String(localized: "Paste Client File", comment: "Settings, TIDAL: read a client file’s text from the clipboard.")) {
                let text = NSPasteboard.general.string(forType: .string) ?? ""
                clientProblem = streaming.installTidalClient(Data(text.utf8))
            }
            if own {
                Button(String(localized: "Remove Client File", comment: "Settings, TIDAL: delete the listener’s own client file.")) {
                    streaming.removeTidalClient()
                    clientProblem = nil
                }
            }
        }
        if own {
            Text("Signing in with your own client file. It is kept in Application Support, readable only by you.", comment: "Settings, TIDAL: the listener’s own client file is in use.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if let clientProblem {
            Text(clientProblem).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The TIDAL account in Settings: who is signed in and at what quality, what it is doing, and what can be done with it.
private struct TidalAccountRow: View {
    @Environment(AppModel.self) private var model
    let source: LibrarySource
    let signIn: () -> Void
    let remove: () -> Void

    var body: some View {
        let state = model.streaming.state(source)
        let signedIn = { if case .signedIn = state.session { true } else { false } }()
        HStack {
            Image(systemName: "waveform")
            VStack(alignment: .leading) {
                Text(verbatim: Tidal.name)
                TimelineView(.periodic(from: .now, by: 5)) { _ in
                    Text(TidalStatus.line(state, waitingUntil: model.streaming.waitingUntil(source), ceiling: model.streaming.quality(Tidal.providerID)))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if state.syncing { ProgressView().controlSize(.small) }
            Button("Refresh") { model.streaming.sync(source) }.disabled(!signedIn || state.syncing)
            if signedIn {
                Button("Sign Out") { model.streaming.signOut(source) }
            } else {
                Button("Sign In…", action: signIn)
            }
            Button("Remove", action: remove)
        }
    }
}

enum TidalStatus {
    /// "Signed in as vesper.listener · Max", or "Signed in · Max" for an account TIDAL knows by its email only (no name).
    static func signedIn(_ user: String, tier: String) -> String {
        user.isEmpty
            ? String(localized: "Signed in · \(tier)", comment: "Settings and the TIDAL sign-in: signed in to an account that has no name besides its email (never shown). %@ is the quality it plays at (Max, Lossless, High).")
            : String(localized: "Signed in as \(user) · \(tier)", comment: "Settings: the TIDAL account. First %@ is the user name, second the quality it plays at (Max, Lossless, High).")
    }

    /// "Signed in as vesper.listener · Max"; otherwise what the music servers' rows say (a wait, a problem, a sync).
    @MainActor static func line(_ state: StreamingModel.AccountState, waitingUntil: Date?, ceiling: StreamQuality?) -> String {
        if let waitingUntil {
            let wait = StreamingError.wait(waitingUntil.timeIntervalSinceNow)
            return String(localized: "TIDAL asked Vespertine to wait. It will try again in \(wait).", comment: "Settings: TIDAL answered “too many requests”. %@ is a duration such as “1 minute”.")
        }
        if waitingUntil == nil, state.problem == nil, !state.syncing, case .signedIn(let user) = state.session {
            return signedIn(user, tier: StreamDelivery.name(min(ceiling ?? .max, state.limit ?? .max)))
        }
        if state.session == .signedOut, state.problem == nil, waitingUntil == nil {
            return String(localized: "Sign in to TIDAL again. Its music stays listed, and plays again once you do.", comment: "Settings: the TIDAL account has no usable sign-in.")
        }
        if state.syncing {
            return String(localized: "Listing your TIDAL collection. Songs so far: \(state.listed.formatted())", comment: "Settings: the listener’s TIDAL collection is being read. %@ is how many songs so far.")
        }
        return ServerStatus.line(state, waitingUntil: waitingUntil)
    }
}

// MARK: - Signing in

/// Signing in to TIDAL: on TIDAL's own page (Max, recommended), or with a code typed at TIDAL's site (Lossless).
struct TidalSignInSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let source: LibrarySource?
    /// QA only: a sign-in shown in a given phase.
    var preview: ServiceSignIn?

    @State private var signIn: ServiceSignIn?

    var body: some View {
        let flow = preview ?? signIn
        VStack(alignment: .leading, spacing: 0) {
            if let flow {
                content(flow)
            }
        }
        .frame(width: 440)
        .background(Palette.window)
        .preferredColorScheme(.dark)
        .onAppear {
            if preview == nil, signIn == nil { signIn = ServiceSignIn(Tidal.providerID, source: source, streaming: model.streaming) }
        }
        .onDisappear { if preview == nil { signIn?.cancel() } }
    }

    @ViewBuilder private func content(_ flow: ServiceSignIn) -> some View {
        switch flow.phase {
        case .page(let url, _):
            pageView(flow, url)
        default:
            VStack(alignment: .leading, spacing: 16) {
                header
                main(flow)
                footer(flow)
            }
            .padding(24)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: TidalSwitch.title).font(Typeface.serif(22, weight: .medium)).foregroundStyle(Palette.text)
            Text("Sign in with your TIDAL account. You need your own TIDAL subscription. Vespertine never sees your password.", comment: "TIDAL sign-in sheet: what signing in needs.")
                .font(Typeface.ui(12.5)).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func main(_ flow: ServiceSignIn) -> some View {
        switch flow.phase {
        case .choosing, .starting, .page:
            VStack(alignment: .leading, spacing: 10) {
                if flow.methods.contains(.browser) {
                    method(symbol: "safari", title: String(localized: "Sign in on TIDAL’s page", comment: "TIDAL sign-in: the recommended way, TIDAL’s own sign-in page in a window."),
                           detail: String(localized: "Recommended. Gets Max: up to 24-bit/192 kHz. The page is TIDAL’s own, in a window that keeps nothing.", comment: "TIDAL sign-in: what the page sign-in gives."),
                           primary: true, busy: flow.phase == .starting(.browser)) { flow.start(.browser) }
                }
                if flow.methods.contains(.deviceCode) {
                    method(symbol: "number", title: String(localized: "Sign in with a code", comment: "TIDAL sign-in: type a short code on TIDAL’s site, on any device."),
                           detail: String(localized: "Type a short code at TIDAL’s site, on any device. TIDAL sends this sign-in CD quality at most.", comment: "TIDAL sign-in: what the code sign-in gives."),
                           primary: !flow.methods.contains(.browser), busy: flow.phase == .starting(.deviceCode)) { flow.start(.deviceCode) }
                }
            }
            .disabled(flow.isWorking)
        case .code(let code, let url, let expires):
            DeviceCodeCard(code: code, url: url, expires: expires)
        case .finishing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Signing in…", comment: "TIDAL sign-in: TIDAL said yes; the sign-in is being kept.").font(Typeface.ui(12.5)).foregroundStyle(Palette.text2)
            }
        case .done(let user, let limit):
            let tier = StreamDelivery.name(limit ?? model.streaming.descriptor(Tidal.providerID)?.qualityCeiling ?? .max)
            Label {
                Text(TidalStatus.signedIn(user, tier: tier))
                    .font(Typeface.ui(13.5, weight: .medium)).foregroundStyle(Palette.text)
            } icon: {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.brass)
            }
            Text("Your collection and playlists are being added to the library. Songs play from TIDAL and are never kept.", comment: "TIDAL sign-in: signed in; the collection is being listed.")
                .font(Typeface.ui(12)).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
        case .failed(let message, _):
            Label {
                Text(message).font(Typeface.ui(12.5)).foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(Palette.copper)
            }
        }
    }

    private func method(symbol: String, title: String, detail: String, primary: Bool, busy: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: symbol).font(.system(size: 17)).foregroundStyle(primary ? Palette.brass : Palette.text2).frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title).font(Typeface.ui(13.5, weight: .medium)).foregroundStyle(Palette.text)
                    Text(verbatim: detail).font(Typeface.ui(12)).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if busy { ProgressView().controlSize(.small) } else { Image(systemName: "chevron.right").foregroundStyle(Palette.text3) }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(primary ? Palette.brass.opacity(0.45) : Palette.hairlineStrong, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }

    @ViewBuilder private func footer(_ flow: ServiceSignIn) -> some View {
        HStack {
            if case .code = flow.phase {
                Button("Back") { flow.back() }.buttonStyle(QuietButtonStyle())
            } else if case .failed(_, let method) = flow.phase {
                Button("Back") { flow.back() }.buttonStyle(QuietButtonStyle())
                if let method { Button("Try Again") { flow.start(method) }.buttonStyle(QuietButtonStyle()) }
            }
            Spacer()
            if case .done = flow.phase {
                Button("Done") { dismiss() }.buttonStyle(BrassButtonStyle()).keyboardShortcut(.defaultAction)
            } else {
                Button("Cancel", role: .cancel) { dismiss() }.buttonStyle(QuietButtonStyle()).keyboardShortcut(.cancelAction)
            }
        }
    }

    private func pageView(_ flow: ServiceSignIn, _ url: URL) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(Palette.text3)
                Text(verbatim: url.host ?? String(localized: "TIDAL’s sign-in page", comment: "TIDAL sign-in window: the page's address, when it has none to show.")).font(Typeface.mono(11)).foregroundStyle(Palette.text2).lineLimit(1)
                Spacer()
                Button("Back") { flow.back() }.buttonStyle(QuietButtonStyle(compact: true))
                Button("Cancel", role: .cancel) { dismiss() }.buttonStyle(QuietButtonStyle(compact: true)).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            Hairline()
            TidalPageView(url: url) { flow.pageWent(to: $0) }
                .frame(height: 560)
        }
    }
}

/// The code to type, large, in brass, with where to type it and how long it lasts.
struct DeviceCodeCard: View {
    let code: String
    let url: URL
    let expires: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Go to the address below on any device, sign in to TIDAL, and type this code:", comment: "TIDAL sign-in with a code: what to do.")
                .font(Typeface.ui(12.5)).foregroundStyle(Palette.text2).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: code)
                .font(Typeface.mono(34, weight: .medium)).tracking(4).foregroundStyle(Palette.brassHi)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Palette.base, in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.brass.opacity(0.35), lineWidth: 1))
                .accessibilityLabel(String(localized: "Code \(code.map(String.init).joined(separator: " "))", comment: "VoiceOver: the TIDAL sign-in code, read letter by letter."))
            HStack(spacing: 10) {
                Button(String(localized: "Open \(Self.display(url))", comment: "TIDAL sign-in: opens TIDAL’s site where the code is typed. %@ is its address, such as link.tidal.com.")) {
                    NSWorkspace.shared.open(url)
                }
                .buttonStyle(BrassButtonStyle())
                Button(String(localized: "Copy Code", comment: "TIDAL sign-in: copies the code.")) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(code, forType: .string)
                }
                .buttonStyle(QuietButtonStyle())
                Spacer()
            }
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(0, expires.timeIntervalSince(context.date))
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(left > 0 ? String(localized: "Waiting for TIDAL. The code works for \(Self.remaining(left)).", comment: "TIDAL sign-in with a code: waiting for the listener; %@ is the time left, such as 4:32.")
                                  : String(localized: "The code has run out.", comment: "TIDAL sign-in with a code: the code expired."))
                        .font(Typeface.ui(12)).foregroundStyle(Palette.text3).monospacedDigit()
                }
            }
        }
    }

    static func display(_ url: URL) -> String {
        let text = url.absoluteString
        return text.replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
    }

    static func remaining(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded(.up))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}
