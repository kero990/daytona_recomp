# Daytona USA — static recompilation

把 1996 年 SEGA PC 版《Daytona USA》的 `DAYTONA.EXE` / `RES_USA.DLL` 静态重编译成 C，
用本机编译器编成 Linux 原生可执行文件。不跑模拟器，不套 Wine：游戏指令变成 C 函数，
Win32 调用进自己的运行库。

状态：能跑完整流程——封面 → 菜单 → 赛道 → 比赛，HUD、对手车、撞车火花、音效和 CD 音乐都在。

## 怎么工作的

```
DAYTONA.EXE ──pe_analyze──> 函数表 ──disasm32──> 指令流 ──lift32──> src/recomp/gen/*.c
                                                                        │
        RES_USA.DLL ────────────────────────────────────────────────────┤
                                                                        ▼
                                                     CMake + cc ──> daytona_recomp
                                                                        │
             Win32 API 调用 ──> win32hle（DirectDraw→SDL2、DirectSound 软件混音、
                                       DirectInput、MCI CD 音频）──────┘
```

- 两张 PE 的 VA 不重叠，合并进一张 2246 个函数的派发表（322k 条指令，覆盖率 95.7%）。
- guest 内存固定基址，`MEM32()` 直接访问；guest 寄存器是 `g_eax` … `g_ebp/g_esp`。
- 输入走窗口消息（游戏自己从 `WM_KEYDOWN` 读键），不是 `GetAsyncKeyState`。

## 需要什么

| 项 | 说明 |
| --- | --- |
| 系统 | 桌面：Linux x86-64 / arm64（开发和验证在 WSL2 里做的）；移动端：Android arm64-v8a、iOS arm64（未含 Windows 原生端口，Win11 走 WSL2） |
| 构建 | CMake ≥ 3.20，C17 编译器，`SDL2`（`SDL2_ttf` 可选） |
| Python | 3.10+，`capstone`（lift 用它在 Python 里反汇编，`pip install capstone`） |
| 工具链 | pcrecomp 的 checkout（`pe_analyze` / `disasm32` / `lift32`） |
| 游戏文件 | 你自己合法持有的 `DAYTONA.EXE` + `RES_USA.DLL`，以及旁边的数据文件 |
| 音乐 | 可选：把你的 CD 音轨转成 WAV，指给 `DAYTONA_CD_DIR`（见 `docs/AUDIO.md`） |

仓库里**没有任何 Sega 的东西**：exe、dll、字体、赛道数据、反编译出来的 C 全都不在仓库里，
也不在 release 里。clone 下来第一件事是把你自己的游戏文件放进去，让工具把它反编译成本工程的代码。

## 准备：放入游戏文件并反编译

```sh
cp /path/to/daytona_usa/* game/    # game/ 已经存在，里面只有一份说明

python3 tools/setup.py             # 校验指纹 → 反编译 → src/recomp/gen/
```

`setup.py` 做的事，按顺序：

1. 找到游戏目录（`--game-dir` > `$DAYTONA_GAME_DIR` > `./game`）
2. 逐文件比对 `config/fingerprints.json` 里的 **size + sha256** —— 版本不对、被改过、
   拷贝不完整，都在这一步拒绝，而不是编出"看着能跑"的错代码
3. 检查 pcrecomp 工具链和 `capstone`
4. 跑 `tools/run_lift.py`，产出 `src/recomp/gen/*.c`
5. 和 `config/lift.lock.json` 比对函数数、产物大小、头文件哈希；一致才说明你得到的是
   这个工程验证过的那份翻译，不一致会明确警告（换过工具链、或留下了过期的生成物）

常用开关：`--check-only` 只校验不反编译；`--clean` 先删旧产物；`--allow-unknown`
在指纹不符时仍然继续（会在 `config/game.json` 里记成未验证）。

生成物（`src/recomp/gen/`、`analysis/`、`config/game.json`、`config/lift_manifest.json`）
全部在 `.gitignore` 里：谁的反编译产物都不该进仓库。

## 构建

```sh
cmake -S . -B build -DPCRECOMP=/path/to/pcrecomp
cmake --build build -j"$(nproc)"
```

没跑过 `setup.py` 时 configure 会直接停下并提示该做什么——而不是等到链接时报一屏
`undefined reference to recomp_*`。反编译过之后，`cmake --build build --target setup`
可以在不离开 CMake 的情况下重新校验并重编一次（换了游戏目录或工具链时用）。

只想跑起来：

```sh
tools/run.sh              # 没反编译过就先 setup，然后配置 + 编译 + 运行
tools/run.sh --build-only
```

安装（只装二进制和文档，游戏文件不装）：

```sh
cmake --install build --prefix ~/.local
```

### glibc 2.28 发布构建（Debian 10）

发布包以 Debian 10 为基线，在**目标架构的原生容器**里构建（x86-64 或 arm64，
不交叉编译），这样产物在 glibc 2.28 的发行版上都能运行：

```sh
# 宿主准备：先在 python:3.11-slim-bookworm 等带 Python 3.10+ 的环境里跑 lift，
# 把 src/recomp/gen/ 和一份 pcrecomp checkout 一起挂进容器。
docker run --rm -v "$PWD":/work -v /path/to/pcrecomp:/pcrecomp debian:10 \
    /work/tools/build_linux_glibc228.sh --arch x64 --pcrecomp /pcrecomp --jobs 2
```

脚本会把 buster 的 apt 源切到 `archive.debian.org`，下载 CMake 官方便携二进制
（buster 自带的 3.13 太旧），从源码编译 SDL2 2.30.11 + SDL2_ttf 2.22.0，用
`readelf -V` 校验所有 ELF 的 GLIBC 符号上限 ≤ 2.28，并把 SDL 运行库连同
`$ORIGIN/lib` rpath 一起打进 `daytona-recomp-linux-<arch>.tar.gz`。默认关闭
`DAYTONA_BASED_MEMORY`（动态内存基址），传 `--based-memory` 可切回固定基址。

### 移动端（Android / iOS）

同一份代码可以编成 Android 与 iOS 的 app；安装包里不含游戏数据，首次启动由用户在
设备上导入自己合法持有的 `DAYTONA.EXE` + `RES_USA.DLL` 和数据文件，带原生导入页/
目录选择器、虚拟按键和手柄映射。构建步骤（Android NDK / iOS 静态 SDL + Xcode）、
导入路径、虚拟按键布局和归档方式都写在 [`docs/BUILD-MOBILE.md`](docs/BUILD-MOBILE.md)。

移动端相关入口：`src/platform.c`、`src/input_bridge.c`、`src/gamepad.c`、
`src/touch_pad.c`、`platform/android/`（Gradle 工程 + `TouchPad.java`）、
`platform/ios/`（`Info.plist.in`、`daytona_ios_ui.m`、图标）。

### CI 与发布

`.github/workflows/ci.yml` 在 GitHub Actions 上构建四个平台：Linux x64 / arm64（Debian 10
容器，glibc 2.28；arm64 用原生 `ubuntu-24.04-arm` runner）、Android arm64、iOS arm64
（不签名）。Android 产物是用仓库共享 key 签名的 release 包 `Daytona-android-arm64.apk`
（签名配置见 `platform/android/keystore.properties`，旧 debug 测试包需先卸载一次）。push
`main` 只构建不发布；手动推 `v*` tag 才发 GitHub Release，且成熟前一律标
pre-release（设仓库变量 `DAYTONA_STABLE_RELEASE=true` 才发正式版）。

临时试一个平台用 **Test build** workflow（`.github/workflows/dev-build.yml`，手动触发）：
选 `android` / `ios` / `linux-x64` / `linux-arm64` 之一，只编该平台，产物上传到
bashupload.app（链接 24 小时内可重复下载），不经过 Release。

反编译产物和 pcrecomp 都不是仓库内容：`deps` job 用仓库 secrets（`WEBDAV_URL` /
`WEBDAV_USER` / `WEBDAV_PASS`）从私有 WebDAV 拉 `gen.tar.gz` 与 `pcrecomp.tar.gz`，
按 `config/lift.lock.json`、`config/toolchain.lock.json` 校验后存入 Actions cache。
WebDAV 目录布局、归档制作方法、版本号规则和本地复现步骤见 [`docs/CI.md`](docs/CI.md)。

## 运行

```sh
./build/daytona_recomp                   # 用构建时 -DDAYTONA_ORIGINAL_DIR 的目录
./build/daytona_recomp /path/to/daytona_usa    # 参数
DAYTONA_GAME_DIR=/path/to/daytona_usa ./build/daytona_recomp   # 环境变量
```

优先级：参数 > `DAYTONA_GAME_DIR` > 构建时的 `DAYTONA_ORIGINAL_DIR` > `./game`。

### Windows 11 / WSL2

本工程不提供 Windows 原生端口（平台矩阵只有 Linux / Android / iOS）。在 Win11 上用 **WSL2**：
在 WSL2 的 Linux 发行版里按上面的 Linux 流程放游戏文件、跑 `tools/setup.py` 和 `tools/run.sh`；
SDL 窗口由 WSLg 显示，音频走 WSLg 的音频通道。没有 WSLg 或想从别的设备看画面时，用
`tools/run_rc.sh` 的浏览器通道。ARM64 版 Win11 的 WSL2 同样按 Linux arm64 流程构建。

## 存档和设置放在哪里

原版是 1996 年的程序，存档就是往当前目录里写一个裸文件名（`CreateFileA("DAYTONA.DAT")`），
双击启动时当前目录就是安装目录，所以存档躺在 `DAYTONA.EXE` 旁边。在没有写权限的目录
（`/usr/share`、Nix store、Flatpak）里，那样只会得到一句 1996 年的
`THE DAYTONA USA GAME DATA CANNOT BE SAVED`。

这里改成：**你名下的文件进数据目录，安装目录保持只读**。

| 文件 | 内容 | 位置 |
| --- | --- | --- |
| `DAYTONA.DAT`、`DAYTONA._01`–`._03` | 游戏自己的存档（4 个槽，每个 2463 字节，异或加扰，不可手改） | 数据目录 |
| `DAYTONA.INI` | 游戏的键位 / 屏幕 / 解锁设置（游戏自己改写） | 数据目录 |
| `daytona_recomp.ini` | 本工程自己的设置（缩放、音量、全屏…） | 数据目录 |

数据目录的搜索顺序（`src/paths.c`）：

1. `$DAYTONA_SAVE_DIR`（原样使用；设成 `.` 就退回"存档在 exe 旁边"的绿色模式）
2. `$XDG_DATA_HOME/daytona_recomp`（XDG 要求是绝对路径，相对路径会被忽略）
3. `~/.local/share/daytona_recomp`

实现上没动游戏一行代码：`main.c` 把数据目录作为 win32hle 的 **overlay** 交给运行时，
于是游戏对安装目录里任何文件的**写**都落到数据目录，**读**先在数据目录找、找不到再回落到
安装目录。所以：

- 1996 年那份 `DAYTONA.DAT` 直接丢进安装目录就能读，第一次存盘起就写进数据目录；
- 安装目录可以整棵树只读；
- 同一个安装多人共用时，各写各的。

启动时会打印一行 `[save] /home/you/.local/share/daytona_recomp`，`tools/paths_check.sh`
会把上面这些逐条验一遍。

## 文件名大小写

Win32 的文件系统不区分大小写，Linux/macOS/Android 区分。一份从 CD、zip 或 Windows 机器上
拷出来的资源，完全可能叫 `daytona.exe`、`table.bin`，在原版机器上是好使的安装，在这里不该
变成"缺文件"。三层都按 Windows 的规矩来：

- **guest 侧**（游戏打开的所有资源）：win32hle 逐路径组件做大小写不敏感匹配，`.\TABLE.BIN`
  能命中 `table.bin`；
- **宿主侧**（本工程自己打开的文件）：`src/paths.c` 的 `daytona_path_ci` 同样先按原样再忽略
  大小写，`DAYTONA.EXE` / `RES_USA.DLL` 如此，菜单改 `DAYTONA.INI` 时也走运行时的
  `hle_host_path*`，不在旁边另开一条精确匹配的路；
- **工具链**：`tools/gamepaths.py` 让 `setup.py` / `run_lift.py` / `run_difftest.py` 接受
  小写安装；`tools/*.sh` 共用的 `find_file` 同理。

指纹校验不受影响：找得到文件只是第一步，是不是这个版本仍由 `config/fingerprints.json` 的
size + sha256 决定。

## 键位

来自游戏自带的 `DAYTONA.INI` `[Input]` 段：

| 动作 | 键 |
| --- | --- |
| 加速 | `X` |
| 刹车 / 倒车 | `Z` |
| 左 / 右 | `←` `→` |
| 上 / 下 | `↑` `↓`（手动挡升挡 / 降挡） |
| Start / 确认 | `Enter` |
| 视角切换 | `F5`–`F8` |
| 返回 | `Esc` |
| 设置菜单 | `Alt`（单按）或 `F10` |

**油门是 `X` 不是 `↑`**。用 `↑` 当油门，车只会以起跑速度往前滑然后撞墙。

手柄与虚拟按键的动作也汇聚到这张键位表上（`src/input_bridge.c`）；手柄默认映射、虚拟按键
布局与移动端导入步骤见 [`docs/BUILD-MOBILE.md`](docs/BUILD-MOBILE.md)。`Enter` 不在游戏的
十个 `[Input]` 绑定里，由桥接层作为固定动作直接注入 `VK_RETURN`：虚拟按键有独立 `ENTER`
键（屏幕底部中间），手柄 Start 即 Enter（长按 Start 或 Back 才开宿主菜单）。虚拟按键另有
`SHIFT+` / `SHIFT-` 两个换挡键，映射到 `↑` / `↓`，手动挡车用它升/降挡。

## 设置菜单

**单按 `Alt`**（或 `F10`）在画面上打开设置菜单。原版是全屏运行、按住 Alt 才露出
Win32 菜单栏的那个窗口，这里把同一批功能换成一个弹出的设置面板：

- **本工程管的**：全屏、缩放滤镜（sharp/smooth/crt/nearest/integer）、画面两侧填充、
  窗口尺寸（640x480 / 1280x960 / 1920x1440 / Fit to desktop，只改 SDL 窗口并配合整数缩放，
  不改游戏内部 640x480；移动端不显示此项）、音效音量、音乐音量。
- **游戏自己管的**：Clip Size、背景/精灵细节、Motion、Background Display、See-Through、
  控制设备。这些不重写逻辑，而是把原菜单的 `WM_COMMAND` id 原样发回游戏，由它自己应用；
  每次打开菜单时从游戏实时全局变量（即启动时由 `DAYTONA.INI` 载入并被游戏菜单/快捷键
  实时更新的那份状态）同步勾选状态。
- **Unlock All Cars**：当年要用 3D 手柄输入的解锁码。现在写进 `DAYTONA.INI` 的
  `[Config] Command=UMAUMA`——就是游戏自己读的那把钥匙，并置位它对应的内存变量。
- **Key Bindings**：十个键盘动作（左/右/上/下/油门/刹车/视角 1–4）的重绑定与
  `Reset to Defaults`。选中后按下新键即生效并立即写进存档目录的 `DAYTONA.INI`
  `[Input]`（重启游戏后依然保留，安装目录原文件不动），`Esc` 取消；移动端没有实体键盘时
  可在提示页点 `Choose Key from List`（从列表选择按键）直接点选。实时改的就是游戏键盘
  轮询表 `0xC58430` 的 VK，并同步给手柄/触屏的动作→VK 桥接层；`menu_keys_check.sh`
  可自动回归。另外修正了原先 `SC_F10` 常量误写成 44（空格）导致 `F10` 开不了菜单的问题。

`Alt+R` 重开、`Alt+F4` 退出仍然有效：只有"Alt 单独按下再松开"才开菜单，组合键不算。

在 Android / iOS 上，设置菜单不走 SDL 弹窗，而是系统原生的左侧抽屉菜单（Android 用纯 framework
`ListView`，iOS 用 `UINavigationController` + `UITableView`）：屏幕顶部 `MENU` 按钮（以及手柄
Back / 长按 Start、键盘 F10）打开；`sub` 子菜单在抽屉里推入新页面，返回键/右滑逐级返回，叶子项点击后关闭
抽屉并把整数 id 交给游戏循环回调（键位重绑定提示会随之重新弹出）。菜单里还有 `Touch Controls`
（自动 / 开启 / 关闭，Auto 下用手柄会自动隐藏、触摸唤回）、`Touch Steering`（触屏转向控件：
`D-Pad` 左右方向键为默认，或切回 `Joystick` 旧八方向摇杆）与 Android 专属的 `Edit Touch Layout`
（虚拟按键布局编辑）；抽屉打开时触屏按键自动隐藏。文案跟随系统语言（中文系统显示中文，见
`src/menu_i18n.c`），直接使用系统字体，不内置字库。

细节（每个菜单项对应哪个命令 id、解锁的代码路径）见 [`docs/MENU.md`](docs/MENU.md)，
后续计划（分辨率、mod、高清材质）见 [`docs/ROADMAP.md`](docs/ROADMAP.md)。

## 声音

两条独立通路，混到同一个 SDL 音频设备：

- **音效**：游戏自己的 DirectSound 代码，`CreateSoundBuffer` 拿到的就是 guest 内存，
  软件混音器按 volume/pan/3D 位置实时读。
- **音乐**：MCI CD 音频。没有光驱，所以由 `src/mci.c` 拿一个目录里的 WAV 当"虚拟 CD"，
  `MCI_STATUS` 报告真实时长，`MCI_PLAY` 从指定 MSF 开始放，放完自动续下一轨（真 CD 机的行为）。

```sh
python3 tools/make_test_cd.py work/testcd --music -s 30   # 造一张占位 CD
DAYTONA_CD_DIR=$PWD/work/testcd ./daytona_recomp /path/to/daytona_usa
```

细节、旋钮和验证方法见 [`docs/AUDIO.md`](docs/AUDIO.md)。

## 性能与帧率诊断

生成代码默认用 `-O2`（`may_alias` 非 volatile 内存访问）+ 本地 guest 寄存器/x87 栈编译，间接调用开启目标缓存并去掉调试环写内存；SDL 事件泵做了 125 Hz 节流（Win32 `PeekMessage` 循环不再每次都泵 SDL），Linux 下默认关闭 SDL 的 udev 手柄后端以避免无 udev 守护进程机器上每次泵事件都重新 `dlopen(libudev)`（手柄仍走 `/dev/input` 枚举）。

排查帧率问题可直接加环境变量看日志：

```sh
HLE_PRESENTTRACE=1 HLE_CPUPROBE=1 ./run-daytona.sh /path/to/daytona_usa
```

`HLE_PACE_K=1` 可临时取消节拍睡眠测 guest 自身翻页率；`docs/PERFORMANCE.md` 有完整选项表、诊断开关说明和热点分析。

## 没有显示器 / 想用浏览器玩

```sh
tools/run_rc.sh        # 打印 http://127.0.0.1:8080/ ，点一下画面再按键盘
tools/run_rc.sh stop
```

Xvfb 里跑游戏，只截游戏窗口走 MJPEG 推流；按键从页面走本地 socket 进
`hle_input_key()`，和脚本化测试是同一条路。为什么不能用 VNC，见
[`docs/INTERACTIVE.md`](docs/INTERACTIVE.md)。

## 目录

```
src/main.c            PE 映射、IAT 改写、启动
src/imports.c         需要标题特有的 Win32 行为（CreateFileA、MessageBoxA…）
src/import_bridge.h   这些 shim 的原型（手写）
src/mci.c             虚拟 CD / MCI 音频
src/frame_capture.c   抓帧 + 脚本化输入（无人值守跑流程）
src/remote_input.c    浏览器遥控按键通道
src/crash_report.c    SIGSEGV 时打印 guest 寄存器和符号化回溯
src/game_menu.c       Alt/F10 设置菜单（弹出菜单 + 原菜单命令 + 解锁 + 键位重绑定）
src/paths.c           存档/设置目录，以及不区分大小写的文件查找
src/input_bridge.c    键盘/手柄/虚拟按键汇聚成 DAYTONA.INI 键位的合成 VK
src/gamepad.c         SDL GameController → 动作（Start=Enter，长按 Start/Back 开菜单）
src/touch_pad.c       虚拟按键动作位 + MENU（Android JNI / iOS 原生覆盖层）
src/platform.c        Android/iOS 的 Documents 或外部目录定位、完整性检测与导入引导
src/game_zip.c         ZIP 解压（zlib + CRC32 + 防路径穿越），iOS 导入使用
src/native_menu.c      移动端原生菜单桥（JSON 序列化 + 无锁事件队列 + menu_choose 语义）
src/menu_i18n.c        原生菜单中文文案表（仅移动端原生桥调用，按系统语言选择）
platform/android/     Android 壳（SDLActivity、GameImporter.java、NativeMenu.java、TouchPad.java）
platform/ios/         iOS 壳（Info.plist.in、daytona_ios_ui.m、daytona_ios_menu.m、Assets.xcassets）
src/recomp/gen/       lift 出来的 C          ← setup.py 生成，不入库
game/                 你自己的游戏文件        ← 不入库
analysis/             PE / 函数清单           ← setup/分析产物，不入库

config/fingerprints.json   支持哪个版本：大小、sha256、PE 头、函数数
config/lift.lock.json      反编译产物应该长什么样：函数数、字节数、头文件哈希
config/toolchain.lock.json pcrecomp 的版本锁定
tools/setup.py             校验 + 反编译（第一件事）
tools/run.sh               一条命令跑起来
tools/build_linux_glibc228.sh  Debian 10 glibc 2.28 桌面包
tools/build_android.sh / build_ios.sh  移动端构建
tools/ci_deps.py            CI 依赖拉取（WebDAV）与 lock 校验
tools/                     抓帧、音频、遥控、分析脚本
.github/workflows/ci.yml   四平台构建 + tag 发布
docs/                      AUDIO.md、MENU.md、INTERACTIVE.md、BUILD-MOBILE.md、TOOLCHAIN.md、CI.md、ROADMAP.md、PERFORMANCE.md
```

## 环境变量

| 变量 | 作用 |
| --- | --- |
| `DAYTONA_GAME_DIR` | 游戏目录（不给参数时用） |
| `DAYTONA_SAVE_DIR` | 存档/设置目录，默认 `$XDG_DATA_HOME/daytona_recomp`，`.` 表示放游戏目录 |
| `DAYTONA_INTERACTIVE` | 打开真实 SDL 窗口（`run.sh` 与发布包 `run-daytona.sh` 默认开启；直接调用 `daytona_recomp` 时需显式设置） |
| `DAYTONA_HEADLESS=1` | 让上述启动脚本不设 `DAYTONA_INTERACTIVE`（无显示器的脚本/服务器用） |
| `DAYTONA_INPUT_SCRIPT` | 脚本化按键，`at:vk[:hold],…`（帧号） |
| `DAYTONA_CAPTURE_DIR` / `_FRAMES` / `_MAX` | 抓帧到目录 |
| `DAYTONA_CD_DIR` | 虚拟 CD 目录（默认 `<game>/cdda`） |
| `DAYTONA_MASTER_GAIN` | 总音量，默认 1.0 |
| `DAYTONA_LOG_MCI` / `DAYTONA_LOG_FILES` | 打印 MCI 命令 / 文件打开 |
| `SDL_AUDIODRIVER` + `SDL_DISKAUDIOFILE` | `disk` 把混音结果写成裸 PCM，用于离线分析 |

## 自查

```sh
python3 tools/setup.py --check-only  # 只校验游戏文件和工具链
tools/run_baseline.sh               # 跑一段流程并抓帧
tools/audio_sfx_probe.sh 45 sfx     # 进比赛采音效
python3 tools/audio_quality.py work/audio/sfx.raw
python3 tools/audio_spectrogram.py work/audio/sfx.raw work/audio/sfx.png
tools/menu_shot.sh                   # Xvfb 里开菜单并截图
tools/menu_unlock_check.sh           # 走一遍 Unlock All Cars 并检查 INI
tools/menu_keys_check.sh             # 走一遍 Key Bindings（绑定/Esc 取消/恢复默认）
tools/paths_check.sh                 # 存档落在数据目录 + 全小写安装仍能跑
```

## 已知问题

- EAX 混响没有模拟，3D 音效只有距离衰减和左右声像。
- 完整 8 圈没实跑过；长时间稳定性未验证。
- 原版 CD 音轨不随包，音乐需要自己准备（或用 `make_test_cd.py` 的占位音轨）。
- 桌面验证以 Linux x86-64 为主；Debian 10 arm64 包与 Android / iOS 端由 CI 构建
  （[`docs/CI.md`](docs/CI.md)），移动端真机行为见
  [`docs/BUILD-MOBILE.md`](docs/BUILD-MOBILE.md) 的待验证项。
- 解锁隐藏车已经写进游戏自己的配置，但"选车界面多出几辆车"这一步还没有截图确认。

## 法律

这个仓库里只有自己的代码：运行库、宿主、工具，以及配置和文档。没有 Sega 的任何文件，
也没有从游戏里提取出来的东西（反编译产物是使用者在自己机器上用自己那份游戏生成的，
`.gitignore` 保证它不会被误提交）。

你需要自备一份合法获得的游戏。Daytona USA 是 SEGA 的商标，游戏资源版权归 SEGA /
原权利方所有。

`vendor/win32hle/` 来自 [pcrecomp](https://github.com/sp00nznet/pcrecomp) 的 MIT 运行时，
完整许可证与第三方声明见 `vendor/win32hle/LICENSE` 和 `vendor/win32hle/NOTICE`。
