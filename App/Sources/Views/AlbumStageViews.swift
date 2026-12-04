//
// Vespertine: the album stage in the app. A page of albums can be shown as its grid or in 3D (a carousel of covers,
// CDs in their cases, records in their sleeves, a shelf of CD spines, a crate of records): the picker, the Metal
// view with its scrolling, keys and clicks, and the words under the chosen album.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AppKit
import MetalKit
import SwiftUI
import VespertineLibrary
import VespertineVisualizer

// MARK: - The choice

/// How a page of albums is shown. The grid unless the listener chooses otherwise.
enum AlbumDisplay: String, CaseIterable, Identifiable {
    case grid, carousel, cases, records, shelf, crate

    static let defaultsKey = "albumDisplay"
    var id: String { rawValue }

    /// The 3D way of showing, for every choice but the grid.
    var stage: AlbumStageStyle? { AlbumStageStyle(rawValue: rawValue) }

    var title: String {
        switch self {
        case .grid: String(localized: "Grid", comment: "Albums page, a way of showing the albums: the ordinary grid of covers.")
        case .carousel: String(localized: "Carousel", comment: "Albums page, a way of showing the albums: covers standing in a row in 3D that turns past the one in front.")
        case .cases: String(localized: "CD Cases", comment: "Albums page, a way of showing the albums: each as a CD in its jewel case, in 3D.")
        case .records: String(localized: "Records", comment: "Albums page, a way of showing the albums: each as a vinyl record in its sleeve, in 3D.")
        case .shelf: String(localized: "CD Shelf", comment: "Albums page, a way of showing the albums: a bookcase of CD spines, in 3D.")
        case .crate: String(localized: "Record Crate", comment: "Albums page, a way of showing the albums: a crate of vinyl records to flip through, in 3D.")
        }
    }

    var symbol: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .carousel: "rectangle.stack"
        case .cases: "opticaldisc"
        case .records: "record.circle"
        case .shelf: "books.vertical"
        case .crate: "shippingbox"
        }
    }
}

/// The menu on a page that chooses how its albums are shown. Favorites keeps its own choice, and its plain way is
/// the list of songs.
struct AlbumDisplayPicker: View {
    @AppStorage private var name: String
    private let plain: (title: String, symbol: String)?

    init(key: String = AlbumDisplay.defaultsKey, plain: (title: String, symbol: String)? = nil) {
        _name = AppStorage(wrappedValue: AlbumDisplay.grid.rawValue, key)
        self.plain = plain
    }

    private func title(_ display: AlbumDisplay) -> String { display == .grid ? plain?.title ?? display.title : display.title }
    private func symbol(_ display: AlbumDisplay) -> String { display == .grid ? plain?.symbol ?? display.symbol : display.symbol }

    var body: some View {
        let chosen = AlbumDisplay(rawValue: name) ?? .grid
        Menu {
            Picker("View", selection: $name) {
                ForEach(AlbumDisplay.allCases) { display in
                    Label(title(display), systemImage: symbol(display)).tag(display.rawValue)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Image(systemName: symbol(chosen))
                .font(.system(size: 13))
                .foregroundStyle(Palette.text2)
                .frame(width: 26, height: 22)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("View")
        .accessibilityLabel("View")
        .accessibilityValue(title(chosen))
    }
}

/// The one renderer every albums page shares: its shaders are compiled once, and the covers it has stay in memory from
/// page to page.
@MainActor
enum AlbumStageShared {
    private static var made = false
    private static var instance: AlbumStageRenderer?

    /// Nil on a Mac whose GPU can't draw the stage (the grid is shown instead).
    static var renderer: AlbumStageRenderer? {
        if !made {
            made = true
            instance = AlbumStageRenderer()
        }
        return instance
    }

    /// The album each page was last on, so coming back from an album returns to it.
    static var lastAlbum: [String: String] = [:]
}

// MARK: - The page

/// One thing standing on the stage (an album; on Favorites, a song in its album's cover), and the words under it.
struct AlbumStageEntry: Identifiable, Equatable {
    let id: String
    var title: String
    /// The name on its spine, and what typing a name finds it by.
    var artist: String
    /// The line under its title, where that says more than the artist ("Artist · Album" under a song).
    var byline: String?
    var artworkKey: String?
    var format: String
    var isHiRes = false
    /// Other pictures to try when `artworkKey`'s can't be read (an album's other editions').
    var otherArtworkKeys: [String] = []
    /// `artworkKey` is another edition's: the album's own has no picture.
    var artworkKeyFromOtherEdition = false

    var item: AlbumStageItem {
        AlbumStageItem(id: id, title: title, artist: artist, artworkKey: artworkKey, otherArtworkKeys: otherArtworkKeys,
                       artworkKeyFromOtherEdition: artworkKeyFromOtherEdition)
    }
}

extension AlbumStageEntry {
    /// An album as the albums pages show it.
    init(_ family: AlbumFamily) {
        let album = family.representative
        // The album's own picture, or failing it any other edition's (any song in the family with one).
        let keys = family.artworkKeys
        self.init(id: family.id, title: family.title.libraryDisplayName, artist: family.artist.libraryDisplayName,
                  artworkKey: keys.first,
                  format: album.year.map { "\(album.formatSummary) · \(String($0))" } ?? album.formatSummary, isHiRes: album.isHiRes,
                  otherArtworkKeys: Array(keys.dropFirst()),
                  artworkKeyFromOtherEdition: album.artworkKey == nil && !keys.isEmpty)
    }
}

/// The albums of a page on the stage.
struct AlbumStagePage: View {
    @Environment(AppModel.self) private var model
    let style: AlbumStageStyle
    let families: [AlbumFamily]
    /// Which page this is (its albums' place is remembered under it).
    let pageKey: String
    /// The albums are in order of their titles (typing a letter goes to a title), not of their artists.
    var sortedByTitle = false

    var body: some View {
        let playingKey = model.player.state != .stopped ? model.player.currentLibraryTrack?.albumKey : nil
        StagePage(style: style, entries: families.map(AlbumStageEntry.init), pageKey: pageKey, sortedByTitle: sortedByTitle,
                  playing: playingKey.flatMap { key in families.first { $0.contains(key) }?.id },
                  open: { index in
                      guard families.indices.contains(index) else { return }
                      let family = families[index]
                      if family.editions.count > 1 { model.openAlbumFamily(family.representative.key) } else { model.openAlbum(family.representative.key) }
                  },
                  play: { index in
                      guard families.indices.contains(index) else { return }
                      model.player.play(model.playableTracks(albumKey: families[index].representative.key), shuffled: false)
                  },
                  menu: { index in if families.indices.contains(index) { AlbumMenu(album: families[index].representative) } })
    }
}

/// A page's albums or songs on the stage, with the chosen one's name and what can be done with it.
struct StagePage<Menu: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let style: AlbumStageStyle
    let entries: [AlbumStageEntry]
    /// Which page this is (the place it was left at is remembered under it).
    let pageKey: String
    /// Typing a letter goes to a title, not to an artist.
    var sortedByTitle = false
    /// What VoiceOver calls the stage.
    var name = String(localized: "Albums")
    /// The entry that is playing, if one is.
    let playing: String?
    let open: (Int) -> Void
    let play: (Int) -> Void
    @ViewBuilder let menu: (Int) -> Menu

    @State private var focus = 0
    @State private var proxy = AlbumStageProxy()

    private var chosen: AlbumStageEntry? { entries.indices.contains(focus) ? entries[focus] : entries.last }
    private var chosenIndex: Int { entries.indices.contains(focus) ? focus : entries.count - 1 }

    /// Developer aid: `-VespertineStageAlbum <title>` opens the stage on that album or song (screenshots).
    private var qaStart: String? {
        LaunchArguments().string(forKey: "VespertineStageAlbum").flatMap { title in entries.first { $0.title == title }?.id }
    }

    var body: some View {
        ZStack(alignment: captionAlignment) {
            if let renderer = AlbumStageShared.renderer {
                AlbumStageMetalView(
                    renderer: renderer, proxy: proxy, style: style,
                    items: entries.map(\.item),
                    playing: playing, isPlaying: model.player.isPlaying, calm: reduceMotion, sortedByTitle: sortedByTitle,
                    start: AlbumStageShared.lastAlbum[pageKey] ?? qaStart,
                    onFocus: { index in
                        focus = index
                        if entries.indices.contains(index) { AlbumStageShared.lastAlbum[pageKey] = entries[index].id }
                    },
                    onOpen: open, onPlay: play)
                    .contextMenu { if chosen != nil { menu(chosenIndex) } }
                    .accessibilityElement()
                    .accessibilityLabel(name)
                    .accessibilityValue(chosen.map { "\($0.title), \($0.byline ?? $0.artist)" } ?? "")
                    .accessibilityAdjustableAction { direction in
                        switch direction {
                        case .increment: proxy.step(1)
                        case .decrement: proxy.step(-1)
                        @unknown default: break
                        }
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { open(focus) }
                    .accessibilityAction(named: "Play") { play(focus) }
            }
            if let chosen { caption(chosen) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.window)
    }

    private var captionAlignment: Alignment {
        switch style {
        case .carousel, .cases, .records: .bottom
        case .shelf: .bottomLeading
        case .crate: .top
        }
    }

    /// The chosen one's name, its format, Play and Go to Album, and where it is among the page's.
    private func caption(_ entry: AlbumStageEntry) -> some View {
        VStack(spacing: 3) {
            Text(entry.title)
                .font(Typeface.serif(19, weight: .medium))
                .foregroundStyle(Palette.text)
                .lineLimit(1)
            Text(entry.byline ?? entry.artist)
                .font(Typeface.ui(12.5))
                .foregroundStyle(Palette.text2)
                .lineLimit(1)
            FormatLabel(summary: entry.format, highlight: entry.isHiRes)
                .padding(.top, 1)
            HStack(spacing: 10) {
                Button { play(focus) } label: { Label("Play", systemImage: "play.fill") }
                    .buttonStyle(BrassButtonStyle())
                Button("Go to Album") { open(focus) }
                    .buttonStyle(QuietButtonStyle())
            }
            .padding(.top, 8)
            if entries.count > 1 {
                AlbumStageScrubber(index: focus, count: entries.count) { proxy.go(to: $0) }
                    .frame(maxWidth: 380)
                    .padding(.top, 8)
            }
        }
        .multilineTextAlignment(.center)
        // Beside the bookcase the words keep to the room the album off the shelf has.
        .padding(.horizontal, style == .shelf ? 10 : 22)
        .padding(.vertical, 14)
        .frame(maxWidth: style == .shelf ? 262 : 520)
        .padding(.horizontal, style == .shelf ? 8 : 0)
        .padding(.vertical, 6)
        .accessibilityElement(children: .contain)
    }
}

/// Where the chosen album is among the page's albums: a thin bar to drag, and "37 of 1,204".
struct AlbumStageScrubber: View {
    let index: Int
    let count: Int
    let go: (Int) -> Void
    @State private var dragging: Int?

    var body: some View {
        let shown = dragging ?? index
        HStack(spacing: 10) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                let x = count > 1 ? width * CGFloat(shown) / CGFloat(count - 1) : 0
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.hairlineStrong).frame(height: 3)
                    Capsule().fill(Palette.brass.opacity(0.75)).frame(width: max(x, 3), height: 3)
                    Circle().fill(Palette.brassHi).frame(width: 9, height: 9).offset(x: min(max(x - 4.5, 0), width - 9))
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        let to = Int((value.location.x / width * CGFloat(count - 1)).rounded())
                        let clamped = min(max(to, 0), count - 1)
                        if clamped != dragging {
                            dragging = clamped
                            go(clamped)
                        }
                    }
                    .onEnded { _ in dragging = nil })
            }
            .frame(height: 14)
            // Left to right in every language, as the transport's scrubber is.
            .environment(\.layoutDirection, .leftToRight)
            Text("\(shown + 1) of \(count)")
                .font(Typeface.mono(10))
                .foregroundStyle(Palette.text3)
                .monospacedDigit()
                .fixedSize()
        }
        .accessibilityHidden(true)
    }
}

// MARK: - The Metal view

/// What the page's buttons and VoiceOver ask of the stage.
@MainActor
final class AlbumStageProxy {
    fileprivate weak var view: AlbumStageMTKView?
    func step(_ albums: Int) { view?.step(albums) }
    func go(to index: Int) { view?.go(to: index) }
}

struct AlbumStageMetalView: NSViewRepresentable {
    let renderer: AlbumStageRenderer
    let proxy: AlbumStageProxy
    let style: AlbumStageStyle
    let items: [AlbumStageItem]
    let playing: String?
    let isPlaying: Bool
    let calm: Bool
    let sortedByTitle: Bool
    let start: String?
    let onFocus: (Int) -> Void
    let onOpen: (Int) -> Void
    let onPlay: (Int) -> Void

    func makeNSView(context: Context) -> AlbumStageMTKView {
        let view = AlbumStageMTKView(frame: .zero, device: renderer.device)
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.isPaused = true            // drawn by hand, only while something moves (`AlbumStageMTKView`)
        view.enableSetNeedsDisplay = false
        view.delegate = renderer
        view.renderer = renderer
        proxy.view = view
        renderer.backdrop = SIMD3<Float>(13, 13, 15) / 255
        renderer.coverRequest = { [weak view] item, side, spine in view?.load(item, side: side, spine: spine) }
        apply(to: view, first: true)
        return view
    }

    func updateNSView(_ view: AlbumStageMTKView, context: Context) {
        proxy.view = view
        apply(to: view, first: false)
    }

    private func apply(to view: AlbumStageMTKView, first: Bool) {
        view.onFocus = onFocus
        view.onOpen = onOpen
        view.onPlay = onPlay
        view.sortedByTitle = sortedByTitle
        renderer.style = style
        renderer.calm = calm
        renderer.playing = playing
        renderer.isPlaying = isPlaying
        if renderer.items != items {
            // The same album stays chosen when the page's albums change (a filter, another order).
            let kept = first ? start : (renderer.items.indices.contains(renderer.motion.focused) ? renderer.items[renderer.motion.focused].id : nil)
            renderer.items = items
            let index = kept.flatMap { id in items.firstIndex { $0.id == id } } ?? (first ? 0 : min(renderer.motion.focused, max(items.count - 1, 0)))
            renderer.motion.go(to: index, animated: false)
        } else if first, let start, let index = items.firstIndex(where: { $0.id == start }) {
            renderer.motion.go(to: index, animated: false)
        }
        view.wake()
        // Not now: the page's own state can't change while SwiftUI is still making or updating this view.
        DispatchQueue.main.async { [weak view] in view?.reportFocus() }
    }

    static func dismantleNSView(_ view: AlbumStageMTKView, coordinator: ()) {
        view.stop()
    }
}

/// The stage's view. It draws only while something moves (the row under a hand, a cover fading in, a record turning),
/// on a display link of its own, and not at all otherwise.
final class AlbumStageMTKView: MTKView {
    weak var renderer: AlbumStageRenderer?
    var onFocus: ((Int) -> Void)?
    var onOpen: ((Int) -> Void)?
    var onPlay: ((Int) -> Void)?
    var sortedByTitle = false

    private var link: CADisplayLink?
    private var idleTicks = 0
    private var reported = -1

    // MARK: Drawing

    /// Something changed: draw until it has settled.
    func wake() {
        idleTicks = 0
        guard link == nil, window != nil else { return }
        renderer?.resumed()
        let link = displayLink(target: Tick(self), selector: #selector(Tick.tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    fileprivate func tick() {
        guard let renderer, window != nil else { stop(); return }
        if renderer.needsFrame {
            idleTicks = 0
            draw()
            reportFocus()
        } else {
            idleTicks += 1
            if idleTicks > 3 { stop() }
        }
    }

    /// What the display link holds on to, so that it doesn't keep the view alive.
    private final class Tick: NSObject {
        private weak var view: AlbumStageMTKView?
        init(_ view: AlbumStageMTKView) { self.view = view }
        @MainActor @objc func tick() { view?.tick() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { stop() } else { wake() }
    }

    override func layout() {
        super.layout()
        wake()
    }

    func reportFocus() {
        guard let renderer else { return }
        let now = renderer.motion.focused
        if now != reported {
            reported = now
            onFocus?(now)
        }
    }

    // MARK: Covers

    /// Makes an album's cover ready off the main thread (the renderer asks for a few at a time, nearest the chosen
    /// album first). Every file of the album's picture is tried, then its other editions' pictures, each decoded as the
    /// 2D grid would if ImageIO can't, and made a texture however this Mac's GPU takes it (`AlbumStageCoverLoader`); why
    /// a cover came another way, or without its picture, goes to the system log once per album.
    func load(_ item: AlbumStageItem, side: Int, spine: Bool) {
        guard let renderer else { return }
        let keys = (item.artworkKey.map { [$0] } ?? []) + item.otherArtworkKeys
        let files = ArtworkCache.shared.store.map { store in keys.map { store.candidateURLs(for: $0, minimumSize: side) } } ?? []
        let device = UncheckedDevice(device: renderer.device)
        // The answer always goes to the renderer, even if this view has gone by then (the page was left): the renderer
        // is shared between pages, and a request it never hears back about would count against it for good. Covers are
        // made on a thread of their own, one at a time, never on the threads Swift's tasks share.
        Task { @MainActor [weak self] in
            let result = await AlbumStageCoverLoader.load(for: item, files: files, side: side, spine: spine, device: device.device)
            AlbumStageCoverLog.shared.note(result.fallbacks, album: item.id, title: item.title)
            renderer.setCover(result.cover, for: item.id)
            self?.wake()
        }
    }

    private struct UncheckedDevice: @unchecked Sendable {
        let device: MTLDevice
    }

    // MARK: Moving

    func step(_ albums: Int) {
        renderer?.motion.step(by: albums)
        wake()
        reportFocus()
    }

    func go(to index: Int) {
        renderer?.motion.go(to: index)
        wake()
        reportFocus()
    }

    private var releaseWork: DispatchWorkItem?

    override func scrollWheel(with event: NSEvent) {
        guard let renderer else { return }
        if event.hasPreciseScrollingDeltas {
            // A trackpad: the row follows the fingers, and their flick; it comes to rest when both are done.
            releaseWork?.cancel()
            var delta = CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY)
            if renderer.style.isRow {
                // A row has one way to go: whichever way the fingers mostly move takes it there.
                delta = CGSize(width: abs(delta.width) >= abs(delta.height) ? delta.width : delta.height, height: 0)
            }
            if delta != .zero { renderer.motion.drag(by: renderer.travel(points: delta, viewHeight: bounds.height)) }
            let fingersUp = event.phase == .ended || event.phase == .cancelled
            let flickOver = event.momentumPhase == .ended || event.momentumPhase == .cancelled
            if flickOver {
                renderer.motion.release()
            } else if fingersUp {
                // A flick may follow within a moment; if none does, this was the end.
                let work = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated {
                        self?.renderer?.motion.release()
                        self?.wake()
                        self?.reportFocus()
                    }
                }
                releaseWork = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.07, execute: work)
            }
        } else {
            // A wheel: an album a notch.
            let d = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : event.scrollingDeltaX
            if d != 0 { renderer.motion.step(by: d > 0 ? -1 : 1) }
        }
        wake()
        reportFocus()
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var typed = ""
    private var typedAt = Date.distantPast

    override func keyDown(with event: NSEvent) {
        guard let renderer, !event.modifierFlags.contains(.command) else { super.keyDown(with: event); return }
        let rowLength = renderer.style == .shelf ? max(lastPerRow, 1) : 0
        switch event.keyCode {
        case 123: step(-1)                                           // left
        case 124: step(1)                                            // right
        case 126:                                                    // up
            if renderer.style == .shelf { step(-rowLength) } else if renderer.style == .crate { step(1) } else { super.keyDown(with: event) }
        case 125:                                                    // down
            if renderer.style == .shelf { step(rowLength) } else if renderer.style == .crate { step(-1) } else { super.keyDown(with: event) }
        case 115: go(to: 0)                                          // home
        case 119: go(to: renderer.items.count - 1)                   // end
        case 116: step(-(rowLength > 0 ? rowLength * 2 : 8))         // page up
        case 121: step(rowLength > 0 ? rowLength * 2 : 8)            // page down
        case 36, 76: onOpen?(renderer.motion.focused)                // return, enter
        case 49 where typed.isEmpty || Date().timeIntervalSince(typedAt) > 1: onPlay?(renderer.motion.focused)   // space
        default:
            // Typing a name goes to it.
            guard let characters = event.characters, !characters.isEmpty,
                  characters.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == " " }) else {
                super.keyDown(with: event)
                return
            }
            if Date().timeIntervalSince(typedAt) > 1 { typed = "" }
            typed += characters
            typedAt = Date()
            if let index = Self.match(typed, in: renderer.items, byTitle: sortedByTitle) { go(to: index) }
        }
    }

    /// The first album whose artist (or title) starts with what was typed, whatever its case or accents.
    static func match(_ typed: String, in items: [AlbumStageItem], byTitle: Bool) -> Int? {
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .anchored]
        return items.firstIndex { (byTitle ? $0.title : $0.artist).range(of: typed, options: options) != nil }
            ?? items.firstIndex { (byTitle ? $0.artist : $0.title).range(of: typed, options: options) != nil }
    }

    /// How many cases stand on one shelf, as last laid out (for the up and down keys).
    private var lastPerRow: Int {
        guard bounds.height > 0 else { return 0 }
        return AlbumStageLayout(style: .shelf, aspect: Float(bounds.width / bounds.height)).perRow
    }

    // MARK: Clicks and drags

    private var pressedAt: CGPoint?
    private var draggedFrom: CGPoint?

    /// The event's point in the view's own points, y down.
    private func viewPoint(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        return CGPoint(x: p.x, y: isFlipped ? p.y : bounds.height - p.y)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        pressedAt = viewPoint(event)
        draggedFrom = nil
    }

    override func mouseDragged(with event: NSEvent) {
        guard let renderer, let start = pressedAt else { return }
        let point = viewPoint(event)
        if draggedFrom == nil, hypot(point.x - start.x, point.y - start.y) >= 5 { draggedFrom = start }
        guard let from = draggedFrom else { return }
        // The row is dragged by the hand, as a trackpad's fingers move it.
        var delta = CGSize(width: point.x - from.x, height: -(point.y - from.y))
        if renderer.style.isRow { delta.height = 0 }
        renderer.motion.drag(by: renderer.travel(points: delta, viewHeight: bounds.height))
        draggedFrom = point
        wake()
        reportFocus()
    }

    override func mouseUp(with event: NSEvent) {
        guard let renderer else { return }
        defer { pressedAt = nil; draggedFrom = nil }
        if draggedFrom != nil {
            renderer.motion.release()
            wake()
            reportFocus()
            return
        }
        guard let start = pressedAt else { return }
        let point = viewPoint(event)
        guard hypot(point.x - start.x, point.y - start.y) < 5, let index = renderer.album(at: point, in: bounds.size) else { return }
        if event.clickCount >= 2 {
            onPlay?(index)
        } else if index == renderer.motion.focused {
            onOpen?(index)
        } else {
            go(to: index)
        }
    }

    // MARK: The pointer

    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard let renderer, bounds.width > 0, bounds.height > 0 else { return }
        let p = viewPoint(event)
        renderer.pointer = SIMD2(Float(p.x / bounds.width) * 2 - 1, 1 - Float(p.y / bounds.height) * 2)
        wake()
    }

    override func mouseExited(with event: NSEvent) {
        renderer?.pointer = .zero
        wake()
    }
}
