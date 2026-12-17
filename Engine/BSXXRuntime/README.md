# BSXXRuntime host framework

Mikage Next runs BSXX games with [MikageBSXX](https://github.com/Mikage-Next/MikageBSXX), Mikage's fork of [bsxx-rs](https://github.com/itsCheney/bsxx-rs), a BSXX engine runtime written in Rust, built as an embeddable iOS dynamic framework.

Pinned input:

- `Source/` submodule: `Mikage-Next/MikageBSXX`, branch `mikage`. It reads `bsxx.dat` and the game's other files and runs the scripts; nothing is converted ahead of time. The C interface is `crates/bsxx-mobile` with the header `platform/ios/include/bsxx_mobile.h`; `MIKAGE.md` in the submodule lists what the fork adds to upstream.

The runtime reads a game from its folder or straight from its disc image (ISO 9660, Joliet or UDF in an `.iso`, `.img` or `.mdf`); nothing is extracted. The session passes the disc image the library found, and the runtime looks for `bsxx.dat` inside it. The game folder around the image is laid over it: a loose file there, or in a subfolder holding `bsxx.dat`, replaces the image's file of the same path (a translation patch's `bsxx.dat`, `bsxx.cfg` or `.bsa`), so a folder with an image and a patch is one game. Without an image, the folder with `bsxx.dat` is the game.

MikageBSXX isn't an SDL program and doesn't use the GPU: the runtime draws the game's screen (800x600 for most games) into an RGBA picture, and the session shows each changed frame as the contents of a layer, fitted into the view with black bars. It has no audio output of its own: the session pulls its mixer from an `AVAudioSourceNode` at 48 kHz. `scripts/build-bsxx-ios.sh` builds the `bsxx-mobile` crate as a dynamic library for the device and Apple Silicon simulator, wraps each in `BSXXRuntime.framework` with the header and a module map, checks the exports, then creates `build/BSXXRuntime.xcframework`. It needs Rust with the `aarch64-apple-ios` and `aarch64-apple-ios-sim` targets.

`App/Engine/BSXXSession.swift` gives the engine its own landscape window, steps it from a display link and reuses the SDL engines' orientation, lifecycle and menu overlay code, as the Silky session does. The runtime reads single font faces, so single-face system fonts are registered: Hiragino Sans and Hiragino Mincho for Japanese games, PingFang for Chinese ones. A touch is the left button; a long press is a right click. Two fingers dragged up and down turn the mouse wheel. Holding Skip holds Ctrl. Auto, Skip, Quick Save, Quick Load, Backlog, Save and Load in Mikage's menu use the game's own functions. Going to the background stops the game's clock and its sound and writes the game's common data.

Saves stay in the game's own `save` folder, where the Windows game writes them: beside the disc image, or beside `bsxx.dat`. A PC `save` folder copied in loads, and Mikage's saves copy back to a PC. Saves that earlier builds wrote to `savedata` are moved into `save` on the next launch.

MikageBSXX is GPL-3.0-or-later like bsxx-rs, which combines with Mikage's GPL-3.0-or-later. The license is in the submodule.
