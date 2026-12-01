# Folder guide Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The finalize writes `README.md` into every recording folder, telling an AI agent how to read the recording.

**Architecture:** `Guide.text(manifest, report, files:)` is a pure function that builds the text from the manifest,
the finalize report and the folder listing. `Finalizer.run` writes it right before it saves the report, so Stop and
crash recovery both get it. Spec: `docs/superpowers/specs/2026-10-22-dabber-folder-guide-design.md`.

**Tech Stack:** Swift 6, SwiftPM, Swift Testing.

Run tests at low priority and only the ones that matter: `nice -n 15 scripts/test.sh --filter <names>`.

---

### Task 1: Guide text

**Files:**
- Create: `Sources/DabberCore/Finalize/Guide.swift`
- Test: `Tests/DabberCoreTests/GuideTests.swift`

- [x] **Step 1: Write the tests.** Three cases, each builds a manifest and a report by hand, no audio:
  `aTypicalCallNamesEveryFileAndReportsNoProblems` (Mac audio, a mic, a backup mic, three marks with two screenshots,
  video and transcript; checks each file line, the speaker labels, the echo line, "Dabber recorded no problems.", and
  that a 759-frame gap and the backup track's gap are left out);
  `aSessionWithErrorsListsEachProblemAndSaysWhyThereIsNoTranscript` (no transcript with `transcriptError`, a silent
  mic, a 2 s gap and a 0.2 s gap, `voicesError`, `slidesError` with `frames` kept, an unreadable CAF);
  `aMicOnlySessionHasNoMacAudioLabelsAndNoEchoLine` (a partial `transcriptError` and a `subtitlesError`).
- [x] **Step 2: Implement `Guide`.** `static let file = "README.md"`, `minGapFrames = Timeline.rate`,
  `text(_:_:files:timeZone:)`. A source has sound when one of its segments is in `report.driftMillis`. File names come
  from `Transcript.textFile`, `Transcript.srtFile`, `Chapters.textFile`, `SessionManifest.screenshotsDir`,
  `SessionManifest.framesDir`, `Finalizer.videoFile`; labels from `Transcript.me`, `other`, `others`.
- [x] **Step 3: Run** `nice -n 15 scripts/test.sh --filter 'aTypicalCall|aSessionWithErrors|aMicOnlySession'`.
  Expected: 3 passed.

### Task 2: Write the guide in the finalize

**Files:**
- Modify: `Sources/DabberCore/Finalize/Finalizer.swift` (before `manifest.save(to:)` in `run`)
- Modify: `Tests/DabberCoreTests/FinalizerTests.swift`, `Tests/DabberCoreTests/RecoveryIntegrityTests.swift`

- [x] **Step 1:** Add `finishWritesTheGuideWithTheNamesTheFilesEndUpWith`: after `Finalizer.finish` the guide names
  `<name>.m4a`, the mic track and its 1 s gap.
- [x] **Step 2:** Add `"README.md"` to every exact folder listing the finalize tests expect.
- [x] **Step 3:** In `Finalizer.run`, list the folder and write `Guide.text(manifest, report, files:)` to
  `Guide.file` right before `manifest.save(to:)`.
- [x] **Step 4: Run** `nice -n 15 scripts/test.sh --filter 'aTypicalCall|aSessionWithErrors|aMicOnlySession|FinalizerTests|RecoveryIntegrity'`.
  Expected: all pass.

### Task 3: README

- [x] Add `README.md` to the folder layout in `README.md` and `README.ru.md`, with a paragraph on what it holds.
- [x] Commit.
