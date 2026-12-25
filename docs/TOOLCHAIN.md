# 工具链与生成树

`DAYTONA.EXE` / `RES_USA.DLL` → `pe_analyze` → `disasm32` → `lift32` → `src/recomp/gen/*.c`
这条链路由 pcrecomp 提供，和本项目自己的运行库（`vendor/win32hle/`）分开管理。

## pcrecomp

- 不是 git checkout：从 zip 解出来的 `pcrecomp-main/` 目录，所以按**文件哈希**锁定在
  `config/toolchain.lock.json`（145 个文件：`cmake/`、`templates/`、`tools/{pe,disasm,lift,classify,cpp}/`、
  `runtime/{compat,recomp32,recomp32_cpu,win32hle}/`、`README.md` / `LICENSE` / `NOTICE`）。
- 构建时 CMake 需要它：`-DPCRECOMP=/path/to/pcrecomp`（或 `$PCRECOMP`），用到
  `cmake/pcrecomp_gen.cmake`（把生成 C 设为 `-O0`）、`runtime/compat`、`runtime/recomp32`、
  `runtime/native32` 头文件目录，以及 `tools/{pe,disasm,lift}` 的 Python 模块（lift 时）。
- 更新工具链后重新生成锁：

  ```sh
  cmake --build build --target toolchain_lock     # 或
  python3 tools/gen_toolchain_lock.py --pcrecomp /path/to/pcrecomp \
      --output config/toolchain.lock.json
  ```

  CI 的 `deps` job 会用这份锁校验 WebDAV 上的 `pcrecomp.tar.gz`，锁变了缓存 key 跟着变。

## 生成树（`src/recomp/gen/`）

- 来自玩家自己的游戏文件，由 `tools/setup.py` 调 `tools/run_lift.py` 生成，**不入库**。
- 当前锁定的翻译：2246 个函数（`DAYTONA.EXE` 2165 + `RES_USA.DLL` 的少量 code stub），
  6 个 chunk + `recomp_dispatch.c`，全部生成 `.c` 合计 35,925,846 字节，覆盖率 95.7%。
- `config/lift.lock.json` 记录：`functions`、`chunks`、`generated_bytes`、
  `recomp_funcs_h_sha256`、`recomp_dispatch_sha256`、`lift_errors`。同一份 EXE 加同一份
  pcrecomp 产出逐字节相同，所以任何一项不符都说明 EXE 或工具链变了。
- `tools/setup.py` 在 lift 后核对这份锁（不一致只警告，因为生成代码最终要靠运行验证）；
  CI 的 `tools/ci_deps.py verify` 把它当硬性条件，不符直接失败。
- 手动更新锁文件时对应关系：

  ```sh
  sha256sum src/recomp/gen/recomp_funcs.h src/recomp/gen/recomp_dispatch.c
  wc -c src/recomp/gen/recomp_*.c        # 求和（含 recomp_dispatch.c）
  grep -c '^void recomp_' src/recomp/gen/recomp_funcs.h
  ls src/recomp/gen/recomp_0*.c | wc -l  # chunk 数（不含 dispatch）
  ```

## 和 CI 的关系

`src/recomp/gen` 与 `pcrecomp` 都不在仓库里。`.github/workflows/ci.yml` 的 `deps` job
从 WebDAV 拉 `gen.tar.gz` / `pcrecomp.tar.gz`，解包后按上述两份锁逐项校验，再存入
Actions cache 供四个平台的构建 job 恢复。目录布局、归档命令和 secrets 配置见
[`CI.md`](CI.md)。

## 自己重新生成

```sh
# 1. 放入自己的合法游戏文件
cp /path/to/daytona_usa/* game/

# 2. 校验指纹 + lift（会打印与 lift.lock.json 的比对结果）
python3 tools/setup.py --pcrecomp /path/to/pcrecomp

# 3. 重新配置/编译
cmake -S . -B build -DPCRECOMP=/path/to/pcrecomp
cmake --build build -j
```
