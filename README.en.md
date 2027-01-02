<h1 align="center">Mikage Next</h1>

<p align="center">
  <b>A multi-engine visual novel player for iOS</b><br>
</p>

<p align="center">
  <a href="https://github.com/Mikage-Next/Mikage-Next/actions/workflows/ios.yml"><img alt="ci" src="https://img.shields.io/github/actions/workflow/status/Mikage-Next/Mikage-Next/ios.yml?branch=main&label=ci"></a>
  <img alt="license" src="https://img.shields.io/badge/license-GPL--3.0--or--later-blue">
  <img alt="platform" src="https://img.shields.io/badge/platform-iOS%2016%2B%20%7C%20iPadOS-purple">
  <img alt="engines" src="https://img.shields.io/badge/engines-13-green">
</p>

<p align="center"><a href="README.md">简体中文</a> · English</p>

<p align="center"><a href="#supported-engines">Supported engines</a> · <a href="#features">Features</a> · <a href="#installing">Installing</a> · <a href="docs/GAME-FOLDERS.en.md">Game folders</a> · <a href="#building">Building</a> · <a href="#license">License</a></p>

> [!NOTE]
> Mikage ships no games; bring ones you own. Many engines are still experimental, and many games haven't been fully verified yet.

Mikage Next is a visual novel player for iPhone and iPad. Drop in a game folder or archive and Mikage recognizes known engines and tries to run the game. It fetches covers and metadata from NextMoe, Bangumi and VNDB, and can record play status, scores and short reviews through Bangumi or VNDB.

| Library | Storage |
| :---: | :---: |
| ![Library](docs/screenshots/library.webp) | ![Storage](docs/screenshots/storage.webp) |

| In a game | In-game menu |
| :---: | :---: |
| ![In a game](docs/screenshots/reading.webp) | ![In-game menu](docs/screenshots/menu.webp) |

## Supported engines

| Engine | Runtime | Status |
| --- | --- | --- |
| KiriKiri | [KRKRSDL3](https://github.com/Mikage-Next/krkrsdl3) | Playable |
| ONScripter | [ONScripter Yuri](https://github.com/Mikage-Next/OnscripterYuri) | Playable |
| Ren’Py 8 | [Ren’Py](https://github.com/Mikage-Next/renpy) | Playable; switching to another Ren’Py game needs an app restart |
| Artemis | [MikageArt3m1s](https://github.com/Mikage-Next/MikageArt3m1s) | Experimental |
| SiglusEngine | [MikageSiglus](https://github.com/Mikage-Next/MikageSiglus) | Experimental |
| FVP | [MikageFVP](https://github.com/Mikage-Next/MikageFVP) | Experimental |
| BGI / Ethornell | [MikageBGI](https://github.com/Mikage-Next/MikageBGI) | Experimental |
| YU-RIS | [MikageYURIS](https://github.com/Mikage-Next/MikageYURIS) | Experimental |
| CMVS | [MikageCMVS](https://github.com/Mikage-Next/MikageCMVS) | Playable |
| SoftPAL | [MikageSoftPAL](https://github.com/Mikage-Next/MikageSoftPAL) | Experimental |
| Silky Engine | [MikageSilky](https://github.com/Mikage-Next/MikageSilky) | Experimental |
| TyranoScript | The game's own engine, run in WebKit | Playable |
| BSXX | [MikageBSXX](https://github.com/Mikage-Next/MikageBSXX) | Experimental; plays from the game folder or its disc image (`.iso`, `.img`, `.mdf`) |

Experimental means the engine runs the games we have tested, but many games haven't been verified yet. What each engine needs in a game folder, along with startup files, text encodings and save locations, is in [docs/GAME-FOLDERS.en.md](docs/GAME-FOLDERS.en.md).

## Features

**Importing**
- Put game folders or ZIP, RAR and 7z archives into Mikage's Documents with the Files app, or use + in the library. Archives are unpacked for you, including multi-part archives, archives inside archives, and Japanese or Chinese file names in ZIPs. Password-protected RAR and 7z archives aren't supported yet.
- You can also drag folders and archives straight into Mikage.
- The library rescans on launch, on returning to the app and on pull to refresh, and detects the engine itself. A game whose folder disappeared is kept as "missing" so you can relink or remove it.

**Library**
- Covers come from an image in the game folder, a picture you choose, or artwork from Bangumi or VNDB. A cover you set yourself is never replaced.
- Metadata comes first from [鲲 Galgame 论坛 (NextMoe)](https://nextmoe.com), which provides ratings, play lengths and how entries on other sites pair up; Bangumi and VNDB fill in and sync. None of this needs an account, and you confirm each match.
- Signed in to Bangumi and VNDB, you can sync play status, scores and short reviews. Tokens are kept in the device keychain.
- Filter by status, played or not, engine, length and developer.
- Sort by recently played, date added, name or size, and show titles as the Bangumi Chinese name, original name, romaji or folder name.
- The Activity tab shows how long you played and which game on which day, by week, month, year and over all time. The log of your sessions stays on the device.

**Playing**
- An in-game menu (floating button or three-finger tap) has save, load, backlog, auto, skip, a screenshot, Mouse mode (the screen becomes a trackpad), performance stats and quit. Actions the engine can't do right now are greyed out.
- Screenshots go to an in-app screenshot library, grouped by game. Open it from the library's top-right menu, a game's page or Settings › Storage to view, share or delete them. A screenshot holds only the game's picture by default; Settings › Advanced › Keep Stats HUD in Screenshots adds the performance stats.
- Up to two quick actions float beside the game, one tap each, and the floating button can be dragged anywhere.
- The game pauses fully in the background and resumes where you left it. You can quit and switch to another game without restarting Mikage.
- Rendering uses Metal, with E-mote animation and each engine's transitions.
- Saves live in the game's own `savedata` folder. Mikage also shows how much space each game uses, exports saves, and can delete a game while keeping its saves.
- Each game's Saves & Patches page lists, imports, exports and deletes saves, with automatic backups you can restore; it adds translation patches (a folder, an archive or an .exe), picks which one to play with, and removes a patch again, putting back the files it replaced.

**App**
- Settings has the full open-source license list (every engine runtime, C/C++ libraries, fonts and Rust crates), readable offline. Report an Issue opens a prefilled GitHub issue.
- Mikage checks for updates at most once a day, or when you ask in Settings › About Mikage. It shows what's new, opens the release page and copies the IPA's URL; signing and installing it is still up to you.

**Languages:** English, 简体中文 and 日本語.

## Installing

You need iOS / iPadOS 16 or later. Add this source in SideStore, LiveContainer or AltStore to install Mikage; it is updated with every new version:

```
https://raw.githubusercontent.com/Mikage-Next/Mikage-Next/source/apps.json
```

The source is for AltStore Classic, not AltStore PAL. You can also download the unsigned IPA from [Releases](https://github.com/Mikage-Next/Mikage-Next/releases) and sign it yourself.

## Building

You need macOS with Xcode 26, CMake, XcodeGen and Git. The first build compiles FFmpeg, SDL3 and other dependencies and takes a while. The Rust engines need Rust with the iOS targets, Ren’Py needs Python 3.12, and BGI needs Java.

```sh
git clone --recursive https://github.com/Mikage-Next/Mikage-Next.git
cd Mikage-Next
brew install cmake xcodegen
bash scripts/fetch-metalangle-ios.sh
bash scripts/build-sdl3-ios.sh
bash scripts/build-ffmpeg-ios.sh
for e in libarchive krkr ons artemis renpy engines bsxx; do
  bash scripts/build-$e-ios.sh
done
xcodegen generate
open Mikage.xcodeproj
```

Pick the Mikage scheme, set your own signing team and run. The minimum deployment target is iOS 16.

To sign in to Bangumi on the web, register an app at [bgm.tv/dev/app](https://bgm.tv/dev/app) and pass `BANGUMI_APP_ID` and `BANGUMI_APP_SECRET` as build settings (see `project.yml`); left empty, Bangumi uses access-token sign-in.

Every push to `main` runs the [iOS build workflow](.github/workflows/ios.yml) on GitHub Actions: tests, then an unsigned `Mikage-unsigned-<number>.ipa` you sign yourself. Development happens directly on `main`.

## Repository layout

| Path | Contents |
| --- | --- |
| `App/` | The SwiftUI app: library, game details, player, settings, storage, Bangumi/VNDB linking, string catalog |
| `App/Engine/` | The bridges that host each engine runtime in the app (TyranoScript is in `Tyrano/`, running the game's own engine in WKWebView); `SDLHost/` is the part shared by the SDL engines (landscape, window switching, per-frame driving, foreground/background) |
| `Sources/VNCore/` | Swift package: library scanning and import, path safety, Bangumi and VNDB clients, matching |
| `Engine/` | The engine runtimes Mikage uses, each pinned as a submodule |
| `Engine/SDL3/patches/`, `Engine/MetalANGLE/` | The patches that make the shared SDL3 run OpenGL ES windows on MetalANGLE instead of Apple's deprecated OpenGLES, and MetalANGLE's license |
| `Engine/MikageSDLHost/` | The shared native host an SDL engine runtime built on SDL's main callbacks compiles in (KiriKiri): drives SDL's main callbacks, stopping, foreground changes, the audio session and the reset between games |
| `Tests/` | Swift unit tests and native runtime tests |
| `scripts/` | Build scripts and diagnostic analysis tools |
| `docs/` | Documentation |

## License

Mikage Next is free software, released under the [GNU General Public License v3.0 or later](LICENSE).

The bundled KiriKiri runtime carries its own license: see [Engine/KRKRRuntime/KRKRSDL3-LICENSE.txt](Engine/KRKRRuntime/KRKRSDL3-LICENSE.txt) and the notices in the runtime submodules.

ONScripter Yuri is released under GPL-2.0-or-later; the GeneralUser GS sound font used for MIDI has its own license. Both are described in [Engine/ONSRuntime/README.md](Engine/ONSRuntime/README.md).

MikageArt3m1s is a fork of [art3m1s-core](https://github.com/Alphaly2K/art3m1s-core) (MPL-2.0); Mikage’s additions are GPL-3.0-or-later, and it uses MikageMotion for E-mote as well: see [Engine/ArtemisRuntime/README.md](Engine/ArtemisRuntime/README.md).

Ren’Py is mostly MIT (some components LGPL), CPython uses the PSF license and MetalANGLE the BSD license: see [Engine/RenPyRuntime/README.md](Engine/RenPyRuntime/README.md).

siglus_rs is MPL-2.0 (some WMV decoding files are LGPL-2.1-or-later) and plays E-mote with MikageMotion (GPL-3.0-or-later): see [Engine/SiglusRuntime/README.md](Engine/SiglusRuntime/README.md).

rfvp is MPL-2.0 (some WMA and VC-1 decoding files are LGPL-2.1-or-later): see [Engine/RFVPRuntime/README.md](Engine/RFVPRuntime/README.md).

ethornell-rs is MPL-2.0: see [Engine/EthornellRuntime/README.md](Engine/EthornellRuntime/README.md).

MikageYURIS is GPL-3.0-or-later (one file is MPL-2.0) and uses MikageMotion for E-mote as well: see [Engine/YurisRuntime/README.md](Engine/YurisRuntime/README.md).

MikageCMVS is MIT or Apache-2.0: see [Engine/CMVSRuntime/README.md](Engine/CMVSRuntime/README.md).

MikageSoftPAL is MPL-2.0: see [Engine/SoftPALRuntime/README.md](Engine/SoftPALRuntime/README.md).

MikageSilky and the MikageMotion it uses for E-mote are GPL-3.0-or-later: see [Engine/SilkyRuntime/README.md](Engine/SilkyRuntime/README.md).

MikageBSXX is GPL-3.0-or-later: see [Engine/BSXXRuntime/README.md](Engine/BSXXRuntime/README.md).

TyranoScript's engine comes with each player's own game; Mikage neither ships nor distributes it.

KiriKiri, ONScripter, Ren’Py, Artemis, SiglusEngine, FVP, BGI (Ethornell), YU-RIS, CMVS, SoftPAL, Silky, TyranoScript, BSXX, Bangumi, VNDB and NextMoe belong to their respective owners, and Mikage is not affiliated with any of them.
