#if os(macOS)
import CoreAudio
import Foundation

public final class InputDeviceSource: CaptureSource, @unchecked Sendable {
    private let uid: String
    private var streamCount = 0

    public init(spec: SourceSpec, dir: URL, baseName: String) {
        uid = spec.uid ?? ""
        super.init(spec: spec, dir: dir, baseName: baseName, channels: 1)
    }

    override func openDevice() throws -> OpenedDevice {
        guard let device = try listedDeviceID(uid: uid) else { throw SourceError.deviceMissing(uid) }
        let streams = try getArray(
            device, address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput),
            filler: AudioObjectID(0))
        guard let stream = streams.first else { throw SourceError.noInputStream(uid) }
        streamCount = streams.count
        let format = try getValue(
            stream, address(kAudioStreamPropertyVirtualFormat), default: AudioStreamBasicDescription())
        return OpenedDevice(
            device: device, format: format,
            watched: [(device, .device), (stream, .inputStream)])
    }

    override func deviceIsPresent() -> Bool { inputDeviceIsPresent(uid: uid) }

    /// Only the first input stream's format is read, but the IOProc gets the buffers of every stream, so such a
    /// device always mismatches. See the backlog for what supporting it takes.
    override func mismatchFailure() -> String {
        streamCount > 1 ? "input device with \(streamCount) input streams is not supported" : super.mismatchFailure()
    }
}
#endif
