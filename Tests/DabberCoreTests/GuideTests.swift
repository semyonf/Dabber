import Foundation
import Testing
@testable import DabberCore

private let utc = TimeZone(identifier: "UTC")!

private func source(_ kind: SourceKind, _ base: String, channels: Int, backup: Bool? = nil) -> SourceManifest {
    let segment = SegmentRecord(
        file: base + ".seg000.caf", startNanos: 1, frames: 48_000, endNanos: nil, sourceRate: 48_000,
        sourceChannels: channels, reason: "start")
    return SourceManifest(
        kind: kind, uid: nil, name: base, file: base + ".m4a", channels: channels, segments: [segment], restarts: [],
        overruns: 0, backup: backup)
}

/// Every source has sound unless it is named in `silent`: the report lists the segments the finalize rendered.
private func report(
    _ m: SessionManifest, seconds: Int, silent: [String] = [], gaps: [GapRecord] = [],
    transcriptError: String? = nil, voicesError: String? = nil, slidesError: String? = nil,
    subtitlesError: String? = nil, unreadable: [String]? = nil, cleanedMics: [String]? = nil, micCleaner: String? = nil,
    echoDelayMillis: [String: Double]? = nil
) -> FinalizeReport {
    var drift: [String: Double] = [:]
    for s in m.sources where !silent.contains(s.trackBase) { drift[s.segments[0].file] = 0 }
    return FinalizeReport(
        totalFrames: seconds * 48_000, gaps: gaps, driftMillis: drift, resampled: [], slidesError: slidesError,
        unreadable: unreadable, transcriptError: transcriptError, subtitlesError: subtitlesError,
        voicesError: voicesError, cleanedMics: cleanedMics, echoDelayMillis: echoDelayMillis, micCleaner: micCleaner)
}

private func manifest(_ title: String, _ sources: [SourceManifest]) -> SessionManifest {
    var m = SessionManifest(appVersion: "0.9", startedAt: Date(timeIntervalSince1970: 1_800_000_000), sessionStartNanos: 0)
    m.title = title
    m.sources = sources
    return m
}

@Test func aTypicalCallNamesEveryFileAndReportsNoProblems() {
    var m = manifest("Weekly sync", [
        source(.computer, "computer audio", channels: 2),
        source(.mic, "mic - AirPods", channels: 1),
        source(.mic, "mic - MacBook Air Microphone (backup)", channels: 1, backup: true),
    ])
    m.marks = [
        Mark(id: 1, offsetNanos: 754_000_000_000, text: "алерты", shot: "screenshots/00-12-34.png"),
        Mark(id: 2, offsetNanos: 1_000_000_000_000, shot: "screenshots/00-16-40.png"),
        Mark(id: 3, offsetNanos: 1_865_000_000_000, text: "AirPods → MacBook Air Microphone (backup)"),
    ]
    let r = report(m, seconds: 2_832, gaps: [
        GapRecord(track: "computer audio", atFrame: 0, frames: 759),
        GapRecord(track: "mic - MacBook Air Microphone (backup)", atFrame: 0, frames: 1_865 * 48_000),
    ], cleanedMics: ["mic - AirPods"], micCleaner: "LocalVQE", echoDelayMillis: ["mic - AirPods": 120])
    let files: Set<String> = [
        "computer audio.m4a", "mic - AirPods.m4a", "mic - MacBook Air Microphone (backup).m4a", "mix.m4a", "mix.mp4",
        "frames", "marks.txt", "screenshots", "transcript.txt", "transcript.srt", "session.json",
    ]
    let text = Guide.text(m, r, files: files, timeZone: utc)
    let lines = text.components(separatedBy: "\n")

    #expect(lines[0] == "# \(m.name)")
    #expect(text.contains("Recorded by Dabber 0.9 on 2027-01-15 at 08:00, 0:47:12 long."))
    #expect(lines.contains("- `\(m.name).m4a`: the mix of all tracks below, stereo, with a chapter at each mark."))
    #expect(lines.contains("- `computer audio.m4a`: Mac audio, stereo. In a call this is the other side."))
    #expect(lines.contains("- `mic - AirPods.m4a`: a microphone of the person who recorded, mono."))
    #expect(lines.contains(
        "- `mic - MacBook Air Microphone (backup).m4a`: the backup microphone, mono. It recorded only while a main "
            + "microphone was lost, so most of it is silence."))
    #expect(lines.contains(
        "- `\(m.name).mp4`: the mix with the screen as slides, chapters and Russian subtitles (off by default)."))
    #expect(lines.contains("- `marks.txt`: 3 marks, one per line as `HH:MM:SS  title`."))
    #expect(lines.contains(
        "- `screenshots/`: 2 PNG files, the screen at the moment of a mark, named by its time: `00-12-34.png`."))
    #expect(lines.contains("- `transcript.txt`: the text with times, speakers and marks. Start here."))
    #expect(lines.contains("- `transcript.srt`: the same lines as subtitles."))
    #expect(!text.contains("`frames/`"))
    #expect(text.contains("## How to read transcript.txt"))
    #expect(text.contains("- «Я»: the microphone"))
    #expect(text.contains("- «Собеседник 1», «Собеседник 2» and so on: voices in Mac audio"))
    #expect(text.contains("Open the PNG"))
    #expect(text.contains("switched to or from the backup microphone"))
    #expect(text.contains("echo cancellation (LocalVQE), and microphone words that repeat Mac audio"))
    #expect(lines.last(where: { !$0.isEmpty }) == "Dabber recorded no problems.")
    #expect(!text.contains("is silent from"))
}

@Test func aSessionWithErrorsListsEachProblemAndSaysWhyThereIsNoTranscript() {
    let m = manifest("", [
        source(.computer, "computer audio", channels: 2),
        source(.mic, "mic - A", channels: 1),
        source(.mic, "mic - B", channels: 1),
    ])
    let r = report(
        m, seconds: 600, silent: ["mic - B"],
        gaps: [
            GapRecord(track: "computer audio", atFrame: 0, frames: 9_600),
            GapRecord(track: "mic - A", atFrame: 60 * 48_000, frames: 96_000),
        ],
        transcriptError: "the speech model is not ready yet", voicesError: "no word inside a voice turn",
        slidesError: "disk full", unreadable: ["mic - A.seg001.caf"])
    let files: Set<String> = [
        "computer audio.m4a", "mic - A.m4a", "mic - B.m4a", "mix.m4a", "frames", "mic - A.seg001.caf", "session.json",
    ]
    let text = Guide.text(m, r, files: files, timeZone: utc)
    let lines = text.components(separatedBy: "\n")

    #expect(text.contains("- `frames/`: the screenshots taken for the slides video"))
    #expect(!text.contains(".mp4`"))
    #expect(!text.contains("transcript.txt`:"))
    #expect(!text.contains("## How to read transcript.txt"))
    #expect(lines.contains("There is no transcript: transcription failed: the speech model is not ready yet."))
    #expect(lines.contains("- `mic - A.m4a` is silent from 00:01:00 for 0:00:02: the source delivered no sound."))
    #expect(!text.contains("from 00:00:00"))
    #expect(lines.contains("- `mic - B.m4a` has no sound at all: the device delivered none."))
    #expect(lines.contains(
        "- Dabber could not read these raw segments, so their sound is missing from the tracks; they are kept in "
            + "the folder: `mic - A.seg001.caf`."))
    #expect(lines.contains("- Mac audio was not split by voice, so its lines say «Собеседники»: no word inside a voice turn."))
    #expect(lines.contains("- The slides video could not be made: disk full."))
    #expect(!text.contains("Dabber recorded no problems."))
}

@Test func aMicThatDeliveredOnlyZerosIsAProblem() {
    let m = manifest("", [
        source(.computer, "computer audio", channels: 2),
        source(.mic, "mic - MacBook Air Microphone", channels: 1),
    ])
    var r = report(m, seconds: 600)
    r.zeroMics = ["mic - MacBook Air Microphone"]
    let files: Set<String> = ["computer audio.m4a", "mic - MacBook Air Microphone.m4a", "mix.m4a", "session.json"]
    let lines = Guide.text(m, r, files: files, timeZone: utc).components(separatedBy: "\n")
    #expect(lines.contains(
        "- `mic - MacBook Air Microphone.m4a` is digital silence from start to end: macOS delivered audio for it, but "
            + "every sample was zero. The voice of the person who recorded is missing from this track and from «Я». "
            + "One cause seen on a Mac: the Voice Isolation mic mode that macOS applied to Dabber's input."))
}

@Test func aMicOnlySessionHasNoMacAudioLabelsAndNoEchoLine() {
    let m = manifest("Заметки", [source(.mic, "mic - A", channels: 1)])
    let r = report(m, seconds: 90, transcriptError: "mic - A: timeout", subtitlesError: "-11800")
    let files: Set<String> = ["mic - A.m4a", "mix.m4a", "mix.mp4", "transcript.txt", "transcript.srt", "session.json"]
    let text = Guide.text(m, r, files: files, timeZone: utc)
    let lines = text.components(separatedBy: "\n")

    #expect(text.contains("- «Я»: the microphone"))
    #expect(!text.contains("Собеседник"))
    #expect(!text.contains("echo"))
    #expect(!text.contains("marks.txt"))
    #expect(!text.contains("A mark line"))
    #expect(lines.contains("- `\(m.name).mp4`: the mix with the screen as slides."))
    #expect(lines.contains("- Part of the transcript is missing, because some tracks failed: mic - A: timeout."))
    #expect(lines.contains("- The slides video has no subtitles: -11800."))
}

@Test func echoCancellationIsNamedOnlyWhenAnEchoWasFoundAndWithoutNestedParentheses() {
    let m = manifest("Call", [source(.computer, "computer audio", channels: 2), source(.mic, "mic - AirPods", channels: 1)])
    let files: Set<String> = ["computer audio.m4a", "mic - AirPods.m4a", "mix.m4a", "transcript.txt", "session.json"]
    func text(_ r: FinalizeReport) -> String { Guide.text(m, r, files: files, timeZone: utc) }
    let noEcho = text(report(m, seconds: 60, cleanedMics: ["mic - AirPods"], micCleaner: "LocalVQE"))
    #expect(!noEcho.contains("echo cancellation"))
    #expect(noEcho.contains("- Microphone words that repeat Mac audio are dropped"))
    let fallback = text(report(
        m, seconds: 60, cleanedMics: ["mic - AirPods"], micCleaner: "MicCleaner (LocalVQE: not loaded yet)",
        echoDelayMillis: ["mic - AirPods": 90]))
    #expect(fallback.contains("by echo cancellation (MicCleaner), and microphone words"))
}
