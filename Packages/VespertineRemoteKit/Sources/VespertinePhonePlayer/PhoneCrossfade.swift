//
// Vespertine: crossfade on the phone, as rules. The end of a song and the start of the next are blended over the chosen number of
// seconds with equal power (the Mac's default curve); an album's own order, songs at another rate or channel count, songs too
// short for it and DoP are joined without a gap as before. Off (0) is gapless, sample for sample. Plain Foundation.
// SPDX-License-Identifier: GPL-3.0-or-later WITH LicenseRef-Vespertine-App-Store-Exception
//

import Foundation
import VespertineRemoteProtocol

public enum PhoneCrossfade {
    /// Seconds, as the Mac's (1 to 12); 0 is off.
    public static let range: ClosedRange<Double> = 1...12
    public static let defaultSeconds = 6.0

    /// 0 for off (or anything that isn't a number); else within `range`.
    public static func clamped(_ seconds: Double) -> Double {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return min(max(seconds, range.lowerBound), range.upperBound)
    }

    /// The levels of the song going out and the one coming in, `t` (0...1) of the way through the overlap: equal power
    /// (a quarter sine and cosine), so two unrelated songs keep one loudness throughout.
    public static func gains(at t: Double) -> (out: Double, in: Double) {
        let t = min(max(t, 0), 1)
        return (t == 1 ? 0 : cos(t * .pi / 2), t == 0 ? 0 : sin(t * .pi / 2))
    }

    /// `to` follows `from` in the album's own order (the next number, or the first of the next disc): the Mac plays those
    /// without a gap, never crossfaded.
    public static func isAlbumJoin(from: TrackSummary, to: TrackSummary) -> Bool {
        guard from.albumKey == to.albumKey, !from.albumKey.isEmpty else { return false }
        let (disc, next) = (from.discNumber ?? 1, to.discNumber ?? 1)
        if disc == next { return (from.trackNumber ?? 0) > 0 && to.trackNumber == (from.trackNumber ?? 0) + 1 }
        return next == disc + 1 && to.trackNumber == 1
    }
}
