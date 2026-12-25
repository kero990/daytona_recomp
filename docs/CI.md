# CI 与发布

`.github/workflows/ci.yml` 在 GitHub Actions 上构建四个平台（Linux x64 / arm64、
Android arm64-v8a、iOS arm64，不含 Windows 原生），并在推送 `v*` tag 时发布 Release。

## Job 一览

| job | runner | 做什么 | 产物 |
| --- | --- | --- | --- |
| `deps` | `ubuntu-latest` | 从 WebDAV 拉 `gen.tar.gz` + `pcrecomp.tar.gz`，解包后按 `config/lift.lock.json` / `config/toolchain.lock.json` 校验，结果存 Actions cache | Actions cache |
| `checks` | `ubuntu-latest` | shell / Python 语法检查、`tools/touch_pad_check.sh`、`tools/ios_platform_check.sh`（不需要游戏文件） | 无 |
| `linux`（矩阵 `x64` / `arm64`） | `ubuntu-latest`（arm64 默认 QEMU，见下文） | `docker run debian:10` 在**目标架构的原生容器**里跑 `tools/build_linux_glibc228.sh`：Debian 10 apt 源切 `archive.debian.org`、CMake 3.25.3 官方二进制、源码编译 SDL2 2.30.11 + SDL2_ttf 2.22.0、`readelf -V` 校验 GLIBC ≤ 2.28、打包带 `$ORIGIN/lib` rpath | `daytona-recomp-linux-x86_64.tar.gz`、`daytona-recomp-linux-aarch64.tar.gz` |
| `android` | `ubuntu-latest` | JDK 17 + Android SDK（`platforms;android-34`、`build-tools;34.0.0`）+ NDK r27c → `tools/build_sdl_android.sh` → `tools/build_android.sh`（`libmain.so` + Gradle `assembleDebug`） | `Daytona-android-arm64-debug.apk` |
| `ios` | `macos-latest` | Xcode + `tools/build_sdl_ios.sh`（含 UIScene 生命周期补丁）→ `tools/build_ios.sh`（不签名） | `Daytona-ios-unsigned.ipa` |
| `release` | `ubuntu-latest`，仅 `v*` tag | 下载全部 artifact，生成 `SHA256SUMS.txt`，`gh release create` 发布；tag 含 `-` 自动标 prerelease；Release 已存在时用 `gh release upload --clobber` 覆盖 | GitHub Release |

## 触发与版本号

- push 到 `main` / `master` 或手动 `workflow_dispatch`：只构建并上传 artifact，不发布。
- 推送 `v*` tag：构建 + 发布 Release。tag `v0.2.0-rc1` 的版本名是 `0.2.0-rc1`（去掉前导 `v`）：
  - Android：`versionName` 取 tag，`versionCode` 取 `git rev-list --count HEAD`；
  - iOS：`CFBundleShortVersionString` / `CFBundleVersion` 取 tag（经 `-DDAYTONA_VERSION`）；
  - 非 tag 构建：Android `versionName = 0.0.0-<sha7>`，iOS 用 `CMakeLists.txt` 的默认版本。
- 版本名以 tag 为唯一来源，不读 `CMakeLists.txt` 里的 `project(... VERSION)`。

## 仓库配置

Secrets（Settings → Secrets and variables → Actions）：

| Secret | 说明 |
| --- | --- |
| `WEBDAV_URL` | 存放 `gen.tar.gz` 和 `pcrecomp.tar.gz` 的 WebDAV 目录 URL（末尾斜杠可有可无） |
| `WEBDAV_USER` | WebDAV 用户名（匿名可读可留空） |
| `WEBDAV_PASS` | WebDAV 密码 / 应用密码 |

可选仓库变量（Settings → Secrets and variables → Actions → Variables）：

| Variable | 说明 |
| --- | --- |
| `DAYTONA_ARM64_RUNNER` | 设为 `ubuntu-24.04-arm` 时，`linux-arm64` 用 GitHub 原生 arm64 runner（公共仓库免费，快很多）；不设置时在 `ubuntu-latest` 上用 `docker/setup-qemu-action` + `docker run --platform linux/arm64` 模拟，任何仓库都能跑但慢 |

`release` job 用 `GITHUB_TOKEN` 创建 Release（job 级 `permissions: contents: write`）。如果仓库
把默认 token 权限限制为只读，需要在 Settings → Actions → General 里允许 workflow 写权限。
不需要额外的 `GH_TOKEN` secret。

## WebDAV 里放什么

两个归档都不属于这个仓库：`src/recomp/gen` 是从玩家自己的 `DAYTONA.EXE` / `RES_USA.DLL`
lift 出来的 C（`tools/setup.py` 生成），`pcrecomp` 是外部工具链 checkout（不是 git 仓库，
按文件哈希锁定）。**不要**把它们提交进公开仓库；放在私有 WebDAV，由 CI 在授权后拉取。

在已经跑过 `python3 tools/setup.py` 的机器上制作：

```sh
# gen.tar.gz：仓库根下的 src/recomp/gen（保留 src/recomp/gen 路径）
tar -czf gen.tar.gz -C /path/to/daytona_recomp src/recomp/gen

# pcrecomp.tar.gz：一个顶层目录，里面是 pcrecomp checkout（含 cmake/pcrecomp_gen.cmake）
tar -czf pcrecomp.tar.gz -C /path/to pcrecomp-main .

# 上传到 WEBDAV_URL 指向的目录
curl -fsS -u "$WEBDAV_USER:$WEBDAV_PASS" -T gen.tar.gz      "$WEBDAV_URL/gen.tar.gz"
curl -fsS -u "$WEBDAV_USER:$WEBDAV_PASS" -T pcrecomp.tar.gz "$WEBDAV_URL/pcrecomp.tar.gz"
```

`tools/ci_deps.py` 解包时的布局要求很宽松：`gen.tar.gz` 里只要有一个目录同时含
`recomp_funcs.h` 和 `recomp_dispatch.c`；`pcrecomp.tar.gz` 里只要有一个目录含
`cmake/pcrecomp_gen.cmake`（顶层目录名不限）。

解包后校验的内容（与仓库里 `tools/setup.py` 的锁一致）：

- `gen`：`recomp_funcs.h` / `recomp_dispatch.c` 的 sha256、chunk 数、全部生成 `.c` 的总字节数、
  函数数 —— 对照 `config/lift.lock.json`；
- `pcrecomp`：`config/toolchain.lock.json` 里 145 个锁定文件的 size + sha256，外加
  `cmake/pcrecomp_gen.cmake` 与 `runtime/native32` 存在。

校验失败（EXE 版本不对、pcrecomp 被改过、归档不完整）会让 `deps` job 直接失败，不会编出与
验证过的翻译不同的二进制。缓存 key 为
`daytona-deps-v1-<lift.lock + toolchain.lock 的哈希>`：lock 变了会自动重拉；换了归档但 lock
没变时，到 Actions → Caches 删掉对应 key，或临时改一下 `ci.yml` 里的 `v1` 前缀。

## 本地复现

```sh
# 已有 gen + pcrecomp checkout 时，只做 CI 的 verify 步骤
python3 tools/ci_deps.py verify --pcrecomp-dir /path/to/pcrecomp

# 用本地归档走一遍 CI 的 fetch（不联网）
python3 tools/ci_deps.py fetch --root /path/to/scratch \
    --gen-tar gen.tar.gz --pcrecomp-tar pcrecomp.tar.gz

# 直接从 WebDAV 拉
WEBDAV_URL=... WEBDAV_USER=... WEBDAV_PASS=... python3 tools/ci_deps.py fetch --root .
```

workflow 里的构建步骤与 `tools/` 脚本一一对应，可在本地单独执行：

```sh
# Linux 原生 glibc 2.28（需要 Docker；在仓库根执行）
docker run --rm --platform linux/amd64 -v "$PWD:/work" -w /work debian:10 \
    bash /work/tools/build_linux_glibc228.sh --arch x64 \
      --pcrecomp /work/pcrecomp --src /work --out /work/dist --jobs "$(nproc)"

# Android（NDK r27c、JDK 17、ANDROID_HOME）
bash tools/build_sdl_android.sh --ndk "$ANDROID_NDK_HOME" --prefix "$PWD/build/android-deps/prefix"
bash tools/build_android.sh --ndk "$ANDROID_NDK_HOME" --sdl-dir "$PWD/build/android-deps/prefix"

# iOS（macOS + Xcode）
bash tools/build_sdl_ios.sh --prefix "$PWD/build/ios-deps/prefix"
bash tools/build_ios.sh --pcrecomp "$PWD/pcrecomp" --sdl-dir "$PWD/build/ios-deps/prefix"
```

## 已知限制

- CI 只做编译、打包和不需要游戏文件的桌面逻辑自检；**不运行游戏**（CI 里没有也不应该有游戏
  数据）。运行时回归仍在有游戏文件的机器上用 `tools/run_baseline.sh`、`tools/input_check.sh` 做。
- 移动端产物未签名：iOS `.ipa` 用 TrollStore / AltStore / Sideloadly 侧载；Android 是 debug APK。
- 真机行为（Android SAF 导入、虚拟按键与布局编辑器、iOS “文件”App 导入与触摸、手柄热插拔）
  无法由 CI 替代，仍需真机验证。
- 本 workflow 尚未在 GitHub Actions 上实跑过：第一次 push 后要留意 `ios` job 的 Xcode 命令行
  参数与 `android` job 的 Gradle wrapper 下载，这是本地无法验证的两处。
