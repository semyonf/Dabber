import DabberCore
import FluidAudio
import Foundation

/// FluidAudio's offline diarizer (the VBx pipeline) on a finished file. Its models (about 22 MB) live in FluidAudio's
/// cache next to Parakeet's. Like `ParakeetSpeech`, `prepare()` loads them in the background, and `split` never
/// downloads: it runs inside finalize, so if the models are not loaded it starts the load and throws at once,
/// and the Mac audio lines keep «Собеседники».
public final class VoiceSplitter: @unchecked Sendable {
    public static let shared = VoiceSplitter()

    public enum SplitError: LocalizedError {
        case notReady(String?)
        case speakerId(String)

        public var errorDescription: String? {
            switch self {
            case .notReady(nil): "the voice model is not ready yet"
            case .notReady(let why?): "the voice model could not be loaded: \(why)"
            case .speakerId(let id): "the voice model returned an unknown speaker id \(id)"
            }
        }
    }

    private let load: @Sendable () async throws -> Loaded
    private let lock = NSLock()
    private var manager: Loaded?
    private var loading = false
    private var loadError: String?
    private var failures = 0
    private var networkFailures = 0
    private var markerDir: URL?
    private static let maxFailures = 3
    private static let maxNetworkFailures = 10
    /// VBx warm-start Fa; FluidAudio's default is 0.07. At 0.07 a call merged two similar voices into one;
    /// 0.1 split them and gave two group calls 9 and 13 voices (about right for them). 0.2 split those calls far too
    /// much (12 and 19 voices).
    /// The AHC threshold made no difference at 0.4-0.6. Measured on 2026-10-05, see the voice split spec.
    static let warmStartFa = 0.1

    init(load: @escaping @Sendable () async throws -> Loaded = makeManager) {
        self.load = load
    }

    /// Starts the download and load in the background. Calling it again is free; after a failure it retries, with the
    /// same caps as `ParakeetSpeech.prepare()`: three failures, or ten network failures, in one app run.
    public func prepare() {
        let start = lock.withLock {
            guard manager == nil, !loading, canRetry else { return false }
            loading = true
            loadError = nil
            if let markerDir {
                try? FileManager.default.createDirectory(at: markerDir, withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: Self.loadMarker(in: markerDir).path, contents: nil)
            }
            return true
        }
        guard start else { return }
        Task.detached(priority: .utility) {
            let result: Result<Loaded, any Error>
            do { result = .success(try await self.load()) } catch { result = .failure(error) }
            self.lock.withLock {
                self.record(result)
                self.loading = false
                self.removeMarker()
            }
        }
    }

    /// The caller holds the lock.
    private var canRetry: Bool { failures < Self.maxFailures && networkFailures < Self.maxNetworkFailures }

    /// A CoreML crash during the load kills the app, as with `ParakeetSpeech.markLoads`. The marker is a file of its
    /// own: with one shared file, whichever load ended first would remove it while the other still runs.
    public func markLoads(in dir: URL) {
        lock.withLock { markerDir = dir }
    }

    public static func loadMarker(in dir: URL) -> URL {
        dir.appendingPathComponent("loading-voice-model")
    }

    /// A normal quit may cut a load short. That is not a crash, so the marker goes, and later loads leave none.
    public func quitting() {
        lock.withLock {
            removeMarker()
            markerDir = nil
        }
    }

    /// The caller holds the lock.
    private func removeMarker() {
        guard let markerDir else { return }
        try? FileManager.default.removeItem(at: Self.loadMarker(in: markerDir))
    }

    /// Blocks until the models are loaded. For the headless mode only: like `ParakeetSpeech.prepareNow()`, it ignores
    /// `loading` and both failure caps and leaves no load marker.
    public func prepareNow() throws {
        if lock.withLock({ manager }) != nil { return }
        let result = Result { try blocking { try await self.load() } }
        lock.withLock { record(result) }
        _ = try result.get()
    }

    /// The caller holds the lock.
    private func record(_ result: Result<Loaded, any Error>) {
        switch result {
        case .success(let loaded):
            manager = loaded
            loadError = nil
        case .failure(let error):
            loadError = error.localizedDescription
            if ParakeetSpeech.isNetwork(error) { networkFailures += 1 } else { failures += 1 }
        }
    }

    func loadState() -> (ready: Bool, busy: Bool) {
        lock.withLock { (manager != nil, loading) }
    }

    public func split(_ url: URL) throws -> [SpeakerTurn] {
        let (loaded, failure) = lock.withLock { (manager, loadError) }
        guard let loaded else {
            prepare()
            throw SplitError.notReady(failure)
        }
        // FluidAudio's disk-backed source reads only the left channel of a stereo file.
        let mono = try ParakeetSpeech.monoCopy(of: url)
        defer { if let mono { try? FileManager.default.removeItem(at: mono) } }
        return try blocking { try Self.turns(await loaded.manager.process(mono ?? url).segments) }
    }

    /// FluidAudio names clusters "S1", "S2", ...; the voice id is the number minus one.
    static func turns(_ segments: [TimedSpeakerSegment]) throws -> [SpeakerTurn] {
        try segments.map { segment in
            guard segment.speakerId.hasPrefix("S"), let n = Int(segment.speakerId.dropFirst()), n > 0 else {
                throw SplitError.speakerId(segment.speakerId)
            }
            return SpeakerTurn(
                startMillis: Int((Double(segment.startTimeSeconds) * 1000).rounded()),
                endMillis: Int((Double(segment.endTimeSeconds) * 1000).rounded()), voice: n - 1)
        }
    }

    /// The manager only reads its models after `initialize`, so passing it to another task is safe.
    struct Loaded: @unchecked Sendable {
        let manager: OfflineDiarizerManager
    }

    /// `OfflineDiarizerModels.load` downloads the models when they are not in the cache. `prepareModels` is not used:
    /// after any failed load it deletes the cache and downloads again. Without a stored manager `process` would call
    /// it too, which is why `split` throws instead.
    @Sendable static func makeManager() async throws -> Loaded {
        let models = try await OfflineDiarizerModels.load()
        var config = OfflineDiarizerConfig.default
        config.clustering.warmStartFa = warmStartFa
        let manager = OfflineDiarizerManager(config: config)
        manager.initialize(models: models)
        return Loaded(manager: manager)
    }
}
