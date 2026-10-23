# Auralis roadmap

Each phase is opt-in (off by default), keeps existing settings (new keys merge with defaults), and builds on the
shared `MusicSessionManager` (track, artwork, average color) instead of adding new playback plumbing.

| Phase | Feature | Status |
|---|---|---|
| 1 | Dock icon artwork: artwork, CD, vinyl (both can spin), jewel case, Polaroid; Dock right-click playback menu | **Done** |
| 2 | Mini Player: rename (UI only; settings keys unchanged), 11 layouts, 6 backgrounds, live preview | **Done** |
| 3 | Shared visualizer: bars, waveform, dots, lines; Mini Player and Dock companion; artwork/system/custom colors | **Done** |
| 4 | Menu bar: Controls mode and Player mode (independent or combined), visualizer, own colors | **Done** |
| 4.5 | Secondary buttons: Shuffle, Loop (off/all/one), Favorite, Volume, Copy Song Link; up to 5 a side, editor + preview | **Done** |
| 5 | Dynamic Notch: compact + open player, hover/click with delay, per-display, sizes, notch-less fallback, full-screen aware | **Done** |
| 6 | Lyrics (window, Mini Player and notch line; synced or static) and song notifications (banner or notch) | **Done** |
| 6.1 | Lyric sync fixes; Sweep / Fade / Static; held-note swell; Apple Music word timing from Music's cache | **Done** |
| 6.2 | Edge Lyrics: swipe to hide, reveal zone, drag to move, resize to full screen | **Done** |
| 6.3 | Reactive lyrics: per-app audio capture, Swell, Jitter, Radiance, Wave, Impact, Shimmer, Dynamic mode | **Done** |
| 6.4 | Unified Player; one Core Animation `LyricStack` gliding lines on every surface | **Done** |
| 6.5 | Desktop mode, scrolling text, synchronized spinning discs, Aura app icon | **Done** |
| 7 | Real audio-reactive visualizer (only if enabled). The capture it needs exists: `LyricAudio` | Next |

## Shared building blocks

- `DockTileRenderer` (Core Graphics) draws the disc, case, and Polaroid styles. `discParts` splits a disc into static
  layers and a print layer for the Mini Player's Core Animation `DiscView`, so the Dock icon and the Mini Player match.
- `MiniPlayerBackgroundView` (backgrounds) and `ProgressBar` are reusable. The notch and the menu bar player should use them.
- `VisualizerView` (Core Animation) is the visualizer for every surface. The decorative loop is baked into
  keyframes that the window server plays back: about 0.5% app CPU while playing, the same as with it off, and it
  freezes when paused. The first version used a 30 fps SwiftUI `Canvas` and cost 12%. Real audio would add a
  `VisualizerSource` case that pushes live levels onto the same layers.

- `TransportControls(secondary:maxWidth:)` adds the optional secondary buttons (`SecondaryButtons`, edited in
  Appearance) to any surface; the Mini Player and Dock companion use it, and the notch should too. Pass `maxWidth`:
  a wider row is scaled down as a whole, so the same buttons show at every widget size (Minimal grows to fit them). The menu bar keeps
  its fixed three buttons because its click mapping depends on that layout.
- `NotchController` keeps one `NotchWindowController` per chosen display. `NotchGeometry` reads the camera housing from
  `safeAreaInsets` and the auxiliary top areas; `NotchLayout` gives every phase (rest, compact, expanded) its size, so the
  view and the window agree. The window grows before the shape animates and shrinks after, so tracking stays exact and
  clicks outside the shape pass through. Song notifications in notch style (phase 6) can reuse `NotchView`.
- `LyricsService` publishes the current song's lyrics on `session.lyrics`, so any surface can show them;
  `CurrentLyricLine` is the reusable one-line view. `SongNotificationController` shows `SongBannerView` or a notch `peek`.
- `MenuBarController` adds the Controls and Player status items beside the Auralis icon, which is untouched. Their
  SwiftUI views reuse `TransportControls` (`compact`: equal buttons, larger glyphs), `InlineVisualizer`, `ControlStyle`
  and the visualizer palette (`Settings.palette`, with the menu bar's own color choice).

## Platform findings

- **Secondary playback support.** Buttons are enabled only from state a source actually reports
  (`PlaybackSnapshot.shuffle`, `repeatMode`, `favorite`, `volume`, `link`; `nil` = unsupported):

  | | Shuffle | Loop | Favorite | Volume | Link |
  |---|---|---|---|---|---|
  | Music (AppleScript, checked live) | ✓ | off / all / one | ✓ (`favorited`) | ✓ (Music's own) | no store/share URL exposed |
  | Spotify (AppleScript dictionary; not installed on this Mac, untested live) | ✓ | off / all (no repeat-one) | no like/save in dictionary | ✓ | `spotify:track:ID` → open.spotify.com |
  | Browsers & system Now Playing | – | – | – | – | – |

  Music applies shuffle and repeat changes a moment after the command returns, so the provider reads state again
  0.6 s later. MediaRemote has shuffle/repeat/like commands, but browser Media Sessions don't publish those states or a
  page URL, so nothing is offered rather than sending commands blind. Demo mode supports everything except Link.

- **Menu bar clicks.** On this macOS, a status item window receives every click located at the window's center, and
  `NSStatusBarButton` takes clicks without hit-testing its subviews. Hover tracking does get real positions. So the
  hosted SwiftUI view sits above the button, swallows clicks, and `MenuBarController.command(atTrailingOffset:)` picks
  the button from the pointer's real position. Items under the notch are hidden by macOS (or moved behind its overflow
  chevron), which is why the player's text width defaults to 160 pt.

- **Dock tile.** An app can only draw a picture into its own Dock tile (`NSDockTile`). Clicks, hover, and live views
  aren't possible there. Auralis is an `LSUIElement` agent, so the tile exists only while "Show Auralis in the Dock"
  switches it to `.regular`, which also puts it in ⌘-Tab. Animation means sending the Dock a new image each frame.
  Measured on this Mac at 10 fps: about 3% CPU in Auralis and 4% in the Dock process, with 0% when paused. That's why
  the spin stops when playback pauses. With Auralis not running, the icon goes back to the default. Fixing that would
  take an `NSDockTilePlugIn`, which can only redraw when the Dock asks.
- **Dock companion vs. Dock.** The companion remains a floating window placed beside the Dock. There's no supported
  API to embed views in the Dock. The supported integrations are the tile image, the badge, and the Dock menu (now used
  for playback controls).
- **Notch.** The resting shape sits inside the camera housing (invisible on the display, though screenshots show it).
  Displays without a notch get a pill at the top center; their resting state is a 3 pt hover strip on the top edge.
  `.canJoinAllSpaces` windows show in full-screen Spaces even without `.fullScreenAuxiliary`, so "Show over full-screen
  apps" off reads each display's current Space type (`CGSCopyManagedDisplaySpaces`, type 4 = full screen; private,
  read-only, loaded with `dlsym`) on every Space change. Synthetic pointer events can't enter the camera area itself,
  so hover was tested in the lower part of the notch and the sides.
- **Haptics (notch phase).** `NSHapticFeedbackManager` only reaches Force Touch trackpads, and only while a finger is on
  the trackpad. Offer it only for hover via a built-in or Magic Trackpad, and label it that way.
- **Audio-reactive visualizer.** On macOS 14.2+, Core Audio process taps (`AudioHardwareCreateProcessTap`) can read a
  player's output. They need the "System Audio Recording" permission, so they belong behind an explicit toggle.
  `LyricAudioCapture` already does this for Reactive lyrics (only the playing app, no sub-devices, started on demand,
  features stamped with when they're heard); phase 7 should feed `VisualizerSource` from the same `LyricAudio`.
- **Lyrics cache identity.** `LyricsService` remembers lyrics per recording (`LyricsIdentity`): title and artist, plus
  album and duration (within 2 s) when both sides report them. A source that omits them, like a browser session,
  still matches; a live take or another album's version doesn't.
- **Click margins.** The window server only passes clicks through fully transparent pixels, so a SwiftUI shadow in a
  widget's margin caught them. `WidgetWindowController` toggles `ignoresMouseEvents` from pointer moves (a tracking area
  on the window, a global mouse-moved monitor while the pointer is elsewhere; no permission needed), never while a
  button is held, so dragging and resizing keep the pointer.
- **Apple Music lyrics (Music's cache).** For songs playing in Music, `AppleMusicLyricsCache` reads the word-timed
  TTML Music already downloaded: `~/Library/Caches/com.apple.Music/Cache.db` (opened read-only) rows whose request is
  `syllable-lyrics`, bodies inline or in `fsCachedData/`. Every word has a begin and end; background vocals (`x-bg`)
  are skipped. Match = same title, artist and album (folded) and duration within 2 s, else rejected. Each cache row
  is decoded once (indexed by `entry_ID`); evicted rows are dropped. No network, no account data, no new permission
  (Auralis isn't sandboxed). Verified on macOS 27.0.1 / Music 1.7: 3 of 3 songs played were cached; for "Breathe"
  Apple's line times were within 0.09 s (median) of LRCLIB's. The format is private and undocumented, so it may break
  with an update; it falls back to the other sources and says why. Not App Store compatible (sandbox), and using
  Apple's licensed lyrics in a distributed app needs legal review. The researched alternative (lyric-player) drives
  music.apple.com's MusicKit with the user's signed-in session: a private, authenticated endpoint, not used.
- **Lyrics.** Spotify licenses its lyrics (Musixmatch) and shares them with no other app; private endpoints aren't
  used. Music's AppleScript `lyrics` is empty for streamed tracks; it has lyrics saved in
  Get Info for your own files, and Auralis also reads a `.lrc` file beside a local track. Online lookup uses LRCLIB
  (lrclib.net): free, open, documented API (no key, a User-Agent requested), timed LRC. Its lyrics are user-contributed
  and not licensed from publishers, so it's an explicit opt-in that discloses what's sent; a commercial release would
  need a licensed provider (Musixmatch or LyricFind agreements and keys). Exact `/api/get` needs album and duration
  to match, so `/api/search` (within 3 s) is the fallback. Lyrics views wake only when a line starts
  (`LyricLine.schedule`); polling at 4 Hz cost about 10% CPU.
- **Lyric sync.** Lines lit seconds late, or two at once, from three causes, each measured on real Music playback
  with the numbers-only `LyricTiming` log: (1) waking exactly on a line's start rounded back before it ~49% of the
  time (fixed with a 5 ms margin); (2) SwiftUI's `TimelineView(.explicit)` kept firing a schedule made before a seek,
  so `LyricCursor` now computes the line from playback and re-arms one timer on every change; (3) Music and Spotify
  don't announce seeks, so a seek showed only at the 10 s fallback poll. Now a disagreeing system Now Playing session
  for the same app triggers an immediate re-read, and while timed lyrics are shown the player is re-read every 2 s
  (~0.3% of a core in Music). AppleScript positions are stamped mid-call, not after the reply and artwork fetch.
  After: lines light 11-29 ms after they start, a seek shows in ~0.7 s.
- **Vocal pacing.** Progressive illumination only ever crosses a word over its own timed duration (word start to end
  stamp, else to the next word), so held words fill slowly and pauses aren't filled. Line-timed lyrics (LRCLIB) light
  the whole line: the estimated line sweep was removed because it looked like word timing it didn't have. Held notes
  swell slightly with a glow that follows the note; no pulsing. Smoothness changes edge softness and easing only.
  The lyric offset is applied once, in `LyricsModel.playback`, so every display shifts identically.
- **Edge Lyrics.** A non-activating panel whose frame is only the banner (plus a 10 pt gap) or, hidden, a 44 pt handle
  strip; the slide happens inside it, so it's clipped at the display edge and never shows on a neighboring display.
  Two-finger swipes are trackpad scroll events with phases (no Accessibility/Input Monitoring). Two findings from
  live testing: the window must set `ignoresMouseEvents = false` and hit-test its whole frame, or the rest of a swipe
  falls through to the app below once the banner slides out from under the pointer; and macOS delivers no scroll
  events to app windows within ~16 pt of a screen edge, so the handle sits just inside that. Lines come from the same
  `FollowingLyrics` cursor and `LyricLineView`; when hidden, the banner isn't rendered at all.
- **Animated lyrics.** Word or syllable timing comes only from enhanced LRC (`<mm:ss.xx>` stamps), mostly local `.lrc`
  files; LRCLIB is line-timed. Line-timed lyrics light a whole line, or sweep at an estimated ~13 characters/s when
  the user opts in, and the window labels "word timing" or "line timing" so nothing is passed off as following the
  voice. `LyricLineLayerView` draws each line once (Core Text into layer contents); the sung line gets per-row bright
  and blurred-glow images revealed by gradient masks whose `position.x` is a `CAKeyframeAnimation` built by
  `LyricSweep.keyframes`, so the window server plays the sweep. Word-timed lines get a layer per word instead, so a
  held note can swell without the line underneath showing through. Every animation sits on a per-line "stage" layer
  whose local time is the song position (`beginTime` now, `timeOffset` = position, `speed` = rate, 0 when paused):
  animations are built once at song timestamps and a pause, seek, speed change or drift over 0.12 s only moves the
  clock. (On an animation itself `timeOffset` wraps and leaves it stuck partway; on the clock layer it doesn't.)
  Reduce Motion shows a static highlight with no scaling. The settings preview uses the same view with made-up timing.
- **Held notes.** A word swells, lifts, glows and pulses only when the lyrics give it an end time (an LRC end stamp
  right after it; TTML has begin and end per syllable) and it lasts at least 0.9 s and 0.15 s a letter. The next
  word's start isn't used as an end: in 7 syllable-timed Apple Music songs cached on the dev Mac, 3% of syllable
  boundaries had a rest of 0.15-1.55 s, which would read as held notes.
- **Song notifications.** In-app banners or the notch, not macOS notifications (those would need the Notification
  permission and can't show the notch style). `NotificationTrigger` compares songs by normalized title only, so source
  switches and metadata refreshes don't repeat; the same song isn't announced twice within 10 s, a stop under 2 s isn't
  a new start, and nothing is announced during the first 4 s after launch.
