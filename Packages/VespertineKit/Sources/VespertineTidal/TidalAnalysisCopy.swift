//
// Vespertine (this fork): a TIDAL song read whole into a temporary file, for the analyzer to read as it reads any file. Asked
// for one song at a time, from its Analysis tab; opened as playback opens it, at the listener's quality, standing aside while
// a playing song needs the network. Only a lossless stream (FLAC) is copied: a lossy one is what it says it is.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import VespertineAudio
import VespertineLibrary
import VespertineStreaming

public enum TidalAnalysisCopyError: Error, Equatable, LocalizedError {
    /// TIDAL sent a lossy (or Dolby Atmos) stream, which analysis has nothing to check in.
    case notLossless(String)

    public var errorDescription: String? {
        switch self {
        case .notLossless(let kind):
            String(localized: "TIDAL sends this song as \(kind) at your quality setting; analysis is for lossless streams.",
                   comment: "TIDAL analysis refused; the value is a file type like M4A.")
        }
    }
}

public extension TidalProvider {
    /// Reads the song from start to end into a new file in `folder` and returns it; the caller deletes it. Blocks: call it off
    /// the main thread and off Swift's pool. `shouldContinue` is asked between reads; false ends it with a CancellationError.
    func analysisCopy(_ songID: String, ceiling: StreamQuality?, in folder: URL, gate: ShareIOGate = .shared,
                      readSize: Int = 1 << 20, shouldContinue: () -> Bool = { true }) throws -> URL {
        guard TidalID.isNumeric(songID) else { throw StreamingError.malformedAnswer }
        let reader = try openStream(songID, ceiling: ceiling)
        defer { reader.cancel() }
        guard reader.fileExtension.lowercased() == "flac" else { throw TidalAnalysisCopyError.notLossless(reader.fileExtension.uppercased()) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "tidal-\(songID)-\(UUID().uuidString).flac")
        guard FileManager.default.createFile(atPath: file.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            var offset: Int64 = 0
            while offset < reader.size {
                while gate.isPaused {
                    guard shouldContinue() else { throw CancellationError() }
                    Thread.sleep(forTimeInterval: 0.05)
                }
                guard shouldContinue() else { throw CancellationError() }
                let part = try reader.read(at: offset, count: Int(min(Int64(readSize), reader.size - offset)))
                guard !part.isEmpty else { throw StreamingError.malformedAnswer }
                try handle.write(contentsOf: part)
                offset += Int64(part.count)
            }
            try handle.close()
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }
}
