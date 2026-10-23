# Auralis

*Aura: a macbook app that lets you OWN your software. Customize your home screen mac to make it your own.*

A native macOS (Swift, SwiftUI, AppKit) menu bar utility for whatever music is playing, inspired by Seelen UI:

- **Mini Player** (formerly the artwork widget): a floating, resizable player in 11 layouts, from the original album cover to spinning discs and compact bars, or a Finder-style desktop item.
- **Dock companion**: a compact `[Art] [Title / Artist] [⏮ ⏯ ⏭]` bar that places itself next to the Dock.
- **Synchronized lyrics**: Apple Music's own word timing, Sweep / Fade / Static styles and audio-reactive effects, in a
  Lyrics Window, Edge Lyrics banner, the notch, the Mini Player, or a fullscreen Unified Player.
- Also: Dynamic Notch, menu bar player, Dock icon artwork, decorative visualizer, song notifications.

No Electron, no web views, no third-party dependencies.

## Build

Requirements: macOS 14+ (developed on macOS 27.0.1 / Xcode 27 / Swift 6.4, Apple Silicon), [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
cd ~/Developer/Auralis
xcodegen generate                       # creates Auralis.xcodeproj from project.yml
xcodebuild -project Auralis.xcodeproj -scheme Auralis -configuration Release \
  -derivedDataPath build -destination 'platform=macOS,arch=arm64' build
open build/Build/Products/Release/Auralis.app
```

Tests: same command with `-configuration Debug ... test`.

Signing uses the local "Apple Development" certificate (team `UHDS4989DY`, manual signing, no provisioning
profile). A stable signature matters: macOS ties the Automation permission to it, so ad-hoc builds would
re-prompt after every rebuild. To build on another machine, change `DEVELOPMENT_TEAM` in `project.yml`.

Headless check of what every provider sees:

```sh
build/Build/Products/Release/Auralis.app/Contents/MacOS/Auralis --diagnose
build/Build/Products/Release/Auralis.app/Contents/MacOS/Auralis --diagnose --send next   # or togglePlayPause, play, pause, previous
build/Build/Products/Release/Auralis.app/Contents/MacOS/Auralis --listen com.apple.Music 10  # reactive lyrics' audio numbers, lag, CPU
```

`AURALIS_MOTION_PROBE=1` in the environment logs how smoothly lyric lines move each display frame
(`log stream --predicate 'category == "LyricMotion"'`); off, it costs nothing.

## Supported players

| Source | How | Notes |
|---|---|---|
| Apple Music | AppleScript (Apple Events), refreshed on `com.apple.Music.playerInfo` notifications | Needs Automation permission. Artwork from `raw data of artwork`; falls back to system Now Playing artwork when AppleScript has none (some streamed tracks). |
| Spotify desktop | AppleScript, refreshed on `com.spotify.client.PlaybackStateChanged` | No Premium or API keys needed. Artwork via the track's `artwork url`, disk-cached. **Not tested here: Spotify isn't installed on this Mac.** |
| YouTube, YouTube Music, other browser media (Chrome, Safari, …) | System Now Playing (MediaRemote) through a helper | Whatever the browser publishes via the Media Session API: title, artist, album, artwork, position, play/pause/next/previous. The source is shown as the browser name; YouTube and YouTube Music can't be told apart. |

Auralis never launches a player: scripts run only when the target app is already running.

### Source selection

Automatic mode keeps the current source while it plays (no flapping). When it stops, Auralis switches to
the highest-priority playing source (Spotify › Music › browsers/system), otherwise keeps the paused current
session, otherwise picks the most recently updated one. A system Now Playing session that duplicates Spotify
or Music is ignored in favor of the dedicated provider. Sessions not refreshed for 30 s are treated as stale.
Manual mode (Settings › General) pins one source and shows "Nothing Playing" when that source is idle.

### How system Now Playing works (and why it's fragile)

`MediaRemote` is a private framework. Since macOS 15.4 it only answers Apple-entitled processes; tested on
this Mac, a direct call from Auralis returns nothing. Auralis ships a small helper dylib
(`Helper/NowPlayingHelper.m`) that runs inside Apple's `/usr/bin/perl`, which macOS still serves. This is
the approach of the open-source `ungive/mediaremote-adapter`. The helper streams JSON lines over a pipe and
takes `play|pause|toggle|next|previous|refresh` on stdin. It exits when Auralis quits, and Auralis restarts
it if it crashes (giving up after 3 exits in 2 minutes).

No privilege escalation is involved, and it only reads what Control Center's Now Playing already shows. It is
**unsupported by Apple and may break in a future macOS update**. Diagnostics then shows an error, and the
Spotify/Music providers keep working. You can turn it off in Settings › General.

A fallback was designed but **not implemented**, because the helper works here: an opt-in browser extension
that reads `navigator.mediaSession.metadata` and talks to a local native-messaging host, which forwards to
Auralis. This would sit behind the same `MusicProvider` protocol.

## Permissions

- **Automation → Music / Spotify.** macOS asks the first time Auralis talks to each app. If you denied it:
  System Settings › Privacy & Security › Automation › Auralis. Settings › Diagnostics shows the state and has
  "Request Access" / "Open Automation Settings" buttons. (`NSAppleEventsUsageDescription` and the
  `com.apple.security.automation.apple-events` entitlement are included; the app is not sandboxed, because
  the sandbox would block the Now Playing helper.)
- **No Accessibility or Screen Recording access needed.** The global shortcut uses Carbon `RegisterEventHotKey`.
  Accessibility is optional: if allowed (Dock Companion tab), Auralis reads the Dock icon bar's size, nothing else.
- **The Dock companion follows the Dock between displays.** The Dock's display is read from the Dock's own window
  (no permission). macOS posts no notification when the Dock changes displays, so Auralis re-checks when the
  cursor pushes against a screen's Dock edge (how the Dock moves), plus on display and app launch/quit changes. No polling timer.
  Moving between displays fades out and back in with a short rise: with "Displays have separate Spaces" (the macOS
  default) a window can't straddle two displays, so a sliding move would be cut off at the display edge.
- **While placed next to the Dock, the companion shows and hides with it** (auto-hide, full-screen apps). Whether
  the Dock is showing is read from its window's on-screen state; the check runs when the cursor enters or leaves the
  Dock area or a Space changes, so it trails the Dock by roughly 0.3–0.5 s. A manually placed companion always shows.
- **System Audio Recording** (only with Reactive lyrics on, Settings › Lyrics & Notifications): a Core Audio process tap on the
  playing app alone, analyzed in memory, never recorded, saved or sent. Without it, effects say why they're inactive
  and lyrics still play normally.
- **Launch at login** uses `SMAppService`. If macOS asks for approval: System Settings › General › Login Items.

## Features

- Menu bar icon: current track, source, play/pause/next/previous, show/hide each widget, hide all widgets,
  disable click-through, refresh detection, settings, quit.
- Global show/hide shortcut, default ⌃⌥M, customizable (with an error message if another app already uses it).
- **Mini Player**: borderless transparent non-activating panel (never takes keyboard focus). It drags anywhere and
  resizes from a corner grip (Size 120–600 scales every layout in proportion). Layouts:
  - **Square**: the original artwork widget, unchanged and still the default. Title/artist over, below, or hidden.
  - **Rounded**: artwork with concentric rounded corners on a card, caption below.
  - **CD, Spinning CD, Vinyl, Spinning Vinyl**: drawn with the Dock icon's renderer.
  - **Horizontal**: artwork, title/artist, and a progress bar with times, plus controls.
  - **Slim**: a single line.
  - **Vertical**: a full player card.
  - **Minimal**: artwork and controls only.
  - **Simple**: text only.

  Backgrounds for every layout except Square: Album Artwork (blurred cover), Frosted Glass, Liquid Glass
  (`NSGlassEffectView` on macOS 26+), Gradient Blur (the cover's average color), Solid, and Transparent (light text
  with a shadow). Settings only shows the options that apply to the chosen layout, under a live preview. Spinning discs
  are turned by Core Animation in the window server: under 1% CPU for Auralis while spinning, and they freeze at their
  current angle when playback pauses. Existing options still apply: corner radius, opacity, controls (hover/always/never),
  optional glow tinted by the cover's average color, and click-through with a confirmation dialog.
- **Dock companion**: adjustable width/height and corner radius. Backgrounds: Glass (`NSGlassEffectView`
  on macOS 26+), Blur, Solid, or None. Artist, artwork, and controls can each be toggled. Automatic placement
  beside a bottom, left, or right Dock, with fine-tune offsets; it falls back to centered above the Dock when
  there's no room beside it. Dragging it switches to manual placement; "Snap to Dock" in its context menu
  switches back.
- **Dock icon** (off by default): "Show Auralis in the Dock" puts Auralis in the Dock and ⌘-Tab, and paints the
  current artwork onto its icon as square artwork, a CD, a vinyl record, a jewel case, or a Polaroid. CD and vinyl can
  spin while music plays (10 fps, speed follows Appearance › Animation speed) and stop when paused. Right-clicking the
  icon shows the track and playback controls. Clicking it opens Settings. With nothing playing it shows the default icon.
- **Visualizer** (off by default, separately for the Mini Player and the Dock companion): Bars, Waveform, Dots
  (LED columns), or Lines. It can sit beside the title, along the bottom, or behind everything, at 0.5–2× size. Colors
  can match the album artwork, follow the system accent color, or use a custom color. Speed is shared (Appearance ›
  Visualizer). It's a **decorative animation**, not driven by the audio: it plays while music plays, settles when
  paused, and goes flat when stopped. Core Animation plays it, so it adds almost no CPU.
- **Lyrics** (off by default; Settings › Lyrics & Notifications). Sources, best first: Music's own word-timed lyrics
  from its local cache (Apple Music playback), a `.lrc` beside a local track, lyrics saved in Music, then LRCLIB
  (opt-in, line-timed). Lyrics are remembered per recording: the same title and artist on another album or at
  another length (a live take, a remix) is looked up again. Offset, font, color, weight, alignment.
  - **Styles**: Sweep (the fill follows each word's timing), Fade, Static. Held notes swell (Swell Size).
  - **Reactive lyrics** (Off / Manual / Dynamic): Swell, Jitter, Radiance, Wave, Impact and Shimmer driven by the
    playing app's audio; Dynamic picks levels from loudness, bass, flux and onsets. Timing always comes from the lyrics;
    audio never moves a word.
  - **Surfaces**: Lyrics Window, a caption under the Mini Player, the notch, Edge Lyrics, Unified Player. Lines glide
    with one Core Animation stack shared by every surface.
- **Edge Lyrics**: a banner on the left or right screen edge. Two-finger swipe toward the edge hides it to a handle;
  swipe in (reveal zone: handle only, medium, large) or click to bring it back. Drag to move along the edge, drag
  its edges to resize up to the whole screen, which opens Unified Player.
- **Unified Player**: native fullscreen on the Edge Lyrics display with artwork, title, progress and controls beside
  or above the synced lyrics. While it shows, the other lyric and player windows step aside, unchanged. Esc, the
  green button or ⌃⌘F leave it.
- **Dynamic Notch**: a compact player in the camera housing that opens on hover or click (pill on notch-less displays).
- **Menu bar**: optional Controls and Player items beside the Auralis icon.
- **Secondary buttons**: Shuffle, Loop, Favorite, Volume, Copy Song Link where the source supports them.
- **Scrolling text** for long titles and artists, per surface. Song notifications as a banner or in the notch.
- Window modes per widget: Desktop (behind windows), Normal, Always on top. Optionally on all Spaces, and
  optionally over full-screen apps (`.fullScreenAuxiliary` + `.canJoinAllApplications`). Otherwise the
  widget is `.auxiliary`, which keeps it out of Stage Manager sets.
- Positions are saved per display (top-left anchored). If a monitor is unplugged, the widget moves onto
  the main screen without losing its saved spot, and returns when the monitor comes back.
- Context menu on each widget: lock/unlock, click-through, reset position and size, hide, settings.
- Appearance: Light, Dark (default), or Automatic theme; accent color; animation speed; font style; bold titles.
- Demo mode: generated tracks and artwork, labelled "Auralis Demo", for trying the UI with nothing playing.
  Normal mode never shows placeholder covers; a track without artwork shows a neutral note tile and its metadata.
- Diagnostics tab and `--diagnose` CLI.

## Architecture

| File | Role |
|---|---|
| `Playback.swift` | `PlaybackSnapshot` (normalized model; missing data stays `nil`), `SourceSelection` (pure selection logic) |
| `MusicSessionManager.swift` | `MusicProvider` protocol, session manager (selection, artwork, command routing), `DemoProvider` |
| `ScriptableAppProvider.swift` | Spotify and Apple Music via AppleScript on a background queue |
| `SystemNowPlayingProvider.swift` + `Helper/NowPlayingHelper.m` | System Now Playing via the perl-hosted helper |
| `ArtworkManager.swift` | Memory cache (24 images) and disk cache (60 files, LRU) for URL artwork; average color |
| `Settings.swift` | `Settings` (Codable, one JSON blob in UserDefaults; new keys merge with defaults), `SettingsStore` |
| `Layout.swift` | `WidgetLayoutStore` (per-display placement and restore) and `DockPositionManager` (Dock geometry) |
| `WidgetWindows.swift` | `WidgetPanel`, `WidgetWindowController` (levels, Spaces, click-through, persistence), artwork and Dock controllers |
| `MiniPlayer.swift` | Mini Player layouts (`MiniPlayerMetrics` shared by the view and window controller), backgrounds, progress bar, Core Animation `DiscView` |
| `Visualizer.swift` | `VisualizerSource` (decorative levels; the hook for real audio later), Core Animation `VisualizerView`, placements |
| `DockTile.swift` | `DockTileRenderer` (Core Graphics icon styles; static disc layers cached) and `DockTileController` (activation policy, spin timer) |
| `WidgetViews.swift` | SwiftUI views and AppKit bridges (drag/hover/menu layer, resize grip, glass/blur backdrop) |
| `DesktopItem.swift` | Mini Player Desktop mode: follows Finder's desktop grid and View Options |
| `SpinClock.swift`, `Marquee.swift` | One rotation timeline for every spinning disc; scrolling text |
| `MenuBar.swift`, `Notch.swift`, `Notifications.swift` | Menu bar Controls/Player items, Dynamic Notch, song notifications |
| `Lyrics.swift` | Lyric model, LRC parser, LRCLIB, `LyricsService` (source order, per-recording cache), `LyricCursor`, Lyrics Window |
| `AppleMusicLyrics.swift` | Read-only reader for Music's cached word-timed TTML |
| `LyricsHighlight.swift` | Lyric styles and layers (`LyricLineLayerView`), sweep keyframes, `LyricStack` glide |
| `LyricAudio.swift`, `LyricReactor.swift` | Per-app audio capture and features; reactive effect levels (Manual / Dynamic) |
| `EdgeLyrics.swift`, `UnifiedPlayer.swift` | Edge Lyrics banner (layout, swipes, resize); fullscreen Unified Player |
| `LyricMotionProbe.swift` | Opt-in frame-by-frame lyric motion log |
| `SettingsView.swift`, `GlobalShortcutManager.swift`, `AuralisApp.swift` | Settings UI, hotkey, app entry/coordinator/menu bar, `--diagnose`/`--listen` |

The playback controller and the provider-priority logic live inside the session manager and `SourceSelection`;
separate classes would add a layer without adding behavior.

Performance: providers are event-driven (distributed notifications, MediaRemote notifications), with one
shared 10 s fallback refresh. AppleScript and artwork decoding run off the main thread. The artwork glow
color is computed once per cover. The Square layout's progress line ticks only while hovered. The progress bars in the Horizontal, Vertical, and Simple layouts tick once a second while playing and stop when paused.

## Known limitations

- System Now Playing depends on an unsupported mechanism (see above).
- Without Accessibility access, the Dock's length is **estimated** from Dock preferences and running apps, and on
  secondary displays (or with auto-hide) its height is estimated from the tile size. Use the Fine-tune X/Y
  sliders if the companion is a little off. Magnification is ignored.
- With "Show over full-screen apps", the widget joins other apps' full-screen Spaces where macOS allows it;
  macOS doesn't allow overlays in every exclusive full-screen mode (for example some games).
- Music's AppleScript `previous track` restarts the current track in some playback contexts (seen with
  streamed tracks); Auralis passes the command through unchanged.
- The transparent margin around the Mini Player, Dock companion, Lyrics Window and desktop item (where shadows
  and glow are drawn) passes clicks to the window underneath: the window ignores the mouse while the pointer is over
  it. The Dock companion keeps its 6 pt grab ring. Edge Lyrics takes clicks in its whole window by design (a swipe
  must keep landing while the banner slides), and a song banner's 16 pt margin still catches clicks for the few
  seconds it shows.
- Music's lyrics cache and the MediaRemote helper are private and undocumented; either may break with a macOS or
  Music update. Lyrics then fall back to the other sources and Diagnostics says why. Apple's and LRCLIB's lyrics
  aren't licensed for redistribution: a commercial release needs a licensed provider. Spotify shares no lyrics.
- Reactive lyrics need System Audio Recording permission; the decorative visualizer still doesn't follow the audio.
- The Dock icon is a picture the Dock draws, so nothing interactive can run inside it, and it returns to the default
  icon when Auralis quits. A spinning disc costs about 3% CPU in Auralis plus 4% in the Dock process (measured on
  Apple Silicon), only while playing. Static styles cost nothing between track changes. See `ROADMAP.md`.
- Spotify support is written against Spotify's documented AppleScript dictionary but **was not run here**
  (Spotify isn't installed).

## Troubleshooting

| Symptom | Fix |
|---|---|
| "Nothing Playing" with Music/Spotify playing | Settings › Diagnostics. If permission is denied, enable Auralis under Automation in System Settings. Then use Refresh Music Detection. |
| Browser media not detected | Diagnostics › Browsers. Check "Browser & system Now Playing" is on. Check that Control Center's Now Playing shows the media; if it doesn't, the browser isn't publishing it. |
| A widget ignores clicks | Click-through is on: menu bar › Disable Click-Through, or Settings. |
| Menu bar icon missing | Open Auralis again from Finder or Spotlight to get Settings, and turn on "Show menu bar icon". On macOS 26+ also check System Settings › Menu Bar to confirm Auralis is allowed. |
| A widget is off screen | Its context menu or Settings › Reset Position and Size; or `defaults delete com.alemartinez.Auralis` to reset everything. |
| Shortcut doesn't work | Settings › General shows an error if another app owns the combination; record a different one. |
