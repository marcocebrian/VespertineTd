//
// Vespertine (this fork): analysis of a TIDAL song, asked for from its Analysis tab. The song is read whole at the listener's
// quality into a temporary file, analyzed there as a file is (bit depth, upsampling, lossy origins, spectrum, and how it
// starts and ends for Smart Mix), the result is kept with the song in the library, and the file is deleted.
// SPDX-License-Identifier: GPL-3.0-or-later
//

import Foundation
import Observation
import VespertineAudio
import VespertineLibrary
import VespertineStreaming
import VespertineTidal

@MainActor @Observable
final class TidalAnalysisModel {
    /// The library rows being analyzed.
    private(set) var busy: Set<Int64> = []
    /// Why the last analysis of a row didn't finish.
    private(set) var problems: [Int64: String] = [:]

    @ObservationIgnored private let folder = FileManager.default.temporaryDirectory.appending(path: "Vespertine TIDAL Analysis", directoryHint: .isDirectory)
    private static let threads = DispatchQueue(label: "Vespertine.TidalAnalysis", qos: .utility)

    init() {
        try? FileManager.default.removeItem(at: folder)   // what an earlier run left behind
    }

    /// A TIDAL song in the library, while TIDAL is on: it can be analyzed.
    func offers(_ track: Track, model: AppModel) -> Bool {
        model.streaming.tidalShown && track.id != nil && track.streamRef?.provider == Tidal.providerID
    }

    func analyze(_ track: Track, model: AppModel) {
        guard let id = track.id, let songID = track.streamRef?.id, !busy.contains(id),
              let (_, provider) = model.streaming.tidalAccount() else { return }
        busy.insert(id)
        problems[id] = nil
        let ceiling = model.streaming.quality(Tidal.providerID), folder = folder, database = model.library.database, path = track.filePath
        Task {
            let outcome = await withCheckedContinuation { (continuation: CheckedContinuation<Result<Void, Error>, Never>) in
                Self.threads.async {
                    continuation.resume(returning: Result {
                        let file = try provider.analysisCopy(songID, ceiling: ceiling, in: folder)
                        defer { try? FileManager.default.removeItem(at: file) }
                        let done = try FileAnalyzer.analyzeWithProfile(url: file)
                        try database.saveAnalysis(done.analysis, filePath: path)
                        if let profile = done.profile { try? database.saveTransitionProfiles([(profile, path)]) }
                    })
                }
            }
            busy.remove(id)
            switch outcome {
            case .success:
                model.analysis.noteSaved()
                model.library.analysisSaved()
            case .failure(let error):
                problems[id] = error.localizedDescription
            }
        }
    }
}
