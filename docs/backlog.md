# Backlog

- **Transcript**: done on 2026-10-04 with Parakeet v3 through FluidAudio (see
  docs/superpowers/plans/2026-10-04-dabber-parakeet-subtitles.md). Splitting Mac audio by voice was added on 2026-10-05
  (docs/superpowers/specs/2026-10-05-dabber-voice-split-design.md). Open ideas:
  - a voice reply shorter than 1 s has no turn of its own (FluidAudio's `minSegmentDuration` is 1.0 s), so it takes
    the voice of the word before it; on one group call 3 of 9 such lines had their midpoint outside any turn.
    Check on real transcripts whether they get the wrong name before tuning it;
  - a short invented line can survive the 0.6 confidence filter (one 0.24 s "I've got" in a 24-minute silent mic
    track); measure confidences of real short replies before adding a rule;
  - the backup mic overlaps the main mic for ~2.5 s after a handoff, so a few words may appear twice;
  - quitting right after a long recording waits for its transcription (~15 s per hour per track, not
    cancellable), and then for the voice split of the Mac track (58-71 s per hour of audio in Step 0, a debug build
    under background QoS, so an upper bound); add a skip-on-quit if it becomes annoying;
  - no way to re-transcribe a recording delivered without a transcript (e.g. before the model was ready); a
    `--transcribe-session <folder>` command would fix it;
  - the model stays loaded while the app runs, and so do the voice models; measure idle memory (`footprint`) and
    load them lazily if it is large. A voice split alone peaked at 764-830 MB footprint in Step 0;
  - a long stereo track uses about 0.46 GB per hour in the temp folder while it is transcribed: our mono Float32
    copy plus FluidAudio's raw copy of it; writing ours as Int16 would halve our part. The voice split of the Mac
    track writes the same two copies again, after speech has removed its own, so the peak stays the same and the
    writes double.
    copy plus FluidAudio's raw copy of it; writing ours as Int16 would halve our part.
- **Clean up microphones**: done on 2026-11-04 (`Sources/DabberCore/Clean`); tuned on simulated rooms only (espeak
  voices, pyroomacoustics impulse responses, a saturating speaker): about 25 dB less echo, 10-20 dB less steady noise.
  Open ideas:
  - measure on real calls (MacBook speakers, a USB speakerphone) and the processing time per hour of audio;
  - transient noise (knocks, keyboard) needs a learned suppressor (RNNoise-like), not the minimum-statistics one;
  - the delay is measured once per track; a track with segments from different devices may need it per segment;
  - the virtual mic (`MicSideChain`) could use the same echo canceller live;
  - keep the raw mic track as an option if cleaning ever damages speech.
- **Deferred review items** (2026-09-23): drift resampler quality (windowed-sinc instead of linear), DC high-pass
  on mics, stereo-mic channel choice, silence-rule thresholds (300 ms RMS, -70 dB), >2-channel input devices.
  IOProc/tap cleanup on rare start errors was done on 2026-10-05.
- **Input devices with several input streams**: planned by the owner for about December 2026. Aggregate devices and
  some USB interfaces deliver their inputs as several streams. `InputDeviceSource.openDevice` reads only the first
  stream's format, but the IOProc gets the buffers of every stream (one per channel for a non-interleaved stream).
  So every call is a format mismatch, and since 2026-10-05 the source fails after three of them in a row with
  "input device with N input streams is not supported". Supporting such devices needs:
  - the format of every input stream, and a rule for which channels the track records: all of them, or a choice
    per device in the menu;
  - either an IOProc limited to the chosen streams with `kAudioDevicePropertyIOProcStreamUsage`, or a ring buffer
    that stores buffers of different sizes from one call: today a slot assumes they are all the same size, and
    `SegmentTracker` checks one buffer count;
  - a conversion of each stream on its own, or an interleave into one format before `AVAudioConverter`, since the
    streams may differ in sample format and channel count; the downmix to mono then takes all chosen channels;
  - restart triggers on every stream: `RestartPolicy` watches the format of the first one only;
  - a check of the 32 KB ring slot: 8 Float32 channels fill it at an IO buffer of 1024 frames, and a larger
    buffer is dropped (counted as an overrun);
  - a test with a real aggregate device and with a USB interface.
