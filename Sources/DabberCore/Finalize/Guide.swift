import Foundation

/// The README.md of a finished recording folder: what each file is, how to read the transcript, what it can get
/// wrong and what went wrong in this recording. It is written for an AI agent asked to analyse the folder and reads
/// as well for a person. Only facts of this recording go in, so no line names a file the folder does not have.
public enum Guide {
    public static let file = "README.md"
    /// Every track has gaps of a few hundred milliseconds (a source starts late, a restart takes 0.2 s); listed, they
    /// would bury the gaps that cost words.
    static let minGapFrames = Timeline.rate

    /// `files` is the folder's listing while the finalize runs: the mix is still `mix.m4a`, the video `mix.mp4`.
    static func text(
        _ manifest: SessionManifest, _ report: FinalizeReport, files: Set<String>, timeZone: TimeZone = .current
    ) -> String {
        let name = manifest.name
        let rendered = Set(report.driftMillis.keys)
        func hasSound(_ s: SourceManifest) -> Bool { s.segments.contains { rendered.contains($0.file) } }
        let mics = manifest.sources.filter { $0.kind == .mic && hasSound($0) }
        let macAudio = manifest.sources.contains { $0.kind == .computer && hasSound($0) }
        let backups = Set(manifest.sources.filter { $0.backup == true }.map(\.trackBase))
        let marks = manifest.marks
        let shots = marks.filter { $0.shot != nil }.count
        let transcript = files.contains(Transcript.textFile)
        let video = files.contains(Finalizer.videoFile)

        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = timeZone
        date.dateFormat = "yyyy-MM-dd 'at' HH:mm"
        var out = [
            "# \(name)",
            "",
            "Recorded by Dabber \(manifest.appVersion) on \(date.string(from: manifest.startedAt)), "
                + "\(duration(report.totalFrames)) long. Dabber wrote this file when it finished the recording. It tells "
                + "whoever analyses the recording, a person or an AI agent, what each file is and how far to trust it.",
            "",
            "## Files",
            "",
            "- `\(name).m4a`: the mix of all tracks below, stereo" + (marks.isEmpty ? "" : ", with a chapter at each mark") + ".",
        ]
        for source in manifest.sources {
            let base = "- `\(source.trackBase).m4a`: "
            switch (source.kind, source.backup == true) {
            case (.computer, _):
                out.append(base + "Mac audio, \(channels(source.channels)). In a call this is the other side.")
            case (.mic, false):
                out.append(base + "a microphone of the person who recorded, \(channels(source.channels)).")
            case (.mic, true):
                out.append(base + "the backup microphone, \(channels(source.channels)). It recorded only while a main "
                    + "microphone was lost, so most of it is silence.")
            }
        }
        if video {
            var parts = ["the screen as slides"]
            if !marks.isEmpty { parts.append("chapters") }
            if transcript && report.subtitlesError == nil { parts.append("Russian subtitles (off by default)") }
            out.append("- `\(name).mp4`: the mix with \(joined(parts)).")
        } else if files.contains(SessionManifest.framesDir) {
            out.append("- `\(SessionManifest.framesDir)/`: the screenshots taken for the slides video, as HEIC images, "
                + "kept because the video could not be made. Each is named by its time from the start in nanoseconds.")
        }
        if !marks.isEmpty {
            out.append("- `\(Chapters.textFile)`: \(count(marks.count, "mark")), one per line as `HH:MM:SS  title`.")
        }
        if shots > 0 {
            out.append("- `\(SessionManifest.screenshotsDir)/`: \(count(shots, "PNG file")), the screen at the moment of a "
                + "mark, named by its time: `00-12-34.png`.")
        }
        if transcript {
            out.append("- `\(Transcript.textFile)`: the text with times, speakers and marks. Start here.")
        }
        if files.contains(Transcript.srtFile) {
            out.append("- `\(Transcript.srtFile)`: the same lines as subtitles.")
        }
        out += [
            "- `\(SessionManifest.fileName)`: the technical record: sources, segments, restarts, and the `finalize` "
                + "report with gaps and errors.",
            "",
            "All times count from the start of the recording, so the same time in any of these files is the same moment "
                + "and the same point in every audio file.",
            "",
        ]

        if transcript {
            out += [
                "## How to read \(Transcript.textFile)",
                "",
                "A speech line is `[HH:MM:SS] Speaker: text`. A line is one stretch of speech of at most "
                    + "\(Transcript.maxChars) characters, so one sentence can run over several lines.",
                "",
                "Speakers:",
                "",
            ]
            if !mics.isEmpty {
                out.append("- «\(Transcript.me)»: the microphone, so mostly the person who recorded. In a room it also "
                    + "hears the people nearby.")
            }
            if macAudio {
                out += [
                    "- «\(Transcript.other) 1», «\(Transcript.other) 2» and so on: voices in Mac audio, numbered in the order "
                        + "they first speak. A second model split them by voice, so the split is a guess. A reply shorter "
                        + "than one second can carry the label of the voice before it. The numbers hold within this "
                        + "recording only.",
                    "- «\(Transcript.other)»: the only voice in Mac audio.",
                    "- «\(Transcript.others)»: everyone in Mac audio, when the split by voice did not run.",
                ]
            }
            out.append("")
            if !marks.isEmpty {
                var line = shots > 0
                    ? "A mark line is `— title — screenshots/00-12-34.png`: the person who recorded flagged that moment. "
                        + "Open the PNG: it shows their screen at that moment (a slide, a ticket, a dashboard) and belongs "
                        + "to the talk around it. A mark line without a path has no screenshot."
                    : "A mark line is `— title —`: the person who recorded flagged that moment."
                line += " A mark the person did not name reads `Mark N`."
                if !backups.isEmpty {
                    line += " A mark like `AirPods → MacBook Air Microphone (backup)` was set by Dabber when it switched "
                        + "to or from the backup microphone."
                }
                out += [line, ""]
            }
            out += [
                "## What the transcript can get wrong",
                "",
                "- Speech is recognised on the Mac by the Parakeet model. English terms, product names and people's names "
                    + "inside Russian speech are often misheard or spelled in Cyrillic. Check a term against the audio at "
                    + "its time before you rely on it.",
                "- Lines the model was unsure of are dropped, so a short quiet reply can be missing.",
            ]
            if macAudio && mics.contains(where: { $0.channels == 1 }) {
                // Cleaning without a found echo delay only removed noise: headphones, nothing came back to the mic.
                let echo = report.cleanedMics?.isEmpty == false && report.echoDelayMillis?.isEmpty == false
                // "MicCleaner (LocalVQE: not loaded yet)" reads as just "MicCleaner" inside the parentheses below.
                let cleaner = report.micCleaner.map { String($0.prefix { $0 != " " }) } ?? "LocalVQE"
                out.append("- "
                    + (echo
                        ? "Mac audio was removed from the microphone by echo cancellation (\(cleaner)), "
                            + "and microphone words"
                        : "Microphone words")
                    + " that repeat Mac audio are dropped from «\(Transcript.me)». When the person who recorded spoke over "
                    + "the other side, some of their words can be missing.")
            }
            out.append("")
        } else {
            let reason = report.transcriptError.map { "transcription failed: \($0)" }
                ?? (report.totalFrames < Timeline.rate
                    ? "the recording is shorter than one second"
                    : "Transcribe was off, or no speech was recognised")
            out += ["## No transcript", "", "There is no transcript: \(reason).", ""]
        }

        var problems: [String] = []
        for source in manifest.sources where !hasSound(source) && source.backup != true {
            problems.append("`\(source.trackBase).m4a` has no sound at all: the device delivered none.")
        }
        for track in report.zeroMics ?? [] {
            problems.append("`\(track).m4a` is digital silence from start to end: macOS delivered audio for it, but "
                + "every sample was zero. The voice of the person who recorded is missing from this track and from "
                + "«\(Transcript.me)». One cause seen on a Mac: the Voice Isolation mic mode that macOS applied to "
                + "Dabber's input.")
        }
        for gap in report.gaps where gap.frames >= minGapFrames && !backups.contains(gap.track) {
            problems.append("`\(gap.track).m4a` is silent from \(clock(gap.atFrame)) for \(duration(gap.frames)): the "
                + "source delivered no sound.")
        }
        if let unreadable = report.unreadable {
            problems.append("Dabber could not read these raw segments, so their sound is missing from the tracks; they "
                + "are kept in the folder: \(unreadable.map { "`\($0)`" }.joined(separator: ", ")).")
        }
        if transcript, let error = report.transcriptError {
            problems.append("Part of the transcript is missing, because some tracks failed: \(error).")
        }
        if let error = report.voicesError {
            problems.append("Mac audio was not split by voice, so its lines say «\(Transcript.others)»: \(error).")
        }
        if let error = report.slidesError { problems.append("The slides video could not be made: \(error).") }
        if let error = report.subtitlesError { problems.append("The slides video has no subtitles: \(error).") }
        out += ["## Problems in this recording", ""]
        out += problems.isEmpty ? ["Dabber recorded no problems."] : problems.map { "- " + $0 }
        return out.joined(separator: "\n") + "\n"
    }

    private static func clock(_ frames: Int) -> String {
        let s = frames / Timeline.rate
        return String(format: "%02d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
    }

    private static func duration(_ frames: Int) -> String {
        let s = frames / Timeline.rate
        return String(format: "%d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
    }

    private static func channels(_ n: Int) -> String { n == 1 ? "mono" : n == 2 ? "stereo" : "\(n) channels" }

    private static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }

    private static func joined(_ items: [String]) -> String {
        items.count < 2 ? items.joined() : items.dropLast().joined(separator: ", ") + " and " + items.last!
    }
}
