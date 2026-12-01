# Echo Cancellation (WebRTC AEC3 in the finalize) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

Reviewed as a Claude Doc: https://claude.ai/artifact/GVBEkDVFbLKwTcfMxaoXP7

**Goal:** Finalizer removes the Mac audio from every microphone track with WebRTC AEC3 before encoding, per the approved
spec `docs/superpowers/specs/2026-10-22-dabber-echo-cancellation-design.md`.

**Architecture:** The webrtc-audio-processing 2.1 and abseil sources live in the target CWebRTCAEC behind a C interface
of three functions. The Swift class EchoCanceller in DabberCore cuts the sound into 10 ms blocks. The chunk loop in
`Finalizer.run` sends every mic chunk through it.

**Tech Stack:** Swift 6, SwiftPM, C++17, WebRTC audio processing, abseil-cpp, Swift Testing.

**Rules for the executor.** No sound through the speakers: every test uses synthetic signals in files. Run tests
narrowly, `nice -n 15 scripts/test.sh --filter …`, with no repeated runs of the whole suite. Commit to main, one-line
messages, no trailers; push nothing.

## Files

| File | Action | Responsibility |
| --- | --- | --- |
| scripts/vendor-webrtc.sh | create | Developer tool: copies into vendor/ exactly the sources meson builds for arm64 macOS, and every header |
| Sources/CWebRTCAEC/vendor/webrtc/, Sources/CWebRTCAEC/vendor/abseil/ | create with the script | Vendored sources and license files, never edited by hand |
| Sources/CWebRTCAEC/NOTICE | create | Where the sources come from, commits and licenses |
| Sources/CWebRTCAEC/include/dabber_aec.h | create | C interface: create, process, destroy |
| Sources/CWebRTCAEC/dabber_aec.cpp | create | The interface over webrtc::AudioProcessing |
| Package.swift | modify | Target CWebRTCAEC, DabberCore depends on it |
| Sources/DabberCore/Finalize/EchoCanceller.swift | create | Swift wrapper: reference downmix, blocks of 480 frames |
| Tests/DabberCoreTests/EchoCancellerTests.swift | create | Three tests of the class |
| Sources/DabberCore/Finalize/Finalizer.swift | modify | Field kind in Track, EchoCanceller call in the chunk loop |
| Tests/DabberCoreTests/FinalizerTests.swift | modify | Sine frequency in makeSession, two new tests |
| README.md, README.ru.md | modify | Echo cancellation in the feature list |

## Task 1. Vendor WebRTC and abseil, build CWebRTCAEC

Result: `swift build --target CWebRTCAEC` passes and the first build time is in the commit. This is the riskiest step.
If the build fails for reasons not listed in step 6, stop and ask about the fallback from the spec.

- [ ] **Step 1. The vendoring script.** Create `scripts/vendor-webrtc.sh` and make it executable (`chmod +x`). The
  script only sets up the meson build for `compile_commands.json` and compiles nothing.

```bash
#!/bin/bash
# Copies the WebRTC audio processing sources that meson builds for arm64 macOS, plus every header, into
# Sources/CWebRTCAEC/vendor. A developer tool: it needs git, uv (for meson) and ninja; building Dabber needs none.
set -euo pipefail
cd "$(dirname "$0")/.."
COMMIT=d0569cfa50c1858ee279d77b3fc8870be6902441
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
git clone -q https://gitlab.freedesktop.org/pulseaudio/webrtc-audio-processing.git "$work/src"
git -C "$work/src" checkout -q "$COMMIT"
(cd "$work/src" && uvx --from meson==1.12.1 meson setup build -Ddefault_library=static --buildtype=release >/dev/null)
out=Sources/CWebRTCAEC/vendor
rm -rf "$out"
/usr/bin/python3 - "$work/src" "$out" <<'EOF'
import json, os, shutil, sys
src, out = sys.argv[1], sys.argv[2]
absl = next(d for d in sorted(os.listdir(f"{src}/subprojects"))
            if d.startswith("abseil-cpp-") and os.path.isdir(f"{src}/subprojects/{d}"))
roots = {"webrtc": f"{src}/webrtc", "abseil": f"{src}/subprojects/{absl}"}

def copy(root, rel):
    dst = os.path.join(out, root, rel)
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    shutil.copy2(os.path.join(roots[root], rel), dst)

compiled = 0
for c in json.load(open(f"{src}/build/compile_commands.json")):
    f = os.path.normpath(os.path.join(c["directory"], c["file"]))
    for root, base in roots.items():
        if f.startswith(base + "/"):
            copy(root, os.path.relpath(f, base))
            compiled += 1
for root, base in roots.items():
    for d, _, files in os.walk(base):
        for name in files:
            if name.endswith((".h", ".inc")):
                copy(root, os.path.relpath(os.path.join(d, name), base))
for rel in ("LICENSE", "PATENTS"):
    copy("webrtc", rel)
copy("abseil", "LICENSE")
print(f"copied {compiled} sources from webrtc and {absl}")
EOF
```

- [ ] **Step 2. Run the script.**

```bash
nice -n 15 scripts/vendor-webrtc.sh
```

Expected: `copied 401 sources from webrtc and abseil-cpp-20240722.0`. That is how many files meson built in the
spike: 356 `.cc` and 45 `.c`. The script does not copy the example in `examples/`: it lies outside both roots.

- [ ] **Step 3. The C interface.** Create `Sources/CWebRTCAEC/include/dabber_aec.h`:

```c
#ifndef DABBER_AEC_H
#define DABBER_AEC_H

#ifdef __cplusplus
extern "C" {
#endif

/// WebRTC AEC3 at 48 kHz mono with the high-pass filter on. Noise suppression and gain control stay off.
typedef struct DabberAEC DabberAEC;

enum { DABBER_AEC_BLOCK_FRAMES = 480 };

DabberAEC *dabber_aec_create(void);
/// One 10 ms block: `reference` is what the speakers played, `mic` is cleaned in place.
void dabber_aec_process(DabberAEC *aec, const float *reference, float *mic);
void dabber_aec_destroy(DabberAEC *aec);

#ifdef __cplusplus
}
#endif

#endif
```

And `Sources/CWebRTCAEC/dabber_aec.cpp`:

```cpp
#include "dabber_aec.h"

#include "api/scoped_refptr.h"
#include "modules/audio_processing/include/audio_processing.h"

struct DabberAEC {
  rtc::scoped_refptr<webrtc::AudioProcessing> apm;
};

DabberAEC *dabber_aec_create(void) {
  auto apm = webrtc::AudioProcessingBuilder().Create();
  webrtc::AudioProcessing::Config config;
  config.echo_canceller.enabled = true;
  config.high_pass_filter.enabled = true;
  apm->ApplyConfig(config);
  return new DabberAEC{apm};
}

void dabber_aec_process(DabberAEC *aec, const float *reference, float *mic) {
  const webrtc::StreamConfig mono(48000, 1);
  float played[DABBER_AEC_BLOCK_FRAMES];
  float *played_out = played;
  aec->apm->ProcessReverseStream(&reference, mono, mono, &played_out);
  aec->apm->set_stream_delay_ms(0);
  aec->apm->ProcessStream(&mic, mono, mono, &mic);
}

void dabber_aec_destroy(DabberAEC *aec) { delete aec; }
```

- [ ] **Step 4. NOTICE.** Create `Sources/CWebRTCAEC/NOTICE`:

```text
vendor/webrtc is webrtc-audio-processing by PulseAudio, a standalone build of the WebRTC audio processing module,
licensed under BSD-3-Clause with the WebRTC patent grant (see vendor/webrtc/LICENSE and vendor/webrtc/PATENTS).
Upstream: https://gitlab.freedesktop.org/pulseaudio/webrtc-audio-processing
Version 2.1, commit d0569cfa50c1858ee279d77b3fc8870be6902441.

vendor/abseil is Abseil C++ 20240722.0, licensed under Apache-2.0 (see vendor/abseil/LICENSE).
Upstream: https://github.com/abseil/abseil-cpp

Only the sources meson builds for arm64 macOS and the headers are copied, unchanged. scripts/vendor-webrtc.sh
repeats the copy.
```

- [ ] **Step 5. The target in Package.swift.** Add the target and the DabberCore dependency, and the language standards
  at the end of `Package(...)`. The whole file:

```swift
// swift-tools-version:6.0
import PackageDescription

let webrtcDefines: [(String, String?)] = [
    ("WEBRTC_MAC", nil), ("WEBRTC_POSIX", nil), ("WEBRTC_ARCH_ARM64", nil), ("WEBRTC_LIBRARY_IMPL", nil),
    ("WEBRTC_APM_DEBUG_DUMP", "0"),
]

let package = Package(
    name: "Dabber",
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(url: "https://github.com/FluidInference/FluidAudio.git", exact: "0.17.5"),
    ],
    targets: [
        .target(
            name: "CWebRTCAEC",
            exclude: ["NOTICE", "vendor/webrtc/LICENSE", "vendor/webrtc/PATENTS", "vendor/abseil/LICENSE"],
            cSettings: [.headerSearchPath("vendor/webrtc"), .headerSearchPath("vendor/abseil"),
                        .define("NDEBUG", .when(configuration: .release))]
                + webrtcDefines.map { .define($0.0, to: $0.1) },
            cxxSettings: [.headerSearchPath("vendor/webrtc"), .headerSearchPath("vendor/abseil"),
                          .define("NDEBUG", .when(configuration: .release))]
                + webrtcDefines.map { .define($0.0, to: $0.1) }),
        .target(name: "DabberCore", dependencies: ["CWebRTCAEC"]),
        .target(name: "DabberSpeech", dependencies: ["DabberCore", .product(name: "FluidAudio", package: "FluidAudio")]),
        .executableTarget(name: "Dabber", dependencies: ["DabberCore", "DabberSpeech"]),
        .testTarget(name: "DabberCoreTests", dependencies: ["DabberCore"]),
        .testTarget(name: "DabberSpeechTests", dependencies: ["DabberSpeech"]),
    ],
    cLanguageStandard: .c11,
    cxxLanguageStandard: .cxx17
)
```

- [ ] **Step 6. Build and time it.**

```bash
/usr/bin/time -p nice -n 15 swift build --target CWebRTCAEC 2>&1 | tail -20
```

Expected: `Build of target: 'CWebRTCAEC' complete` and a `real …` line with the time. SwiftPM warnings about unhandled
`.inc` files are fine: those files are only included by others. Known errors and what to do:

| Error | Cause | Action |
| --- | --- | --- |
| no `__crc32…` or `vmull_p64` functions in `absl/crc/…` | meson built 12 abseil files with `-march=armv8-a+crypto` | add `.unsafeFlags(["-march=armv8-a+crc+crypto"])` to cxxSettings; Dabber is the root package, so unsafeFlags are allowed |
| object files with the same name collide | abseil has namesakes: `escaping.cc`, `usage.cc`, `globals.cc`, `cpu_features.cc`, `commandlineflag.cc` | stop and ask: renaming breaks the "unchanged" rule |
| `'X.h' file not found` | a file expects an include path meson added for its folder | add `.headerSearchPath("vendor/webrtc/<folder>")` for that folder to both lists |

- [ ] **Step 7. Build the whole package.** `nice -n 15 swift build 2>&1 | tail -5`. Expected: `Build complete!`.

- [ ] **Step 8. Commit.** Put the time from step 6 in the message.

```bash
git add scripts/vendor-webrtc.sh Sources/CWebRTCAEC Package.swift
git commit -m "feat: vendor WebRTC audio processing 2.1 and abseil into the CWebRTCAEC target with a three-function C interface, first build <N> s"
```

## Task 2. The EchoCanceller class

Result: a Swift wrapper over the C interface and three green tests. The thresholds keep a margin from the spike. On
noise delayed by 10 ms and 3 times quieter AEC3 removed 16.1 dB, so the threshold is 12 dB. Noise without a reference
changed by 0.29 dB, so the threshold is 1 dB.

- [ ] **Step 1. Tests.** Create `Tests/DabberCoreTests/EchoCancellerTests.swift`:

```swift
import Foundation
import Testing
@testable import DabberCore

/// Uniform noise from a fixed seed, so every run sees the same signal.
private func noise(frames: Int, amplitude: Float, seed: UInt64) -> [Float] {
    var x = seed
    return (0..<frames).map { _ in
        x = x &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return amplitude * (Float(x >> 40) / Float(1 << 24) * 2 - 1)
    }
}

private func db(_ x: ArraySlice<Float>) -> Float {
    10 * log10(x.reduce(0) { $0 + $1 * $1 } / Float(x.count) + 1e-12)
}

@Suite struct EchoCancellerTests {
    @Test func theSpeakersHeardByTheMicAreRemoved() {
        let rate = 48_000
        let played = noise(frames: 10 * rate, amplitude: 0.3, seed: 1)
        // The mic hears the speakers 10 ms late and 3 times quieter.
        var mic = [Float](repeating: 0, count: 480) + played.dropLast(480).map { $0 / 3 }
        let before = db(mic[(5 * rate)...])
        EchoCanceller().process(&mic, reference: played, referenceChannels: 1)
        #expect(before - db(mic[(5 * rate)...]) > 12)
    }

    @Test func aVoiceWithoutEchoPasses() {
        let voice = noise(frames: 3 * 48_000, amplitude: 0.3, seed: 2)
        var mic = voice
        EchoCanceller().process(&mic, reference: [Float](repeating: 0, count: voice.count), referenceChannels: 1)
        #expect(abs(db(mic[48_000...]) - db(voice[48_000...])) < 1)
    }

    @Test func aPartialBlockKeepsItsLengthAndAStereoReferenceIsAccepted() {
        var mic = noise(frames: 1_000, amplitude: 0.3, seed: 3)
        EchoCanceller().process(&mic, reference: [Float](repeating: 0, count: 2_000), referenceChannels: 2)
        #expect(mic.count == 1_000)
    }
}
```

- [ ] **Step 2. Make sure the tests fail.**

```bash
nice -n 15 scripts/test.sh --filter EchoCancellerTests 2>&1 | tail -5
```

Expected: a compile error `cannot find 'EchoCanceller' in scope`.

- [ ] **Step 3. Implementation.** Create `Sources/DabberCore/Finalize/EchoCanceller.swift`:

```swift
import CWebRTCAEC

/// WebRTC AEC3 over one microphone track: it subtracts what the speakers played (Mac audio) from the mic.
/// The adaptive filter carries over between calls, so one instance serves one track for the whole finalize.
final class EchoCanceller {
    static let blockFrames = Int(DABBER_AEC_BLOCK_FRAMES)
    private let aec: OpaquePointer

    init() { aec = dabber_aec_create() }
    deinit { dabber_aec_destroy(aec) }

    /// `mic` is mono. `reference` holds the same frames with `referenceChannels` interleaved channels and is
    /// downmixed to mono. A last partial block is padded with silence, so only the last call may pass one.
    func process(_ mic: inout [Float], reference: [Float], referenceChannels: Int) {
        let n = Self.blockFrames
        var played = [Float](repeating: 0, count: n)
        var block = [Float](repeating: 0, count: n)
        var start = 0
        while start < mic.count {
            let count = min(n, mic.count - start)
            for i in 0..<n {
                var sum: Float = 0
                if i < count {
                    for c in 0..<referenceChannels { sum += reference[(start + i) * referenceChannels + c] }
                }
                played[i] = sum / Float(referenceChannels)
                block[i] = i < count ? mic[start + i] : 0
            }
            dabber_aec_process(aec, played, &block)
            mic.replaceSubrange(start..<start + count, with: block[0..<count])
            start += count
        }
    }
}
```

- [ ] **Step 4. Run the tests.** The command from step 2. Expected: `Suite EchoCancellerTests passed`, 3 tests. If the
  first test gives less than 12 dB, do not lower the threshold: report the number, it means the setup differs from the
  spike.

- [ ] **Step 5. Commit.**

```bash
git add Sources/DabberCore/Finalize/EchoCanceller.swift Tests/DabberCoreTests/EchoCancellerTests.swift
git commit -m "feat: EchoCanceller runs WebRTC AEC3 over a mic track in 10 ms blocks with a downmixed Mac audio reference"
```

## Task 3. AEC3 in Finalizer.run

Result: every mic chunk goes through its own EchoCanceller when the session has a non-empty Mac audio track. The
transcript is not touched: it reads the already cleaned m4a.

Before starting. The test session `makeSession()` in FinalizerTests.swift writes the same 440 Hz sine into the mic
and into Mac audio. In the spike AEC3 brought such a mic down to 0.001, and
`finalizerRendersTracksMixAndReportThenDeletesCAFs` would fail on `> 0.2`. A 660 Hz sine in the mic against 440 Hz in
the reference passed almost unchanged: 0.341 for an input of 0.354. The other sessions with a mic write silence into
Mac audio, and silence in the reference changes the mic by 0.4 dB.

- [ ] **Step 1. The frequency in the test session.** In `Tests/DabberCoreTests/FinalizerTests.swift` replace the
  helper `sine`:

```swift
private func sine(frames: Int, channels: Int, amplitude: Float = 0.5, hz: Double = 440) -> [Float] {
    (0..<(frames * channels)).map { i in amplitude * Float(sin(Double(i / channels) / 48_000 * 2 * .pi * hz)) }
}
```

And the two mic lines in `makeSession()`:

```swift
    // 660 Hz against 440 Hz in Mac audio: echo cancellation must not take the mic for an echo.
    try writeCAF(dir.appendingPathComponent("mic - A.seg000.caf"), samples: sine(frames: 48_000, channels: 1, hz: 660), channels: 1)
    try writeCAF(dir.appendingPathComponent("mic - A.seg001.caf"), samples: sine(frames: 24_000, channels: 1, hz: 660), channels: 1)
```

- [ ] **Step 2. Tests.** Append to FinalizerTests.swift. The helpers `writeCAF` and `rms` are file-private there, so the
  tests live in the same file.

```swift
extension FinalizerTests {
    /// 4 s of noise in Mac audio; the mic hears the same noise 3 times quieter, so its RMS is 0.3 / √3 / 3.
    private static let echoRMS: Float = 0.3 / 3.squareRoot() / 3

    private func echoSession(withMacAudio: Bool) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("fin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let s: UInt64 = 10_000_000_000
        let frames = 192_000
        var x: UInt64 = 7
        let played: [Float] = (0..<frames).map { _ in
            x = x &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return 0.3 * (Float(x >> 40) / Float(1 << 24) * 2 - 1)
        }
        var m = SessionManifest(appVersion: "t", startedAt: Date(), sessionStartNanos: s)
        m.sources = [
            SourceManifest(kind: .mic, uid: "bi", name: "Built-in", file: "mic - Built-in.m4a", channels: 1, segments: [
                SegmentRecord(file: "mic - Built-in.seg000.caf", startNanos: s, frames: frames, endNanos: s + 4_000_000_000, sourceRate: 48_000, sourceChannels: 1, reason: "start"),
            ], restarts: [], overruns: 0),
        ]
        if withMacAudio {
            m.sources.append(SourceManifest(kind: .computer, uid: nil, name: "Computer audio", file: "computer audio.m4a", channels: 2, segments: [
                SegmentRecord(file: "computer audio.seg000.caf", startNanos: s, frames: frames, endNanos: s + 4_000_000_000, sourceRate: 48_000, sourceChannels: 2, reason: "start"),
            ], restarts: [], overruns: 0))
            try writeCAF(dir.appendingPathComponent("computer audio.seg000.caf"), samples: played.flatMap { [$0, $0] }, channels: 2)
        }
        try m.save(to: dir)
        try writeCAF(dir.appendingPathComponent("mic - Built-in.seg000.caf"), samples: played.map { $0 / 3 }, channels: 1)
        return dir
    }

    @Test func theMacAudioHeardByTheMicIsRemovedFromItsTrack() throws {
        let dir = try echoSession(withMacAudio: true)
        try Finalizer.run(dir)
        let mic = try rms(dir.appendingPathComponent("mic - Built-in.m4a"), from: 144_000, frames: 48_000)
        #expect(mic < Self.echoRMS / 4)
    }

    @Test func aMicWithoutMacAudioIsLeftAsItIs() throws {
        let dir = try echoSession(withMacAudio: false)
        try Finalizer.run(dir)
        let mic = try rms(dir.appendingPathComponent("mic - Built-in.m4a"), from: 144_000, frames: 48_000)
        // AAC at 96 kbit/s cuts the top of white noise: about 1.3 dB of it is gone without any echo cancellation.
        // (The plan said 1 dB; the implementation measured 1.33 dB from AAC alone and uses 2 dB.)
        #expect(abs(20 * log10(mic / Self.echoRMS)) < 2)
    }
}
```

- [ ] **Step 3. Make sure the first test fails.**

```bash
nice -n 15 scripts/test.sh --filter "theMacAudioHeardByTheMicIsRemovedFromItsTrack|aMicWithoutMacAudioIsLeftAsItIs" 2>&1 | tail -8
```

Expected: `theMacAudioHeardByTheMicIsRemovedFromItsTrack` fails (level about 0.058); `aMicWithoutMacAudioIsLeftAsItIs`
already passes, it guards the case without a reference.

- [ ] **Step 4. Field kind in Track.** In `Sources/DabberCore/Finalize/Finalizer.swift`:

```swift
    private struct Track {
        let base: String
        let kind: SourceKind
        let channels: Int
        let backup: Bool
        let speaker: String
        let reader: TimelineReader
        let plans: [FinalizePlan]
    }
```

And where the track is created:

```swift
            tracks.append(Track(
                base: source.trackBase, kind: source.kind, channels: source.channels, backup: source.backup == true,
                speaker: source.kind == .mic ? Transcript.me : Transcript.others,
                reader: TimelineReader(placements: placements, sources: sources, channels: source.channels),
                plans: plans))
```

- [ ] **Step 5. The call in the loop.** Replace the start of the chunk loop:

```swift
        let mix = try AACWriter(url: dir.appendingPathComponent(mixFile), channels: 2)
        // Every mic hears the speakers too: with Mac audio recorded, AEC3 subtracts it from each mic before encoding,
        // so the mic tracks, the mix and the transcript all get the clean sound.
        let reference = tracks.firstIndex { $0.kind == .computer && !$0.reader.placements.isEmpty }
        let cancellers = tracks.map { track in
            reference != nil && track.kind == .mic && !track.reader.placements.isEmpty ? EchoCanceller() : nil
        }
        var start = 0
        while start < total {
            let range = start..<min(start + chunkFrames, total)
            var pcms = try tracks.map { try $0.reader.read(range) }
            if let reference {
                for i in tracks.indices {
                    cancellers[i]?.process(&pcms[i], reference: pcms[reference], referenceChannels: tracks[reference].channels)
                }
            }
            let contributing = zip(tracks, pcms).filter { !$0.0.reader.placements.isEmpty }
```

The rest of the loop stays. `chunkFrames` = 48 000 divides by 480, so a partial block only happens in the last chunk.
TimelineReader.read always returns `range.count` frames with silence in the gaps, so the mic and reference chunks have
the same length.

- [ ] **Step 6. The new tests.** The command from step 3. Expected: both pass.

- [ ] **Step 7. The finalize tests as a whole.** One run of the suites that call Finalizer:

```bash
nice -n 15 scripts/test.sh --filter "FinalizerTests|RecoveryIntegrityTests|EchoCancellerTests" 2>&1 | tail -8
```

Expected: all pass. If an old test fails on a mic level, first check whether it writes the same signal into the mic as
into Mac audio. If it does, give the mic `hz: 660` as in step 1. Do not loosen the thresholds of old tests.

- [ ] **Step 8. Commit.**

```bash
git add Sources/DabberCore/Finalize/Finalizer.swift Tests/DabberCoreTests/FinalizerTests.swift
git commit -m "feat: the finalize removes Mac audio from every mic track with AEC3 before encoding, so the mic tracks, the mix and the transcript lose the speaker echo"
```

## Task 4. README and README.ru

- [ ] **Step 1. README.md.** Right after the **Transcript** item of the feature list insert:

```markdown
- **Echo cancellation**: when a call plays through the Mac's speakers, the microphone hears it too. After Stop,
  Dabber removes the Mac audio from every microphone track, so the other side is not recorded twice. This needs
  Mac audio to be recorded. A word said at the same moment as the other side may be lost.
```

- [ ] **Step 2. README.ru.md.** Right after the **Расшифровка** item:

```markdown
- **Подавление эха**: если созвон идёт через динамики Mac, микрофон тоже его слышит. После Stop Dabber вычитает
  звук Mac из каждой дорожки микрофона, поэтому собеседник не записывается дважды. Для этого нужно
  записывать звук Mac. Слово, сказанное одновременно с собеседником, может пропасть.
```

- [ ] **Step 3. Commit.**

```bash
git add README.md README.ru.md
git commit -m "docs: README and README.ru describe echo cancellation of the mic tracks"
```

## Task 5. A check on a live call

Result: the number of echo words in the mic track of a real call. A person makes the recording; the executor plays
no sound.

- [ ] **Step 1. Install the build from main.** Ask first: the script quits the running Dabber and replaces
  /Applications/Dabber.app.

```bash
scripts/install-app.sh
```

- [ ] **Step 2. The recording (a person).** A call of at least 10 minutes through the laptop speakers, built-in mic,
  Mac audio on. After Stop, wait for the finalize and tell the recording folder.

- [ ] **Step 3. Transcribe both tracks without the text filter.** transcript.txt does not fit the check: withoutEcho
  has already hidden the remaining echo there. `D` is the folder from step 2, `S` is the session scratchpad.

```bash
nice -n 15 scripts/build-app.sh >/dev/null
for f in "computer audio" "mic - MacBook Air Microphone"; do
  nice -n 15 .build/release/Dabber --transcribe "$D/$f.m4a" | grep -v EXIT | cut -f2- > "$S/$f.txt"
done
```

- [ ] **Step 4. Count the echo words.** The same rule as in the spike: a mic line of 3 words or more is echo when 60%
  of its words are in Mac audio within 5 s.

```bash
/usr/bin/python3 - "$S/computer audio.txt" "$S/mic - MacBook Air Microphone.txt" <<'EOF'
import re, sys
def read(path):
    out = []
    for line in open(path):
        end, _, text = line.rstrip("\n").partition("\t")
        words = [re.sub(r"[^\w]", "", w.lower().replace("ё", "е")) for w in text.split()]
        out.append((int(end), [w for w in words if w]))
    return out
mac, mic = read(sys.argv[1]), read(sys.argv[2])
echo = own = 0
for end, words in mic:
    near = {w for e, ws in mac if abs(e - end) <= 5000 for w in ws}
    if len(words) >= 3 and sum(w in near for w in words) / len(words) >= 0.6:
        echo += len(words)
    else:
        own += len(words)
print(f"echo words {echo}, own words {own}, echo share {echo / max(echo + own, 1):.1%}")
EOF
```

Expected: the echo share is at most 5%. In the spike, 59 echo words were left after AEC3 out of about 2700 mic words.
Report the numbers to the person; they listen to the track in headphones themselves.

This task has no commit.

## Check against the spec

| Requirement | Task |
| --- | --- |
| AEC3 on every mic track, the backup one included | 3, step 5: the condition `kind == .mic` has no backup check |
| Only with a non-empty Mac audio track | 3, step 5 and the test `aMicWithoutMacAudioIsLeftAsItIs` |
| Clean sound in the mic file, the mix, the video and the transcript | 3, step 5: AEC3 changes `pcms` before the mix and the encoding; the video is built from the mix, the transcript reads the m4a |
| withoutEcho stays | no task touches it |
| 48 kHz, mono, high-pass on, noise suppression and gain control off, reference downmixed to mono | 1, step 3 (APM config); 2, step 3 (downmix) |
| No menu setting | the menu does not change |
| Recovery and headless `--record` | both go through Finalizer.run, no task of their own |
| Sources in the repository, NOTICE, fallback | 1 |
| The five tests of the spec | 2 (three) and 3 (two) |
| README and README.ru | 4 |
| A check on a live call | 5 |

Not checked in advance, may need a decision on the way:

- The SwiftPM build (Task 1). The meson build passed; SwiftPM was not tried.
- The test thresholds. In the spike AEC3 ran with the same config but on Gaussian noise and without AAC encoding. The
  tests use uniform noise, and the Finalizer test measures the level after AAC. If a threshold is not met, the executor
  reports the number and does not loosen it.
