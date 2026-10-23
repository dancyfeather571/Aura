# Vocal-reactive lyrics: feasibility (October 2026)

An experiment, not part of Auralis. `main.swift` is a small isolated probe; nothing here is built into the app.

## Question

Can Auralis listen to the playing music and tell when the singer holds a note, so the matching lyric swells and glows
for exactly as long as the note lasts?

## Short answer

- **Capturing the music: yes.** A Core Audio process tap captured Apple Music's output on this Mac (macOS 27.0.1,
  Music 1.7), including a streamed catalog track, after the user allowed "System Audio Recording".
- **Knowing that someone is singing: yes, roughly, at line scale.** Apple's on-device SoundAnalysis classifier
  ("singing", 1 s window) separated vocal and instrumental passages clearly on the test song.
- **Detecting a held note: not with lightweight methods.** Pitch tracking on the full mix lost the voice exactly when
  singing started; no held notes were detected. It needs the vocal separated from the band first, which wasn't
  measured here and is the expensive part.
- **Recommendation:** don't integrate held-note detection. If anything ships, it's an opt-in "vocal presence" signal
  that only dims or brightens the current line's glow, never word timing.

## Measured (one song, 70 s, Apple Music, MacBook speakers)

| | Intro (no vocals) | During lyric lines |
| --- | --- | --- |
| SoundAnalysis "singing" confidence (mean) | 0.01 | 0.43 |
| SoundAnalysis "music" confidence (mean) | 0.88 | 0.73 |
| Frames with a pitch (YIN on mid channel) | 50% | 5% |
| Frames with a stable pitch | 2% | 0% |

- "Singing" rose at 15.4 s; the first lyric line starts at 15.7 s (LRCLIB timing). With a 1 s window and 75% overlap
  the signal trails the voice by roughly 0.3-0.7 s.
- Pitch on the mix tracked the intro's instruments, then failed once vocals and full band entered. A stable vocal
  pitch, the thing a held note is, was never found. Zero held notes reported, which is the honest result.
- CPU: 4.9% of one core for the whole probe (tap, classifier, pitch); pitch tracking alone ~1%.
- Only line *start* times were used to evaluate; no lyrics text, and no audio was saved.

## Capture APIs

| | Core Audio process tap (used) | ScreenCaptureKit audio |
| --- | --- | --- |
| macOS | 14.2+ (`CATapDescription`, `AudioHardwareCreateProcessTap`) | 13+ (`SCStreamConfiguration.capturesAudio`) |
| Permission | System Audio Recording only (`NSAudioCaptureUsageDescription`) | Screen Recording, re-confirmed periodically on newer macOS |
| Scope | Chosen processes (or everything except some) | Chosen apps or a display |
| Fit | Better: no screen access, per-app | Works, but asks for far more than needed |

- **Apple Music:** captured (verified), including streamed catalog audio.
- **Spotify:** not installed here; not verified. Its audio is ordinary process output, so a tap should see it.
- **Browsers:** not verified. Chrome plays through `com.google.Chrome.helper` processes (tap by bundle prefix).
  Safari and other WebKit apps share `com.apple.WebKit.GPU`, so a tap would also hear other WebKit audio.
  Protected (EME) media wasn't tested.

## Why held notes need separation, and what that costs

A held note is one stable pitch from the voice. In a full mix, the strongest periodic sound is often the bass, a pad
or a guitar, and the voice's pitch is masked. Mid-channel extraction (vocals are usually centered) wasn't enough.

Options, none measured here:

- **Source separation** (Demucs/HTDemucs, Open-Unmix, Spleeter): real vocal stems, then frame-level pitch (pYIN/CREPE)
  on the stem. Costs: a large model (tens to hundreds of MB), sustained GPU/ANE use and battery while music plays, and
  seconds of context per chunk. On a live tap there's no look-ahead, so results arrive after the note is heard.
- **Melody extraction on the mix** (Melodia-style): cheaper, but follows whatever leads (often not the voice).

The next experiment, if pursued: convert a small separation model to Core ML, run it on 2 s chunks of the tap, and
measure real-time factor, latency and energy on this Mac before anything else.

## Combining with timed lyrics, honestly

- Lyrics already say *which* word is sung (word timing) or only which line (line timing). Audio can't create word
  timing and must not: a detected held note during a line-timed lyric has no word to attach to.
- With word timing that has no end stamps, a reliable vocal-end signal could say when the held word stops. That needs
  the separated-vocal pitch above.
- Achievable today: line-level vocal presence (singing vs. instrumental) to keep a line's glow from staying bright
  through an instrumental break. Even that needs testing across genres first: rap and spoken vocals may not score as
  "singing", and confidence on this song averaged 0.43, so a fixed threshold won't do.

## Latency and alignment

- Tapped audio is what's sent to the output device; the listener hears it after the device's output latency
  (near zero on built-in speakers, often 100-250 ms on Bluetooth). Device-reported latency is unreliable over
  Bluetooth; this probe read 0 ms for the built-in speakers.
- Analysis adds its own delay: ~0.5 s for the classifier, ~30-60 ms for frame pitch, seconds for chunked separation.
- Practical alignment: keep lyric timing as the clock (it's accurate now) and treat audio only as a slow, smoothed
  modifier. Never let audio move a line or word.

## Privacy and consent (requirements for any integration)

- Off by default; a clear toggle explaining what's analyzed; macOS's System Audio Recording prompt as the gate.
- Audio stays in memory: a ring buffer of at most a couple of seconds, overwritten continuously.
- Never written to disk, logged or sent anywhere. Diagnostics may record numbers only (confidences, timings).
- Tap only the app being shown, never global audio.

## Running the probe

```sh
./build.sh
open build/VocalProbe.app --args -target com.apple.Music -seconds 60 -out /tmp/rows.tsv
```

It prints one row every 0.25 s (time, singing and music confidence, voiced share, median pitch, stable flag) and a
line per detected held note. macOS asks for System Audio Recording permission the first time. To revoke it later:
`tccutil reset AudioCapture com.alemartinez.Auralis.VocalProbe`.
