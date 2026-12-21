#!/usr/bin/env python3
"""extract_pets.py — 把 assets/ 里的 AI 宠物设计图提取成真实的 48×48 像素 .pet 资源包.

源图
----
* ``assets/pet-types-sheet-v2.png``  六系（火/水/雷/草/冰/岩）图鉴，
  每行 5 列：[系别徽章][蛋][成长体][进阶体][庆祝帧]
* ``assets/pet-sprites-sheet-v1.png`` 星系（星星蛋/小星仔/流星兽/庆祝）

处理流程
--------
1. 按「非背景像素」做连通域标记，自动切出每一行的角色框（徽章按列位剔除）；
2. 去底：只保留角色像素，软阴影按色相/明度规则单独剔除，索引 0 即透明；
3. 形态映射（源图只有 蛋/成长体/进阶体 三张）：
       0 蛋   = 源蛋
       1 幼体 = 源成长体 × 0.8（约 30 px 高）
       2 成长体 = 源成长体 100%（38 px 高）
       3 进阶体 = 源进阶体 100%（40 px 高）
4. 每形态独立聚类出 15 色调色板（索引 0 透明，索引 15 留给主色闪光），
   源图颜色直接参与聚类，避免先缩放再取色导致的发灰；
5. 每形态 6 帧：0~3 待机（原位/下沉 1px/回弹/上浮 1px），
   4~5 庆祝（整体上移 2/3 px + 该系主色星芒点缀）；
6. 打包成契约 §4 的 ``.pet``（27,840 B）写入 ``app/assets/pets/``，
   并输出 3× 放大预览 ``assets/extracted/preview-contact-sheet.png``。

依赖：Pillow + numpy（系统 /usr/bin/python3 自带即可运行）。
"""

from __future__ import annotations

import struct
import zlib
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
ASSET_DIR = ROOT / "assets"
OUT_DIR = ROOT / "app" / "assets" / "pets"
PREVIEW_DIR = ROOT / "assets" / "extracted"
PREVIEW_PATH = PREVIEW_DIR / "preview-contact-sheet.png"

TYPES_SHEET = ASSET_DIR / "pet-types-sheet-v2.png"
SPRITES_SHEET = ASSET_DIR / "pet-sprites-sheet-v1.png"

FRAME_W = 48
FRAME_H = 48
FRAMES = 6
FORMS = 4
FRAME_BYTES = FRAME_W * FRAME_H // 2          # 1152
PALETTE_ENTRIES = 16
COLOR_ENTRIES = PALETTE_ENTRIES - 1           # 1..15 = 原图配色，0 = 透明
FORM_HEADER_BYTES = 8
PALETTE_BYTES = PALETTE_ENTRIES * 2
FORM_BYTES = FORM_HEADER_BYTES + PALETTE_BYTES + FRAMES * FRAME_BYTES
PAYLOAD_BYTES = FORMS * FORM_BYTES
PACKAGE_BYTES = 32 + PAYLOAD_BYTES          # 27,840 B，契约 §4 固定长度

CREAM = (255, 248, 238)


@dataclass(frozen=True)
class PetSpec:
    key: str
    element: int
    pet_id: int
    name: str
    sheet: str
    row: int
    title: str          # 预览图中文标题
    accent: tuple[int, int, int]   # 该系主色（预览/标题用）


PETS = (
    PetSpec("fire", 1, 101, "火羽团雀", "types", 0, "火系 · 火羽团雀", (232, 96, 60)),
    PetSpec("water", 2, 102, "浪花小鲸", "types", 1, "水系 · 浪花小鲸", (46, 150, 226)),
    PetSpec("volt", 3, 103, "紫电小貂", "types", 2, "雷系 · 紫电小貂", (150, 100, 220)),
    PetSpec("leaf", 4, 104, "苔藓球宝", "types", 3, "草系 · 苔藓球宝", (110, 170, 70)),
    PetSpec("frost", 5, 105, "霜尾冰狐", "types", 4, "冰系 · 霜尾冰狐", (120, 190, 230)),
    PetSpec("stone", 6, 106, "晶背小熊", "types", 5, "岩系 · 晶背小熊", (150, 105, 70)),
    PetSpec("star", 7, 107, "星屑小灵", "sprites", 0, "星系 · 星屑小灵", (250, 196, 40)),
)

STAGE_NAMES = ("蛋", "幼体", "成长体", "进阶体")

# 每个形态在 48×48 画布里的目标尺寸（可留出上移空间又不贴边）
STAGE_LAYOUT = (
    dict(max_h=40, max_w=42),   # 0 蛋
    dict(max_h=30, max_w=38),   # 1 幼体 ≈ 成长体 80%
    dict(max_h=38, max_w=43),   # 2 成长体
    dict(max_h=40, max_w=44),   # 3 进阶体
)
BOTTOM_ROW = 45                 # 角色脚底落位（右侧留 2 px 阴影余量）


# --------------------------------------------------------------------------- #
# 图像读取 / 连通域
# --------------------------------------------------------------------------- #
def load_rgb(path: Path) -> np.ndarray:
    return np.asarray(Image.open(path).convert("RGB"), dtype=np.int16)


def background_color(rgb: np.ndarray) -> np.ndarray:
    """取四条边框出现最多的颜色作为底色。"""
    border = np.concatenate(
        [rgb[0, :, :], rgb[-1, :, :], rgb[:, 0, :], rgb[:, -1, :]], axis=0
    )
    colors, counts = np.unique(border, axis=0, return_counts=True)
    return colors[int(np.argmax(counts))]


def sprite_mask(rgb: np.ndarray, bg: np.ndarray, kind: str) -> np.ndarray:
    """非背景像素掩码；soft shadow（暖灰投影）单独剔除。"""
    dist = np.abs(rgb - bg).sum(axis=2)
    sat = rgb.max(axis=2) - rgb.min(axis=2)
    lum = rgb.mean(axis=2)

    if kind == "types":
        return dist > 22

    keep = dist > 40
    r, g, b = rgb[:, :, 0], rgb[:, :, 1], rgb[:, :, 2]
    shadow = (sat > 25) & (sat < 95) & (lum > 140) & (lum < 235) & (r > g) & (g > b)
    return keep & ~shadow


def connected_boxes(mask: np.ndarray, min_area: int, min_side: int):
    """行游程 + 并查集的连通域标记，返回 (area, x0, y0, x1, y1)。

    4-连通：只要相邻两行的游程在 x 上有重叠就属于同一个角色。
    """
    parent: list[int] = []
    rows_runs: list[list[tuple[int, int, int]]] = []

    def find(i: int) -> int:
        while parent[i] != i:
            parent[i] = parent[parent[i]]
            i = parent[i]
        return i

    def union(a: int, b: int) -> int:
        ra, rb = find(a), find(b)
        if ra == rb:
            return ra
        parent[rb] = ra
        return ra

    prev_runs: list[tuple[int, int, int]] = []
    for y in range(mask.shape[0]):
        row = mask[y]
        padded = np.concatenate(([False], row, [False]))
        diff = np.flatnonzero(padded[1:] != padded[:-1])
        starts, ends = diff[0::2].tolist(), (diff[1::2] - 1).tolist()
        cur: list[tuple[int, int, int]] = []
        j = 0
        for x0, x1 in zip(starts, ends):
            label = -1
            while j < len(prev_runs) and prev_runs[j][1] < x0:
                j += 1
            k = j
            while k < len(prev_runs) and prev_runs[k][0] <= x1:
                other = prev_runs[k][2]
                label = union(label, other) if label >= 0 else other
                k += 1
            if label < 0:
                label = len(parent)
                parent.append(label)
            cur.append((x0, x1, label))
        rows_runs.append(cur)
        prev_runs = cur

    stats: dict[int, list[int]] = {}
    for y, runs in enumerate(rows_runs):
        for x0, x1, label in runs:
            root = find(label)
            item = stats.get(root)
            if item is None:
                stats[root] = [x1 - x0 + 1, x0, y, x1, y]
            else:
                item[0] += x1 - x0 + 1
                item[1] = min(item[1], x0)
                item[3] = max(item[3], x1)
                item[4] = y

    boxes = []
    for area, x0, y0, x1, y1 in stats.values():
        if area >= min_area and (x1 - x0 + 1) >= min_side and (y1 - y0 + 1) >= min_side:
            boxes.append((area, x0, y0, x1, y1))
    return boxes


def sheet_rows(rgb: np.ndarray, bg: np.ndarray, kind: str):
    """把图鉴切成 行 → 角色框，自动剔除左侧系别徽章。"""
    mask = sprite_mask(rgb, bg, kind)
    boxes = connected_boxes(mask, min_area=1200, min_side=90)
    if not boxes:
        raise RuntimeError("没有检测到任何角色，检查源图")

    boxes.sort(key=lambda b: (b[2] + b[4]) / 2)
    rows: list[list[tuple]] = []
    for box in boxes:
        center = (box[2] + box[4]) / 2
        if rows and center - rows[-1][-1][2] < 150:
            rows[-1].append(box)
        else:
            rows.append([box])

    out = []
    for row in rows:
        row.sort(key=lambda b: b[1])
        if len(row) == 5 and row[0][1] < 260:
            row = row[1:]                       # 丢掉系别徽章
        if len(row) != 4:
            raise RuntimeError(f"行结构异常：检测到 {len(row)} 个角色框")
        out.append(row)
    return out


def crop_rgba(rgb: np.ndarray, bg: np.ndarray, box, kind: str) -> np.ndarray:
    """裁出角色（RGB + 0/1 alpha），带 2 px 余量以保住边缘细节。"""
    _, x0, y0, x1, y1 = box
    pad = 2
    x0 = max(0, x0 - pad)
    y0 = max(0, y0 - pad)
    x1 = min(rgb.shape[1] - 1, x1 + pad)
    y1 = min(rgb.shape[0] - 1, y1 + pad)
    sub = rgb[y0:y1 + 1, x0:x1 + 1]
    alpha = sprite_mask(sub, bg, kind)
    return sub, alpha


# --------------------------------------------------------------------------- #
# 栅格化 / 量化
# --------------------------------------------------------------------------- #
def area_downsample(rgb: np.ndarray, alpha: np.ndarray, tw: int, th: int):
    """按 alpha 加权的面积平均：只平均角色像素，不把奶油底混进颜色。"""
    sh, sw = alpha.shape
    out = np.zeros((th, tw, 3), dtype=np.float32)
    out_a = np.zeros((th, tw), dtype=np.float32)
    for ty in range(th):
        sy0 = int(round(ty * sh / th))
        sy1 = max(sy0 + 1, int(round((ty + 1) * sh / th)))
        for tx in range(tw):
            sx0 = int(round(tx * sw / tw))
            sx1 = max(sx0 + 1, int(round((tx + 1) * sw / tw)))
            a = alpha[sy0:sy1, sx0:sx1]
            if not a.any():
                continue
            w = a.astype(np.float32)[:, :, None]
            px = rgb[sy0:sy1, sx0:sx1].astype(np.float32)
            total = float(a.sum())
            out[ty, tx] = (px * w).sum(axis=(0, 1)) / total
            out_a[ty, tx] = total / a.size
    return out, out_a


def median_cut(colors: np.ndarray, count: int) -> np.ndarray:
    """经典 median cut，输出 count 个代表色（按覆盖像素数降序）。"""
    boxes = [(colors, np.arange(len(colors)))]
    while len(boxes) < count:
        target = -1
        score = -1.0
        for i, (px, _) in enumerate(boxes):
            if len(px) < 2:
                continue
            rng = float(np.ptp(px.max(axis=0).astype(np.int32)))
            s = rng * len(px)
            if s > score:
                score, target = s, i
        if target < 0:
            break
        px, idx = boxes.pop(target)
        widest = int(np.argmax(px.max(axis=0).astype(np.int32) - px.min(axis=0)))
        order = np.argsort(px[:, widest], kind="stable")
        half = len(order) // 2
        boxes.append((px[order[:half]], idx[order[:half]]))
        boxes.append((px[order[half:]], idx[order[half:]]))
    boxes.sort(key=lambda b: -len(b[0]))
    colors = [np.clip(np.round(b[0].mean(axis=0)), 0, 255).astype(np.uint8) for b in boxes]
    while len(colors) < count:
        colors.append(np.array([0, 0, 0], dtype="uint8"))
    return np.stack(colors[:count])


def rgb_to_565(color) -> int:
    r, g, b = (int(v) for v in color)
    return ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)


def build_palette(src_colors: np.ndarray) -> np.ndarray:
    """15 色：median cut 主体色 + 显式保留最暗（描边）与最亮（高光）两端。

    只按像素占比做 median cut 容易把面积很小但很关键的深色描边挤掉，
    这里单独把最暗 2% / 最亮 1% 的均值补进调色板。
    """
    lum = src_colors.astype(np.float32).mean(axis=1)
    dark = src_colors[lum <= np.percentile(lum, 3)].mean(axis=0)
    bright = src_colors[lum >= np.percentile(lum, 98)].mean(axis=0)
    core = median_cut(src_colors, COLOR_ENTRIES - 2)

    candidates = [np.clip(np.round(dark), 0, 255), *core, np.clip(np.round(bright), 0, 255)]
    palette: list[np.ndarray] = []
    for color in candidates:
        color = color.astype(np.uint8)
        if all(np.abs(color.astype(np.int16) - c.astype(np.int16)).sum() > 12 for c in palette):
            palette.append(color)
    for color in core:                        # 去重后不足 15 色就用主体色补齐
        color = color.astype(np.uint8)
        if len(palette) >= COLOR_ENTRIES:
            break
        if all(np.abs(color.astype(np.int16) - c.astype(np.int16)).sum() > 6 for c in palette):
            palette.append(color)
    while len(palette) < COLOR_ENTRIES:
        palette.append(palette[0].copy())    # 不足 15 色时重复主色，不引入灰调
    return np.stack(palette[:COLOR_ENTRIES]).astype(np.uint8)


@dataclass
class SpriteArt:
    """一只宠物四个形态的索引图 + 调色板。"""
    frames: list[list[np.ndarray]]     # [form][6][48][48] dtype uint8
    palettes: list[np.ndarray]         # [form][16][3] uint8


@dataclass
class FormArt:
    canvas: np.ndarray
    palette: np.ndarray                # [16][3]，索引 0 = 黑但要按透明处理
    sparkle: int                       # 主色高光（最亮调色板项）
    outline: int                       # 描边（最暗调色板项）


def build_form(sprite: tuple[np.ndarray, np.ndarray], layout: dict) -> FormArt:
    """把一个源角色缩放/居中到 48×48，并聚类出 15 色调色板。"""
    rgb, alpha = sprite
    sh, sw = alpha.shape
    scale = min(layout["max_h"] / sh, layout["max_w"] / sw)
    th = max(4, int(round(sh * scale)))
    tw = max(4, int(round(sw * scale)))

    small, coverage = area_downsample(rgb, alpha, tw, th)
    opaque = coverage >= 0.30

    # 调色板直接取源图的全分辨率颜色，缩放后的模糊色只参与映射
    src_colors = rgb[alpha].astype(np.uint8)
    if len(src_colors) == 0:
        raise RuntimeError("角色区域为空")
    palette = build_palette(src_colors)

    pal16 = np.zeros((PALETTE_ENTRIES, 3), dtype=np.uint8)
    pal16[1:] = palette

    # 主色 = 覆盖像素最多的代表色（用于统计/日志）
    counts = np.zeros(len(palette), dtype=np.int64)
    flat = small[opaque]
    if len(flat) == 0:
        raise RuntimeError("缩放后没有不透明像素")
    dist = ((flat[:, None, :] - palette[None, :, :].astype(np.float32)) ** 2).sum(axis=2)
    idx = dist.argmin(axis=1)
    for i in idx:
        counts[i] += 1
    main = palette[int(np.argmax(counts))]

    lum = palette.astype(np.float32).mean(axis=1)
    sparkle_idx = int(np.argmax(lum)) + 1
    outline_idx = int(np.argmin(lum)) + 1

    # 索引图（0 = 透明）
    canvas = np.zeros((FRAME_H, FRAME_W), dtype=np.uint8)
    idx_map = np.zeros((th, tw), dtype=np.uint8)
    idx_map[opaque] = idx.astype(np.uint8) + 1
    ys, xs = np.nonzero(opaque)
    x0 = (FRAME_W - tw) // 2
    y0 = BOTTOM_ROW - th + 1
    canvas[y0 + ys, x0 + xs] = idx_map[ys, xs]
    return FormArt(canvas, pal16, sparkle_idx, outline_idx)


def shift(canvas: np.ndarray, dy: int) -> np.ndarray:
    out = np.zeros_like(canvas)
    if dy == 0:
        return canvas.copy()
    if dy > 0:
        out[dy:, :] = canvas[:-dy, :]
    else:
        out[:dy, :] = canvas[-dy:, :]
    return out


SPARKLE_SPOTS = (
    (5, 7), (42, 7), (4, 22), (43, 21),
    (7, 41), (40, 40), (24, 3), (12, 2), (35, 2), (2, 32), (45, 31),
)


def draw_star(canvas: np.ndarray, cx: int, cy: int, big: bool, fill: int, outline: int) -> bool:
    """画一颗带描边的小星，只在透明区落笔；位置被角色挡住就放弃。"""
    if big:
        pattern = (
            (0, -2, outline), (-2, 0, outline), (2, 0, outline), (0, 2, outline),
            (-1, -1, outline), (1, -1, outline), (-1, 1, outline), (1, 1, outline),
            (0, 0, fill), (-1, 0, fill), (1, 0, fill), (0, -1, fill), (0, 1, fill),
        )
    else:
        pattern = (
            (0, -1, outline), (-1, 0, outline), (1, 0, outline), (0, 1, outline),
            (0, 0, fill),
        )
    h, w = canvas.shape
    for dx, dy, _ in pattern:
        x, y = cx + dx, cy + dy
        if not (0 <= x < w and 0 <= y < h) or canvas[y, x] != 0:
            return False
    for dx, dy, color in pattern:
        canvas[cy + dy, cx + dx] = color
    return True


def build_frames(base: np.ndarray, sparkle: int, outline: int) -> list[np.ndarray]:
    frames = [base.copy()]
    frames.append(shift(base, 1))      # 下沉 1px
    frames.append(base.copy())         # 回弹
    frames.append(shift(base, -1))     # 上浮 1px

    jump2 = shift(base, -2)
    jump3 = shift(base, -3)
    drawn = 0
    for (sx, sy) in SPARKLE_SPOTS:
        if draw_star(jump2, sx, sy, big=False, fill=sparkle, outline=outline):
            drawn += 1
            if drawn >= 4:
                break
    drawn = 0
    for (sx, sy) in SPARKLE_SPOTS:
        if draw_star(jump3, sx, sy, big=True, fill=sparkle, outline=outline):
            drawn += 1
            if drawn >= 4:
                break
    frames.extend([jump2, jump3])
    return frames


def pack_frames(frames: list[np.ndarray]) -> bytes:
    data = bytearray()
    for frame in frames:
        flat = frame.reshape(-1)
        packed = ((flat[0::2] << 4) | flat[1::2]).astype(np.uint8)
        data.extend(packed.tobytes())
    return bytes(data)


def build_pet(spec: PetSpec, rows_by_sheet: dict) -> SpriteArt:
    row = rows_by_sheet[spec.sheet][spec.row]
    egg_box, grow_box, adv_box, _cel_box = row
    rgb, bg = rows_by_sheet["_rgb"][spec.sheet], rows_by_sheet["_bg"][spec.sheet]

    egg = crop_rgba(rgb, bg, egg_box, spec.sheet)
    grow = crop_rgba(rgb, bg, grow_box, spec.sheet)
    adv = crop_rgba(rgb, bg, adv_box, spec.sheet)

    forms = []
    palettes = []
    for stage, sprite in enumerate((egg, grow, grow, adv)):
        form = build_form(sprite, STAGE_LAYOUT[stage])
        forms.append(build_frames(form.canvas, form.sparkle, form.outline))
        palettes.append(form.palette)
    return SpriteArt(frames=forms, palettes=palettes)


def write_pet(spec: PetSpec, art: SpriteArt, path: Path):
    payload = bytearray()
    for form in range(FORMS):
        payload.extend(struct.pack("<BBBB I", FRAMES, FRAME_W, FRAME_H, 4, 0))
        for color in art.palettes[form]:
            payload.extend(struct.pack("<H", rgb_to_565(color)))
        payload.extend(pack_frames(art.frames[form]))

    name = spec.name.encode("utf-8")[:15]
    header = (
        b"APET"
        + bytes((1, spec.element))
        + struct.pack("<H", spec.pet_id)
        + name.ljust(16, b"\0")
        + struct.pack("<I", len(payload))
        + struct.pack("<I", zlib.crc32(bytes(payload)) & 0xFFFFFFFF)
    )
    assert len(header) == 32
    assert len(payload) == PAYLOAD_BYTES
    path.write_bytes(header + payload)


# --------------------------------------------------------------------------- #
# 预览图
# --------------------------------------------------------------------------- #
def load_font(size: int):
    candidates = (
        "/System/Library/Fonts/Hiragino Sans GB.ttc",
        "/System/Library/Fonts/STHeiti Medium.ttc",
        "/System/Library/Fonts/Supplemental/Songti.ttc",
    )
    for path in candidates:
        try:
            return ImageFont.truetype(path, size)
        except OSError:
            continue
    return ImageFont.load_default()


def expand_565(value: int) -> tuple[int, int, int]:
    r = (value >> 11) & 0x1F
    g = (value >> 5) & 0x3F
    b = value & 0x1F
    return ((r << 3) | (r >> 2), (g << 2) | (g >> 4), (b << 3) | (b >> 2))


def frame_image(canvas: np.ndarray, palette565: np.ndarray, scale: int) -> Image.Image:
    rgb = np.zeros((FRAME_H, FRAME_W, 3), dtype=np.uint8)
    for i, v in enumerate(palette565):
        if i == 0:
            continue
        rgb[canvas == i] = expand_565(int(v))
    alpha = (canvas != 0).astype(np.uint8) * 255
    img = Image.fromarray(np.dstack([rgb, alpha]))  # RGBA
    return img.resize((FRAME_W * scale, FRAME_H * scale), Image.NEAREST)


def render_preview(arts: dict[str, SpriteArt], path: Path):
    scale = 3
    tile = FRAME_W * scale
    cols = [f"{stage} {name}" for stage, name in enumerate(STAGE_NAMES)] + ["4-5 庆祝"]
    name_w = 268
    pad = 22
    gap = 16
    header_h = 126
    row_h = tile + 64
    width = name_w + pad * 2 + len(cols) * (tile + gap)
    height = header_h + len(PETS) * row_h + pad

    img = Image.new("RGB", (width, height), CREAM)
    draw = ImageDraw.Draw(img)
    font_title = load_font(32)
    font_sub = load_font(17)
    font_name = load_font(23)
    font_label = load_font(16)

    draw.text((pad + 2, 22), "AI Passport · 48×48 像素宠物资源包预览（3× 放大）",
              font=font_title, fill=(74, 46, 30))
    draw.text((pad + 4, 68), "索引 0 = 透明 · 每形态独立 15 色 RGB565 调色板 · 每形态 6 帧",
              font=font_sub, fill=(138, 112, 92))

    # 列标题
    for c, caption in enumerate(cols):
        x = name_w + pad + c * (tile + gap)
        draw.text((x + 4, header_h - 30), caption, font=font_label, fill=(120, 96, 78))

    for r, spec in enumerate(PETS):
        art = arts[spec.key]
        y = header_h + r * row_h
        # 左侧名称
        draw.rectangle([pad, y + 12, pad + 6, y + 60], fill=spec.accent)
        draw.text((pad + 18, y + 8), spec.title, font=font_name, fill=(66, 44, 30))
        draw.text((pad + 20, y + 46), f"pet_id {spec.pet_id} · element {spec.element}",
                  font=font_label, fill=(150, 126, 108))

        for c in range(5):
            form = min(c, 3)
            frame = 5 if c == 4 else 0
            palette565 = np.array([rgb_to_565(color) for color in art.palettes[form]])
            tile_img = frame_image(art.frames[form][frame], palette565, scale)
            x = name_w + pad + c * (tile + gap)
            # 棋盘格底，方便看出透明区
            checker = Image.new("RGB", (tile, tile), (247, 240, 228))
            cd = ImageDraw.Draw(checker)
            for cy in range(0, tile, 12):
                for cx in range(0, tile, 12):
                    if (cx // 12 + cy // 12) % 2:
                        cd.rectangle([cx, cy, cx + 11, cy + 11], fill=(238, 229, 214))
            checker.paste(tile_img, (0, 0), tile_img)
            img.paste(checker, (x, y + 6))
            draw.rectangle([x - 2, y + 4, x + tile + 1, y + tile + 7],
                           outline=(226, 214, 196))
            if c == 4:
                draw.text((x + 4, y + tile + 20), "跳跃 + 星芒", font=font_label,
                          fill=(176, 120, 60))

    PREVIEW_DIR.mkdir(parents=True, exist_ok=True)
    img.save(path)
    return path


# --------------------------------------------------------------------------- #
# main
# --------------------------------------------------------------------------- #
def main() -> int:
    sheets: dict[str, tuple[np.ndarray, np.ndarray]] = {}
    for name, path in (("types", TYPES_SHEET), ("sprites", SPRITES_SHEET)):
        rgb = load_rgb(path)
        bg = background_color(rgb)
        sheets[name] = (rgb, bg)
        print(f"[sheet] {path.name}: {rgb.shape[1]}×{rgb.shape[0]} bg={tuple(int(v) for v in bg)}")

    rows_by_sheet = {"_rgb": {}, "_bg": {}}
    for name, (rgb, bg) in sheets.items():
        rows = sheet_rows(rgb, bg, name)
        print(f"[grid]  {name}: {len(rows)} 行 × {len(rows[0])} 列")
        rows_by_sheet[name] = rows
        rows_by_sheet["_rgb"][name] = rgb
        rows_by_sheet["_bg"][name] = bg

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    arts: dict[str, SpriteArt] = {}
    for spec in PETS:
        art = build_pet(spec, rows_by_sheet)
        arts[spec.key] = art
        out_path = OUT_DIR / f"{spec.key}.pet"
        write_pet(spec, art, out_path)
        print(f"[pet]   {out_path.relative_to(ROOT)}  {out_path.stat().st_size} B  "
              f"id={spec.pet_id} element={spec.element} name={spec.name}")

    preview = render_preview(arts, PREVIEW_PATH)
    print(f"[preview] {preview.relative_to(ROOT)}  {preview.stat().st_size} B")
    print("done: 7 × .pet + 1 张预览图")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
