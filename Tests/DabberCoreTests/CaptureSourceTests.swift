import CoreAudio
import Foundation
import Synchronization
import Testing
@testable import DabberCore

/// What the fake device delivers right after each IO start.
private enum Feed: Int {
    case audio
    case nothing
    /// Two buffers per call where the format promises one, as a device with two input streams does.
    case twoStreams
    case audioThenTwoStreams
}

private final class Probe: Sendable {
    let ioStarts = Atomic<Int>(0)
    let ioRunning = Atomic<Bool>(false)
    let handlers = Mutex<[AudioObjectID: PropertyWatcher.Handler]>([:])
    let feed = Atomic<Int>(Feed.audio.rawValue)
    /// Feeds for the next starts, one per start; `feed` once it is empty.
    let script = Mutex<[Feed]>([])
    let ioFailures = Atomic<Int>(0)

    var hooks: CaptureHooks {
        CaptureHooks(
            startIO: { [self] _, ring in
                if ioFailures.load(ordering: .relaxed) > 0 {
                    ioFailures.wrappingSubtract(1, ordering: .relaxed)
                    throw CAError(status: kAudioHardwareNotRunningError, op: "start device")
                }
                ioStarts.wrappingAdd(1, ordering: .relaxed)
                ioRunning.store(true, ordering: .relaxed)
                let now = HostClock.nowNanos()
                let next = script.withLock { $0.isEmpty ? nil : $0.removeFirst() }
                switch next ?? Feed(rawValue: feed.load(ordering: .relaxed))! {
                case .audio:
                    pushSlot(ring, samples: tone(frames: 480, rate: 48_000), sampleTime: 0, hostNanos: now)
                case .nothing:
                    break
                case .twoStreams:
                    pushBuffers(ring, sizes: [960, 960], sampleTime: 0, hostNanos: now)
                case .audioThenTwoStreams:
                    pushSlot(ring, samples: tone(frames: 480, rate: 48_000), sampleTime: 0, hostNanos: now)
                    pushBuffers(ring, sizes: [960, 960], sampleTime: 480, hostNanos: now + 10_000_000)
                }
                return { [self] in ioRunning.store(false, ordering: .relaxed) }
            },
            watch: { [self] objects, handler in
                handlers.withLock { h in for (object, _) in objects { h[object] = handler } }
                return {}
            })
    }

    var running: Bool { ioRunning.load(ordering: .relaxed) }
    var starts: Int { ioStarts.load(ordering: .relaxed) }

    func fire(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        let handler = handlers.withLock { $0[object] }
        handler?(object, selector)
    }
}

private final class FakeDeviceSource: CaptureSource, @unchecked Sendable {
    let present = Atomic<Bool>(true)
    let streamlessOpens = Atomic<Int>(0)
    let closes = Atomic<Int>(0)

    override func openDevice() throws -> OpenedDevice {
        guard present.load(ordering: .relaxed) else { throw SourceError.deviceMissing("fake") }
        if streamlessOpens.load(ordering: .relaxed) > 0 {
            streamlessOpens.wrappingSubtract(1, ordering: .relaxed)
            throw SourceError.noInputStream("fake")
        }
        return OpenedDevice(device: 42, format: int16Mono(rate: 48_000), watched: [(42, .device), (43, .inputStream)])
    }

    override func deviceIsPresent() -> Bool { present.load(ordering: .relaxed) }
    override func closeDevice() { closes.wrappingAdd(1, ordering: .relaxed) }
}

private func makeSource(_ probe: Probe, in dir: URL? = nil) throws -> FakeDeviceSource {
    let dir = dir ?? FileManager.default.temporaryDirectory.appendingPathComponent("cs-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let source = FakeDeviceSource(
        spec: SourceSpec(kind: .mic, uid: "fake", name: "Fake"), dir: dir, baseName: "mic - Fake", channels: 1,
        hooks: probe.hooks)
    source.restartDelay = 0.2
    return source
}

@Test func deviceMissingRestartResumesWhenTheSystemReportsTheUIDBack() async throws {
    let probe = Probe()
    let source = try makeSource(probe)
    try source.start()
    #expect(source.status == .running)
    source.present.store(false, ordering: .relaxed)
    probe.fire(42, kAudioDevicePropertyDeviceIsAlive)
    #expect(await eventually { source.status == .waitingForDevice })
    #expect(!probe.running)
    source.present.store(true, ordering: .relaxed)
    probe.fire(systemObject, kAudioHardwarePropertyDevices)
    #expect(await eventually { source.status == .running })
    #expect(probe.starts == 2)
    #expect(source.restarts.map(\.reason) == ["livn", "device returned"])
    source.stop()
}

@Test func startWithTheDeviceMissingWaitsThenRecordsWhenItAppears() async throws {
    let probe = Probe()
    let source = try makeSource(probe)
    source.present.store(false, ordering: .relaxed)
    try source.start()
    #expect(source.status == .waitingForDevice)
    #expect(!probe.running)
    source.present.store(true, ordering: .relaxed)
    probe.fire(systemObject, kAudioHardwarePropertyDevices)
    #expect(await eventually { source.status == .running })
    #expect(probe.starts == 1)
    #expect(source.writer.segments.map(\.reason) == ["restart: device returned"])
    source.stop()
    #expect(source.status == .stopped)
}

@Test func wakeWhileWaitingKeepsWaiting() async throws {
    let probe = Probe()
    let source = try makeSource(probe)
    source.present.store(false, ordering: .relaxed)
    try source.start()
    source.pause()
    source.resume()
    #expect(await eventually { source.status == .waitingForDevice })
    #expect(source.restarts.isEmpty)
    source.stop()
}

@Test func aStartErrorOnWakeIsRetried() async throws {
    let probe = Probe()
    let source = try makeSource(probe)
    source.retryDelay = 0.2
    try source.start()
    source.pause()
    #expect(!probe.running)
    source.streamlessOpens.store(1, ordering: .relaxed)
    source.resume()
    #expect(await eventually { source.status == .running })
    #expect(probe.starts == 2)
    #expect(source.restarts.map(\.reason) == ["wake", "wake"])
    source.stop()
}

@Test func aSecondWakeDuringARetryStartsCaptureOnce() async throws {
    let probe = Probe()
    let source = try makeSource(probe)
    source.retryDelay = 1
    try source.start()
    source.pause()
    source.streamlessOpens.store(1, ordering: .relaxed)
    source.resume()
    #expect(await eventually { if case .restarting = source.status { true } else { false } })
    source.resume()
    #expect(await eventually { source.status == .running })
    try? await Task.sleep(for: .seconds(1.2))
    #expect(probe.starts == 2)
    source.stop()
    #expect(!probe.running)
}

@Test func deviceThatAppearsBeforeItsInputStreamIsRetried() async throws {
    let probe = Probe()
    let source = try makeSource(probe)
    source.retryDelay = 0.2
    source.present.store(false, ordering: .relaxed)
    try source.start()
    source.streamlessOpens.store(1, ordering: .relaxed)
    source.present.store(true, ordering: .relaxed)
    probe.fire(systemObject, kAudioHardwarePropertyDevices)
    #expect(await eventually { source.status == .running })
    #expect(probe.starts == 1)
    source.stop()
}

@Test func triggerStopsIOAtOnceAndReopensOnlyAfterTheDebounce() async throws {
    let probe = Probe()
    let source = try makeSource(probe)
    source.restartDelay = 1
    try source.start()
    let fired = Date()
    probe.fire(42, kAudioDevicePropertyDeviceHasChanged)
    #expect(await eventually { !probe.running })
    #expect(source.status == .restarting("diff"))
    #expect(probe.starts == 1)
    #expect(await eventually { source.status == .running })
    #expect(Date().timeIntervalSince(fired) >= 1)
    #expect(probe.starts == 2)
    #expect(source.writer.segments.map(\.reason) == ["start", "restart: diff"])
    source.stop()
}

@Test(arguments: [(AudioObjectID(42), kAudioDevicePropertyNominalSampleRate), (AudioObjectID(43), kAudioStreamPropertyVirtualFormat)])
func formatChangeReopensAfterAShortDelay(object: AudioObjectID, selector: AudioObjectPropertySelector) async throws {
    let probe = Probe()
    let source = try makeSource(probe)
    source.restartDelay = 2
    try source.start()
    let fired = Date()
    probe.fire(object, selector)
    #expect(await eventually { probe.starts == 2 && source.status == .running })
    let elapsed = Date().timeIntervalSince(fired)
    #expect(elapsed >= 0.1)
    #expect(elapsed < 1)
    source.stop()
}

@Test func stopDuringAPendingRestartLeavesTheSourceStopped() async throws {
    let probe = Probe()
    let source = try makeSource(probe)
    source.restartDelay = 1
    try source.start()
    probe.fire(42, kAudioDevicePropertyDeviceHasChanged)
    #expect(await eventually { source.status == .restarting("diff") })
    source.stop()
    try? await Task.sleep(for: .seconds(1.2))
    #expect(source.status == .stopped)
    #expect(probe.starts == 1)
    #expect(!probe.running)
}

@Test func aStartErrorLeavesTheSourceFailed() throws {
    let probe = Probe()
    let source = try makeSource(probe)
    source.streamlessOpens.store(1, ordering: .relaxed)
    #expect(throws: SourceError.self) { try source.start() }
    #expect(source.status == .failed("device fake has no input stream"))
    #expect(!probe.running)
}

@Test func aDeviceWhoseBuffersNeverMatchItsFormatFailsAfterTwoRestarts() async throws {
    let probe = Probe()
    probe.feed.store(Feed.twoStreams.rawValue, ordering: .relaxed)
    let source = try makeSource(probe)
    source.restartDelay = 0.05
    try source.start()
    #expect(await eventually { source.status == .failed("its buffers do not match its format") })
    try? await Task.sleep(for: .seconds(0.3))
    #expect(probe.starts == 3)
    #expect(!probe.running)
    source.stop()
}

@Test func aFormatMismatchAfterRecordedAudioIsRestartedEveryTime() async throws {
    let probe = Probe()
    probe.feed.store(Feed.audioThenTwoStreams.rawValue, ordering: .relaxed)
    let source = try makeSource(probe)
    source.restartDelay = 0.05
    try source.start()
    #expect(await eventually { probe.starts >= 6 })
    #expect(source.status != .failed("its buffers do not match its format"))
    source.stop()
}

@Test func aStartWhoseIOFailsLeavesNoSegmentBehind() throws {
    let probe = Probe()
    probe.ioFailures.store(1, ordering: .relaxed)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cs-\(UUID().uuidString)")
    let source = try makeSource(probe, in: dir)
    #expect(throws: CAError.self) { try source.start() }
    #expect(source.writer.segments.isEmpty)
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
}

@Test func aRestartBeforeTheFirstBufferLeavesOnlyTheNewSegment() async throws {
    let probe = Probe()
    probe.feed.store(Feed.nothing.rawValue, ordering: .relaxed)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("cs-\(UUID().uuidString)")
    let source = try makeSource(probe, in: dir)
    source.restartDelay = 0.05
    try source.start()
    probe.fire(42, kAudioDevicePropertyDeviceHasChanged)
    #expect(await eventually { probe.starts == 2 && source.status == .running })
    #expect(source.writer.segments.map(\.reason) == ["restart: diff"])
    #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["mic - Fake.seg000.caf"])
    source.stop()
}

/// One stale buffer of the old format right after a reopen, now and then over a long call, is not a broken device.
@Test func formatMismatchesWithRecordedAudioBetweenThemNeverFailTheSource() async throws {
    let probe = Probe()
    probe.script.withLock { $0 = [.twoStreams, .audio, .twoStreams, .audio, .twoStreams, .audio] }
    let source = try makeSource(probe)
    source.restartDelay = 0.05
    try source.start()
    for round in 1...3 {
        #expect(await eventually { probe.starts == 2 * round && source.status == .running })
        if round < 3 { probe.fire(42, kAudioDevicePropertyDeviceHasChanged) }
    }
    try? await Task.sleep(for: .seconds(0.3))
    #expect(source.status == .running)
    #expect(probe.starts == 6)
    source.stop()
}

/// ComputerAudioSource creates its tap before it reads the aggregate's streams; if that read throws, the tap must
/// not outlive the failed open.
@Test func aThrowingOpenIsCleanedUpThroughCloseDevice() throws {
    let probe = Probe()
    let source = try makeSource(probe)
    source.streamlessOpens.store(1, ordering: .relaxed)
    #expect(throws: SourceError.self) { try source.start() }
    #expect(source.closes.load(ordering: .relaxed) == 1)
}
