# Apple Music animated album artwork: feasibility (October 2026)

An experiment, not part of Auralis. `main.swift` is a small isolated probe; nothing here is built into the app.
Tested on macOS 27.0.1, Music 1.7, Apple silicon. Nothing in Auralis, Music or system preferences was changed, and no
music was played.

## Short answer

- **Yes, the original animation can be retrieved and played.** It's Apple's own file: unencrypted HEVC/H.264 MP4,
  no DRM, no audio track.
- **Working route:** Music.app's own cached catalog responses (read-only) → `editorialVideo` HLS URL → one rendition
  from Apple's video CDN (`mvod.itunes.apple.com`, no authentication) → AVFoundation loop.
- **Square (1:1) and portrait (3:4) are both available** for most albums that have motion art.
- **Catch:** this only covers albums Music has already loaded catalog data for, and `editorialVideo` isn't part of
  the documented Apple Music API. It's private and unsupported, and could break with any update.
- **Recommendation:** worth a small, opt-in integration in the Unified Player / mini player only, with static
  fallback everywhere. Don't use the reference projects' token-scraping route.

## 1. Where the artwork comes from

| Source | Found | Usable |
| --- | --- | --- |
| `~/Library/Caches/com.apple.Music/Cache.db` (+ `fsCachedData`) | Music's own `amp-api` JSON: 171 albums, **18 with `editorialVideo`**, with exact catalog IDs | Yes, read-only, the same way Auralis already reads lyrics |
| `~/Library/Caches/com.apple.Music/MusicUIVideoArtworkCache` | Music's own motion-art cache: master playlists + 3 MP4s (310×414 HEVC) | Plays, but only the smallest renditions, only 3 items, evicted at will |
| Apple Music API (documented, MusicKit) | `editorialVideo` isn't documented. Apple staff: "not made available by Apple Music API for third-party apps" | No |
| m8tec / animart approach | Scrapes the web player's embedded developer JWT from music.apple.com JS, then calls private `amp-api` with `extend=editorialVideo` | Works for them, but borrows Apple's credential. Not used here |
| `AMPArtworkAgent` container | 1,569 static JPEGs | Static only |

The streams themselves (`mvod.itunes.apple.com/.../P<id>_default.m3u8`) return 200 with no cookies or tokens and
`Access-Control-Allow-Origin: *`. No rendition has `#EXT-X-KEY`, and each rendition is **a single fragmented MP4**
addressed by byte ranges. That means one plain GET downloads the whole loop, exactly like Music's own cache does.

## 2. What the open-source projects do

Both do the same thing: get a bearer token by regex-matching an `eyJ…` JWT out of music.apple.com's JS bundles, call
`amp-api.music.apple.com/v1/catalog/{sf}/search` (animart) or `/albums/{id}` (m8tec) with `extend=editorialVideo`,
then read `motionDetailSquare.video` / `motionDetailTall.video`. animart then transcodes to WebP with ffmpeg, and
m8tec plays the HLS stream in the browser with hls.js. Their album matching (normalize, strip "(Deluxe)"/" - EP",
then rank exact over edition matches) was adapted for this probe. Their token approach wasn't.

## 3. Renditions (8 fetched, 6 albums)

- Square: 28–29 renditions, **768×768 → 2160×2160**. Tall: **664×886 → 2048×2732** (0.749–0.750).
  Codecs: H.264 (`avc1.6400xx`) and HEVC (`hvc1 L123/H150`), all SDR, 23.98/29.97/30 fps, 10–30 s long.
- The probe picks the smallest HEVC rendition with a short side of at least 600 px. That's 768² or 664×886 at
  1.6–2.4 Mb/s, **2.2–7.1 MB per album**. Resolving and fetching took 0.43–0.86 s.
- Visual check: middle frames were the correct covers (The Marías *Submarine* tall, PinkPantheress *Fancy That*
  square), at the correct aspect ratio.
- Keys: albums carry `motionSquareVideo1x1` and `motionTallVideo3x4` plus older `motionDetailSquare/Tall`. These are
  usually identical, but for *Pink Tape* the two tall keys point to different assets; prefer the `…1x1`/`…3x4` keys.
  Playlists and editorial items also carry `motionWideVideo21x9`.

## 4. Matching

Auralis only knows title, artist and album for a Music track, so matching is by name against cached albums:

| Now playing | Result |
| --- | --- |
| The Marías / Submarine, "Marias" / Submarine | exact (diacritics and "The" ignored) |
| PinkPantheress / Fancy That - EP | edition → Fancy That |
| Whitney Houston / The Bodyguard | edition → The Bodyguard (Original Soundtrack Album) |
| Yeat / Lyfe, Benji Blue Bills / Out The Blue | exact (Lyfë; "& BNYX®" collaborator) |
| **Yeat / 2093** | **2 exact editions without motion art, plus "2093 (P2)" with it.** Exact wins → static. Correct, but shows the edition risk |
| Destroy Lonely / If Looks Could Kill | edition → *(Directors Cut)*. Correct only if the standard edition has no motion art; it wasn't cached |
| Deftones / Gore | exact, no motion art → static |
| Someone Else / Submarine | no match → static |

Rule that held up: use motion art only when the **best-scoring** candidate has it, never borrow it from a lower-ranked
edition. Clean/explicit twins share a name; they usually share motion art too, but that wasn't verified. Exact
recording identity would need the catalog song ID, which Music's AppleScript dictionary doesn't expose. Lyrics
matching (title + duration against cached songs) could refine this later.

## 5. Playback (AVFoundation, window 420 px tall)

`AVQueuePlayer` + `AVPlayerLooper`, `isMuted`, no external playback, `AVPlayerLayer` with `.resizeAspect` over a
static-artwork layer that stays until `isReadyForDisplay`. Playback pauses when the window's occlusion state loses
`.visible` and resumes when it's visible again.

| Run | Static | Playing | Hidden | Footprint | Loops | Stall at seam |
| --- | --- | --- | --- | --- | --- | --- |
| Bodyguard square 768², 10 s loop | 0.6% | 3.7% | 0.7% | 25.9 → 27.0 MB | 2 | 0.000 s, 0.000 s |
| Fancy That tall 664×886, 16 s loop | 0.6% | 3.5% | 0.7% | 28.1 → 29.0 MB | 1 | 0.000 s |
| Music's own cached 310×414 file | 0.6% | 3.3% | 0.7% | 21.7 → 21.8 MB | – | – |
| Gore (no motion art: fallback) | 0.5% | 0.7% | 0.7% | 24.7 MB | – | – |

CPU is in-process, as a percentage of one core. VideoToolbox's shared `VTDecoderXPCService` sat at 6–11%
system-wide in every phase, including static, so it's other apps' load and no delta could be attributed to the probe.
Video adds about **3% CPU and about 1 MB**, and pausing on hide brings it back to idle. Measured with rusage and
`phys_footprint` only (no Instruments).

Loop seams: the player adds no gap. Whether the *content* loops cleanly depends on the artwork. Mean gray difference
between last and first frame vs. motion within the loop:

| Album | Seam diff | Adjacent-frame diff | First vs middle |
| --- | --- | --- | --- |
| Submarine square / tall | 1.37 / 1.29 | 0.12 / 0.11 | 6.51 / 11.56 |
| Fancy That square / tall | 0.49 / 0.49 | 0.00 / 0.00 | 40.70 / 43.19 |
| Bodyguard square | 1.08 | 0.46 | 17.85 |
| Soft Sounds… square | 0.31 | 0.00 | 0.14 |
| Strictly 4 The Scythe tall | 1.31 | 0.00 | 0.95 |
| Ginkgo square | 5.14 | 0.00 | 3.07 |

Most loops are designed to be seamless. Ginkgo's seam is bigger than its motion, so it may show a visible jump,
which is how Apple authored it.

Note for testing: when the probe's only window was hidden, *something on this Mac* sent it a Quit Apple Event. The
probe now ignores it. Auralis is an `LSUIElement` agent, so this doesn't apply there.

## 6. WidgetKit (Wallposter)

Per Apple's "Animating data updates in widgets and Live Activities": widgets animate **only when their content
changes** (a timeline entry or reload), using built-in SwiftUI transitions (`.opacity`, `.move`, `.slide`,
`.push`), `contentTransition` (including `.numericText`) and `animation(_:value:)`, with a **maximum of 2 seconds**.
Images get a default content transition, and inserted or removed views fade. `Transaction` isn't available. There's no
continuous, repeating or video animation: widget views are rendered snapshots, so `AVPlayer` isn't possible.
Wallposter's timeline uses `.never` and is reloaded by the app, so the most it could do is a ≤2 s transition
(crossfade or push) to a still frame from the motion art when the track changes. Wallposter was left unchanged.

## 7. Legal, policy and risk

- **Private interface:** `editorialVideo` and `mvod` URLs are undocumented, and Apple says third-party apps don't get
  this data. App Store guideline 2.5.1 (public APIs only) would rule it out for the Mac App Store. Auralis already
  reads Music's private caches outside the App Store, so it would carry the same kind of risk the lyrics integration
  already does.
- **Copyright:** the animations belong to the labels and artists. Displaying them to a user who's listening is close
  to what Music does. Offering export, saving, wallpapers or sharing would be redistribution. Don't.
- **What this probe avoided:** no token scraping, no account data, no DRM (there is none on these files), no writes to
  Music's files. The CDN is contacted unauthenticated, one rendition at a time, into a 40 MB LRU cache.
- **Fragility:** the cache layout, key names and CDN can change with any Music update. Coverage is only what Music
  has already fetched (18 of 171 cached albums here). **Untested:** whether playing an album in Music, without
  opening its page, caches its `editorialVideo`. Checking that needs a playback test you'd run.

## 8. Where it fits in Auralis

| Surface | Fit |
| --- | --- |
| Unified Player / expanded player | Best: large, visible, tall 3:4 suits a portrait layout |
| Mini player, notch expanded | Good with square 768² (or a smaller rendition), paused when collapsed |
| Wallposter widget | Still frame plus a ≤2 s transition on track change only |
| Menu bar, Dock tile, tiny surfaces | No: too small to justify decoding |

## Verdict

Worth implementing as an **opt-in, best-effort** feature: about 3% CPU, about 1 MB, a few MB of capped cache,
seamless looping, and a clean static fallback. The limits are coverage (only albums Music has already loaded) and the
private-interface risk. Ship it behind a setting, say plainly that it's best-effort, and keep static artwork as the
default path. A next step, with your OK: play one motion-art album in Music without opening its page, then rerun
`probe index` to see whether coverage grows by itself.

## Follow-up: does ordinary playback discover motion art? (approved test, same day)

**No. Music caches `editorialVideo` only when it loads an album's page, not when it plays a track.**

- Every playback start makes one catalog request: `/v1/catalog/us?ids[songs]=<now>,<next>` with
  `extend[songs]=extendedAssetUrls,…` and `include[songs]=audio-analysis,…`. There's no album, and no
  `editorialVideo`.
- `editorialVideo` only arrives with the album-page request
  (`/v1/catalog/us/albums/<id>?include[songs]=…&extend=offers,editorialArtwork,editorialVideo,extendedAssetUrls`).
- Today's cache timeline: from 13:07 to 15:55, about 25 playback starts across several albums produced only 2 album-page
  loads. During interactive use from 17:07 to 17:08 (tracks changed every 8–10 s, plus an artist page), 6 album
  pages loaded in under 2 minutes.
- Kali Uchis *ORQUÍDEAS* played at 13:06 with no album fetch. It gained square and tall motion art only at 17:07:50,
  together with an artist-page load.
- Test: Billie Eilish *Happier Than Ever* ("Not My Responsibility") was played from Favorite Songs via AppleScript,
  with no page opened by the script. Its album page loaded 12 s later and it gained square motion art (it has no tall
  variant). The UI was being used at the same moment (the track was skipped away from the test track), so this
  instance can't be credited to playback alone. The 13:07–15:55 record is the clean evidence.
- Verified renditions, with correct covers in the middle frames:
  - *Happier Than Ever*: square 360²→2160², 11.7 s loop.
  - *ORQUÍDEAS*: square 360²→2160² and tall 310×414→2048×2732, 15 s loops.
  - All seams were clean (diff 0.1–0.3).
- Matching note: "Billie Eilish / Happier Than Ever" ties two exact editions, 1564530719 (with motion art) and
  1564530526 (without, probably the clean version). An exact tie needs a tie-break such as an explicit flag or the
  track list.

Consequence: coverage grows only as you browse in Music. To discover motion art for whatever is playing, Auralis
would itself have to request the album, and the only way to do that is the private, token-scraping route, which
isn't acceptable.

## Running it

```sh
swiftc -O -swift-version 5 main.swift -o /tmp/probe
/tmp/probe index
/tmp/probe match "The Marías" "Submarine"
/tmp/probe fetch 1733730985 tall        # rendition list, download, validation, loop seam
/tmp/probe play 1733730985 square 20    # muted window: still → video → hidden → visible
```

Downloads go to `$TMPDIR/AuralisAnimatedArtworkProbe` (40 MB cap, oldest evicted first, 20 MB per-file cap).
