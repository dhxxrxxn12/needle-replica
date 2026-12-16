# Needle (needlemac.com) — REA analysis of the shipped macOS app

Clean-room rebuild notes. Evidence gathered statically with REA (`inspect_artifact`,
`open_bundle_resources`/`inspect_plist`, `list_architectures`, `inspect_macho`) plus
read-only inventory of the bundle. The app binary was **not executed**.

## Artifact identity (observed, REA Evidence)

| Item | Value |
|---|---|
| DMG | `Needle.dmg`, 81,763,840 bytes, SHA-256 `cd80453ef4aa7f1a17cf376d9182c5047609ce55a5539eb949f55152f5e91bb3` (REA `inspect_artifact`, format `dmg`, 285 nodes) |
| App bundle | `app.needle.mac` v1.7 (build 21), `LSUIElement=true` (menu-bar agent), min macOS 14.0 (REA `inspect_plist`) |
| Executable | Mach-O 64-bit **arm64 thin**, SHA-256 `432f41bab2655d1c9e272825dda64f13c2b882026acddae908857ccd1b9c8615`, UUID `574D3AD4-2F5C-3962-956B-A14241F4FC9C` (REA `inspect_macho`: 67 deps, 2,496 imports) |
| Signing | Developer ID `Olga Vasylenko (RLNAUCTYKK)`, notarization stapled, hardened runtime |
| Deep provider | **None installed** (Ghidra/Hopper/IDA/Kuna unavailable) → no decompilation/pseudocode; analysis is metadata, strings, resources and site behaviour |

## What the app is (from site + WhatsNew.json + plist strings)

A notch/top-of-screen "island" music player for Spotify & Apple Music, plus:

- **Island pages** (strings: `island-player`, `island-weather`, `island-volume`,
  `island-headphones`, `island-peek`, `island-face-*`): player page, weather page
  (MET Norway `api.met.no` locationforecast), calendar events (EventKit), camera
  mirror, Face Unlock (Vision + Keychain), AirPods connect/battery, volume &
  brightness edge sliders (DisplayServices symbols present), Clock-app timer ring.
  Notch-aware geometry (`islandNotchCover`, Caveat/Adaptive, "Simulate Notch",
  Floating vs Classic modes in `IslandShapeChoice`).
- **Now Playing sources**: bundled **MediaRemoteAdapter** framework (BSD-3, Jonas van den
  Berg; `mediaremote-adapter.pl` + test client) streaming `MRMediaRemote`
  now-playing for *any* app/browser; AppleScript control of Spotify
  (`com.spotify.client`) and Music (`com.apple.Music`) for play/pause/next/like/shuffle;
  Safari extension (`NeedleSafari.appex`, MV3, `nativeMessaging`) reporting Safari videos;
  YouTube thumbnails via `i.ytimg.com`.
- **Lyrics**: `LyricsEngine` fetching synced lyrics from **lrclib.net**, rendered
  word-by-word via a Metal shader (`Contents/Resources/LyricsShaders/words.metal`),
  styles incl. Lens (`LensView`), Stars/constellation, Terminal (`CodeLine`), Aura.
- **Desktop**: turntable (`VinylView`), sleeve, aura scenes behind windows
  (`DesktopSceneController`); live wallpapers (`.metal` shaders + previews `.mp4`,
  `LiveSceneView`), painted wallpapers (`WallpaperStore`, 90+; NewYear set), motion
  album covers (`motion-covers.json`, 19 `.mp4` covers observed).
- **Beat Glow**: screen-edge light pulsing to audio (`BeatGlowController`, audio-capture
  usage string, per-band EQ names in strings).
- **Extras**: "Michael" typing keycap with per-key sounds (`KeySoundEngine`, `office/` +
  `retro/` `.caf` sets), listening diary (`TaskStore`/`TrayStore` names), license
  code sheet + trial offer (`CodeSheet`, `TrialOfferController` — **not** replicated/bypassed),
  update check against `needlemac.com/download/update.json`, artwork via iTunes Search API.
- **Frameworks linked** (otool): SwiftUI, AppKit, Metal/MetalKit, SceneKit, Vision,
  EventKit, CoreLocation, AVFoundation, CoreAudio/AudioToolbox, CryptoKit, Security,
  ServiceManagement, SafariServices, IOKit, Accelerate.

## Clone scope (`app/` in this repo)

Clean-room functional clone (“Needle Replica”), own code/UI text/assets:

- ✅ Notch-aware floating island (collapsed peek / expanded page), hover & click.
- ✅ Real now-playing from Spotify/Music via AppleScript (only when those apps are
  already running — never launches them), play/pause/next/previous/shuffle.
- ✅ Demo-track fallback (clearly labelled) so the UI works with nothing playing.
- ✅ Synced lyrics from LRCLIB (LRC parse, current-line highlighting), built-in demo lines.
- ✅ Weather page (MET Norway), calendar page (EventKit, permission-gated).
- ✅ Desktop turntable + aura windows behind other windows (toggle).
- ✅ Volume slider (CoreAudio default output), menu-bar item, settings window,
  launch-at-login (SMAppService), beat-glow rim (timing pulse, toggle).
- ⚠️ Lock-screen is a **preview window only** (third-party apps cannot replace the real
  login/lock screen).
- ❌ Not replicated: Face Unlock, Safari/Chrome video capture, MediaRemote private-API
  streaming for arbitrary apps, real audio-beat analysis, AirPods battery, motion covers,
  live-wallpaper shader packs, keycap sounds/Michael, listening diary, license/trial logic.

## Decompiled findings (Ghidra 12.2 via REA, added later)

Ghidra 12.2 was installed locally (JDK 25; the arm64 native decompiler was built
from the included sources per REA's docs, since the release zip ships only
linux/win decompilers) and registered with REA (`rea doctor --provider ghidra`
healthy; checkpoint in `evidence/ghidra-checkpoints/`, pseudocode in
`evidence/ghidra/*.c`). Recovered exactly:

- **Island animations** (`Island` statics): open `spring(0.4, 0.66)`,
  peek `spring(0.3, 0.68)`, close `spring(0.3, 0.95)`, songGrow `spring(0.32, 0.72)`.
- **Collapsed geometry** (`NotchGeometry.of`): floating pill **68×24** centred,
  6pt below top edge; compact/simulated notch **140** wide (midX−70) with height
  `max(menuBarHeight, 24)`; simulated-notch variant **164×30** (midX−82).
  Real-notch mode uses the screen's actual notch rect.
- **`NotchView.inset` = `plateCorner` = 20.0** (expanded plate corner radius).
- **`NotchIslandController.update(locked:music:)`** logic: on lock it stops the
  camera mirror and moves the island to the lock screen (`moveIsland(toLockScreen:)`);
  on unlock it closes with the close animation; when music starts it plays the
  songGrow animation. Pause collapses the island back to the bare notch.

442 Swift types were inventoried from 23,936 demangled symbols
(`evidence/needle-symbols-*.txt`); key types include `NotchIslandController`,
`IslandState`, `SystemNowPlaying`, `LyricsEngine`, `Forecast`, `Licensing`.

### Lyrics word timing, level follower, beat glow (second decompile pass)

Also decompiled (`evidence/ghidra/*.c`): `NowPlaying.parseLRC` (line splitting),
`WordClock.init/shown/line`, `LyricsEngine.draws`, `LyricsLevelsFollower.follow`,
`BeatListener.start`, `BeatGlowController.update`, `DesktopSceneModel.init`,
`VinylView` init/body, `DesktopSceneView.init`.

- **WordClock.shown(i)** — future word fades in from 0.45 s *before* its start
  over 0.3 s (words ≤1.8 s long stay fully shown); the singing word holds until
  0.7 s after its end, then fades over 0.35 s unless the next word begins within
  1.8 s. `WordClock.init` binary-searches the last word with `start ≤ position`.
- **LyricsLevelsFollower.follow(levels, seconds)** — inputs sanitised (bands
  clamped to [0, 1.4], kick [0, 1], heard-peak [0, 1.6]); integrated in 1/240 s
  substeps with per-band springs (semi-implicit Euler):
  bass k=174.0998 c=14.514157, mid k=404.25894 c=28.952917,
  treble k=986.96027 c=53.407074. Heard peak decays as exp(−dt/0.035);
  loudness normalisation `(maxBand − 0.03) / 0.15` clamped to [0, 1].
- **BeatListener** taps audio at 48 kHz (FFT-based band levels > `Levels` with
  bass/mid/treble/kick/beatStrength). **BeatGlowController.update** shows the
  edge glow only when playing (or locked with glow-on-lock), stops the listener
  otherwise, and refreshes colours from the cover.
- Vinyl spin rate comes from a caller-supplied `fps` (no literal recovered);
  the clone uses standard 33⅓ rpm = 200°/s, noted as an assumption.

The clone implements the WordClock ramps with proportionally interpolated word
times (enhanced-LRC `<mm:ss.xx>` tags honoured when present), and the exact
follower springs.

### BeatListener.measure — the audio analysis itself (decompiled)

- Mono mixdown of the tap's buffers, then two cascaded one-pole lowpasses:
  deep path **α = 0.015**, mid path **α = 0.23** (recovered float constants
  `0x3c75c28f`, `0x3e6b851f`).
- Energies per buffer: bass = mean(LPdeep²), mid = mean((LPdeep−LPmid)²),
  treble = mean((x−LPdeep)²). Running per-band peaks decay ×0.9975/buffer
  (floor 0.0002); band level = `min(rms/peak, 1.4)`.
- Beat detection on bass mean-square energy: running average
  `avg = E·0.015 + avg·0.985` per buffer; a beat fires when `E > 2e-6`,
  `E > avg·1.45`, and >0.2 s since the last beat; strength
  `min((E/avg − 1.45)/3 + 0.4, 1)`, dispatched to the main queue (`onBeat`).
- Desktop scene switch (`DesktopSceneView.body`) has five internal scenes:
  Turntable, Sleeve, Aura, Words, Voxel. The clone implements the first four
  (Sleeve = record slides out of the cover; Words = sung line large on the
  desktop); the 3D Voxel scene is not replicated.

The clone's `BeatMeasure` implements this algorithm verbatim over a public
ScreenCaptureKit audio tap (48 kHz stereo, mono mixdown) — a synthetic-signal
test of the transcription detects transient kicks with strength saturating at
1.0. Capture needs Screen Recording permission (Settings → Privacy &
Security → Screen & Audio Recording); without it, or with the setting off,
the follower is driven by simulated levels as before.

### Weather symbols, forecast page, lyrics styles, Aurora scene (third pass)

- **`WeatherSymbol.of` + `IslandForecast.sky`** — MET symbol mapping recovered
  branch-for-branch (night via `_night`/`_polartwilight` suffix; thunder →
  `cloud.bolt.rain.fill`, sleet → `cloud.sleet.fill`, snow → `cloud.snow.fill`,
  heavyrain/rain/showers → `cloud.heavyrain.fill` / `cloud.rain.fill`
  (moon variants at night), clearsky+fair → `moon.fill`/`sun.min.fill`
  (sky() rewrites to `sun.max.fill`), partlycloudy → `cloud.moon.fill`/
  `cloud.sun.fill`, fog → `cloud.fog.fill`, clearsky default →
  `moon.stars.fill`/`sun.max.fill`). Clone implements this mapping, a
  24-hour strip with temperature-positioned labels, and a 10-day view.
- **Lyrics styles** — scene types recovered (`LensView`, `CodeLine` terminal,
  classic words). Clone implements Classic / Lens (focus word sharp+scaled,
  others dimmed+blurred) / Terminal (monospaced typed lines), all on the
  decompiled WordClock ramps.
- **`AuroraField.step`** — per-band envelopes (attack `min(dt*0.6,1)`,
  release `pow(0.9,dt)` bass/treble, `pow(0.97,dt)` mid, clamp 1.3), slow
  bass baseline (`dt*0.02`), beat pulse `min(beatStrength*0.5 +
  pow(max(bass-baseline*1.05,0)*2.4, 1.2), 1.3)` decaying `pow(0.9,dt)`,
  rings spawned when pulse > 0.3 (0.25 s throttle). Clone implements this
  as a full-screen desktop-level Canvas scene (ribbed aurora bands + beat
  rings + twinkling stars).
- Desktop scene switch recovered in full: Turntable, Sleeve, Aura, Words,
  Voxel — clone implements the first four.

### Remaining scenes (fourth pass)

`Silk.step`, `Tide.step`, `InkBloom.step`, `VoxelField.step` and
`IslandForecast.body/dayRow` decompiled (pseudocode in `evidence/ghidra/`).
All live scenes share the Aurora envelope pattern with scene constants
(Silk folds, Tide wave scales 80/40, InkBloom 4096-buffer blobs with 2.6
pulse gain, Voxel 0.55/0.025). Forecast rows use absolute-positioned
"Spots" in a ~329pt design space scaled by the island unit; the clone uses
equivalent flexible layouts. Clone now implements Turntable, Sleeve, Aura,
Words, Aurora, Silk, Tide, Ink Bloom and Voxel desktop scenes (Voxel as an
isometric Canvas approximation), all verified running.

### Metal live scenes (clean-room ports)

The original ships 9 main `.metal` scenes plus a full fluid-simulation ink
shader and 25 NewYear variants. The clone implements two of the effects as
**original Metal shaders** (`MetalScene.swift`, MTKView): rain-on-glass
(hash-cell drops with trails + beat rings) and snowfall night (layered
falling snow, moon glow, gust-lit ground), driven by time, band levels and
beat pulse through the follower. Executed and screenshot-verified.

Second Metal set (`MetalScenes2.swift`, original shaders): **Ink Bloom**
(semi-Lagrangian dye advection through a curl-ish flow field with beat
splats, ping-pong dye textures), **Kaleidoscope** (angular-fold tunnel),
**Marble** (domain-warped fbm veins) — all screenshot-verified. A GPU
instanced Voxel attempt read as flat planks, so Voxel stays on the Canvas
renderer. **Winter Painting** is a procedural Canvas landscape (ridges,
cabin, pines, falling snow) approximating the painted NewYear backdrops.

### Remaining features batch (MediaRemote, AirPods, Michael, wallpapers…)

- **Any-app Now Playing**: vendored BSD-3 MediaRemoteAdapter (framework +
  perl driver, loaded by entitled `/usr/bin/perl` — same approach the
  original uses; in-process MediaRemote calls crash on modern macOS).
  Verified against a Safari video track with artwork. AppleScript remains
  the fallback source; demo track last.
- **AirPods**: paired-device battery via IOBluetooth KVC + connect popup.
  (First build crashed with a TCC abort — missing
  `NSBluetoothAlwaysUsageDescription`; added to the bundle plist.)
- **Brightness**: DisplayServices private API via dlopen (working on this
  display); **audio output picker** via CoreAudio HAL; **edge HUD capsule**
  on volume/brightness changes (launch-burst suppression added).
- **Camera mirror** page (AVFoundation preview layer).
- **Timer** page with countdown ring + **Tasks** checklist + **Diary**
  (on-device JSON, flushes every 60 s listened).
- **Drag & drop**: files dropped on the island are copied to
  `~/Documents/NeedleReplica Drops`; cover art drags out as a PNG file.
- **Michael the keycap**: synthesized office/retro click WAVs, CGEvent tap
  (needs Accessibility; graceful status otherwise), bouncing keycap buddy
  window with WPM.
- **Wallpapers**: 10 locally generated landscapes (CoreGraphics) in
  Settings, applied via NSWorkspace (no third-party images downloaded).

Fidelity pass: Winter Painting now has all **25 variants** (palette/seed/
feature per name — cabin, lighthouse with rotating beam, carousel, water
reflection, pines); lyrics gained **Blurred Cover, Stars, Wave, Big Words**
styles on the same WordClock ramps (7 total); Voxel rebuilt on GPU with
cell gaps and hash-field heights (screenshot-verified). Expanded-island
absolute layout constants were only partially recoverable from `place()`
(register soup) — collapsed sizes/springs/corner remain exact, expanded
frame stays flexible.

Cleanup (2026-12-16): download archives (673 MB), build artifacts (285 MB),
extracted app copy (90 MB) and full-size screenshots removed;
`~/needle-replica` went 2.4 GB → 1.3 GB. Ghidra + JDK 25 + REA checkpoint
remain (the REA Ghidra provider needs them); the DMG remains as evidence.

## Unknowns / limitations

No runtime observation was performed, so internal algorithms (lyric word-timing
interpolation, beat detection, face matching) remain **unknown** — the clone
recreates the observable behaviour, not the internals. Names/versioning above are
from `Info.plist`, `WhatsNew.json`, linked libraries, strings and the decompiled
functions cited in `evidence/ghidra/`.
