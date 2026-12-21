#!/usr/bin/env python3
"""build_pet_art_c.py — 把 ``app/assets/pets/*.pet`` 烘焙成固件内置像素美术.

固件首启时要把内置宠物写进 ``pets_data`` 分区，这份 C 数组就是它的像素来源。
所有帧和调色板都直接从 ``.pet`` 资源包解出，保证「App 里的资源」与「卡片内置的
资源」逐字节一致（``pet_store.c`` 的 payload CRC 也由这些帧现算，不会对不上）。

用法::

    python3 tools/build_pet_art_c.py            # 重新生成 firmware/main/pet_art.c

生成的文件只声明数据 + 两个对外函数，``pet_art.h`` 的接口保持不变。
"""

from __future__ import annotations

import struct
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PET_DIR = ROOT / "app" / "assets" / "pets"
OUT_PATH = ROOT / "firmware" / "main" / "pet_art.c"

FRAME_W = 48
FRAME_H = 48
FRAMES = 6
FORMS = 4
FRAME_BYTES = FRAME_W * FRAME_H // 2
PALETTE_ENTRIES = 16

# element(1..7) → .pet 文件
ELEMENTS = (
    (1, "fire", "火"),
    (2, "water", "水"),
    (3, "volt", "雷"),
    (4, "leaf", "草"),
    (5, "frost", "冰"),
    (6, "stone", "岩"),
    (7, "star", "星"),
)


def parse_pet(path: Path):
    data = path.read_bytes()
    if len(data) != 32 + 4 * (8 + 32 + FRAMES * FRAME_BYTES):
        raise SystemExit(f"{path.name}: 文件长度 {len(data)} 不是 27840")
    if data[:4] != b"APET" or data[4] != 1:
        raise SystemExit(f"{path.name}: 不是 APET v1")
    element = data[5]
    payload_len = struct.unpack("<I", data[24:28])[0]
    payload_crc = struct.unpack("<I", data[28:32])[0]
    if payload_len != len(data) - 32:
        raise SystemExit(f"{path.name}: payload 长度不符")

    forms = []
    cursor = 32
    for _ in range(FORMS):
        frame_count, width, height, bpp = data[cursor:cursor + 4]
        if (frame_count, width, height, bpp) != (FRAMES, FRAME_W, FRAME_H, 4):
            raise SystemExit(f"{path.name}: 形态头异常 {frame_count}/{width}/{height}/{bpp}")
        cursor += 8
        palette = struct.unpack("<16H", data[cursor:cursor + 32])
        cursor += 32
        frames = []
        for _ in range(frame_count):
            frames.append(data[cursor:cursor + FRAME_BYTES])
            cursor += FRAME_BYTES
        forms.append((palette, frames))
    if cursor != len(data):
        raise SystemExit(f"{path.name}: 尾部有多余字节")
    return element, payload_crc, forms


def format_u16_array(values, indent: str = "            ") -> str:
    lines = []
    row = []
    for value in values:
        row.append(f"0x{value:04X}")
        if len(row) == 8:
            lines.append(indent + ", ".join(row) + ",")
            row = []
    if row:
        lines.append(indent + ", ".join(row) + ",")
    return "\n".join(lines)


def format_u8_rows(indent: str, data: bytes) -> str:
    lines = []
    for offset in range(0, len(data), 16):
        chunk = data[offset:offset + 16]
        lines.append(indent + ", ".join(f"0x{value:02X}" for value in chunk) + ",")
    return "\n".join(lines)


def main() -> int:
    pets = []
    for element, key, label in ELEMENTS:
        path = PET_DIR / f"{key}.pet"
        if not path.is_file():
            raise SystemExit(f"缺少 {path}，先跑 tools/extract_pets.py")
        got_element, payload_crc, forms = parse_pet(path)
        if got_element != element:
            raise SystemExit(f"{path.name}: element={got_element} 与约定 {element} 不符")
        pets.append((key, label, payload_crc, forms))

    out = []
    out.append("// pet_art.c —— 内置像素宠物的美术数据（自动生成，勿手改）")
    out.append("//")
    out.append("// 生成器: tools/build_pet_art_c.py")
    out.append("// 数据源: app/assets/pets/{fire,water,volt,leaf,frost,stone,star}.pet")
    out.append("//")
    out.append("// 每只宠物 4 形态 × 6 帧，48×48、4 bpp，与 docs/CONTRACT.md §4 的 .pet")
    out.append("// 资源包逐字节一致；首启写分区时 pet_store.c 直接用这些帧现算 payload CRC。")
    out.append("// 帧序列: 0~3 待机(睁眼/下沉/回弹/上浮)，4~5 加分庆祝(跳跃 + 星芒)。")
    out.append("")
    out.append('#include "pet_art.h"')
    out.append("")
    out.append("#include <string.h>")
    out.append("")
    out.append(f"#define PET_ART_PETS {len(pets)}")
    out.append("")
    out.append("// element 1..7 依次为 火/水/雷/草/冰/岩/星；索引 0 为透明色。")
    out.append("static const uint16_t s_palettes[PET_ART_PETS][PET_ART_FORMS][PET_PALETTE_ENTRIES] = {")
    for key, label, _crc, forms in pets:
        out.append(f"    {{ // {label}系 · {key}")
        for form in range(FORMS):
            palette = forms[form][0]
            out.append("        {")
            out.append(format_u16_array(palette))
            out.append("        }," if form < FORMS - 1 else "        },")
        out.append("    },")
    out.append("};")
    out.append("")
    out.append("static const uint8_t s_frames[PET_ART_PETS][PET_ART_FORMS][PET_ART_FRAMES]"
               "[PET_ART_FRAME_BYTES] = {")
    for key, label, _crc, forms in pets:
        out.append(f"    {{ // {label}系 · {key}")
        for form in range(FORMS):
            out.append("        {")
            for frame in range(FRAMES):
                out.append("            {")
                out.append(format_u8_rows("                ", forms[form][1][frame]))
                out.append("            },")
            out.append("        },")
        out.append("    },")
    out.append("};")
    out.append("")
    out.append("static int pet_index(uint8_t element)")
    out.append("{")
    out.append("    if (element < 1 || element > PET_ART_PETS) return 0;   // 未知系别退回火系")
    out.append("    return (int)element - 1;")
    out.append("}")
    out.append("")
    out.append("// 各 .pet 的 payload CRC32（与 App 资源头里的值相同），首启/升级时用来判断是否需要重写")
    out.append("static const uint32_t s_payload_crc[PET_ART_PETS] = {")
    out.append("    " + ", ".join(f"0x{crc:08X}U" for _k, _l, crc, _f in pets) + ",")
    out.append("};")
    out.append("")
    out.append("uint32_t pet_art_payload_crc(uint8_t element)")
    out.append("{")
    out.append("    return s_payload_crc[pet_index(element)];")
    out.append("}")
    out.append("")
    out.append("void pet_art_palette(uint8_t element, uint16_t out[PET_PALETTE_ENTRIES])")
    out.append("{")
    out.append("    // 兼容旧接口：返回蛋形态（stage 0）的调色板")
    out.append("    pet_art_palette_for_stage(element, 0, out);")
    out.append("}")
    out.append("")
    out.append("void pet_art_palette_for_stage(uint8_t element, uint8_t stage,")
    out.append("                               uint16_t out[PET_PALETTE_ENTRIES])")
    out.append("{")
    out.append("    if (stage >= PET_ART_FORMS) stage = 0;")
    out.append("    memcpy(out, s_palettes[pet_index(element)][stage],")
    out.append("           sizeof(uint16_t) * PET_PALETTE_ENTRIES);")
    out.append("}")
    out.append("")
    out.append("void pet_art_frame(uint8_t element, uint8_t stage, uint8_t frame,")
    out.append("                   uint8_t out[PET_ART_FRAME_BYTES])")
    out.append("{")
    out.append("    if (stage >= PET_ART_FORMS) stage = 0;")
    out.append("    if (frame >= PET_ART_FRAMES) frame = 0;")
    out.append("    memcpy(out, s_frames[pet_index(element)][stage][frame], PET_ART_FRAME_BYTES);")
    out.append("}")
    out.append("")

    OUT_PATH.write_text("\n".join(out), encoding="utf-8")
    size = OUT_PATH.stat().st_size
    print(f"写入 {OUT_PATH.relative_to(ROOT)}  {size} B  ({len(pets)} 只 × 4 形态 × 6 帧)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
