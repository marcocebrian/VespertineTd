//
// Vespertine: hi-res FLAC from DASH segments, rewrapped into a plain FLAC file, held to the FLAC file the segments were made
// from (Fixtures/dash, docs/fixtures/make-tidal-dash-fixtures.sh: synthesized tones, muxed by FFmpeg). The frames are the same
// bytes, the STREAMINFO is the same, the engine's decoder reads the same samples, each segment starts where its frame
// number says, and damaged, encrypted or other-codec input is refused rather than followed.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import AVFAudio
import CryptoKit
import Foundation
import SFBAudioEngine
import Testing
@testable import VespertineTidal

@Suite("TIDAL DASH FLAC")
struct DASHFLACTests {
    struct Set {
        let initSegment: Data
        let segments: [Data]
        let source: Data
        let manifest: Data
    }

    static func set(_ name: String) throws -> Set {
        let folder = FakeTidal.fixture("dash/\(name)")
        var segments: [Data] = []
        var number = 1
        while let data = try? Data(contentsOf: folder.appending(path: "segment-\(number).m4s")) {
            segments.append(data)
            number += 1
        }
        return Set(initSegment: try Data(contentsOf: folder.appending(path: "init.mp4")), segments: segments,
                   source: try Data(contentsOf: folder.appending(path: "source.flac")), manifest: try Data(contentsOf: folder.appending(path: "manifest.mpd")))
    }

    /// Where a FLAC file's frames begin: after its last metadata block.
    static func audioStart(_ flac: Data) throws -> Int {
        let bytes = [UInt8](flac)
        #expect(bytes.starts(with: Array("fLaC".utf8)))
        var offset = 4
        while true {
            let head = bytes[offset]
            let length = Int(bytes[offset + 1]) << 16 | Int(bytes[offset + 2]) << 8 | Int(bytes[offset + 3])
            offset += 4 + length
            if head & 0x80 != 0 { return offset }
        }
    }

    /// Replaces the first `from` four-character code in `data` with `to`.
    static func renamed(_ data: Data, _ from: String, _ to: String) throws -> Data {
        var copy = data
        let range = try #require(copy.range(of: Data(from.utf8)))
        copy.replaceSubrange(range, with: Data(to.utf8))
        return copy
    }

    /// Every sample the engine's decoder (SFBAudioEngine) reads from a FLAC file, as raw bytes, and how many frames.
    static func decoded(_ flac: Data) throws -> (pcm: Data, frames: Int, rate: Double, channels: Int) {
        let url = FileManager.default.temporaryDirectory.appending(path: "dashflac-\(UUID().uuidString).flac")
        try flac.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        let decoder = try AudioDecoder(url: url)
        try decoder.open()
        defer { try? decoder.close() }
        let format = decoder.processingFormat
        let description = format.streamDescription.pointee
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096))
        var pcm = Data()
        var frames = 0
        while true {
            try decoder.decode(into: buffer, length: 4096)
            let count = Int(buffer.frameLength)
            if count == 0 { break }
            frames += count
            for list in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
                pcm.append(Data(bytes: list.mData!, count: min(Int(list.mDataByteSize), count * Int(description.mBytesPerFrame))))
            }
        }
        return (pcm, frames, format.sampleRate, Int(description.mChannelsPerFrame))
    }

    // MARK: The same frames

    @Test("Rewrapping gives the source file's frames byte for byte, behind the same STREAMINFO", arguments: ["hires", "cd"])
    func byteIdentity(_ name: String) throws {
        let set = try Self.set(name)
        #expect(set.segments.count == 3)
        let rewrapped = try DASHFLAC.rewrap(initSegment: set.initSegment, segments: set.segments)
        let start = try Self.audioStart(set.source)
        let header = 4 + 4 + FLACStreamInfo.length
        #expect(rewrapped.prefix(4) == Data("fLaC".utf8))
        #expect(rewrapped[4] == 0x80, "one metadata block, marked last")
        #expect(rewrapped.subdata(in: 8..<header) == set.source.subdata(in: 8..<header), "the same STREAMINFO, MD5 and length included")
        #expect(rewrapped.count - header == set.source.count - start)
        #expect(rewrapped.subdata(in: header..<rewrapped.count) == set.source.subdata(in: start..<set.source.count))
    }

    @Test("The engine's decoder reads the rewrapped file as the same samples as the source, every one of them", arguments: ["hires", "cd"])
    func samePCM(_ name: String) throws {
        let set = try Self.set(name)
        let rewrapped = try DASHFLAC.rewrap(initSegment: set.initSegment, segments: set.segments)
        let info = try DASHFLAC.track(initSegment: set.initSegment).streamInfo
        let source = try Self.decoded(set.source)
        let ours = try Self.decoded(rewrapped)
        #expect(ours.frames == Int(info.totalSamples))
        #expect(ours.rate == Double(info.sampleRate))
        #expect(ours.channels == Int(info.channels))
        #expect(ours.frames == source.frames)
        #expect(SHA256.hash(data: ours.pcm) == SHA256.hash(data: source.pcm))
        #expect(name == "hires" ? (info.sampleRate, info.bitsPerSample) == (96_000, 24) : (info.sampleRate, info.bitsPerSample) == (44_100, 16))
    }

    @Test("FFmpeg's manifest for the set is read by the MPD reader, and its timeline is the segments' own", arguments: ["hires", "cd"])
    func manifestMatches(_ name: String) throws {
        let set = try Self.set(name)
        let text = String(decoding: set.manifest, as: UTF8.self).replacingOccurrences(of: "<Period id=\"0\" start=\"PT0.0S\">",
                                                                                   with: "<Period id=\"0\" start=\"PT0.0S\"><BaseURL>https://cdn.example/\(name)/</BaseURL>")
        let mpd = try DASHManifestParser.parse(Data(text.utf8))
        #expect(mpd.codecs == "flac")
        #expect(mpd.initialization.absoluteString == "https://cdn.example/\(name)/init.mp4")
        #expect(mpd.segments.map(\.url.lastPathComponent) == ["segment-1.m4s", "segment-2.m4s", "segment-3.m4s"])
        let track = try DASHFLAC.track(initSegment: set.initSegment)
        #expect(Int64(track.timescale) == mpd.timescale)
        #expect(UInt64(mpd.totalDuration) == track.streamInfo.totalSamples)
        for (segment, listed) in zip(set.segments, mpd.segments) {
            let read = try DASHFLAC.segment(segment, track: track)
            #expect(read.duration == listed.duration)
            #expect(read.decodeTime == listed.start)
        }
    }

    @Test("A STREAMINFO that doesn't know the song's length is given it, from the manifest")
    func lengthFilledIn() throws {
        let set = try Self.set("hires")
        var initSegment = set.initSegment
        // The total-samples field is the low 36 bits of STREAMINFO's bytes 10-17, here inside the dfLa box.
        let dfLa = try #require(initSegment.range(of: Data("dfLa".utf8)))
        let info = dfLa.upperBound + 4 + 4
        initSegment[info + 13] &= 0xf0
        for index in info + 14..<info + 18 { initSegment[index] = 0 }
        #expect(try DASHFLAC.track(initSegment: initSegment).streamInfo.totalSamples == 0)
        let filled = try DASHFLAC.track(initSegment: initSegment, totalSamples: 120_000)
        #expect(filled.streamInfo.totalSamples == 120_000)
        #expect(filled.header == (try DASHFLAC.track(initSegment: set.initSegment)).header)
        #expect(try DASHFLAC.track(initSegment: set.initSegment, totalSamples: 5).streamInfo.totalSamples == 120_000, "a known length is kept")
    }

    @Test("STREAMINFO reads and writes back to the same 34 bytes")
    func streamInfoRoundTrip() throws {
        let source = try Self.set("cd").source
        let block = source.subdata(in: 8..<42)
        let info = try FLACStreamInfo(block)
        #expect(info.bytes == block)
        #expect(info.channels == 2)
        #expect(info.totalSamples == 33_075)
        #expect(throws: MP4Refusal.self) { try FLACStreamInfo(block.prefix(33)) }
    }

    // MARK: Where each segment lands

    /// The frame number a fixed-block-size FLAC frame header carries (RFC 9639, 9.1.5: UTF-8-like coding).
    static func frameNumber(_ bytes: [UInt8], at offset: Int) -> Int {
        let first = bytes[offset + 4]
        var length = 0
        while length < 8, first & (0x80 >> UInt8(length)) != 0 { length += 1 }
        if length == 0 { return Int(first) }
        var value = Int(first & (0xff >> UInt8(length + 1)))
        for index in 1..<length { value = value << 6 | Int(bytes[offset + 4 + index] & 0x3f) }
        return value
    }

    @Test("Each segment's frames start in the file where its first frame's number says, and every byte has its place")
    func layout() throws {
        let set = try Self.set("hires")
        let track = try DASHFLAC.track(initSegment: set.initSegment)
        let segments = try set.segments.map { try DASHFLAC.segment($0, track: track) }
        let rewrapped = [UInt8](try DASHFLAC.rewrap(initSegment: set.initSegment, segments: set.segments))
        var layout = DASHFLACLayout(headerSize: track.header.count, segments: segments.count)
        #expect(layout.size == nil)
        #expect(layout.place(of: 10) == .header(offset: 10))
        #expect(layout.place(of: 42) == .unknown(firstUnread: 0))
        layout.learn(segment: 0, size: segments[0].frames.count)
        #expect(layout.start(of: 1) == 42 + segments[0].frames.count)
        #expect(layout.start(of: 2) == nil, "not before segment 1's size is known")
        #expect(layout.place(of: 42 + segments[0].frames.count) == .unknown(firstUnread: 1))
        for (index, segment) in segments.enumerated() { layout.learn(segment: index, size: segment.frames.count) }
        #expect(layout.size == rewrapped.count)
        #expect(layout.place(of: rewrapped.count) == .end)
        for (index, segment) in segments.enumerated() {
            let start = try #require(layout.start(of: index))
            #expect(rewrapped[start] == 0xff && rewrapped[start + 1] & 0xfe == 0xf8, "a frame starts there")
            #expect(Self.frameNumber(rewrapped, at: start) == Int(segment.decodeTime ?? -1) / Int(track.streamInfo.maximumBlockSize))
            #expect(layout.place(of: start + 5) == .segment(index: index, offset: 5))
            #expect(Data(rewrapped[start..<start + segment.frames.count]) == segment.frames)
        }
        #expect(segments.map(\.frameCount) == [5, 5, 5])
    }

    // MARK: Refusals

    @Test("An encrypted track is refused as protected, another codec as not FLAC, and a missing dfLa as missing")
    func refusedTracks() throws {
        let initSegment = try Self.set("hires").initSegment
        #expect(throws: MP4Refusal.protected) { try DASHFLAC.track(initSegment: try Self.renamed(initSegment, "fLaC", "enca")) }
        #expect(throws: MP4Refusal.notFLAC("mp4a")) { try DASHFLAC.track(initSegment: try Self.renamed(initSegment, "fLaC", "mp4a")) }
        #expect(throws: MP4Refusal.missing("dfLa")) { try DASHFLAC.track(initSegment: try Self.renamed(initSegment, "dfLa", "dfLb")) }
        #expect(throws: MP4Refusal.missing("moov")) { try DASHFLAC.track(initSegment: try Self.renamed(initSegment, "moov", "free")) }
    }

    @Test("A sample that isn't a FLAC frame, a size past the box, or a data offset outside the mdat is refused")
    func refusedSegments() throws {
        let set = try Self.set("cd")
        let track = try DASHFLAC.track(initSegment: set.initSegment)
        let segment = set.segments[0]
        let bytes = MP4Bytes(segment)
        let boxes = try bytes.boxes()
        let mdat = try #require(boxes.first { $0.type == "mdat" })
        let moof = try #require(boxes.first { $0.type == "moof" })

        var notFrame = segment
        notFrame[mdat.bodyStart] = 0x00
        #expect(throws: MP4Refusal.malformed("not a FLAC frame")) { try DASHFLAC.segment(notFrame, track: track) }

        var oversized = segment
        oversized.replaceSubrange(moof.start..<moof.start + 4, with: [0x7f, 0xff, 0xff, 0xff])
        #expect(throws: MP4Refusal.self) { try DASHFLAC.segment(oversized, track: track) }

        // trun's data offset is the 4 bytes after its version, flags and count.
        let trun = try #require(try bytes.find(["moof", "traf", "trun"], in: boxes))
        var outside = segment
        outside.replaceSubrange(trun.bodyStart + 8..<trun.bodyStart + 12, with: [0x00, 0x01, 0x00, 0x00])
        #expect(throws: MP4Refusal.malformed("sample outside mdat")) { try DASHFLAC.segment(outside, track: track) }

        #expect(throws: MP4Refusal.self) { try DASHFLAC.segment(segment.prefix(segment.count / 2), track: track) }
        var otherTrack = track
        otherTrack.trackID = 9
        #expect(throws: MP4Refusal.missing("samples")) { try DASHFLAC.segment(segment, track: otherTrack) }
    }

    @Test("Every cut of the init segment and of a media segment is read or refused, never followed out of its bytes")
    func truncations() throws {
        let set = try Self.set("cd")
        let track = try DASHFLAC.track(initSegment: set.initSegment)
        var refused = 0
        for length in stride(from: 0, to: set.initSegment.count, by: 3) {
            if (try? DASHFLAC.track(initSegment: set.initSegment.prefix(length))) == nil { refused += 1 }
        }
        #expect(refused > 0)
        let segment = set.segments[2]
        for length in 0..<min(segment.count, 400) {
            _ = try? DASHFLAC.segment(segment.prefix(length), track: track)
        }
        // A slice that doesn't start at index 0 reads the same as a copy.
        let padded = Data([1, 2, 3]) + segment
        #expect(try DASHFLAC.segment(padded.dropFirst(3), track: track) == DASHFLAC.segment(segment, track: track))
    }
}
