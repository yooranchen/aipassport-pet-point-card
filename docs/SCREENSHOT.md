# 真机截屏使用说明

卡片固件已内置 USB 串口截屏服务（`FAP_SCREENSHOT_V1`）。USB 连接电脑后，在项目根目录 `points-pet-card/` 下运行一条命令即可抓取 240×320 的真机画面。

## 快速开始

```bash
cd /path/to/points-pet-card
/usr/bin/python3 tools/screenshot.py
```

成功后输出：

```text
已抓取 240×320: /path/to/points-pet-card/artifacts/device-screen.png
```

![真机截屏示例](../artifacts/device-screen.png)

默认输出到 `artifacts/device-screen.png`，重复抓图会覆盖该文件。

## 命令参数

```bash
/usr/bin/python3 tools/screenshot.py [选项]
```

| 参数 | 默认值 | 说明 |
| --- | --- | --- |
| `--port` | 自动探测 `/dev/cu.usbmodem*`、`/dev/ttyACM*`、`/dev/ttyUSB*` | 指定串口，例如 `/dev/cu.usbmodem20101` |
| `--out` | `artifacts/device-screen.png` | 输出路径 |
| `--scale` | `1` | 最近邻放大倍数，例如 `--scale 2` 输出 480×640 |
| `--timeout` | `5` | 等待设备响应头的秒数 |

示例：

```bash
# 指定串口并放大 2 倍
/usr/bin/python3 tools/screenshot.py --port /dev/cu.usbmodem20101 --scale 2 --out /tmp/screen@2x.png
```

脚本只依赖 Python 标准库；系统 Python 自带 Pillow 时输出 PNG，没有 Pillow 时自动退化为输出同路径的 `.ppm` 文件。

## 抓不同页面

卡片当前显示什么页面，抓到的就是什么页面：

1. 先用卡片按键切到目标界面（主页 / 流水 / 菜单 / 资料等）；
2. 在电脑上重新运行 `tools/screenshot.py`。

截屏命令是只读的，不会改积分、宠物或绑定状态。抓图瞬间界面会暂停几十到几百毫秒，属于正常现象。

## 工作原理

新固件运行在 ESP32-C3（无 PSRAM）上，LVGL 只配置了 240×20 的局部刷新缓冲，无法分配 240×320×2 = 150 KB 的整屏快照缓冲。因此截屏没有走 `lv_snapshot`，而是复用 LVGL 刷新屏幕的每一块 20 行横条：

1. 电脑通过 USB-Serial-JTAG 发送 ASCII 命令 `FAP_SCREENSHOT_V1\n`；
2. 固件在 LVGL 锁内先消化已有局部刷新，再触发一次整屏无效刷新；
3. LVGL 把整屏自上而下拆成 16 个 240×20 的刷新块，显示 flush 回调在字节交换送屏前，把原始 RGB565 小端像素按 512 字节分块写回 USB；
4. 电脑端收齐 153,600 字节后转换为 PNG；
5. 二进制传输期间固件静音全部日志，发送完成或失败后恢复。

### 协议细节

- 串口参数：USB-Serial-JTAG，115200 8N1（USB CDC，波特率不敏感）。
- 请求（主机 → 设备）：

  ```text
  FAP_SCREENSHOT_V1\n
  ```

- 响应头（设备 → 主机）：

  ```text
  FAP_SCREENSHOT_V1 240 320 RGB565LE 153600\n
  ```

- 响应体：紧跟恰好 `153600` 字节的 RGB565 小端像素，按行优先（每像素 2 字节，`低字节在前`），共 240 列 × 320 行。
- 失败语义：命令只读；LVGL 锁超时、刷新块不连续、发送中断等情况设备不发送响应头，主机会超时报错。

## 故障排查

| 现象 | 处理 |
| --- | --- |
| `没找到串口设备` | 确认卡片已通过能传数据的 USB 线连接电脑；运行 `ls /dev/cu.usbmodem*` 查看设备名并用 `--port` 指定 |
| `没收到 FAP_SCREENSHOT_V1 响应头` | 卡片固件不是带截屏服务的版本，或串口被 `idf.py monitor` 等其他程序占用；关闭占用程序，必要时重新刷入当前固件 |
| `超时：只收到 .../153600 字节` | 传输中断，重新插拔 USB 后重试；避免抓图时同时打开串口监视器或进行刷机 |
| 截图固定断在 `124577/153600`，设备闪屏后重启 | 旧固件的截屏任务栈溢出（`Stack protection fault`，任务 `fap_shot`）。`capture_once()` 在截屏任务内直接跑 `lv_refr_now()` 渲染整屏，4 KB 栈不够；已改为 8 KB 静态栈，重新构建并只刷 app 分区 |
| 抓到的画面不是想要的页面 | 卡片会抓“当前屏幕”；先按按键切页，再重新运行脚本 |
| 截图颜色不对或花屏 | 确认使用的是本目录 `tools/screenshot.py`（按 RGB565LE 解析）；重新抓图验证 |

### 截屏任务栈为什么是 8 KB

截屏没有单独的快照线程：`fap_screenshot_task` 收到命令后，在**自己**的任务上下文里
调用 `capture_once()`，再由 `lv_refr_now()` 同步走完 LVGL 渲染和 flush。LVGL 的绘制
函数调用层级较深，4 KB 栈实测会越过栈底 260 字节并触发 panic 重启，表现就是画面闪烁、
截图在中途固定中断（约第 260 行，收到 124577 字节）。

改为 8 KB 后：静态栈放在 `.bss`（不占 heap），开机 heap 从约 44 KB 降到约 40 KB，
连续截图与 25 秒运行观察均无崩溃。若以后在截屏路径里再加缓冲或嵌套绘制，需要重新
评估这个值，不要退回 4 KB。

## 固件重新构建与刷写

本次截屏实现位于：

- [firmware/main/fap_screenshot.c](../firmware/main/fap_screenshot.c)
- [firmware/main/fap_screenshot.h](../firmware/main/fap_screenshot.h)
- [firmware/main/main.c](../firmware/main/main.c)（启动时调用 `fap_screenshot_start()`）
- [tools/screenshot.py](../tools/screenshot.py)

修改固件后按常规流程构建，并只刷应用分区（不会动 `nvs` / `cardid` / `pets_data`）：

```bash
source ~/esp/esp-idf-v5.5.3/export.sh
cd firmware
./tools/flash_app.sh             # 构建 + 写入 0x10000，保留积分/宠物进度
./tools/flash_app.sh --no-build  # 只刷现有产物
```

`build/FoloToy-AI-Passport-full.bin` 是从 `0x0` 开始的合并镜像，**会清空 `nvs`**
（积分、流水、家长绑定、4 槽宠物进度、标题），只用于首次烧录空片或换芯片。
它不会覆盖 `cardid` 与 `pets_data`，但这不等于“整包刷不丢数据”。
