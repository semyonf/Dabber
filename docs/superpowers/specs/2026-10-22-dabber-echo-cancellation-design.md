# Dabber: echo cancellation with AEC3

Date: 2026-10-22. Status: approved. Reviewed as a Claude Doc:
https://claude.ai/artifact/VVdDogbJTSNtPqcbEHEvrt

Dabber removes the sound of the speakers from every microphone track after Stop, during the finalize.

## Problem

When a call plays through the laptop speakers, the built-in microphone records the other side a second time. The
echo is heard in the mic track and in the mix. Only the transcript loses it, through the text filter `withoutEcho`
(`Sources/DabberCore/Transcribe/Echo.swift`).

Google Meet and Zoom solve this with acoustic echo cancellation (AEC). The canceller gets a reference, the sound the
speakers played, and subtracts its reflection from the microphone. Dabber already records that reference: the
"computer audio" track, on the same timeline as the microphones.

## What the spike showed

On a 40-minute call through the speakers, AEC3 removed 97% of the echo words and kept 89% of the user's own words.
The lost words are mostly replies said over the other side, such as «да да да это фасад да». These losses are
accepted.

The spike ran offline on finished recordings from the Dabber folder, with no sound played. The reference was
`computer audio.m4a`. Words came from Parakeet through `Dabber --transcribe`. A mic word counted as echo when the
Mac audio track had it within 5 s.

| Recording | Microphone | Echo before → after | User's words after AEC3 |
| --- | --- | --- | --- |
| 2026-09-28 15-05 дела, 40 min | built-in, speakers | −36.1 → −62.1 dB; echo words 1916 → 59 | 2612 of 2930 (89%) |
| 2026-10-04 23-23 and 23-48, tests | built-in, audiobook from the speakers | median per second −30.6 and −47.3 dB | not counted |
| 2026-10-05 group call | AirPods, no echo | — | 256 of 285 in the same order (90%), mostly «угу» and "Mm-hmm" lost |

While the Mac is silent, AEC3 barely changes the voice: the level drops by 0.3–0.9 dB. Part of the word difference
is recognition noise («Всем» → "Bien"); its size was not measured separately.

Two variants were dropped:

- The linear AEC3 output, without the suppressor, keeps every word but removes only 10 dB of echo. The echo stays
  clear enough to be transcribed.
- A gentler suppressor tuning (dominant nearend detection) changes almost nothing: in a synthetic double talk the
  same 9 s of speech were lost.

The build from source and LiveKit's Python wrapper gave the same numbers: echo lower by 26.4 and 24.5 dB, median.

## Decision

Finalizer runs every microphone track through WebRTC AEC3 before encoding it to AAC. The reference is the Mac audio
track of the same session.

- **Every microphone.** AEC3 runs on every mic track, the backup one included. Dabber does not record where the
  sound went, and on AirPods without echo AEC3 keeps the meaning. Echo also happens with an external USB mic next to
  the speakers.
- **Only with recorded Mac audio.** If the session has no Mac audio track, or it is empty, the mic goes through
  unchanged.
- **One clean sound for everything.** The cleaned sound becomes the `mic - …m4a` file, the mix, the slides video and
  the transcript. The raw microphone is not kept.
- **The text filter stays.** `withoutEcho` keeps running on top of the clean sound. It removes the rare echo words
  AEC3 lets through: 59 of 1916 in the spike.
- **Default AEC3 settings.** 48 kHz, mono, high-pass filter on. Noise suppression and gain control off. The reference
  is the stereo Mac audio downmixed to mono, as in the spike.
- **No menu setting.** Echo cancellation is always on.

## Where in the code

The change touches one loop in Finalizer and adds two modules. Recording, the virtual mic and speech recognition do
not change.

1. **Target CWebRTCAEC (C++).** Vendored WebRTC audio processing sources and the part of abseil they need. It exposes
   only a C interface of three functions: create, process 10 ms (480 frames), destroy. The process function first
   gives the reference to `ProcessReverseStream`, then the mic to `ProcessStream`, as in the spike.
2. **Class EchoCanceller in DabberCore/Finalize.** A Swift wrapper over the C interface. It downmixes the stereo
   reference to mono, cuts a chunk into blocks of 480 frames and pads the last partial block with silence. One
   instance lives for the whole finalize of one track, because AEC3 keeps the filter state.
3. **The chunk loop in `Finalizer.run`.** After `tracks.map { try $0.reader.read(range) }` (line 67) every mic chunk
   goes through its EchoCanceller with the Mac audio chunk of the same frame range. The rest stays as it is: encoding
   the tracks and the mix. TimelineReader already places both tracks on one timeline with silence in the gaps, so no
   alignment is needed.
4. **The transcript needs no code change.** Recognition reads the encoded `mic - …m4a` (`speech(url)` in
   `transcribe`), so the clean sound gets there on its own.

Recovery after a crash and headless `--record` go through the same `Finalizer.run` and get AEC3 automatically. In the
spike, 40 minutes of audio, decoding the m4a included, took 16 s. AEC3 alone was not timed.

## Build and licenses

The sources live in the repository and build with a plain `swift build` together with the app. The BlackHole sources
are kept in the repository the same way. Installation needs nothing new: the Command Line Tools are enough.

- **Source.** [webrtc-audio-processing](https://gitlab.freedesktop.org/pulseaudio/webrtc-audio-processing) 2.1,
  commit d0569cf (10 November 2025). It is the separately buildable part of WebRTC maintained by PulseAudio. It pulls
  abseil-cpp 20240722.0.
- **Checked in the spike.** The meson build passed on this Mac with Apple clang 21 without patches: 245 WebRTC object
  files and 156 abseil ones. Code outside the library needs the defines `WEBRTC_MAC`, `WEBRTC_POSIX`,
  `WEBRTC_APM_DEBUG_DUMP=0`.
- **SwiftPM build (checked during implementation).** The same files build as a SwiftPM C++ target; a clean build of
  the target takes 21 s. The file list is taken from the meson build for arm64; nothing else is copied. One abseil
  file, `chi_square.cc`, is excluded: it is test support that needs a file meson does not build.
- **Licenses.** WebRTC is BSD-3-Clause, abseil is Apache-2.0. Both allow including the code in the repository with
  their license files kept. A NOTICE next to the sources follows `Driver/NOTICE`: where it comes from, which commit,
  which license.

Fallback if SwiftPM cannot build it: a script builds a static library with meson and SwiftPM links it as a binary
target. That adds meson to the install requirements, so it is a last resort.

## Limits

- **Replies over the other side are lost.** About 10% of the user's words in the sound and in the transcript, mostly
  «да», «угу» and interruptions. The raw microphone is not kept, so they cannot be recovered.
- **Dabber's own sounds are not in the reference.** The process tap excludes Dabber, so its own signals from the
  speakers stay in the microphone.
- **No Mac audio, no cancellation.** If Mac audio is off before the recording, there is no reference.
- **The virtual mic is out of scope.** Dabber Mic works live, and this design cleans the sound only after Stop.
- **Old recordings are not redone.** AEC3 runs in the finalize, and finished recordings no longer have their CAFs.

## Tests

All tests use synthetic signals in memory and in files. No sound goes to the speakers. Runs are targeted, through
`swift test --filter`.

| Test | Input | Expectation |
| --- | --- | --- |
| Echo is removed | Reference: noise with a fixed seed; mic: the reference delayed by 10 ms and 3 times quieter, 10 s | In the last 5 s the output is more than 12 dB below the input (the spike measured 16.1 dB on this signal) |
| Voice without echo passes | Reference: silence; mic: noise or a 440 Hz tone | Output level within 1 dB of the input |
| Length does not change | A chunk whose length is not a multiple of 480 frames | As many frames out as in |
| Finalizer cleans the mic | A session with a Mac audio CAF and a mic CAF, the mic a quieter copy of the Mac audio | The `mic - …m4a` level is clearly below the CAF's |
| Nothing changes without Mac audio | A session with a microphone only | The `mic - …m4a` level as today |

The manual check after installing: listen in headphones to the mic track of the next call through the speakers. A
person does this.

## Order of work

The riskiest step, the SwiftPM build, goes first. If it fails, we switch to the fallback before touching Finalizer.

1. Vendor the WebRTC and abseil sources into the target CWebRTCAEC with the C interface and NOTICE. Done when
   `swift build` passes and the first build time is measured.
2. The EchoCanceller class and its three tests on synthetic signals.
3. The call in the `Finalizer.run` loop and the two finalize tests.
4. README and README.ru: a line about echo cancellation in the feature list.
5. A check on a live call: the user calls through the speakers, then the transcript is compared with the spike
   numbers. Finished recordings have no CAFs, so they cannot be finalized again.
