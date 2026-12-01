import FluidAudio
import Foundation
import Testing
import DabberCore
@testable import DabberSpeech

struct VoiceSplitterTests {
    private func segment(_ id: String, _ start: Float, _ end: Float) -> TimedSpeakerSegment {
        TimedSpeakerSegment(speakerId: id, embedding: [], startTimeSeconds: start, endTimeSeconds: end, qualityScore: 1)
    }

    @Test func speakerIdsBecomeVoicesFromZeroWithoutRenumbering() throws {
        let turns = try VoiceSplitter.turns([segment("S3", 0.25, 1.5), segment("S1", 1.5, 2.0004)])
        #expect(turns == [SpeakerTurn(startMillis: 250, endMillis: 1_500, voice: 2),
                          SpeakerTurn(startMillis: 1_500, endMillis: 2_000, voice: 0)])
    }

    @Test func anUnknownSpeakerIdIsAnError() {
        for id in ["A1", "S0", "S", "speaker"] {
            #expect(throws: VoiceSplitter.SplitError.self) { try VoiceSplitter.turns([segment(id, 0, 1)]) }
        }
    }

    @Test func splitBeforeTheLoadThrowsAndStartsIt() async {
        let calls = Calls()
        let splitter = VoiceSplitter(load: { calls.count += 1; throw Boom() })
        #expect(throws: VoiceSplitter.SplitError.self) { try splitter.split(URL(fileURLWithPath: "/nonexistent.m4a")) }
        await settle(splitter)
        #expect(calls.count == 1)
    }

    private final class Calls: @unchecked Sendable {
        var count = 0
    }

    private struct Boom: Error {}

    private func settle(_ splitter: VoiceSplitter) async {
        while splitter.loadState().busy { try? await Task.sleep(for: .milliseconds(1)) }
    }

    private func loads(failingWith error: any Error) async -> Int {
        let calls = Calls()
        let splitter = VoiceSplitter(load: { calls.count += 1; throw error })
        for _ in 0..<15 {
            splitter.prepare()
            await settle(splitter)
        }
        return calls.count
    }

    @Test func failedLoadsStopAfterThreeOrTenNetworkFailures() async {
        #expect(await loads(failingWith: Boom()) == 3)
        #expect(await loads(failingWith: URLError(.notConnectedToInternet)) == 10)
    }

    private final class Gate: @unchecked Sendable {
        var open = false
        func load() async throws -> VoiceSplitter.Loaded {
            while !open { try await Task.sleep(for: .milliseconds(1)) }
            return VoiceSplitter.Loaded(manager: OfflineDiarizerManager())
        }
    }

    @Test func theLoadMarkerIsThereWhileTheModelsLoadAndGoesOnQuit() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dabber-voices-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let marker = VoiceSplitter.loadMarker(in: dir)
        #expect(marker != ParakeetSpeech.loadMarker(in: dir))
        let gate = Gate()
        let splitter = VoiceSplitter(load: { try await gate.load() })
        splitter.markLoads(in: dir)
        splitter.prepare()
        #expect(FileManager.default.fileExists(atPath: marker.path))
        gate.open = true
        await settle(splitter)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        #expect(splitter.loadState().ready)

        let later = Gate()
        let quitting = VoiceSplitter(load: { try await later.load() })
        quitting.markLoads(in: dir)
        quitting.prepare()
        #expect(FileManager.default.fileExists(atPath: marker.path))
        quitting.quitting()
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        later.open = true
        await settle(quitting)
    }
}
