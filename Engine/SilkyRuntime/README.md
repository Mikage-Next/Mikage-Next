# SilkyRuntime

Mikage Next runs Silky Engine games with [MikageSilky](https://github.com/Mikage-Next/MikageSilky), Mikage's fork of [silky-rs](https://github.com/itsCheney/silky-rs), a Silky engine runtime written in Rust, built into the shared `MikageEngines.framework`.

Pinned input:

- `Source/` submodule: `Mikage-Next/MikageSilky`, branch `mikage`. It reads the game's `.arc` archives and scripts and runs them; nothing is converted ahead of time. The C interface is `crates/silky-mobile` with the header `platform/ios/include/silky_mobile.h`; `MIKAGE.md` in the submodule lists what the fork adds to upstream.

MikageSilky isn't an SDL program. It draws with wgpu into the `CAMetalLayer` of a view and has no audio output of its own: the session pulls its mixer from an `AVAudioSourceNode`. The `mikage-silky` crate, with its C interface, is linked into `MikageEngines.xcframework` with the other Rust engines that draw with wgpu, so the app holds one copy of what they share; see [MikageEngines](../MikageEngines/README.md). The runtime's `ffmpeg` feature links the shared `build/FFmpeg.xcframework` for the movies, and it pulls MikageMotion (E-mote) as a git dependency.

`App/Engine/SilkySession.swift` gives the engine its own landscape window with a `CAMetalLayer` view, steps it from a display link and reuses the SDL engines' orientation, lifecycle and menu overlay code, as the CMVS session does. The game's screen (1280x720 for most games) is fitted into the view with black bars. The runtime reads a single font face, so single-face system fonts are registered: PingFang first for Chinese, Hiragino Sans first for Japanese. A touch is the left button; a long press is a right click. Two fingers dragged up and down turn the mouse wheel. Holding Skip holds Ctrl. When a screen uses the arrow keys (the map of 同級生 Remake) a small D-pad appears at the bottom left, and when a screen takes typed text (the name entry) the keyboard opens. Going to the background stops the game's clock and its sound.

The game language is chosen on the game's page: Automatic follows the device's preferred languages among those the folder offers. A translation folder next to the archives (such as `kimaten2_chs`) adds Simplified Chinese. A game folder needs its `.arc` archives, and the detection looks for `Patch.xml`, `FileInfo.xml`, `updateInfo.json` or `systeminfo.json` beside them, or `script.arc` with a known game executable. Saves go to the game folder's `savedata`.

MikageSilky is GPL-3.0-or-later like silky-rs, which combines with Mikage's GPL-3.0-or-later. So is MikageMotion. The licenses are in the submodule.
