# CI 与发布

`.github/workflows/ci.yml` 在 GitHub Actions 上构建四个平台（Linux x64 / arm64、
Android arm64-v8a、iOS arm64，不含 Windows 原生），并在推送 `v*` tag 时发布 Release。

## Job 一览

构建逻辑放在可复用 workflow 里（`_deps.yml`、`_build-linux.yml`、`_build-android.yml`、
`_build-ios.yml`），`ci.yml` 和试编用的 `dev-build.yml` 都调用它们，改一处两边生效。

| job | runner | 做什么 | 产物 |
| --- | --- | --- | --- |
| `deps`（`_deps.yml`） | `ubuntu-latest` | 从 WebDAV 拉 `gen.tar.gz` + `pcrecomp.tar.gz`，解包后按 `config/lift.lock.json` / `config/toolchain.lock.json` 校验，结果存 Actions cache | Actions cache |
| `checks` | `ubuntu-latest` | shell / Python 语法检查、`tools/touch_pad_check.sh`、`tools/ios_platform_check.sh`（不需要游戏文件） | 无 |
| `linux`（矩阵 `x64` / `arm64`，`_build-linux.yml`） | x64：`ubuntu-latest`；arm64：`ubuntu-24.04-arm`（原生，不走 QEMU） | `docker run debian:10` 在**目标架构的原生容器**里跑 `tools/build_linux_glibc228.sh`：Debian 10 apt 源切 `archive.debian.org`、CMake 3.25.3 官方二进制、源码编译 SDL2 2.30.11 + SDL2_ttf 2.22.0、`readelf -V` 校验 GLIBC ≤ 2.28、打包带 `$ORIGIN/lib` rpath | `daytona-recomp-linux-x86_64.tar.gz`、`daytona-recomp-linux-aarch64.tar.gz` |
| `android`（`_build-android.yml`） | `ubuntu-latest` | JDK 17 + Android SDK（`platforms;android-34`、`build-tools;34.0.0`）+ NDK r27c → `tools/build_sdl_android.sh` → `tools/build_android.sh --release`（`libmain.so` + Gradle `assembleRelease`，用仓库共享 key `platform/android/daytona-release.keystore` 签名，`apksigner verify` 校验证书） | `Daytona-android-arm64.apk` |
| `ios`（`_build-ios.yml`） | `macos-latest` | Xcode + `tools/build_sdl_ios.sh`（含 UIScene 生命周期补丁）→ `tools/build_ios.sh`（不签名） | `Daytona-ios-unsigned.ipa` |
| `release` | `ubuntu-latest`，仅 `v*` tag | 下载全部 artifact，生成 `SHA256SUMS.txt`，`gh release create` 发布；**默认一律 `--prerelease`**（见下文） | GitHub Release |

## APK 签名

Android 的 Release 与 Test build 产物都是 **release 签名包**（不再是 debug APK），签名使用仓库里
随代码提交的共享 key：`platform/android/keystore.properties` +
`platform/android/daytona-release.keystore`（PKCS12，alias `daytona`，证书 SHA-256
`EA:E6:37:5B:C7:A9:DF:3E:90:AF:27:B2:9A:52:06:C3:4F:D8:6C:D0:80:A4:EC:53:54:00:09:BD:57:D4:D6:F8`）。
所有 CI 运行和本地 `--release` 构建得到的 APK 签名相同，可以互相覆盖安装；这是公开的项目构建
key，不是商店 / 私密 key。CI 不需要额外的签名 secrets。旧 debug 签名测试包需卸载一次后再装
release 包。细节见 [`BUILD-MOBILE.md`](BUILD-MOBILE.md)。

## 触发与版本号

- push 到 `main` / `master` 或手动 `workflow_dispatch`：只构建并上传 artifact，**不发布**。
- 只有手动推送 `v*` tag 才发 Release（推 main 永远不会自动发版）。
- **成熟前只发 pre-release**：`release` job 默认总是带 `--prerelease`。等要发正式版时，在仓库
  Variables 里设 `DAYTONA_STABLE_RELEASE=true`，之后 tag 的 Release 才是正式版。tag 名建议
  用 `v0.2.0-pre.1` 这类形式。
- tag `v0.2.0-pre.1` 的版本名是 `0.2.0-pre.1`（去掉前导 `v`）：
  - Android：`versionName` 取 tag，`versionCode` 取 `git rev-list --count HEAD`；
  - iOS：`CFBundleShortVersionString` / `CFBundleVersion` 取 tag（经 `-DDAYTONA_VERSION`）；
  - 非 tag 构建（如试编）：Android `versionName = 0.0.0-<sha7>`，iOS 同样用 `0.0.0-<sha7>`。
- 版本名以 tag 为唯一来源，不读 `CMakeLists.txt` 里的 `project(... VERSION)`。

## Test build：单平台试编 → bashupload.app

改完代码想立刻在设备上试，又不想打 tag 发 Release 时用
`.github/workflows/dev-build.yml`（Actions 页面里的 **Test build (one platform ->
bashupload.app)**，只能手动触发）：

1. Actions → Test build → **Run workflow**；
2. 在分支下拉里选要测的分支（`workflow_dispatch` 的 ref；测未合并的改动要先 push 分支）；
3. `platform` 选一个：`android` / `ios` / `linux-x64` / `linux-arm64`；
4. 运行结束后打开 run 页面的 **Summary**，里面有一条 bashupload.app 链接（job 日志里也有）。

行为：

- 只跑 `deps` 和所选平台的 build job，其余平台跳过；产物仍然会作为 Actions artifact 保留；
- `upload` job 用 `curl -T` 把产物传到 `https://bashupload.app/`，带
  `X-Expiration-Seconds: 86400`（24 小时内可重复下载，过期自动删除）；
- 每次运行都会消耗一次 `deps` 缓存恢复（命中缓存时几秒）和所选平台的构建时间。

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
| `DAYTONA_STABLE_RELEASE` | 设为 `true` 时 `release` job 才发正式版；不设置（或其它值）时所有 tag Release 都是 pre-release。成熟前不要设。 |

arm64 Linux 用 GitHub 托管的原生 `ubuntu-24.04-arm` runner（公共仓库可用），已直接写在
`ci.yml` 的矩阵里，不需要额外变量。之前如果设置过 `DAYTONA_ARM64_RUNNER` 变量，可以删掉。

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
bash tools/build_android.sh --ndk "$ANDROID_NDK_HOME" --pcrecomp "$PWD/pcrecomp" \
    --sdl-dir "$PWD/build/android-deps/prefix"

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
- 首次实跑暴露并修复的三处：`android-actions/setup-android` 的 `packages` 必须是空格分隔的
  单行字符串；iOS 的 `MACOSX_BUNDLE` 目标安装规则必须带 `BUNDLE DESTINATION`；
  `build_android.sh` 的 cmake 没有传 `-DPCRECOMP`（干净构建目录会直接报错）。
