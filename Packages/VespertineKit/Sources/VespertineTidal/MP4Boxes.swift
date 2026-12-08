//
// Vespertine: TIDAL (unofficial, beta). The boxes of an ISO base media file (ISO/IEC 14496-12) that fragmented MP4 audio is
// made of, read with every size and offset checked against the bytes there are: a box that claims more than there is, or an
// offset that points outside its box, is refused rather than followed. Only what the DASH FLAC rewrapping needs.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation

public enum MP4Refusal: Error, Sendable, Equatable {
    /// A size, an offset or a count that doesn't fit the bytes.
    case malformed(String)
    /// A box the layout needs isn't there.
    case missing(String)
    /// The track's samples are encrypted ('enca', a 'sinf' box).
    case protected
    /// The track holds another codec than FLAC (its sample entry's type).
    case notFLAC(String)
}

/// Big-endian reads at offsets from the start of `data`, each checked.
struct MP4Bytes {
    let data: Data

    init(_ data: Data) {
        // Offsets are from the first byte, whatever slice `data` is.
        self.data = data.startIndex == 0 ? data : Data(data)
    }

    var count: Int { data.count }

    func check(_ offset: Int, _ length: Int, _ what: String) throws {
        guard offset >= 0, length >= 0, offset <= count, length <= count - offset else { throw MP4Refusal.malformed(what) }
    }

    func u8(_ offset: Int) throws -> UInt8 {
        try check(offset, 1, "byte")
        return data[offset]
    }

    func u16(_ offset: Int) throws -> UInt16 { UInt16(try uint(offset, 2)) }
    func u24(_ offset: Int) throws -> UInt32 { UInt32(try uint(offset, 3)) }
    func u32(_ offset: Int) throws -> UInt32 { UInt32(try uint(offset, 4)) }
    func u64(_ offset: Int) throws -> UInt64 { try uint(offset, 8) }
    func i32(_ offset: Int) throws -> Int32 { Int32(bitPattern: try u32(offset)) }

    private func uint(_ offset: Int, _ length: Int) throws -> UInt64 {
        try check(offset, length, "integer")
        var value: UInt64 = 0
        for index in offset..<offset + length { value = value << 8 | UInt64(data[index]) }
        return value
    }

    func type(_ offset: Int) throws -> String {
        try check(offset, 4, "type")
        return String(decoding: data[offset..<offset + 4], as: UTF8.self)
    }

    func slice(_ range: Range<Int>) throws -> Data {
        try check(range.lowerBound, range.count, "slice")
        return data.subdata(in: range)
    }
}

/// One box: its four-character type and where it and its body lie.
struct MP4Box: Sendable, Equatable {
    let type: String
    /// The box's first byte.
    let start: Int
    /// The body's first byte, after the size, the type and a 64-bit size if there is one.
    let bodyStart: Int
    /// One past the box's last byte.
    let end: Int

    var body: Range<Int> { bodyStart..<end }
}

extension MP4Bytes {
    /// The boxes one after another in `range`. A box that claims to reach past `range` is refused.
    func boxes(in range: Range<Int>) throws -> [MP4Box] {
        try check(range.lowerBound, range.count, "box range")
        var boxes: [MP4Box] = []
        var offset = range.lowerBound
        while offset < range.upperBound {
            guard range.upperBound - offset >= 8 else { throw MP4Refusal.malformed("box header") }
            var size = UInt64(try u32(offset))
            let type = try type(offset + 4)
            var header = 8
            if size == 1 {
                size = try u64(offset + 8)
                header = 16
            } else if size == 0 {
                size = UInt64(range.upperBound - offset)
            }
            guard size >= UInt64(header), size <= UInt64(range.upperBound - offset) else { throw MP4Refusal.malformed("size of '\(type)'") }
            let end = offset + Int(size)
            boxes.append(MP4Box(type: type, start: offset, bodyStart: offset + header, end: end))
            offset = end
            if boxes.count > 100_000 { throw MP4Refusal.malformed("box count") }
        }
        return boxes
    }

    func boxes() throws -> [MP4Box] { try boxes(in: 0..<count) }

    /// The first child of `box` of `type`; children start `skip` bytes into the body (a sample entry's fields, a full box's
    /// version and flags).
    func child(_ type: String, of box: MP4Box, skip: Int = 0) throws -> MP4Box? {
        guard box.body.count >= skip else { throw MP4Refusal.malformed("'\(box.type)' body") }
        return try boxes(in: box.bodyStart + skip..<box.end).first { $0.type == type }
    }

    func children(of box: MP4Box, skip: Int = 0) throws -> [MP4Box] {
        guard box.body.count >= skip else { throw MP4Refusal.malformed("'\(box.type)' body") }
        return try boxes(in: box.bodyStart + skip..<box.end)
    }

    /// The box at the end of a path of types from the top ("moov", "trak", "mdia").
    func find(_ path: [String], in boxes: [MP4Box]) throws -> MP4Box? {
        guard let first = path.first, var box = boxes.first(where: { $0.type == first }) else { return nil }
        for type in path.dropFirst() {
            guard let next = try child(type, of: box) else { return nil }
            box = next
        }
        return box
    }

    /// A full box's version and flags.
    func versionAndFlags(_ box: MP4Box) throws -> (version: UInt8, flags: UInt32) {
        let word = try u32(box.bodyStart)
        return (UInt8(word >> 24), word & 0x00ff_ffff)
    }
}
