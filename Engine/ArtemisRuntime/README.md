# ArtemisRuntime host framework

Mikage Next runs Artemis games with [MikageArt3m1s](https://github.com/Mikage-Next/MikageArt3m1s), Mikage's fork of [art3m1s-core](https://github.com/Alphaly2K/art3m1s-core), an Artemis runtime written in Rust, built as an embeddable iOS dynamic framework.

Pinned inputs:

- `Source/` submodule: `Mikage-Next/MikageArt3m1s`, branch `mikage`. The C interface is `crates/mikage-artemis` with the header `crates/mikage-artemis/include/mikage_artemis.h`; `MIKAGE.md` in the submodule lists what the fork changes.
- FFmpeg 7.1.2 for movies: the shared `build/FFmpeg.xcframework` from `scripts/build-ffmpeg-ios.sh`, which the app embeds once for every engine.

MikageArt3m1s isn't an SDL program. It draws with Metal into the `CAMetalLayer` of a view and has no audio output of its own: the session pulls its mixer, movie soundtracks included, from an `AVAudioSourceNode`. `scripts/build-artemis-ios.sh` builds the `mikage-artemis` crate as a dynamic library for the device and Apple Silicon simulator, links it to the shared FFmpeg, wraps each in `ArtemisRuntime.framework` with the header and a module map, checks the exports, then creates `build/ArtemisRuntime.xcframework`. It needs Rust with the `aarch64-apple-ios` and `aarch64-apple-ios-sim` targets, cmake and python3 (shaderc is built from source), and `build/FFmpeg.xcframework`.

`App/Engine/ArtemisSession.swift` gives the engine its own landscape window with a `CAMetalLayer` view of the game's aspect ratio, centred on black, steps it from a display link and reuses the SDL engines' orientation, lifecycle and menu overlay code. PingFang (Traditional on Traditional Chinese devices) draws text in fonts the game names but does not bring, and characters its own font lacks; Hiragino Sans is registered after it. A finger is the left button and also a touch, for the Android and iOS versions of games; a long press is a right click, and so is the game menu's Back tile. Two fingers dragged up and down turn the mouse wheel. Holding Skip holds Ctrl. The game's message boxes and text input show as iOS alerts. A three-finger touch opens the Mikage menu when that setting is on. Going to the background stops the game's clock and its sound.

A game folder needs `root.pfs` (with its `.pfs.000` volumes), another `.pfs` pack, or an extracted project with `system.ini`. The runtime boots the first of the `[ANDROID]`, `[IOS]` and `[WINDOWS]` sections of `system.ini` that starts without a script error. Saves go to the game folder's `savedata`. Saves made by the original engine on PC and by openArtemis, which Mikage used before, are read too; the old file is kept as `<name>.official` or `<name>.openartemis` before the runtime replaces it. The original engine can't read the runtime's own saves.

E-mote characters are played by [MikageMotion](https://github.com/Mikage-Next/MikageMotion) (GPL-3.0-or-later); the runtime draws them with its own Metal renderer.

MikageArt3m1s is MPL-2.0 as art3m1s-core is, and Mikage's additions are GPL-3.0-or-later; FFmpeg is built LGPL-2.1-or-later. The licenses are in the submodule.
