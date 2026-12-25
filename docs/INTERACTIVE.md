# 交互测试：浏览器里直接玩

给"人上手试"用的会话。跑起来以后浏览器里就是真实游戏画面，键盘直接驱动游戏，
不是录像、不是脚本回放。

```
tools/run_rc.sh          # 启动，最后打印 http://127.0.0.1:8080/
tools/run_rc.sh stop     # 结束
```

打开页面后先**点一下画面**（取得键盘焦点，遮罩会消失），然后就能开。

## 键位

键位来自游戏自带的 `DAYTONA.INI` 的 `[Input]` 段，不是猜的：

| 动作 | 键 | VK |
| --- | --- | --- |
| 加速 | `X` | 0x58（`ACCEL=88`）|
| 刹车 / 倒车 | `Z` | 0x5A（`BREAK=90`）|
| 左 / 右 | `←` `→` | 0x25 / 0x27 |
| 上 / 下 | `↑` `↓` | 0x26 / 0x28 |
| Start / 确认 | `Enter` | 0x0D |
| 视角切换 | `F5`–`F8` | 0x74–0x77 |
| 返回 | `Esc` | 0x1B |

注意**油门是 X 不是 ↑**。用 ↑ 当油门时车只会以起跑速度往前滑然后撞墙，很容易
被误判成"控制没接上"。

## 为什么不用 VNC

一开始的交互窗口方案是 Xvfb + x11vnc + noVNC，走不通，两个原因都记在这里免得
再踩一遍：

1. **XTEST 注入的键到不了游戏。** 这个移植版的输入走 win32hle 自己的按键表，
   XTEST / `xdotool key` / VNC 客户端发的键只到 X server，游戏读不到。所以哪怕
   VNC 连上了也只能看画面不能玩。
2. **x11vnc 和 websockify 打架。** 本机 x11vnc 0.9.17 的 libvncserver 会对首包做
   WebSocket 嗅探，而 websockify 转发的是解封后的裸 RFB，于是 x11vnc 记
   `webSocketsHandshake: unknown connection error` 并挂断，浏览器页面能开、画面永远
   出不来。另外 `-nowebsockets` 在 0.9.17 里已被移除（传了会直接 `unrecognized
   option` 退出），x11vnc 自带的 `-httpdir` 端口也不处理 WS 升级。

## 现在的做法

```
Xvfb :97 (1280x960)
  └── daytona_recomp（SDL x11 窗口，启动后由 xdotool 缩到 640x480 并移到 0,0）
        └── DAYTONA_INPUT_PORT=7080  ← 按键从这里进
ImageMagick import ──► JPEG ──► rc_server.py ──► 浏览器 multipart/x-mixed-replace
                                        ▲
                                   POST /key?vk=&down=
```

- **画面**：`import -window <游戏窗口>` 抓 640x480，JPEG 质量 62，约 35 fps。
  抓整个 1280x960 root 只有 9.9 fps，抓窗口后提到 35——像素量是决定因素。
- **按键**：页面把 `event.keyCode`（数值与 Windows VK 一致）POST 给 `rc_server.py`，
  它转成 `<vk> <down>\n` 写进游戏的 localhost socket，`src/remote_input.c` 收到后调
  `hle_input_key()`，也就是脚本化测试用的同一条路径，所以行为与已验证的注入一致。
- 第二个连接会顶掉第一个，刷新页面不会留下卡住的按键；页面失焦时会把所有按下的
  键补发 `up`。

## 启动时可能遇到的

- 端口：网页 8080、游戏输入 7080、显示号从 97 起自动找空闲的（`WEB_PORT` /
  `INPUT_PORT` / `DISPLAY_NUM` 可覆盖）。
- 音频是 `dummy`：WSL 里没有 PulseAudio，浏览器这边听不到声音。音频实现本身是好的，
  见 `docs/AUDIO.md`，用 `SDL_AUDIODRIVER=disk` 可以把声音落成文件听。
- 页面上 F5 已经被 `preventDefault` 拦下，不会刷新；Esc 在某些浏览器会退出全屏，
  按之前先退全屏即可。

## 相关文件

- `tools/run_rc.sh` —— 启动/停止会话
- `tools/rc_server.py` —— 抓屏推流 + 按键转发 + 页面
- `src/remote_input.c` —— 游戏内 socket → `hle_input_key()`
- `src/frame_capture.c` —— headless 用的抓帧与脚本输入（另一条路，见 `docs/AUDIO.md`）
