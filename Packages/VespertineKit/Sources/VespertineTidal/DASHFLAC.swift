//
// Vespertine: TIDAL (unofficial, beta). Hi-res FLAC that arrives as MPEG-DASH segments of fragmented MP4, rewrapped into a
// plain FLAC file the engine plays like any other. The FLAC frames are untouched: the init segment's 'dfLa' box holds the
// stream's STREAMINFO (the FLAC-in-ISOBMFF encapsulation), each media segment's samples are whole FLAC frames, and the file
// is "fLaC", that STREAMINFO, then the frames in order. Nothing is decoded or re-encoded, so a rewrapped song can still be
// bit-perfect. Every size and offset is checked; encrypted tracks and other codecs are refused.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation

/// FLAC's STREAMINFO block (RFC 9639, 8.2).
public struct FLACStreamInfo: Sendable, Equatable {
    public var minimumBlockSize: UInt16
    public var maximumBlockSize: UInt16
    public var minimumFrameSize: UInt32
    public var maximumFrameSize: UInt32
    public var sampleRate: UInt32
    public var channels: UInt8
    public var bitsPerSample: UInt8
    /// 0: not known.
    public var totalSamples: UInt64
    /// All zero: not known.
    public var md5: Data

    static let length = 34

    init(_ block: Data) throws {
        let bytes = MP4Bytes(block)
        guard bytes.count == Self.length else { throw MP4Refusal.malformed("STREAMINFO length") }
        minimumBlockSize = try bytes.u16(0)
        maximumBlockSize = try bytes.u16(2)
        minimumFrameSize = try bytes.u24(4)
        maximumFrameSize = try bytes.u24(7)
        let packed = try bytes.u64(10)
        sampleRate = UInt32(packed >> 44)
        channels = UInt8((packed >> 41) & 0x7) + 1
        bitsPerSample = UInt8((packed >> 36) & 0x1f) + 1
        totalSamples = packed & 0xf_ffff_ffff
        md5 = try bytes.slice(18..<34)
        guard sampleRate > 0, minimumBlockSize >= 16, maximumBlockSize >= minimumBlockSize else { throw MP4Refusal.malformed("STREAMINFO values") }
    }

    var bytes: Data {
        var out = Data()
        func put(_ value: UInt64, _ count: Int) { for shift in stride(from: (count - 1) * 8, through: 0, by: -8) { out.append(UInt8(truncatingIfNeeded: value >> UInt64(shift))) } }
        put(UInt64(minimumBlockSize), 2)
        put(UInt64(maximumBlockSize), 2)
        put(UInt64(minimumFrameSize), 3)
        put(UInt64(maximumFrameSize), 3)
        put(UInt64(sampleRate) << 44 | UInt64(channels - 1) << 41 | UInt64(bitsPerSample - 1) << 36 | (totalSamples & 0xf_ffff_ffff), 8)
        out.append(md5)
        return out
    }
}

/// What the init segment says of the FLAC track.
public struct DASHFLACTrack: Sendable, Equatable {
    public var streamInfo: FLACStreamInfo
    /// "fLaC" and the STREAMINFO block, marked last: the plain FLAC file's start.
    public var header: Data
    public var trackID: UInt32
    public var timescale: UInt32
    /// The 'trex' defaults for the track's fragments.
    var defaultDuration: UInt32 = 0
    var defaultSize: UInt32 = 0
}

/// One media segment's FLAC frames.
public struct DASHFLACSegment: Sendable, Equatable {
    /// The frames, back to back, exactly as they were in the segment.
    public var frames: Data
    public var frameCount: Int
    /// The segment's length in the track's timescale (for audio, its sample rate: samples).
    public var duration: Int64
    /// Where it starts, in the same units ('tfdt'), when the segment says.
    public var decodeTime: Int64?
}

public enum DASHFLAC {
    // MARK: The init segment

    /// Reads the init segment: the FLAC track's STREAMINFO and its fragment defaults. `totalSamples`: the song's length in
    /// samples, written into a STREAMINFO that says 0 (unknown), so a decoder can seek and show the length.
    public static func track(initSegment: Data, totalSamples: Int64? = nil) throws -> DASHFLACTrack {
        let bytes = MP4Bytes(initSegment)
        let top = try bytes.boxes()
        guard let moov = top.first(where: { $0.type == "moov" }) else { throw MP4Refusal.missing("moov") }
        let tracks = try bytes.children(of: moov).filter { $0.type == "trak" }
        // The audio track: the one whose handler is 'soun'.
        var chosen: (trak: MP4Box, entry: MP4Box)?
        for trak in tracks {
            guard let mdia = try bytes.child("mdia", of: trak), let hdlr = try bytes.child("hdlr", of: mdia) else { continue }
            try within(hdlr, 8, 4)
            guard try bytes.type(hdlr.bodyStart + 8) == "soun" else { continue }
            guard let minf = try bytes.child("minf", of: mdia), let stbl = try bytes.child("stbl", of: minf),
                  let stsd = try bytes.child("stsd", of: stbl) else { continue }
            try within(stsd, 0, 8)
            guard try bytes.u32(stsd.bodyStart + 4) >= 1, let entry = try bytes.children(of: stsd, skip: 8).first else { throw MP4Refusal.missing("sample entry") }
            chosen = (trak, entry)
            break
        }
        guard let (trak, entry) = chosen else { throw MP4Refusal.missing("audio track") }
        switch entry.type {
        case "fLaC": break
        case "enca", "encv", "encf": throw MP4Refusal.protected
        default: throw MP4Refusal.notFLAC(entry.type)
        }
        // An audio sample entry has 28 bytes of fields before its boxes (ISO/IEC 14496-12, 12.2.3).
        if try bytes.child("sinf", of: entry, skip: 28) != nil { throw MP4Refusal.protected }
        guard let dfLa = try bytes.child("dfLa", of: entry, skip: 28) else { throw MP4Refusal.missing("dfLa") }
        let (version, _) = try versionAndFlags(bytes, dfLa)
        guard version == 0 else { throw MP4Refusal.malformed("dfLa version") }

        // The metadata blocks: STREAMINFO first (RFC 9639, 8.1). Only it is carried over: a seek table would point into the
        // segments, not the file.
        var offset = dfLa.bodyStart + 4
        var streamInfo: FLACStreamInfo?
        while offset < dfLa.end {
            try within(dfLa, offset - dfLa.bodyStart, 4)
            let head = try bytes.u8(offset)
            let length = Int(try bytes.u24(offset + 1))
            try within(dfLa, offset + 4 - dfLa.bodyStart, length)
            if streamInfo == nil {
                guard head & 0x7f == 0 else { throw MP4Refusal.malformed("first block is not STREAMINFO") }
                streamInfo = try FLACStreamInfo(bytes.slice(offset + 4..<offset + 4 + length))
            }
            offset += 4 + length
            if head & 0x80 != 0 { break }
        }
        guard var info = streamInfo else { throw MP4Refusal.missing("STREAMINFO") }
        if info.totalSamples == 0, let totalSamples, totalSamples > 0, totalSamples < 1 << 36 { info.totalSamples = UInt64(totalSamples) }

        guard let tkhd = try bytes.child("tkhd", of: trak) else { throw MP4Refusal.missing("tkhd") }
        let (tkhdVersion, _) = try versionAndFlags(bytes, tkhd)
        let idOffset = tkhdVersion == 1 ? 20 : 12
        try within(tkhd, idOffset, 4)
        let trackID = try bytes.u32(tkhd.bodyStart + idOffset)

        guard let mdia = try bytes.child("mdia", of: trak), let mdhd = try bytes.child("mdhd", of: mdia) else { throw MP4Refusal.missing("mdhd") }
        let (mdhdVersion, _) = try versionAndFlags(bytes, mdhd)
        let scaleOffset = mdhdVersion == 1 ? 20 : 12
        try within(mdhd, scaleOffset, 4)
        let timescale = try bytes.u32(mdhd.bodyStart + scaleOffset)
        guard timescale > 0 else { throw MP4Refusal.malformed("timescale") }

        var header = Data("fLaC".utf8)
        header.append(contentsOf: [0x80, 0x00, 0x00, UInt8(FLACStreamInfo.length)])
        header.append(info.bytes)
        var track = DASHFLACTrack(streamInfo: info, header: header, trackID: trackID, timescale: timescale)
        if let mvex = try bytes.child("mvex", of: moov) {
            for trex in try bytes.children(of: mvex) where trex.type == "trex" {
                try within(trex, 0, 24)
                guard try bytes.u32(trex.bodyStart + 4) == trackID else { continue }
                track.defaultDuration = try bytes.u32(trex.bodyStart + 12)
                track.defaultSize = try bytes.u32(trex.bodyStart + 16)
            }
        }
        return track
    }

    // MARK: A media segment

    /// One sample a 'trun' box places: where it is in the segment, how long it is, and how long it lasts.
    struct PlacedSample: Equatable {
        var offset: Int
        var size: Int
        var duration: Int64
    }

    /// The samples of `track` that one 'moof' places, in order, with the decode time its 'tfdt' gives. `dataEnd`: where the
    /// previous fragment's data ended, which is where this one's is counted from when it says nothing else. Only the moof's
    /// own bytes are read, so a segment's frames can be measured from its first bytes before the rest arrives.
    static func samples(in moof: MP4Box, _ bytes: MP4Bytes, track: DASHFLACTrack, dataEnd: inout Int?, segmentLength: Int) throws
        -> (samples: [PlacedSample], decodeTime: Int64?) {
        var placed: [PlacedSample] = []
        var decodeTime: Int64?
        for traf in try bytes.children(of: moof) where traf.type == "traf" {
            guard let tfhd = try bytes.child("tfhd", of: traf) else { throw MP4Refusal.missing("tfhd") }
            let (_, flags) = try versionAndFlags(bytes, tfhd)
            var at = 4
            try within(tfhd, at, 4)
            guard try bytes.u32(tfhd.bodyStart + at) == track.trackID else { continue }
            at += 4
            var base: Int?
            if flags & 0x01 != 0 {
                try within(tfhd, at, 8)
                let value = try bytes.u64(tfhd.bodyStart + at)
                guard value < UInt64(segmentLength) else { throw MP4Refusal.malformed("base data offset") }
                base = Int(value)
                at += 8
            }
            if flags & 0x02 != 0 { at += 4 }
            var defaultDuration = track.defaultDuration
            var defaultSize = track.defaultSize
            if flags & 0x08 != 0 {
                try within(tfhd, at, 4)
                defaultDuration = try bytes.u32(tfhd.bodyStart + at)
                at += 4
            }
            if flags & 0x10 != 0 {
                try within(tfhd, at, 4)
                defaultSize = try bytes.u32(tfhd.bodyStart + at)
                at += 4
            }
            // ISO/IEC 14496-12, 8.8.7.1: without an explicit base, the first fragment's data is counted from its moof,
            // and a later one's from where the one before it ended (default-base-is-moof makes it the moof too).
            let start = base ?? ((flags & 0x020000 != 0) ? moof.start : (dataEnd ?? moof.start))

            if let tfdt = try bytes.child("tfdt", of: traf) {
                let (version, _) = try versionAndFlags(bytes, tfdt)
                try within(tfdt, 4, version == 1 ? 8 : 4)
                let time = version == 1 ? try bytes.u64(tfdt.bodyStart + 4) : UInt64(try bytes.u32(tfdt.bodyStart + 4))
                guard time < UInt64(Int64.max) else { throw MP4Refusal.malformed("tfdt") }
                if decodeTime == nil { decodeTime = Int64(time) }
            }

            var next = start
            for trun in try bytes.children(of: traf) where trun.type == "trun" {
                let (_, runFlags) = try versionAndFlags(bytes, trun)
                var field = 4
                try within(trun, field, 4)
                let samples = Int(try bytes.u32(trun.bodyStart + field))
                field += 4
                guard samples <= 1_000_000 else { throw MP4Refusal.malformed("sample count") }
                if runFlags & 0x001 != 0 {
                    try within(trun, field, 4)
                    let offset = Int(try bytes.i32(trun.bodyStart + field))
                    next = start + offset
                    field += 4
                }
                if runFlags & 0x004 != 0 { field += 4 }
                let perSample = [0x100, 0x200, 0x400, 0x800].filter { runFlags & UInt32($0) != 0 }.count * 4
                try within(trun, field, samples * perSample)
                for _ in 0..<samples {
                    var sampleDuration = defaultDuration
                    var sampleSize = defaultSize
                    if runFlags & 0x100 != 0 {
                        sampleDuration = try bytes.u32(trun.bodyStart + field)
                        field += 4
                    }
                    if runFlags & 0x200 != 0 {
                        sampleSize = try bytes.u32(trun.bodyStart + field)
                        field += 4
                    }
                    if runFlags & 0x400 != 0 { field += 4 }
                    if runFlags & 0x800 != 0 { field += 4 }
                    let size = Int(sampleSize)
                    guard size >= 2, next >= 0, next <= segmentLength - size else { throw MP4Refusal.malformed("sample outside mdat") }
                    placed.append(PlacedSample(offset: next, size: size, duration: Int64(sampleDuration)))
                    next += size
                }
            }
            dataEnd = next
        }
        return (placed, decodeTime)
    }

    /// The FLAC frames of one media segment, in order: every 'moof' and the samples its 'trun' boxes place in an 'mdat'.
    public static func segment(_ data: Data, track: DASHFLACTrack) throws -> DASHFLACSegment {
        let bytes = MP4Bytes(data)
        let top = try bytes.boxes()
        let mdats = top.filter { $0.type == "mdat" }.map(\.body)
        var frames = Data()
        var count = 0
        var duration: Int64 = 0
        var decodeTime: Int64?
        for moof in top where moof.type == "moof" {
            var dataEnd: Int?
            let (placed, time) = try samples(in: moof, bytes, track: track, dataEnd: &dataEnd, segmentLength: bytes.count)
            if decodeTime == nil { decodeTime = time }
            for sample in placed {
                guard let mdat = mdats.first(where: { $0.contains(sample.offset) }), sample.offset + sample.size <= mdat.upperBound else {
                    throw MP4Refusal.malformed("sample outside mdat")
                }
                // Every sample of a FLAC track is one frame, which starts with the frame sync code (RFC 9639, 9.1).
                guard try bytes.u8(sample.offset) == 0xff, try bytes.u8(sample.offset + 1) & 0xfe == 0xf8 else { throw MP4Refusal.malformed("not a FLAC frame") }
                frames.append(try bytes.slice(sample.offset..<sample.offset + sample.size))
                duration += sample.duration
                count += 1
            }
        }
        guard count > 0 else { throw MP4Refusal.missing("samples") }
        return DASHFLACSegment(frames: frames, frameCount: count, duration: duration, decodeTime: decodeTime)
    }

    /// What a segment's frames will come to, measured from its first bytes alone: their length, how long they last (in the
    /// track's timescale) and how long the first lasts. `prefix`: the segment's first bytes; `length`: the whole segment's.
    /// Nil when the prefix doesn't hold every 'moof' (the whole segment must be read to know).
    public static func measure(prefix: Data, length: Int, track: DASHFLACTrack) throws -> (bytes: Int, duration: Int64, firstDuration: Int64)? {
        let bytes = MP4Bytes(prefix)
        guard length >= bytes.count else { throw MP4Refusal.malformed("segment length") }
        var offset = 0
        var total = 0
        var duration: Int64 = 0
        var first: Int64?
        var count = 0
        while offset < length {
            // Each box's header must be in the prefix to step over it; a moof must be there whole.
            guard bytes.count - offset >= 8 else { return nil }
            var size = UInt64(try bytes.u32(offset))
            let type = try bytes.type(offset + 4)
            var header = 8
            if size == 1 {
                guard bytes.count - offset >= 16 else { return nil }
                size = try bytes.u64(offset + 8)
                header = 16
            } else if size == 0 {
                size = UInt64(length - offset)
            }
            guard size >= UInt64(header), size <= UInt64(length - offset) else { throw MP4Refusal.malformed("size of '\(type)'") }
            let box = MP4Box(type: type, start: offset, bodyStart: offset + header, end: offset + Int(size))
            if type == "moof" {
                guard box.end <= bytes.count else { return nil }
                var dataEnd: Int?
                let (placed, _) = try samples(in: box, bytes, track: track, dataEnd: &dataEnd, segmentLength: length)
                for sample in placed {
                    total += sample.size
                    duration += sample.duration
                    if first == nil { first = sample.duration }
                    count += 1
                }
            }
            offset = box.end
            if count > 1_000_000 { throw MP4Refusal.malformed("sample count") }
        }
        guard count > 0, let first else { throw MP4Refusal.missing("samples") }
        return (total, duration, first)
    }

    /// "fLaC", the STREAMINFO block, then a SEEKTABLE with one point per segment, marked last: the start of a file whose
    /// frames are the segments' in order. `points`: each segment's first sample and where its frames begin, counted from the
    /// first frame; `frameSamples`: each first frame's length in samples. A decoder that seeks lands on the segment at once,
    /// instead of searching the file (and so fetching segment after segment) for the frame.
    public static func header(_ track: DASHFLACTrack, points: [(sample: UInt64, offset: UInt64, frameSamples: UInt16)]) -> Data {
        var header = Data("fLaC".utf8)
        let usable = points.count <= 0xff_ffff / 18 ? points : []
        header.append(contentsOf: [usable.isEmpty ? 0x80 : 0x00, 0x00, 0x00, UInt8(FLACStreamInfo.length)])
        header.append(track.streamInfo.bytes)
        guard !usable.isEmpty else { return header }
        let length = usable.count * 18
        header.append(contentsOf: [0x83, UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff)])
        func put(_ value: UInt64, _ count: Int) {
            for shift in stride(from: (count - 1) * 8, through: 0, by: -8) { header.append(UInt8(truncatingIfNeeded: value >> UInt64(shift))) }
        }
        for point in usable {
            put(point.sample, 8)
            put(point.offset, 8)
            put(UInt64(point.frameSamples), 2)
        }
        return header
    }

    /// The whole plain FLAC file of an init segment and its media segments in order (for tests and short songs; the
    /// playback reader builds the same file segment by segment).
    public static func rewrap(initSegment: Data, segments: [Data], totalSamples: Int64? = nil) throws -> Data {
        let track = try track(initSegment: initSegment, totalSamples: totalSamples)
        var file = track.header
        for segment in segments { file.append(try self.segment(segment, track: track).frames) }
        return file
    }

    // MARK: Checks

    private static func versionAndFlags(_ bytes: MP4Bytes, _ box: MP4Box) throws -> (version: UInt8, flags: UInt32) {
        try within(box, 0, 4)
        return try bytes.versionAndFlags(box)
    }

    /// Throws unless `length` bytes at `offset` into `box`'s body are inside the box.
    private static func within(_ box: MP4Box, _ offset: Int, _ length: Int) throws {
        guard offset >= 0, length >= 0, offset <= box.body.count, length <= box.body.count - offset else { throw MP4Refusal.malformed("'\(box.type)' field") }
    }
}

/// Where each byte of a rewrapped file comes from: the header, then each segment's frames in order. A segment's size is
/// known once it has been read; the file's size is known once every segment has been.
public struct DASHFLACLayout: Sendable, Equatable {
    public let headerSize: Int
    public private(set) var segmentSizes: [Int?]

    public init(headerSize: Int, segments: Int) {
        self.headerSize = headerSize
        segmentSizes = Array(repeating: nil, count: segments)
    }

    public mutating func learn(segment index: Int, size: Int) {
        guard segmentSizes.indices.contains(index), size >= 0 else { return }
        segmentSizes[index] = size
    }

    /// The file's size, once every segment's is known.
    public var size: Int? {
        var total = headerSize
        for size in segmentSizes {
            guard let size else { return nil }
            total += size
        }
        return total
    }

    /// Where segment `index`'s frames begin in the file, once every segment before it is known.
    public func start(of index: Int) -> Int? {
        guard segmentSizes.indices.contains(index) else { return nil }
        var offset = headerSize
        for size in segmentSizes[..<index] {
            guard let size else { return nil }
            offset += size
        }
        return offset
    }

    public enum Place: Sendable, Equatable {
        case header(offset: Int)
        case segment(index: Int, offset: Int)
        /// In or past a segment whose size isn't known yet: read it first.
        case unknown(firstUnread: Int)
        case end
    }

    /// Which part of the file byte `offset` is in.
    public func place(of offset: Int) -> Place {
        if offset < headerSize { return .header(offset: max(0, offset)) }
        var start = headerSize
        for (index, size) in segmentSizes.enumerated() {
            guard let size else { return .unknown(firstUnread: index) }
            if offset < start + size { return .segment(index: index, offset: offset - start) }
            start += size
        }
        return .end
    }
}
