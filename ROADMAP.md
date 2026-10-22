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
| 5 | Dynamic notch: live activity, hover/click expansion, per-display, sizes, notch-less fallback; reuse `TransportControls(secondary:)` | Next |
| 6 | Song notifications (standard or notch-style), then lyrics | |
| 7 | Real audio-reactive visualizer (only if enabled; investigate first) | |

## Shared building blocks

- `DockTileRenderer` (Core Graphics) draws the disc, case, and Polaroid styles. `discParts` splits a disc into static
  layers and a print layer for the Mini Player's Core Animation `DiscView`, so the Dock icon and the Mini Player match.
- `MiniPlayerBackgroundView` (backgrounds) and `ProgressBar` are reusable. The notch and the menu bar player should use them.
- `VisualizerView` (Core Animation) is the visualizer for every surface. The decorative loop is baked into
  keyframes that the window server plays back: about 0.5% app CPU while playing, the same as with it off, and it
  freezes when paused. The first version used a 30 fps SwiftUI `Canvas` and cost 12%. Real audio would add a
  `VisualizerSource` case that pushes live levels onto the same layers.

- `TransportControls(secondary:maxWidth:)` adds the optional secondary buttons (`SecondaryButtons`, edited in
  Appearance) to any surface; the Mini Player and Dock companion use it, and the notch should too. Narrow rows fall
  back through `SecondaryButtons.variants` (the fuller side loses its outermost button first). Beside flexible
  content, pass `maxWidth`, since a stack would otherwise give the controls only an even share. The menu bar keeps
  its fixed three buttons because its click mapping depends on that layout.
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
- **Haptics (notch phase).** `NSHapticFeedbackManager` only reaches Force Touch trackpads, and only while a finger is on
  the trackpad. Offer it only for hover via a built-in or Magic Trackpad, and label it that way.
- **Audio-reactive visualizer.** On macOS 14.2+, Core Audio process taps (`AudioHardwareCreateProcessTap`) can read a
  player's output. They need the "System Audio Recording" permission, so they belong behind an explicit toggle. The
  decorative mode comes first.
- **Lyrics.** Neither Apple Music nor Spotify exposes synced lyrics publicly. Music's AppleScript `lyrics` property returns only
  embedded (usually local-file) lyrics. Third-party lyric APIs need licensing review before shipping.
