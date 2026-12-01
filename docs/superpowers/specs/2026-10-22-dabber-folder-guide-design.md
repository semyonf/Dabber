# Dabber: a reading guide in every recording folder

Date: 2026-10-22. Status: approved. Reviewed as a Claude Doc:
https://claude.ai/artifact/CnAuqFAPGX4W4ubZbV6Zb5

Every finished recording folder gets a `README.md` written by the finalize. It tells an AI agent (or a person) what
each file is, how to read `transcript.txt`, what the transcript can get wrong, and what went wrong in this recording.

## Why

Today an agent learns this only from the user's global CLAUDE.md (one line about screenshot paths) or by guessing.
It does not know that «Я» is the microphone, that «Собеседник 2» is a diarization guess, that a missing reply may
have been removed as echo, or that `session.json` → `finalize` holds the errors. The guide puts these facts next to
the data, written by the same Dabber version that produced the files.

## Decisions

| Topic | Decision |
| --- | --- |
| Content | Generated per session: the general rules plus this recording's facts (length, files present, marks, gaps, errors) |
| File name | `README.md`: an agent listing an unknown folder opens README first, and so does a person in Finder |
| Language | English, with the Russian speaker labels quoted as they appear |
| Where | `Finalizer.run`, right before `session.json` gets its `finalize` report, so Stop and crash recovery both get it |
| Who «Я» is | Not named: agents get it from the user's CLAUDE.md, and recordings may be shared |
| Out of scope | Guides for recordings finalized before this change; changes to the user's global CLAUDE.md |

## Example

A call with Mac audio split into two voices, AirPods, the backup microphone used once, slides on, three marks and one
gap. Lines in brackets are not in the file; they show the variants.

```markdown
# 2026-10-22 14-00 Weekly sync

Recorded by Dabber 0.9 on 2026-10-22 at 14:00, 0:47:12 long. Dabber wrote this file when it
finished the recording. It tells whoever analyses the recording, a person or an AI agent, what
each file is and how far to trust it.

## Files

- `2026-10-22 14-00 Weekly sync.m4a`: the mix of all tracks below, stereo, with a chapter at each mark.
- `computer audio.m4a`: Mac audio, stereo. In a call this is the other side.
- `mic - AirPods.m4a`: a microphone of the person who recorded, mono.
- `mic - MacBook Air Microphone (backup).m4a`: the backup microphone, mono. It recorded only while
  a main microphone was lost, so most of it is silence.
- `2026-10-22 14-00 Weekly sync.mp4`: the mix with the screen as slides, chapters and Russian subtitles.
- `marks.txt`: 3 marks, one per line as `HH:MM:SS  title`.
- `screenshots/`: 2 PNG files, the screen at the moment of a mark, named by its time.
- `transcript.txt`: the text with times, speakers and marks. Start here.
- `transcript.srt`: the same lines as subtitles.
- `session.json`: the technical record: sources, segments, restarts, and the `finalize` report
  with gaps and errors.

All times count from the start of the recording: `00:12:34` in the transcript, in `marks.txt`
and in `screenshots/00-12-34.png` is the same moment, and the same point in every audio file.

## How to read transcript.txt

A speech line is `[HH:MM:SS] Speaker: text`. ...speakers, mark lines...

## What the transcript can get wrong

- recognition errors on English terms and names; dropped low-confidence lines;
  [only with Mac audio] echo cancellation and the echo filter can remove words said over the other side.

## Problems in this recording

- `mic - AirPods.m4a` is silent from 00:31:05 for 0:00:42.
  [no problems: "Dabber recorded no problems."]
```

## Generation

`Guide.text(manifest, report, files:)` is a pure function of the manifest, the finalize report and the folder's
top-level listing at the moment it is written.

| Part | Source | Shown when |
| --- | --- | --- |
| Title, date, length, version | `manifest.name`, `startedAt`, `report.totalFrames` / 48 000, `appVersion` | Always |
| Mix line | `<name>.m4a` (renamed from `mix.m4a` right after) | Always |
| One line per track | `manifest.sources`: kind, `trackBase`, `channels`, `backup` | Always. A track with no segments says it has no sound |
| Slides video | `mix.mp4` in the listing | The video exists |
| `frames/` | `frames` in the listing | The video failed and the HEIC slides were kept |
| `marks.txt`, count | `manifest.marks` | At least one mark |
| `screenshots/`, count | marks with `shot` | At least one screenshot |
| Transcript files | `transcript.txt`, `transcript.srt` in the listing | They exist; otherwise one line says why not |
| No transcript | `report.transcriptError`, or none | Error → that error; none → Transcribe off, under one second, or no speech |
| Speaker labels | Fixed text for all three Mac audio labels; `voicesError` adds the reason to «Собеседники» | With a transcript |
| Echo line | A computer track with sound and a mono mic with sound, the condition `Finalizer.run` uses for AEC3 | Only then |
| Problems | gaps ≥ 1 s on non-backup tracks, `unreadable`, `transcriptError`, `slidesError`, `subtitlesError`, `voicesError` | Each that is set |

Gaps shorter than one second are left out: a real recording of 2026-10-22 has five gaps of 16–204 ms (a leading one
at 0:00, three between microphone segments). The backup track is silent by design, so its gaps are not problems.
In a room meeting the microphone also hears people next to the recorder, so «Я» is mostly, not always, the person
who recorded.

## Code and tests

- `Sources/DabberCore/Finalize/Guide.swift`: `enum Guide` with `static let file = "README.md"` and `text(...)`.
- `Finalizer.run` writes the guide right before `manifest.save(to:)`. A failed write fails the finalize like any other
  write; the session stays unfinished for recovery.
- File names come from the existing constants (`Transcript.textFile`, `Chapters.textFile`, `screenshotsDir`, ...).
- README.md and README.ru.md list `README.md` in the folder layout.
- `GuideTests`: a typical session, a session with errors, a mic-only session; one `FinalizerTests` case checks that
  `README.md` exists after `Finalizer.finish` and names the renamed mix.
