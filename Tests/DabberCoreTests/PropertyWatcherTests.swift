import CoreAudio
import Synchronization
import Testing
@testable import DabberCore

private let sleeping = address(kAudioHardwarePropertySleepingIsAllowed)

private func setSleeping(_ value: UInt32) throws {
    var a = sleeping
    var v = value
    try check(
        AudioObjectSetPropertyData(systemObject, &a, 0, nil, UInt32(MemoryLayout<UInt32>.size), &v), "set slep")
}

/// Toggles only kAudioHardwarePropertySleepingIsAllowed: AudioHardware.h makes it a setting of this process, so the
/// test changes nothing for other apps or for any device. The original value is put back.
@Test func removedWatcherIsNotCalledAgain() async throws {
    let original: UInt32 = try getValue(systemObject, sleeping, default: 0)
    defer { try? setSleeping(original) }
    let calls = Atomic<Int>(0)
    let watcher = try PropertyWatcher(objects: [(systemObject, [kAudioHardwarePropertySleepingIsAllowed])]) { _, selector in
        if selector == kAudioHardwarePropertySleepingIsAllowed { calls.wrappingAdd(1, ordering: .relaxed) }
    }
    try setSleeping(original == 0 ? 1 : 0)
    #expect(await eventually { calls.load(ordering: .relaxed) == 1 })
    watcher.remove()
    try setSleeping(original)
    try await Task.sleep(for: .seconds(1))
    #expect(calls.load(ordering: .relaxed) == 1)
}
