# 各引擎的游戏文件夹要求

[English](GAME-FOLDERS.en.md)

Mikage 会根据文件自动识别引擎。下面是每种引擎需要的文件，以及各自的启动文件、文本编码和存档约定。游戏文件夹可以是文件夹，也可以是 ZIP、RAR、7z 压缩包（导入时自动解压）。

- Ren’Py 游戏文件夹中需要有 `game` 文件夹，里面有 `.rpy` 或 `.rpyc` 脚本，或 `.rpa` 包。Mikage 内置 Ren’Py 8。每次打开 Mikage 只能运行一个 Ren’Py 游戏：要玩另一个 Ren’Py 游戏，请先在 App 切换器中关闭 Mikage 再重新打开。
- Artemis 游戏文件夹中需要有 `root.pfs`（或其他 `.pfs` 包），或解包后带 `system.ini` 的工程目录。
- SiglusEngine 游戏文件夹中需要有 `Scene.pck` 或 `Gameexe.dat`。首次运行时 siglus_rs 会自动求出资源的二级密钥，写入游戏文件夹的 `key.toml`。汉化版常附带改过的启动程序（如 `SiglusEngineCHS.exe`），它读取改名后的 `Scene.chs`、`Gameexe.chs` 等文件；Mikage 会从 exe 中读出这些文件名，把它列为启动文件。名字带语言标记（`_CHS`、`中文`等）、带 Siglus 或 SiglusEngine、或含有游戏（文件夹）名的 exe 也会列为启动文件。用 Enigma Virtual Box 把汉化文件打包进 exe 的版本同样列为启动文件，从它启动时，exe 内的文件优先于游戏文件夹里的同名文件（与在 Windows 上一致），首次用到时解包到 App 的缓存中。自动选择时优先选与系统语言一致的启动文件，同语言中优先选确实读取改名文件或自带打包文件的那个；没有语言标记但读取改名文件或自带打包文件的 exe，除日语用户外都优先于原版。部分“高压”重打包版把 g00 图片换成了 UCI（H.264）格式，把汉化图片放在同名的 `.g01` 里，语音放在 `koe/uca.dat`、`uca2.dat` 中；Mikage 都能读取，语音用游戏自带的 `ucadec.dll` 解码（在内置的 x86 解释器中运行）；改名为 `.mpg` 的 MP4 片头动画由系统的 AVFoundation 播放。
- FVP 游戏文件夹中需要有脚本 `*.hcb`（或汉化补丁脚本 `*.bch`），以及 `*.bin` 资源包。有多个脚本时优先启动补丁脚本，游戏详情页可以用“启动文件”手动指定。FVP 脚本不记录文字编码：“自动”会把补丁脚本（以及文件名含 GBK 的脚本）按 GBK 读取，其余按 Shift-JIS 读取；游戏详情页有“文本编码”选项可以手动指定。rfvp 的存档以自己的格式保存在游戏文件夹的 `savedata` 中，无法读取原版 Windows 引擎的存档。
- BGI（Ethornell）游戏文件夹中需要有 `system.arc`。文字编码可在游戏详情页的“文本编码”中选择 Shift-JIS 或 GBK；“自动”在文件夹名标明是中文版（如 CHS、汉化、GBK）时使用 GBK，否则使用 Shift-JIS。存档以游戏自己的格式保存在游戏文件夹的 `savedata` 中，不会导入原版 Windows 引擎留在游戏文件夹里的存档。片头动画目前没有声音，WMV、MP4 格式的动画无法播放。
- YU-RIS 游戏文件夹中需要有 `*.ypf` 资源包（放在游戏文件夹或其中的 `pac` 文件夹里）。用 Enigma Virtual Box 打包的汉化补丁启动程序（如 `erewhon_chs.exe`）会作为单独的启动文件，补丁里的文件优先于游戏原有文件。“自动”编码由运行时读取脚本来判断是 GBK 还是 Shift-JIS；也可以在游戏详情页的“文本编码”中手动指定。存档保存在游戏文件夹的 `savedata` 中。目前只用《エレホン》（Erewhon）测试过。
- CMVS（Purple software）游戏文件夹中需要有 `data/pack/start.ps3` 和 `*.cpz` 资源包。游戏文件夹里的汉化补丁会被自动读取，补丁里的文件优先于游戏原有文件，无需选择补丁的启动程序：茶组的 PKP 包（《アマツツミ》的 `Pk/*.pk`）和 Longinus 的 `Longinus.dat`（《アオイトリ》天之圣杯汉化）按文件内容识别，改名或放在子文件夹里也能找到。其他补丁可以解包（例如用 GARbro）后放进游戏文件夹的 `patch` 文件夹：文件名与游戏原文件相同即可（脚本 `.ps3`、图片 `.pb3` 或同名 `.png`、动画 `.cmv`），可以分子文件夹存放。“自动”编码在有补丁时使用 GBK，否则使用 Shift-JIS；也可以在游戏详情页的“文本编码”中手动指定。存档保存在游戏文件夹的 `savedata` 中。目前用《アマツツミ》和《アオイトリ》（日文版与汉化版）测试过，尚未在真机上验证。
- SoftPAL 游戏文件夹中需要有 `data.pac` 以及其他 `*.pac` 资源包。游戏详情页有“文本编码”选项（Shift-JIS 或 GBK）。存档保存在游戏文件夹的 `savedata` 中，首次启动时会把原版引擎的 `save` 文件夹复制过去，原有存档可以读取。游戏文件夹里的 Longinus 汉化补丁（`Longinus.ini`，如《魔女こいにっき》的汉化）会被自动读取，此时“自动”编码使用 GBK。请保留游戏的 `.exe`：较旧的引擎版本启动时会校验其中的一个值。目前用《恋×シンアイ彼女》（日文版）和《魔女こいにっき》（日文版与汉化版）测试过，尚未在真机上验证；《恋×シンアイ彼女》的 XmoeLinker 汉化补丁暂不支持。
- Silky Engine 游戏文件夹中需要有 `.arc` 资源包（`script.arc` 等）以及列出它们的文件：`Patch.xml`、`FileInfo.xml`、`updateInfo.json` 或 `systeminfo.json`；只有 `script.arc` 的文件夹按游戏的 `.exe` 识别。这些游戏内含多种语言（英语、简体中文、繁体中文、日语），资源包旁的翻译文件夹（如 `kimaten2_chs`）会加入简体中文。游戏详情页有“语言”选项：“自动”按设备的语言顺序选择文件夹提供的语言，都没有时使用游戏的第一种语言；没有文本编码可选。存档保存在游戏文件夹的 `savedata` 中。画面使用方向键时，左下角会出现一个小方向键；画面需要输入文字（如输入姓名）时会弹出键盘。动画通过 App 共用的 FFmpeg 播放。尚未在真机上验证。
- ONScripter 游戏文件夹中需要有 `0.txt`、`00.txt` 或 `nscript.dat` 等脚本文件。文件夹里有 `default.ttf` 时使用它，否则使用系统字体（日文游戏用冬青黑体，中文游戏用苹方）。
- TyranoScript 游戏文件夹中需要有 `data/system/Config.tjs` 和 `tyrano` 文件夹，可以直接放在游戏文件夹里，也可以是 Electron 导出的 `resources/app.asar`、NW.js 导出的 `package.nw` / `app.nw`，或末尾附带 ZIP 的 `.exe`。Mikage 在 WebKit 中运行游戏自带的 TyranoScript 引擎，不附带任何 TyranoScript 代码。存档以每个键一个 `.sav` 文件的形式保存在游戏文件夹的 `savedata/tyrano/` 中，PC 版“文件”模式写出的存档可以复制进去。尚未在真机上验证。
- BSXX 游戏文件夹中需要有 `bsxx.dat`（在游戏文件夹里或下一层文件夹中，如 `Files`），或者游戏的光盘镜像：包含 `bsxx.dat` 的 `.iso`、`.img` 或 `.mdf`，直接读取，无需解压。单独放进 Mikage 文件夹的光盘镜像会自动放进以它命名的游戏文件夹。存档保存在游戏文件夹的 `savedata` 中，首次启动时会复制游戏原有 `save` 文件夹中的存档。日文游戏使用Hiragino Sans 和 Hiragino Mincho，中文游戏使用苹方。暂不支持替换光盘镜像内文件的汉化补丁。尚未在真机上验证。
- KiriKiri 游戏可以从根目录的 `startup.tjs`、通过签名校验的 XP3，或末尾附带 XP3 的 `.exe` 启动。Mikage 会优先选择文件名标明了你的语言的那个（如中文的 `xxx_CHS.exe`、`启动游戏.xp3`，英文的 `xxx_EN.exe`）；都没有标明时，依次选 `startup.tjs`、`启动游戏.xp3`、`startup.xp3`、`start.xp3`、`boot.xp3`、带 XP3 的 `.exe`、`data.xp3`。在游戏详情页的“启动文件”里也可以手动指定。
- KiriKiri、SiglusEngine 和 FVP 游戏可能有多个启动文件（例如汉化版与原版放在一起）。每次启动游戏时，Mikage 会根据系统语言和上述规则自动选定要运行的文件，不会再询问。你在游戏页面中手动选的文件始终优先，且仅在文件消失时才会失效。
