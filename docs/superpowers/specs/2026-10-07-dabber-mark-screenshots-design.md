# Dabber: a screenshot for each mark

Date: 2026-10-07. Status: approved. Reviewed as a Claude Doc:
https://claude.ai/code/artifact/7ffeff1d-1cf9-4fbd-bccc-fe6da79b79a6

Every mark the user sets saves a screenshot next to the recording, and the transcript line of that mark points at it.

## Why

A mark says "this moment matters", but the transcript only shows its title. What was on the screen at that moment
(a slide, a dashboard, a ticket) is lost unless **Record slides** was on, and even then it is only inside the video.

## Decisions

| Topic | Decision |
| --- | --- |
| Which marks | Marks set by the user: the **Mark** button and the ⌥⌥ hotkey. Not the automatic backup-mic switch marks |
| Switch | None. A screenshot is taken for every user mark, also when **Record slides** is off |
| What to capture | The display under the mouse cursor, without the cursor, like slides |
| Dabber's own windows | Left out of the capture, so the open menu does not cover the screen. Slides get the same exclusion |
| Size | The display's pixel size, scaled down only above 3456 wide (`Frames.fitSize`), like slides |
| Format | PNG, so small text stays sharp |
| Place | `screenshots/` in the session folder, delivered with the rest of the folder |
| File name | Elapsed time of the mark: `screenshots/00-12-34.png`; a second mark in the same second gets `00-12-34 2.png` |
| Record | The file name is stored in the mark in `session.json` (`Mark.shot`, optional) right after the file is written |
| Transcript | The mark line in `transcript.txt` gets the path: `— Обсуждаем алерты — screenshots/00-12-34.png` |
| Chapters, subtitles | Unchanged: chapter titles in `.m4a`/`.mp4`, `marks.txt`, `transcript.srt` and the subtitle track in `.mp4` never show the path |

## Behaviour

### Capture

1. `RecorderModel.mark()` adds the mark as today. The mark appears in the menu at once.
2. The model starts an async capture through the same `ScreenGrabber` that slides use. It runs whether or not
   **Record slides** is on, and asks for Screen Recording permission the same way slides do. On this Mac the
   permission is already granted.
3. The PNG goes to a new `SessionRecorder` method with the mark's id and offset. The method writes the file into
   `screenshots/`, sets `shot` on that mark and saves `session.json`.
4. The method matches the mark by id **and** offset. Ids are reused after the last mark is removed (`max + 1`), so a
   late screenshot of a removed mark must not land on a new mark with the same id.

### Failures

Capture problems never stop the recording or the mark.

- No permission or a failed capture: the mark stays without a screenshot. The existing warning line shows
  "Screen: no permission (…)" or "Screen: <error>", and the menu bar icon shows the warning.
- The recording stopped before the screenshot was stored: the method returns false, and the mark stays without one.
- The mark was removed before the screenshot was stored: the screenshot is dropped.

### Removing a mark

The **−** button removes the mark and deletes its screenshot file.

### Finalize

- `Transcript.text` appends ` screenshots/<file>` to the mark line when the mark has `shot`.
- Nothing else in finalize changes. `Chapters`, `ChapterWriter`, `Transcript.srt` and `Subtitles` keep using only the
  mark title, so players show the same chapters and subtitles as before.
- Without a transcript (Transcribe off or failed) the screenshots are still in `screenshots/`. The time in the file
  name matches the mark time in `marks.txt`.
- Crash recovery sees `shot` in `session.json`, so a recovered session gets the same transcript lines.

## Disk use

A PNG of a 2560x1600 screen is estimated at a few MB; to be measured on a real screenshot. Marks are set by hand, a few
per call, so this is small next to the audio. The free-space estimate is not changed.

## Units

| Unit | Change | Test |
| --- | --- | --- |
| `Mark` + `SessionManifest` | Optional `shot` field; old manifests decode without it | Unit test |
| `SessionRecorder.setMarkShot(id:offsetNanos:png:)` | File naming, same-second suffix, id and offset match, write, manifest record; `removeMark` deletes the file | Unit test |
| `Frames` | PNG encoder next to the HEIC one | Synthetic image |
| `RecorderModel.mark()` | Starts the capture for user marks; capture failures go to `warning` | Fake `ScreenGrabber` |
| `Transcript.text` | Mark line with and without `shot` | Unit test |
| `LiveScreenGrabber` (app) | Leaves out Dabber's own windows (`SCContentFilter` with `excludingApplications`) | Hardware check only |

## Privacy

A mark now captures the screen even with **Record slides** off. Notifications, chats or passwords shown at that moment
go into `screenshots/`. The README states this next to the description of marks.
