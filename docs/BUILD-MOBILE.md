# 移动端（Android / iOS）

同一份静态重编译结果（`src/` + `vendor/win32hle/` + `src/recomp/gen/`）可以编成
Android 与 iOS 的 app。移动端安装包里**不含任何游戏数据**：首次启动时由用户导入
自己合法持有的 `DAYTONA.EXE`、`RES_USA.DLL` 和旁边全部数据文件。

> 目前阶段：CMake、构建脚本、Android / iOS 平台壳、原生导入页与虚拟按键均已落地，并由
> `.github/workflows/ci.yml` 在 CI 中构建（Android 在 `ubuntu-latest`、iOS 在 `macos-latest`，
> 配置见 [`docs/CI.md`](CI.md)）。真机安装、首次导入和触控行为仍需在设备上验证。

## 平台范围

| 平台 | 状态 | 入口 |
| --- | --- | --- |
| Linux x86-64 / arm64 | 已验证（桌面） | `src/main.c` 普通 `main()` |
| Android arm64-v8a | 壳、导入器、虚拟按键已写；CI 构建 APK；待真机 | `SDLActivity` → `libmain.so` 的 `SDL_main` |
| iOS arm64 | 壳、导入页、虚拟按键已写；CI 构建 unsigned ipa；待真机 | SDL 的 UIKit `main()` → `SDL_main` |
| Windows 原生 | 不提供（沿用原版 EXE 或 WSL2 跑 Linux 版） | — |

移动端共同点：

- 编译期默认 `DAYTONA_BASED_MEMORY=OFF`：Android 的 39 位用户地址空间、iOS 都放不下
  固定的 16 TiB guest 映射，改由宿主在运行期选基址（语义不变），如需固定基址可显式
  `-DDAYTONA_BASED_MEMORY=ON`。
- `src/main.c` 经 `<SDL2/SDL_main.h>` 把入口改名为 `SDL_main`；SDL2 提供平台 `main()`。
- 存档/设置目录取平台默认根（Android：应用外部文件目录；iOS：`Documents/`），
  win32hle 的 overlay 把游戏对 `DAYTONA.DAT` 和 `DAYTONA.INI` 的写入改道到
  `<根>/daytona_recomp/`，读取时先 overlay 再回落安装目录。
- 文件匹配沿用 Windows 的大小写不敏感规则（`daytona_path_ci` + win32hle 逐组件匹配）。

## 输入：键位表、手柄、虚拟按键

所有来源汇聚到 `src/input_bridge.c`：

```
DAYTONA.INI [Input] 的键位（overlay 优先）
        ▲
        │ 动作位 DAYTONA_ACT_*（LEFT/RIGHT/UP/DOWN/ACCEL/BREAK/V1–V4/ENTER）
   ┌────┴─────┬──────────────┐
 手柄(SDL)  虚拟按键       脚本/遥控
 src/gamepad.c  Android: TouchPad.java → JNI → touch_pad.c
                iOS:     daytona_ios_ui.m 的 DaytonaTouchPadView
```

桥把动作翻译成 `DAYTONA.INI` 里对应的 VK，以 `hle_input_key_state()` 合成按下状态，
游戏原始的 `GetAsyncKeyState`/窗口消息路径不变，所以改 `DAYTONA.INI` 的键位对三种
来源都生效（`DAYTONA_PADMAP` 可重排手柄，见 `src/gamepad.c` 头部注释）。

**手柄默认映射（XInput 风格）**

| 手柄 | 动作 |
| --- | --- |
| 左摇杆 / 十字键 | 转向（`LEFT`/`RIGHT`）与换挡（`UP` 升挡 / `DOWN` 降挡） |
| A 或 RT | 加速 `ACCEL` |
| B 或 LT | 刹车 `BREAK` |
| X / Y / LB / RB | V1 / V2 / V3 / V4 |
| Start | `ENTER`（`VK_RETURN`，开始界面按回车进入游戏） |
| 长按 Start（≥0.7 秒）或 Back | 打开宿主设置菜单（等价 F10） |

`ENTER` 不在游戏的十个 `[Input]` 键位里（游戏直接轮询 `VK_RETURN`），所以它在
`src/input_bridge.c` 中作为固定动作存在、不读 `DAYTONA.INI`，键盘改键菜单也不会动它。

**虚拟按键默认布局（两平台一致，横屏）**

| 控件 | 位置（屏幕宽高比例） | 说明 |
| --- | --- | --- |
| 转向（方向键 / 摇杆） | 左下 (0.16, 0.68)，尺寸 0.34 | 默认左右方向键（`LEFT`/`RIGHT`）；`Touch Steering` 切到 `Joystick` 时为旧八方向摇杆（0.28 死区，也发 `UP`/`DOWN`） |
| GAS | 右下 (0.86, 0.72)，0.24 | `ACCEL` |
| BRK | 下方 (0.68, 0.83)，0.17 | `BREAK` |
| SHIFT+ / SHIFT- | 右侧中部 (0.70, 0.40) / (0.70, 0.59)，各 0.14 | `UP` / `DOWN`：游戏的手动挡升挡 / 降挡键，跟随 `↑`/`↓` 的重绑定 |
| ENTER | 底部中间 (0.50, 0.88)，0.13 | `VK_RETURN`；开始界面/确认提示用（游戏主屏只认回车），传统手柄 Start 位 |
| V1–V4 | 顶部右侧一排 (0.65/0.74/0.83/0.92, 0.10)，各 0.11 | `V1`–`V4`，避开右侧油门/刹车 |
| MENU | 顶部中间 (0.50, 0.07)，0.10 | 打开原生设置抽屉（等价 F10）；Android / iOS 通用 |

- Android：`TouchPad.java`（移植自 re3-recomp MIT 实现）支持多点触控、顶部 `MENU` 按钮；
- 触屏显示模式（两端一致）：设置菜单 **Touch Controls** = `Auto`（默认，无手柄时显示，
  一有手柄输入自动让开，之后触摸屏幕重新唤出）/ `On`（常显）/ `Off`（关闭）。
- 转向控件形状（两端一致）：设置菜单 **Touch Steering** = `D-Pad`（默认，两枚左右箭头键）/
  `Joystick`（旧八方向摇杆）。游戏键盘路径只有数字式左右（`GetAsyncKeyState` 轮询
  `LEFT`/`RIGHT`），模拟转向只存在于原版接 DirectInput 方向盘/手柄时，而本工程的
  win32hle 不模拟手柄设备，所以触屏两种形状发出的都是数字 `LEFT`/`RIGHT`，摇杆并无线性力度。
- **布局编辑（Android）**：入口移到设置菜单 **Edit Touch Layout**，进入后拖动控件改位置、
  `SMALLER`/`BIGGER` 调大小、`RESET` 还原、`DONE` 保存到 SharedPreferences（布局键升为
  `layout_v3`，旧布局的 ENTER 位置与缺少换挡键的问题不会被沿用）；菜单按钮本身不可编辑。
  转向控件在编辑时仍按一个控件拖动/缩放（id 仍为 `stick`），形状由 Touch Steering 决定。
  `ENTER`、`SHIFT+`、`SHIFT-` 与其他按钮一样可拖动/缩放。iOS 仍为固定布局（无编辑器）。
- iOS：`platform/ios/daytona_ios_ui.m` 的 `DaytonaTouchPadView` 提供同一套默认布局与
  MENU 键；只在按到控件的点接管触摸，其余触摸落到 SDL 画面上（游戏内菜单仍可用）。已接
  多点触控、摇杆/按钮间滑动、Auto/On/Off、D-Pad/Joystick 与手柄使用自动隐藏（Auto 下点一下
  屏幕唤回）。
- 原生抽屉菜单打开时，两端都会自动隐藏触屏控件并释放正在按住的油门/刹车。

## Android 构建

需要：macOS/Linux/WSL 任一宿主（编 SDL 与 native 库）+ Android NDK r27c；
打 APK 另需 JDK 17、Android SDK（`platforms;android-34`、`build-tools;34.0.0`）。

```sh
# 1. 预编译 SDL2 2.30.11 + freetype + SDL2_ttf -> build/android-deps/prefix
bash tools/build_sdl_android.sh --ndk "$ANDROID_NDK_HOME" -j2

# 2. native 库 + Gradle APK
#    pcrecomp 默认取仓库根的 pcrecomp/，在别处就加 --pcrecomp DIR（或设 PCRECOMP）
bash tools/build_android.sh --ndk "$ANDROID_NDK_HOME" \
     --sdl-dir build/android-deps/prefix -j2
# -> platform/android/app/build/outputs/apk/debug/app-debug.apk

# 发布 / CI 用的 release 包（用仓库共享 key 签名）
bash tools/build_android.sh --ndk "$ANDROID_NDK_HOME" \
     --sdl-dir build/android-deps/prefix --release -j2
# -> platform/android/app/build/outputs/apk/release/app-release.apk

# 只编 libmain.so（不需 JDK / Android SDK）
bash tools/build_android.sh --native-only
```

`build_android.sh` 做的事：用 NDK 工具链 `cmake` 出 `libmain.so`；把 `libmain.so`、
`libSDL2.so`、`libSDL2_ttf.so` 放进 `platform/android/app/src/main/jniLibs/arm64-v8a/`；
再跑 `./gradlew --no-daemon assembleDebug`（`--release` 时 `assembleRelease`）。APK 内没有游戏数据。

### APK 签名

- release 构建（`--release`，以及 CI 的 Release / Test build）统一使用仓库里的共享签名 key：
  `platform/android/daytona-release.keystore`（PKCS12，RSA 2048，alias `daytona`，配置在
  `platform/android/keystore.properties`），证书 SHA-256 为
  `EA:E6:37:5B:C7:A9:DF:3E:90:AF:27:B2:9A:52:06:C3:4F:D8:6C:D0:80:A4:EC:53:54:00:09:BD:57:D4:D6:F8`。
- 这个 key 有意随仓库公开，只用于保证所有 CI / 本地构建签名一致、新包能覆盖旧包安装；**不是**
  应用商店或私密发布的 key，不要复用到别处。若 `keystore.properties` 或 keystore 缺失，Gradle
  回退到 debug 签名（本地 `assembleDebug` 仍是 debug 签名）。
- 之前的测试包都是 debug 签名且每次 CI 的 debug keystore 都不同；换成 release 包后需要
  **先卸载旧包一次**（签名不同无法覆盖安装，`adb uninstall com.daytona.recomp`），之后所有
  release / Test build APK 都可以直接覆盖升级。

安装与首次启动：

```sh
adb install -r platform/android/app/build/outputs/apk/debug/app-debug.apk
adb logcat -s SDL daytona_recomp DEBUG
```

- 启动时检测游戏文件完整性（`DAYTONA.EXE`、`RES_USA.DLL`、`COURSE0.BIN` 必需；
  `DAYTONA.INI` 和 `DAYTONA.DAT` 由游戏首次运行自动生成，不作门槛；文件名大小写不敏感）。
  缺失或不完整时弹出原生导入对话框，可选两种方式（SAF，无需存储权限）：
  - **选择文件夹**：调系统目录选择器（`ACTION_OPEN_DOCUMENT_TREE`）递归复制；
  - **选择 ZIP 包**：调系统文件选择器（`ACTION_OPEN_DOCUMENT`），用 `ZipInputStream`
    流式解压（CRC32 校验、`..` 路径穿越拦截、跳过 `__MACOSX`/`.DS_Store`、限制解压体积），
    ZIP 里带一层外层目录也可以自动展平。
- 导入先写入 `Android/data/com.daytona.recomp/files/game.import`，校验齐全后才替换 `game/`；
  旧的 `game/` 先改名 `game.old` 备份，失败自动回滚，非破坏式更新。导入失败对话框会显示原因
  并允许直接重试，不会直接退出游戏；只有点“退出”才结束进程。
- 导入器与游戏一样按 Windows 规则忽略文件名大小写（`findCi`）：小写 `daytona.exe` /
  `res_usa.dll` / `course0.bin` 也能通过校验，安装时重命名为标准大写名。文件直接位于所选
  文件夹或 ZIP 根目录（没有外层目录）时也能正常安装（此前暂存目录会在搬移前被误删）。
- 也可以提前 `adb push` 到该目录；`src/platform.c` 会连同 `game/<子目录>/` 一起查找。
- 菜单：触屏顶部 `MENU` 按钮 / 手柄 Back 或长按 Start / 键盘 `F10` 打开的是 Android 原生左侧抽屉
  （`NativeMenu.java`，纯 framework 控件，无 androidx 依赖），子页在抽屉内推入，实体返回键逐级
  返回。菜单树由 `src/native_menu.c` 序列化为 JSON 交给 Java，点击结果只把整数 id 投进无锁队列，
  在游戏循环里调 `chosen(id)`。系统语言为中文时显示中文文案（`src/menu_i18n.c`），字体直接用
  系统默认字体。菜单内 `Touch Controls` 切换 Auto/On/Off，`Touch Steering` 切换 D-Pad/摇杆，
  `Edit Touch Layout` 进入触屏布局编辑；
  键位修改除按外接键盘外，还可在改键提示页点 **Choose Key from List** 从屏幕列表选键。
- 存档与设置写到 `Android/data/com.daytona.recomp/files/daytona_recomp/`。
- CD 音乐可选：把 WAV 音轨放到游戏目录的 `cdda/`。

## iOS 构建

需要 macOS + Xcode（含 `iphoneos` SDK）、CMake ≥ 3.20、Python 3.10+ 生成的
`src/recomp/gen/` 与 pcrecomp checkout。**不需要** MoltenVK 或 Vulkan。

```sh
# 1. 静态 SDL2 2.30.11 + freetype + SDL2_ttf（含 UIScene 生命周期补丁）
bash tools/build_sdl_ios.sh --prefix "$PWD/build/ios-deps/prefix" -j2

# 2. 配置 + 无签名构建 + 打包 ipa
bash tools/build_ios.sh --pcrecomp /path/to/pcrecomp \
     --sdl-dir "$PWD/build/ios-deps/prefix" -j2
# -> build-ios/Release-iphoneos/daytona_recomp.app
# -> dist/Daytona-ios-unsigned.ipa (Payload/daytona_recomp.app)
```

`build_ios.sh` 内部等价于：

```sh
cmake -S . -B build-ios -G Xcode \
  -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_DEPLOYMENT_TARGET=13.0 \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DPCRECOMP=/path/to/pcrecomp -DDAYTONA_SDL2_DIR="$PWD/build/ios-deps/prefix"
cmake --build build-ios --config Release -- \
  -sdk iphoneos -destination 'generic/platform=iOS' \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
```

关键配置：

- `platform/ios/Info.plist.in`：bundle id `com.daytona.recomp`、显示名 **Daytona**、
  仅横屏、`UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`（Documents 在
  “文件”App 与 Finder/iTunes 文件共享里可见）、`UIApplicationSceneManifest`
  （UIScene 生命周期，Xcode 26 / iOS 26 SDK 强制要求；SDL2 端补丁在
  `tools/patch_sdl2_ios.py`）。
- `platform/ios/Assets.xcassets`：本工程自己生成的棋盘旗图标（全套 iPhone/iPad 尺寸 +
  1024 营销图标，`tools/make_icons.py`），CMake 以 `ASSETCATALOG_COMPILER_APPICON_NAME=AppIcon`
  交给 Xcode 的 `actool`。
- `platform/ios/daytona_ios_ui.m`（ARC）：导入引导页（可直接选文件夹或 ZIP 包导入）、
  `stderr → Documents/daytona.log`、虚拟按键覆盖层。
- `platform/ios/daytona_ios_menu.m`（ARC）：原生左侧抽屉菜单，内嵌 `UINavigationController`
  与 `UITableView`（系统字体自动回退苹方），页栈、返回按钮与右滑返回手势都由系统处理。
- `CMakeLists.txt`：`IOS` 时 `enable_language(OBJC)`、`MACOSX_BUNDLE` 属性、链接
  `libSDL2main.a`（静态 SDL2 的 UIKit `main()`）与 `UIKit/Foundation/...` 框架。

安装与首次启动：

1. 用 **TrollStore** 直接装 `dist/Daytona-ios-unsigned.ipa`（TrollStore 在设备上伪签名，
   无需 Mac/证书），或用 AltStore / Sideloadly 等自签工具；有自己的开发者证书时也可用
   Xcode 打开 `build-ios` 的工程配置签名。
2. 首次启动若 `Documents` 里没有完整游戏文件，`src/platform.c` 会调用
   `daytona_ios_show_import_guide()` 显示原生导入页，并显示具体缺失项。
3. 导入方式（任选）：
   - 点页面上的 **“选择游戏文件夹”** 或 **“选择 ZIP 包”** 直接通过系统文档选择器导入：
     后台复制/解压（ZIP 走 `src/game_zip.c` 的 C 解压器，CRC32 校验）到暂存目录，校验齐全后
     非破坏式替换到 `Documents/game/`，失败原地显示错误原因可立即重选；必需文件同样大小写
     不敏感匹配并重命名为大写，文件夹/ZIP 根目录直接放文件也可正常安装；
   - 手动拷贝：iPhone/iPad 用“文件”App → 我的 iPhone/iPad → **Daytona** 拷入；或 macOS 访达
     文件共享 / Windows iTunes 文件共享拖入，然后点“重新检查”。
4. `Documents/`、`Documents/game/` 或 `Documents/<任意一层子目录>/` 都会被识别（大小写不敏感），
   要求 `DAYTONA.EXE`、`RES_USA.DLL`、`COURSE0.BIN` 存在；`DAYTONA.INI`、`DAYTONA.DAT` 自动生成，
   不要求导入。顶部 `MENU` 按钮 / 手柄 Back 或长按 Start / 键盘 F10 打开原生抽屉；菜单打开时触屏按钮
   自动隐藏；菜单文案跟随系统语言（中文系统显示中文）。触屏模式（Auto/On/Off）与改键列表
   （**Choose Key from List**）与 Android 相同。
5. 存档与设置在 `Documents/daytona_recomp/`（`src/paths.c` + overlay），启动日志在
   `Documents/daytona.log`。CD 音乐可选：把 WAV 放在游戏目录的 `cdda/`。

## CI 构建与产物

`.github/workflows/ci.yml` 的 `android` / `ios` job 就是上面脚本的自动化版本：

- `android`（`ubuntu-latest`）：JDK 17 + Android SDK 34 + NDK r27c → `build_sdl_android.sh` →
  `build_android.sh --release`，产出用共享 key 签名的 `Daytona-android-arm64.apk`（job 里用
  `apksigner verify` 校验证书；`--native-only` 只编 `libmain.so`）；
- `ios`（`macos-latest`）：`build_sdl_ios.sh`（静态 SDL2 + UIScene 补丁）→ `build_ios.sh`，
  产出 `Daytona-ios-unsigned.ipa`。

两个 job 都从 `deps` job 的 Actions cache 恢复 `src/recomp/gen` 与 `pcrecomp`（由
`tools/ci_deps.py` 从私有 WebDAV 拉取并按 lock 校验），完整配置、WebDAV 目录布局和本地复现
命令见 [`docs/CI.md`](CI.md)。CI 只构建，不运行游戏、不替代真机验证。

## 已知限制 / 待验证

- iOS 壳、原生导入页、虚拟按键尚未在真机上跑过：CI 只验证到能编出 `.app` / `.ipa`；需在设备上
  侧载验证（首次导入流程、触摸坐标、横屏、UIScene 生命周期）。
- Android 壳与虚拟按键自移植后尚未在真机复测；`build_android.sh` 的 NDK/Gradle 路径由 CI
  构建验证，真机仍需复测 SAF 导入与触控。
- iOS 虚拟按键为固定布局（无布局编辑器；支持 Auto/On/Off 与 D-Pad/Joystick，Auto 下首次手柄
  输入后隐藏、点屏幕唤回）；Android 的布局编辑器在设置菜单 `Edit Touch Layout` 中。
- 触屏改键：改键提示页的 `Choose Key from List` 提供常用键（方向/回车/空格/字母/数字/
  F1–F12 等），外接键盘仍可按任意键捕获、Esc 取消。
- 移动端软键盘/文本输入未接（游戏内改名等场景不受影响）；手柄热插拔每 60 帧轮询一次。
- 移动包不含任何游戏数据；请勿把游戏文件放进 app/APK 的 bundle 或 `assets/`。
