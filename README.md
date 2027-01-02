<h1 align="center">Mikage Next</h1>

<p align="center">
  <b>一个多引擎的 iOS 视觉小说播放器</b><br>
</p>

<p align="center">
  <a href="https://github.com/Mikage-Next/Mikage-Next/actions/workflows/ios.yml"><img alt="ci" src="https://img.shields.io/github/actions/workflow/status/Mikage-Next/Mikage-Next/ios.yml?branch=main&label=ci"></a>
  <img alt="license" src="https://img.shields.io/badge/license-GPL--3.0--or--later-blue">
  <img alt="platform" src="https://img.shields.io/badge/platform-iOS%2016%2B%20%7C%20iPadOS-purple">
  <img alt="engines" src="https://img.shields.io/badge/engines-13-green">
</p>

<p align="center">简体中文 · <a href="README.en.md">English</a></p>

<p align="center"><a href="#支持的引擎">支持的引擎</a> · <a href="#功能">功能</a> · <a href="#安装">安装</a> · <a href="docs/GAME-FOLDERS.md">游戏文件夹</a> · <a href="#编译">编译</a> · <a href="#许可证">许可证</a></p>

> [!NOTE]
> Mikage 不附带任何游戏，请使用你拥有的游戏。许多引擎仍处于试验性运行状态，仍有许多游戏尚未充分验证。

Mikage Next 是 iPhone 和 iPad 上的视觉小说播放器。把游戏文件夹或压缩包放进来，Mikage 能够识别已知引擎并尝试运行。并从NextMoe、Bangumi和VNDB上刮削封面和元数据，并能够通过Bangumi或VNDB记录游玩状态、评分和吐槽。Mikage 不附带任何游戏，请使用你拥有的游戏。

| 游戏库 | 存储空间 |
| :---: | :---: |
| ![游戏库](docs/screenshots/library.webp) | ![存储空间](docs/screenshots/storage.webp) |

| 游戏中 | 游戏内菜单 |
| :---: | :---: |
| ![游戏中](docs/screenshots/reading.webp) | ![游戏内菜单](docs/screenshots/menu.webp) |

## 支持的引擎

| 引擎 | 运行时 | 状态 |
| --- | --- | --- |
| KiriKiri | [KRKRSDL3](https://github.com/Mikage-Next/krkrsdl3) | 可运行 |
| ONScripter | [ONScripter Yuri](https://github.com/Mikage-Next/OnscripterYuri) | 可运行 |
| Ren’Py 8 | [Ren’Py](https://github.com/Mikage-Next/renpy) | 可运行，切换另一个 Renpy 游戏需要重启App |
| Artemis | [MikageArt3m1s](https://github.com/Mikage-Next/MikageArt3m1s) | 试验性 |
| SiglusEngine | [MikageSiglus](https://github.com/Mikage-Next/MikageSiglus) | 试验性 |
| FVP | [MikageFVP](https://github.com/Mikage-Next/MikageFVP) | 试验性 |
| BGI / Ethornell | [MikageBGI](https://github.com/Mikage-Next/MikageBGI) | 试验性 |
| YU-RIS | [MikageYURIS](https://github.com/Mikage-Next/MikageYURIS) | 试验性 |
| CMVS | [MikageCMVS](https://github.com/Mikage-Next/MikageCMVS) | 可运行 |
| SoftPAL | [MikageSoftPAL](https://github.com/Mikage-Next/MikageSoftPAL) | 试验性 |
| Silky Engine | [MikageSilky](https://github.com/Mikage-Next/MikageSilky) | 试验性 |
| TyranoScript | 游戏自带引擎， 运行在 WebKit | 可运行 |
| BSXX | [MikageBSXX](https://github.com/Mikage-Next/MikageBSXX) | 试验性；可直接运行游戏文件夹或光盘镜像（`.iso`、`.img`、`.mdf`） |

“试验性”指引擎已经能识别并运行我们测试过的游戏，但仍有多数游戏尚未充分验证。每种引擎需要的文件、启动文件、文本编码和存档位置见 [docs/GAME-FOLDERS.md](docs/GAME-FOLDERS.md)。

## 功能

**导入**
- 用 iOS 的“文件”App 把游戏文件夹或 ZIP、RAR、7z 等压缩包放进 Mikage 的`Documents/`文件夹，或在游戏库里点击 + 号。压缩包会自动解压，支持分卷、嵌套压缩包；带密码的 RAR 和 7z 暂不支持。
- 支持将文件夹和压缩包直接拖进 Mikage。

**游戏库**
- 封面可以来自游戏文件夹里的图片、你自己选的图片，或者 Bangumi / VNDB 的封面，你手动设置的封面不会被覆盖。
- 元数据优先从 [鲲 Galgame 论坛（NextMoe）](https://nextmoe.com)刮削，它提供评分、游玩时长和各站条目的对应关系；Bangumi 和 VNDB 用于同步和补充。
- 登录 Bangumi 和 VNDB 后，可以同步游玩状态、评分和短评。Token 保存在设备 Key Chain 中。
- 可按游玩状态、是否玩过、引擎、时长和开发筛选。
- 可按最近游玩、添加日期、名称或大小排序，标题可按 Bangumi 中文名、原名、罗马字或文件夹名显示。
- “游玩记录”标签页按周、月、年和全部显示玩了多久、哪天玩了哪部。每次游玩的记录只存在设备上。

**游玩**
- 游戏内菜单（悬浮球或三指轻点）提供存档、读档、回看、自动、快进、截图、鼠标指针、性能统计和退出。引擎当前无法执行的操作会置灰。
- 截图直接存进应用内的截图库，按游戏分组；可从游戏库右上角菜单、游戏详情页或「设置 › 存储空间」打开，在那里查看、分享或删除。截图默认只有游戏画面，可在「设置 › 高级 › 截图中保留性能统计」中加入性能统计。
- 最多两个快捷操作悬浮在游戏旁，一次轻点即可执行，悬浮球可以拖拽到任意位置。
- 切到后台时游戏暂停，切回来后继续。可以随时退出并换另一个游戏，无需重启 Mikage。
- 使用 Metal 渲染，支持 E-mote 动画和各引擎的转场效果。
- 存档保存在游戏自己的 `savedata` 文件夹中；Mikage 还可以显示每个游戏占用的空间，导出存档，或在保留存档的前提下删除游戏。
- 每个游戏的“存档与补丁”页面：查看、导入、导出和删除存档，自动备份并可恢复；添加汉化补丁（文件夹、压缩包或 exe）、选择用哪个补丁游玩，以及移除补丁并放回原文件。

**应用**
- 设置里有完整的开源许可证列表（各引擎运行时、C/C++ 库、字体和 Rust 依赖），可离线查看。“报告问题”会打开一个预填好的 GitHub issue。
- 每天最多检查一次更新，也可以在「设置 › 关于 Mikage」手动检查。有新版本时显示更新内容，可前往 Release 页面或复制安装包 URL，安装仍需自行签名。

**界面语言：** English、简体中文、日本語。

## 安装

需要 iOS / iPadOS 16 或更高版本。在 SideStore、LiveContainer 或 AltStore 里添加下面的源，就能安装 Mikage；有新版本时，源会跟着更新：

```
https://raw.githubusercontent.com/Mikage-Next/Mikage-Next/source/apps.json
```

源只适用于 AltStore Classic，不适用于 AltStore PAL。也可以从 [Releases](https://github.com/Mikage-Next/Mikage-Next/releases) 下载未签名的 IPA，自行签名后安装。

## 编译

需要 macOS 和 Xcode 26、CMake、XcodeGen、Git。首次构建要编译 FFmpeg、SDL3 等依赖，耗时较长。Rust 引擎需要 Rust 和 iOS target，Ren’Py 需要 Python 3.12，BGI 需要 Java。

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

选择 Mikage scheme，设置你自己的签名 Team 后运行。最低部署版本为 iOS 16。

如需通过 Bangumi 网页登录，请在 [bgm.tv/dev/app](https://bgm.tv/dev/app) 注册应用，并通过构建设置传入 `BANGUMI_APP_ID` 和 `BANGUMI_APP_SECRET`（见 `project.yml`）；留空时使用 Access Token 登录。

每次推送到 `main` 时，GitHub Actions 会运行 [iOS 构建流程](.github/workflows/ios.yml)，运行测试并上传未签名的 `Mikage-unsigned-<编号>.ipa`，安装前需要自行签名。开发直接在 `main` 上进行。

## 目录结构

| 路径 | 内容 |
| --- | --- |
| `App/` | SwiftUI App：游戏库、游戏详情、播放器、设置、存储空间、Bangumi/VNDB 关联、字符串目录 |
| `App/Engine/` | 在 App 内承载各引擎运行时的桥接层；`SDLHost/` 是各 SDL 引擎共用的部分（横屏、窗口切换、逐帧驱动、前后台） |
| `Sources/VNCore/` | Swift 包：游戏库扫描与导入、Bangumi 和 VNDB 客户端、条目匹配 |
| `Engine/` | Mikage使用的引擎运行时 |
| `Engine/SDL3/patches/`、`Engine/MetalANGLE/` | 让共享 SDL3 的 OpenGL ES 窗口使用 MetalANGLE 而非 Apple 已弃用的 OpenGLES 的补丁，以及 MetalANGLE 的许可证 |
| `Engine/MikageSDLHost/` | 基于 SDL 主回调的引擎运行时编译进去的共享宿主层（KiriKiri）：驱动 SDL 主回调、停止与前后台、音频会话、每局之间的复位 |
| `Tests/` | Swift 单元测试和原生运行时测试 |
| `scripts/` | 构建脚本和诊断分析工具 |
| `docs/` | 文档 |

## 许可证

Mikage Next 是自由软件，以 [GNU 通用公共许可证第 3 版或更高版本（GPL-3.0-or-later）](LICENSE) 发布。

内置的 KiriKiri 运行时有其自身的License，见 [Engine/KRKRRuntime/KRKRSDL3-LICENSE.txt](Engine/KRKRRuntime/KRKRSDL3-LICENSE.txt) 以及运行时子模块中的声明。

内置的 ONScripter Yuri 以 GPL-2.0-or-later 发布，播放 MIDI 使用的 GeneralUser GS 有其自身的License，均见 [Engine/ONSRuntime/README.md](Engine/ONSRuntime/README.md)。

内置的 MikageArt3m1s 是 [art3m1s-core](https://github.com/Alphaly2K/art3m1s-core)（MPL-2.0）的 fork，Mikage 新增部分以 GPL-3.0-or-later 发布，E-mote 同样使用 MikageMotion，见 [Engine/ArtemisRuntime/README.md](Engine/ArtemisRuntime/README.md)。

内置的 Ren’Py 以 MIT 为主（部分组件为 LGPL），CPython 使用 PSF 许可证，MetalANGLE 使用 BSD 许可证，见 [Engine/RenPyRuntime/README.md](Engine/RenPyRuntime/README.md)。

内置的 siglus_rs 以 MPL-2.0 发布（WMV 解码的部分文件为 LGPL-2.1-or-later），E-mote 由 GPL-3.0-or-later 的 MikageMotion 播放，见 [Engine/SiglusRuntime/README.md](Engine/SiglusRuntime/README.md)。

内置的 rfvp 以 MPL-2.0 发布（WMA、VC-1 解码的部分文件为 LGPL-2.1-or-later），见 [Engine/RFVPRuntime/README.md](Engine/RFVPRuntime/README.md)。

内置的 ethornell-rs 以 MPL-2.0 发布，见 [Engine/EthornellRuntime/README.md](Engine/EthornellRuntime/README.md)。

内置的 MikageYURIS 以 GPL-3.0-or-later 发布（其中一个文件为 MPL-2.0），E-mote 同样使用 MikageMotion，见 [Engine/YurisRuntime/README.md](Engine/YurisRuntime/README.md)。

内置的 MikageCMVS 以 MIT 或 Apache-2.0 发布，见 [Engine/CMVSRuntime/README.md](Engine/CMVSRuntime/README.md)。

内置的 MikageSoftPAL 以 MPL-2.0 发布，见 [Engine/SoftPALRuntime/README.md](Engine/SoftPALRuntime/README.md)。

内置的 MikageSilky 和 MikageMotion（E-mote）均以 GPL-3.0-or-later 发布，见 [Engine/SilkyRuntime/README.md](Engine/SilkyRuntime/README.md)。

内置的 MikageBSXX 以 GPL-3.0-or-later 发布，见 [Engine/BSXXRuntime/README.md](Engine/BSXXRuntime/README.md)。


KiriKiri、ONScripter、Ren’Py、Artemis、SiglusEngine、FVP、BGI（Ethornell）、YU-RIS、CMVS、SoftPAL、Silky、TyranoScript、BSXX、Bangumi、VNDB 和 NextMoe 归各自作者所有，Mikage 与它们没有任何关联。
