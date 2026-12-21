#!/usr/bin/env python3
"""Host tests for the checked-in 16 px LVGL font and its title charset."""

from __future__ import annotations

import importlib.util
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
FONT_C = ROOT / "main" / "vpet_font_16.c"
CHARSET = ROOT / "tools" / "vpet_font_charset.txt"
GENERATOR = ROOT / "tools" / "build_vpet_font.py"
CACHE_FONT = ROOT / "tools" / ".cache" / "NotoSansSC-Regular.otf"

BITMAP_LIMIT = 1 << 20  # LVGL 默认 LV_FONT_FMT_TXT_LARGE=0 时 bitmap_index 为 20 位
UINT16_MAX = 0xFFFF
TITLE_SAMPLE = "小明的记分牌"

GLYPH_DSC_RE = re.compile(
    r"\{\.bitmap_index = (\d+), \.adv_w = (\d+), \.box_w = (\d+), "
    r"\.box_h = (\d+), \.ofs_x = (-?\d+), \.ofs_y = (-?\d+)\}"
)
CMAP_RE = re.compile(
    r"\.range_start = (\d+), \.range_length = (\d+), \.glyph_id_start = (\d+),\s*"
    r"\.unicode_list = (\w+), \.glyph_id_ofs_list = (\w+),\s*"
    r"\.list_length = (\d+), \.type = (LV_FONT_FMT_TXT_CMAP_\w+)"
)


def _strip_comments(text: str) -> str:
    return re.sub(r"/\*.*?\*/", "", text, flags=re.S)


def _brace_block(source: str, marker: str) -> str:
    start = source.index(marker)
    open_brace = source.index("{", start)
    close_brace = source.index("};", open_brace)
    return source[open_brace + 1 : close_brace]


def _hex_values(block: str) -> list[int]:
    return [int(token, 16) for token in re.findall(r"0x[0-9a-fA-F]+", block)]


def load_charset() -> set[str]:
    chars: set[str] = set()
    for line in CHARSET.read_text(encoding="utf-8-sig").splitlines():
        line = line.strip()
        if line and not line.startswith("#"):
            chars.update(ch for ch in line if ch >= " ")
    return chars


def _has_pillow() -> bool:
    try:
        return importlib.util.find_spec("PIL") is not None
    except (ImportError, ValueError):
        return False


class CheckedInFontTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.source = FONT_C.read_text(encoding="utf-8")
        cls.source_bytes = FONT_C.read_bytes()
        cls.charset = load_charset()
        cls.glyph_dsc = [tuple(map(int, m)) for m in GLYPH_DSC_RE.findall(cls.source)]
        assert cls.glyph_dsc, "glyph_dsc[] 未解析到任何字形"
        cls.bitmap_len = len(
            _hex_values(_strip_comments(_brace_block(cls.source, "glyph_bitmap[]")))
        )
        cls.unicode_offsets = _hex_values(_brace_block(cls.source, "unicode_list_1[]"))
        cls.cmaps = CMAP_RE.findall(cls.source)
        assert cls.cmaps, "cmaps[] 未解析到任何 cmap"

    def _sparse_cmap(self):
        sparse = [cmap for cmap in self.cmaps if cmap[6].endswith("SPARSE_TINY")]
        self.assertEqual(len(sparse), 1, "应当只有 1 个 SPARSE_TINY cmap")
        range_start, range_length, glyph_id_start, unicode_list, _, list_length, _ = sparse[0]
        self.assertEqual(unicode_list, "unicode_list_1")
        return (
            int(range_start),
            int(range_length),
            int(glyph_id_start),
            int(list_length),
        )

    def test_sparse_cmap_fits_lvgl_uint16_fields(self) -> None:
        range_start, range_length, _, list_length = self._sparse_cmap()
        self.assertLessEqual(range_length, UINT16_MAX)
        self.assertEqual(list_length, len(self.unicode_offsets))
        self.assertTrue(self.unicode_offsets, "unicode_list_1 为空")
        self.assertEqual(
            self.unicode_offsets,
            sorted(set(self.unicode_offsets)),
            "unicode_list_1 必须严格升序且不重复（LVGL 走二分查找）",
        )
        self.assertLess(max(self.unicode_offsets), range_length)
        self.assertGreaterEqual(range_start, 0)

    def test_charset_is_complete_and_bmp_only(self) -> None:
        self.assertGreaterEqual(len(self.charset), 6500, "通用字集疑似被截断")
        self.assertTrue(all(ord(ch) <= 0xFFFF for ch in self.charset))
        missing = [ch for ch in TITLE_SAMPLE if ch not in self.charset]
        self.assertEqual(missing, [], f"字集缺少标题用字: {''.join(missing)}")

    def test_every_charset_and_title_codepoint_has_a_glyph(self) -> None:
        range_start, _, glyph_id_start, list_length = self._sparse_cmap()
        offsets = self.unicode_offsets
        covered = {range_start + offset for offset in offsets}
        missing = sorted(ch for ch in self.charset if ord(ch) not in covered)
        self.assertEqual(
            missing,
            [],
            "生成字库缺少字集中的字形: " + " ".join(f"U+{ord(ch):04X}({ch})" for ch in missing[:10]),
        )
        for ch in TITLE_SAMPLE:
            self.assertIn(ord(ch), covered, f"生成字库缺少标题用字 {ch} (U+{ord(ch):04X})")
        self.assertLessEqual(glyph_id_start + list_length, len(self.glyph_dsc))
        for index in range(list_length):
            box_w = self.glyph_dsc[glyph_id_start + index][2]
            box_h = self.glyph_dsc[glyph_id_start + index][3]
            self.assertTrue(
                box_w > 0 and box_h > 0,
                f"U+{range_start + offsets[index]:04X} 的字形为空",
            )

    def test_glyph_bitmap_indices_stay_within_lvgl_limit(self) -> None:
        self.assertTrue(self.glyph_dsc)
        for index, (byte_index, _adv_w, box_w, box_h, _ofs_x, _ofs_y) in enumerate(self.glyph_dsc):
            self.assertLess(
                byte_index,
                BITMAP_LIMIT,
                f"glyph_dsc[{index}].bitmap_index={byte_index} 超过 20 位上限",
            )
            end = byte_index + (box_w * box_h) // 2
            self.assertLessEqual(
                end,
                self.bitmap_len,
                f"glyph_dsc[{index}] 越界读取 glyph_bitmap（{end} > {self.bitmap_len}）",
            )
        last_end = max(
            byte_index + (box_w * box_h) // 2
            for byte_index, _adv_w, box_w, box_h, _ofs_x, _ofs_y in self.glyph_dsc
        )
        self.assertEqual(last_end, self.bitmap_len)

    @unittest.skipUnless(
        CACHE_FONT.is_file() and _has_pillow(),
        "需要 Pillow 与 tools/.cache/NotoSansSC-Regular.otf 才能重跑字库生成",
    )
    def test_generator_reproduces_checked_in_font(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "vpet_font_16.c"
            result = subprocess.run(
                [sys.executable, str(GENERATOR), "--out", str(output)],
                cwd=ROOT,
                capture_output=True,
                text=True,
            )
            self.assertEqual(result.returncode, 0, result.stderr)
            generated = output.read_bytes()
            self.assertEqual(
                len(generated),
                len(self.source_bytes),
                "生成的 vpet_font_16.c 与仓库文件长度不一致",
            )
            self.assertTrue(
                generated == self.source_bytes,
                "生成的 vpet_font_16.c 与仓库文件内容不一致（字集或渲染参数已漂移）",
            )


if __name__ == "__main__":
    unittest.main()