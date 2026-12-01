# Dabber: split «Собеседники» by voice

Date: 2026-10-05. Status: design approved in chat; revised after review the same day.

## Why

The transcript has two speakers: «Я» (the microphone) and «Собеседники» (Mac audio). On a call with several remote
people every remote line is «Собеседники», so the reader cannot tell who said what. The Mac audio track should be
split by voice. FluidAudio 0.17.5, already used for Parakeet, has an offline diarizer (the VBx pipeline:
pyannote segmentation, WeSpeaker embeddings, VBx clustering) that works on a finished file.

## Decisions

| Topic | Decision |
|---|---|
| Scope | Only the Mac audio track is split (a session has one). The microphone and backup mic tracks stay «Я» |
| Model | FluidAudio `OfflineDiarizerManager` (VBx). Sortformer was rejected: it tracks at most 4 speakers and, per its docs, misses quiet speech. The models (`speaker-diarization-coreml`, offline variant) are about 22 MB and live in FluidAudio's cache next to Parakeet. FluidAudio defaults are kept, including `minSegmentDuration` 1.0 s, except VBx warm-start Fa: 0.1 instead of 0.07 (see Fa tuning under Testing) |
| Labels | «Собеседник 1», «Собеседник 2», numbered in `Finalizer.transcribe` by the order in which voices first appear in the word sequence, so «Собеседник 1» is the first one the reader meets. One voice gives «Собеседник». Numbers are not linked across recordings; naming people is left to the reader. Because the order comes from words, a voice whose lines are all dropped by the confidence filter still takes a number, and that number is then missing from the text |
| Module boundary | DabberCore does not import FluidAudio. It gets `SpeakerTurn` (`startMillis`, `endMillis`, `voice: Int`) and `SplitVoices = @Sendable (URL) throws -> [SpeakerTurn]`, shaped like `SpeechToText`. An optional `voices: SplitVoices?` goes next to `speech` everywhere `speech` is passed today: `Finalizer.run`, `Finalizer.finish`, `Finalizer.recoverAll`, `Delivery.finishAndDeliver`, `Delivery.recover`, the `finalize:` closure and the recovery call in `AppDelegate`, and `Finalizer.run` in headless `--record` |
| Voice ids | `VoiceSplitter` maps FluidAudio's `speakerId` `"S<n>"` to `n - 1` and does not renumber; numbering for the reader happens only in `Finalizer.transcribe` |
| Loading | `VoiceSplitter` in DabberSpeech mirrors `ParakeetSpeech`. `prepare()` loads in the background with `OfflineDiarizerModels.load(from:configuration:)` and `OfflineDiarizerManager.initialize(models:)`, not `prepareModels`, which deletes the cache and downloads again after any load error. `load` itself is not free of this: its `ModelHub.loadModels` also deletes the cache and downloads once more after a failed load, but not after a network error or a cancellation (checked in the FluidAudio 0.17.5 source). For a 22 MB model that is acceptable. The manager is stored only after a successful load; `split(url)` throws `notReady` when it is nil, because `process` would otherwise download inside finalize. Same retry caps as Parakeet. `prepare()` is called where `ParakeetSpeech.shared.prepare()` is called today, and from `split` when not ready |
| Load crash | `prepare()` keeps a load marker like `ParakeetSpeech.markLoads` (its own file in `AppPaths.supportRoot`; a shared file would be removed by whichever load finishes first). `VoiceSplitter.quitting()` removes it on a normal quit, called in `applicationShouldTerminate` next to `ParakeetSpeech.shared.quitting()`. AppDelegate treats either marker found at launch as "a model load stopped Dabber", and the notice says "a speech model" instead of "the speech model" |
| Async | The private `blocking` helper in ParakeetSpeech.swift becomes internal so `VoiceSplitter` can use it |
| Audio | FluidAudio reads only the left channel of a file (its disk-backed source does not downmix), so the stereo Mac track goes through `ParakeetSpeech.monoCopy` first, as for speech. Speech and diarization each make their own copy; sharing one would cross the module boundary |
| Word to voice | A word takes the voice of the turn that contains its midpoint `mid = (start + end) / 2`, with half-open turns: `start <= mid && mid < end` (turns do not overlap but can touch). A word whose midpoint is in no turn takes the voice of the previous word; leading such words take the first assigned voice. If no word gets a voice, the track is labelled as if diarization failed and `voicesError` is "no word inside a voice turn" |
| Lines | The words are cut into runs of the same voice, and each run goes through the existing `Transcript.lines(_:speaker:)`. So a line also breaks on a voice change, and the other rules (1 s pause, 84 characters, sentence end after 1 s, mean confidence 0.6 per line) are unchanged. A voice change makes shorter lines, so a short low-confidence reply is dropped more often than before |
| When it runs | After speech of the Mac track, only if that speech succeeded and gave at least one word. Echo removal from «Я» uses the Mac words as before and does not depend on voices |
| Failure | Diarization error or models not ready: the track keeps «Собеседники», the transcript does not fail, and the error goes to a new optional `voicesError` in `FinalizeReport` (saved in the session manifest, older manifests still decode). It is not shown in the menu. When diarization is skipped because speech of the track failed, `voicesError` stays nil: `transcriptError` already explains it |
| Crash during split | Diarization runs inside the existing `transcribing` marker window, so a crash in it counts as an unfinished transcription attempt |
| Launch recovery | Recovery waits for Parakeet as today and does not wait for the diarizer; a recording recovered before the diarizer is ready gets «Собеседники» |
| Headless | `--record` splits voices too (blocking `prepareNow`, like Parakeet). A new `--split-voices <file>` prints the turns of one file; Step 0 uses it |
| Quit | Diarization cannot be cancelled once started, so quitting during finalize waits longer. Not changed in this feature; the backlog item about the quit wait gets the Step 0 numbers |
| Menu | Unchanged. The "Speech model ready" line describes Parakeet only |

## Testing

- Step 0, before the rest of the feature: build a minimal `VoiceSplitter` (`prepareNow` and `split`, no background
  load, retries or marker) and `--split-voices`, which also prints the elapsed time. Run it on the Mac track of 2–3
  real recordings, including the longest available. `--split-voices` downmixes with `monoCopy`; running
  `fluidaudiocli` on the stereo file would measure the left channel only. Record: time per hour of audio, peak memory,
  number of voices against the real call, and whether short replies under 1 s are lost. The numbers are recorded
  below; the user decides later what time per hour is too slow.
- Step 0 results (2026-10-05). Debug build, run under `taskpolicy -b nice -n 19` (background QoS) while the Mac was
  in use, so the times are an upper bound. Peak memory is the process footprint from `/usr/bin/time -l`, without
  Parakeet; in the app Parakeet's memory adds to it.

  | Mac track | Audio | Split time | Per hour of audio | Peak footprint (RSS) | Voices | Turns |
  |---|---|---|---|---|---|---|
  | Group call | 26.3 min | 31.0 s | 71 s | 764 MB (499 MB) | 10 | 192 |
  | Longest recording | 63.2 min | 60.9 s | 58 s | 830 MB (676 MB) | 3 | 142 |

  The split time includes the `monoCopy` downmix. The first model load, with the download from Hugging Face and the
  compile, took 26.6 s; a load from the cache took 0.2 s. Whether 10 and 3 voices match the people on these calls is
  for the user to judge. No turn is shorter than 1 s in either result, because FluidAudio drops shorter segments
  (`minSegmentDuration` 1.0 s). The group call has a transcript, so its «Собеседники» lines were compared with the
  turns by the midpoint of each line. Of 9 lines shorter than 1 s, 6 have their midpoint inside a turn; 3 do not, and
  2 of those overlap no turn at all. Of 93 lines from 1 to 2 s long, 80 have their midpoint inside a turn. Such a
  reply is not lost from the transcript: by the word-to-voice rule it takes the voice of the previous word, which may
  be the wrong person. The longest recording has no transcript, so it was used only for time and memory.
- Fa tuning (2026-10-05, after the first real use). On a 22-minute call the default Fa 0.07 found 2 voices and put a
  third person's lines from 19:27 under the first voice. The AHC threshold changed nothing at 0.4, 0.45 and 0.5.
  Voices found per Fa (the user's expected counts: about 3, about 8, about 13):

  | Call | Fa 0.07 | Fa 0.1 | Fa 0.14 | Fa 0.2 |
  |---|---|---|---|---|
  | 22-min call with three remote people | 2 | 4 | 4 | 4 |
  | Group call, 13 min | 9 | 9 | 10 | 12 |
  | Group call, 26 min | 10 | 13 | 14 | 19 |

  Fa 0.1 was chosen: it separates the third voice (96 s of speech from 19:27) and leaves the 13-minute group call as it was.
  On the 22-minute call it also adds a fourth voice with 4 s of speech, which is probably spurious.
- Unit tests for word-to-voice assignment: midpoint inside a turn, midpoint in a gap, leading words without a turn,
  zero-length words, no turns.
- A test that a voice change breaks a line and that all existing `TranscriptTests` pass unchanged.
- A Finalizer test with a fake `SplitVoices`: two voices give «Собеседник 1/2» in first-word order, one voice gives
  «Собеседник», a throwing fake gives «Собеседники», `voicesError` set and `transcriptError` nil.
- A DabberSpeech test for the `"S<n>"`-to-turn conversion (FluidAudio's `TimedSpeakerSegment` has a public init).

## Backlog notes

- Quit wait: add the measured diarization time to the existing "quitting waits for transcription" item.
- Temp files: speech and diarization each write a mono copy plus FluidAudio's raw copy of the Mac track.

## Out of scope

- Names of known people (voice enrollment across recordings).
- Splitting voices in the microphone track.
- Showing diarizer model status in the menu.
- Skipping or cancelling diarization on quit.
