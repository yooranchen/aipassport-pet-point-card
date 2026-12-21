#!/usr/bin/env python3
"""screenshot.py — 从 AI Passport 积分卡抓一张真机屏幕 PNG.

依赖固件内置的 USB 串口截屏服务(FAP_SCREENSHOT_V1)：电脑发送一行命令，
卡片通过 USB-Serial-JTAG 回传 240×320 的 RGB565LE 整屏像素。

用法::

    python3 tools/screenshot.py                       # 自动找串口,存到 artifacts/device-screen.png
    python3 tools/screenshot.py --scale 2             # 放大 2 倍(最近邻)
    python3 tools/screenshot.py --port /dev/cu.usbmodem20101 --out screen.png

不依赖 pyserial;有 Pillow 时输出 PNG,没有则退化为 PPM。
"""

from __future__ import annotations

import argparse
import glob
import os
import re
import select
import sys
import termios
import time
import tty
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_OUT = ROOT / "artifacts" / "device-screen.png"
CMD = b"FAP_SCREENSHOT_V1\n"
HEADER_RE = re.compile(rb"FAP_SCREENSHOT_V1\s+(\d+)\s+(\d+)\s+RGB565LE\s+(\d+)\r?\n")


class CaptureError(RuntimeError):
    pass


def find_port() -> str:
    patterns = ("/dev/cu.usbmodem*", "/dev/ttyACM*", "/dev/ttyUSB*")
    ports: list[str] = []
    for pattern in patterns:
        ports.extend(sorted(glob.glob(pattern)))
    if not ports:
        raise CaptureError("没找到串口设备，请确认卡片已用 USB 连接电脑，或用 --port 指定")
    return ports[0]


def open_raw_port(path: str) -> int:
    try:
        fd = os.open(path, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    except OSError as exc:
        raise CaptureError(f"打不开串口 {path}: {exc}") from exc

    attrs = termios.tcgetattr(fd)
    speed = getattr(termios, "B115200", None)
    if speed is not None:
        attrs[4] = speed
        attrs[5] = speed
        termios.tcsetattr(fd, termios.TCSANOW, attrs)
    tty.setraw(fd)

    # 丢掉串口里残留的日志/旧响应
    while True:
        r, _, _ = select.select([fd], [], [], 0.05)
        if not r:
            break
        try:
            if not os.read(fd, 4096):
                break
        except BlockingIOError:
            break
    return fd


def read_until(fd: int, buf: bytearray, deadline: float, pattern: re.Pattern[bytes]):
    while True:
        match = pattern.search(buf)
        if match:
            return match
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return None
        r, _, _ = select.select([fd], [], [], min(remaining, 0.2))
        if r:
            chunk = os.read(fd, 4096)
            if chunk:
                buf.extend(chunk)
                if len(buf) > 256 * 1024:
                    del buf[: 128 * 1024]


def read_exact(fd: int, already: bytes, length: int, deadline: float) -> bytes:
    out = bytearray(already)
    while len(out) < length:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise CaptureError(
                f"超时：只收到 {len(out)}/{length} 字节（固件是否已刷入截屏版？）"
            )
        r, _, _ = select.select([fd], [], [], min(remaining, 0.5))
        if r:
            chunk = os.read(fd, min(8192, length - len(out)))
            if chunk:
                out.extend(chunk)
    return bytes(out[:length])


def rgb565le_to_rgb(data: bytes, width: int, height: int) -> bytes:
    count = width * height
    if len(data) != count * 2:
        raise CaptureError(f"像素数据长度不符：{len(data)} != {count * 2}")
    out = bytearray(count * 3)
    src = memoryview(data)
    o = 0
    for i in range(0, count * 2, 2):
        v = src[i] | (src[i + 1] << 8)
        r = (v >> 11) & 0x1F
        g = (v >> 5) & 0x3F
        b = v & 0x1F
        out[o] = (r << 3) | (r >> 2)
        out[o + 1] = (g << 2) | (g >> 4)
        out[o + 2] = (b << 3) | (b >> 2)
        o += 3
    return bytes(out)


def save_image(rgb: bytes, width: int, height: int, out_path: Path, scale: int) -> Path:
    try:
        from PIL import Image
    except ImportError:
        ppm = out_path.with_suffix(".ppm")
        ppm.parent.mkdir(parents=True, exist_ok=True)
        with ppm.open("wb") as f:
            f.write(f"P6\n{width} {height}\n255\n".encode("ascii"))
            f.write(rgb)
        return ppm

    image = Image.frombytes("RGB", (width, height), rgb)
    if scale > 1:
        image = image.resize((width * scale, height * scale), Image.Resampling.NEAREST)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    image.save(out_path)
    return out_path


def capture(port: str, timeout: float) -> tuple[bytes, int, int]:
    fd = open_raw_port(port)
    try:
        deadline = time.monotonic() + timeout
        os.write(fd, CMD)
        buf = bytearray()
        match = read_until(fd, buf, deadline, HEADER_RE)
        if match is None:
            raise CaptureError(
                "没收到 FAP_SCREENSHOT_V1 响应头。确认卡片已刷入带截屏服务的固件并重新上电。"
            )
        width, height, nbytes = (int(match.group(i)) for i in (1, 2, 3))
        payload_head = bytes(buf[match.end():])
        if len(payload_head) > nbytes:
            payload_head = payload_head[:nbytes]
        data = read_exact(fd, payload_head, nbytes, deadline + 5.0)
        return data, width, height
    finally:
        os.close(fd)


def main() -> int:
    parser = argparse.ArgumentParser(description="抓取 AI Passport 积分卡真机屏幕")
    parser.add_argument("--port", help="串口设备路径，默认自动探测 /dev/cu.usbmodem*")
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT, help=f"输出 PNG 路径（默认 {DEFAULT_OUT}）")
    parser.add_argument("--scale", type=int, default=1, help="最近邻放大倍数（默认 1）")
    parser.add_argument("--timeout", type=float, default=5.0, help="等待响应超时秒数（默认 5）")
    args = parser.parse_args()

    try:
        port = args.port or find_port()
        data, width, height = capture(port, args.timeout)
        rgb = rgb565le_to_rgb(data, width, height)
        out = save_image(rgb, width, height, args.out, max(1, args.scale))
        print(f"已抓取 {width}×{height}: {out}")
        return 0
    except CaptureError as exc:
        print(f"抓图失败: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())