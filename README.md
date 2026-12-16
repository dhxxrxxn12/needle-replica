# Needle Replica

**Unofficial, clean-room reimplementation of the Needle macOS app**
([needlemac.com](https://needlemac.com)) — the notch/top-of-screen music
island player for Spotify and Apple Music — plus a browser edition.

> Not affiliated with or endorsed by Needle or its makers. Built by
> statically analysing the shipped app with [REA](https://github.com/morluto/rea)
> (Mach-O/plist inspection, string/symbol mining, and Ghidra decompilation)
> and reimplementing the observed behaviour in original code. No original
> code, artwork, sounds, or other assets are included, and the original's
> licensing/trial machinery is not replicated or bypassed.

Screenshots: [`docs/screenshots/`](docs/screenshots/) · Full reverse-engineering
notes: [`docs/REA-ANALYSIS.md`](docs/REA-ANALYSIS.md)

## macOS app

SwiftUI/AppKit menu-bar agent (macOS 14+, Apple Silicon):

- **Island** — notch-fitting / floating / compact modes with the original's
  recovered geometry (floating 68×24, compact 140 wide, simulated-notch
  164×30) and animation springs (open 0.4/0.66, peek 0.3/0.68, close 0.3/0.95)
- **Any-app Now Playing** via MediaRemote (vendored BSD-3
  [MediaRemoteAdapter](vendor/mediaremote-adapter/LICENSE)) with
  Spotify/Music AppleScript fallback and a labelled demo track
- **Synced lyrics** from LRCLIB with the decompiled WordClock word-timing
  ramps; Classic / Lens / Terminal / Blurred Cover / Stars / Wave / Big Words styles
- **Weather** (MET Norway, 24 h + 10-day, exact symbol mapping), **Calendar**
  (EventKit), **Timer** ring, **Tasks**, **Notes**, **Listening diary**
- **Camera mirror**, **AirPods** battery/popup, **brightness** slider
  (DisplayServices), **output-device picker**, per-app volumes, edge HUD
- **Desktop scenes**: Turntable, Sleeve, Aura, Words, Voxel, Winter Painting
  (25 procedural variants)
- **Beat glow** rim and a real 48 kHz audio tap (ScreenCaptureKit) using the
  decompiled BeatMeasure DSP + spring level follower; simulated fallback
- **Drag & drop** files onto the island; drag cover art out as PNG
- **Michael the keycap**: synthesized key-click sounds (office/retro) with a
  typing buddy window (needs Accessibility permission)

### Build

```bash
./scripts/build-app.sh   # swift build -c release, bundle, sign
open dist/NeedleReplica.app
```

Signing uses a stable self-signed identity (created once in your login
keychain) so macOS TCC grants persist across rebuilds — ad-hoc signing
changes the cdhash every build and macOS re-prompts for every permission.
The script falls back to ad-hoc with a warning if the identity is absent.
See the script header / `tools/signing` notes in the analysis doc.
Permissions are requested lazily (Location on Weather, Calendar on its
page, Camera on the mirror page, Screen Recording only if you enable the
real audio tap in Settings).

## Web edition

[`web/`](web/) — a dependency-free browser port (no build step): island UI,
synthesized demo audio (WebAudio sequencer — no audio files), word-by-word
lyrics, MET weather, tasks/notes/timer/diary (localStorage), camera mirror
(getUserMedia), EQ from a real analyser through the same spring follower,
and desktop Canvas scenes (Turntable/Aurora/Snow/Rain/Ink/Voxel).

A live demo is published with this repo via GitHub Pages at
<https://dhxxrxxn12.github.io/needle-replica/>, or run it locally:

```bash
cd docs && python3 -m http.server 8000   # then open http://localhost:8000
```

## How it was made

REA static analysis of `Needle.dmg` → bundle inventory, plist/permissions
evidence, 23,936 demangled Swift symbols (442 types), then Ghidra 12.2
decompilation (after building its missing arm64 native decompiler) of the
geometry/animation/DSP heartland: `NotchGeometry.of`, island springs,
`WordClock.shown`, `LyricsLevelsFollower.follow`, `BeatListener.measure`,
`BeatGlowController.update`, `NotchIslandController.update/place`.
Recovered constants are cited throughout the source and in
[`docs/REA-ANALYSIS.md`](docs/REA-ANALYSIS.md). Pseudocode dumps and the
original binary are **not** included in this repo.

## Layout

- `Sources/NeedleReplica/` — the macOS app (SwiftPM, no Xcode needed)
- `vendor/mediaremote-adapter/` — BSD-3 MediaRemoteAdapter (framework +
  perl driver + test client), loaded by `/usr/bin/perl` at runtime
- `docs/` (the web edition's HTML/CSS/JS lives there so GitHub Pages can serve it from `/docs`)
- `scripts/build-app.sh` — build + bundle + sign
- `docs/` — REA analysis notes and screenshots

## License

MIT for the clone's own code (see `LICENSE`). The vendored
MediaRemoteAdapter is BSD-3 (see
`vendor/mediaremote-adapter/LICENSE`). Everything else generated locally at
build/runtime (demo audio synthesized, wallpapers generated in-app).
