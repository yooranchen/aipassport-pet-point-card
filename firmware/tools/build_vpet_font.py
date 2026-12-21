#!/usr/bin/env python3
"""用系统字体渲染出 vpet_font_16(LVGL fmt_txt / 4bpp 子集字库)。

为什么不用 lv_font_conv:这个工程要在没有 node/npm 的机器上也能重新出字库,
所以用 Python + Pillow 直接把字形栅格化成 LVGL 需要的 nibble 流。

字库收录 ASCII 可见区、main/ 源码"字符串字面量"里真正出现的字符,以及
tools/vpet_font_charset.txt 里的《通用规范汉字表》BMP 字集(约 7900 字)。
源码字面量保证界面改文案之后重跑一次不会缺字;通用字集保证家长自定义的
卡片标题(含孩子姓名用字)能正常显示,不会变成方框。

注意 LVGL 默认配置(LV_FONT_FMT_TXT_LARGE=0)的 bitmap_index 只有 20 位,
位图总大小不能超过 1 MB,所以生成前会校验,超限直接报错而不是静默截断。

用法:
    python3 tools/build_vpet_font.py                    # 写 main/vpet_font_16.c
    python3 tools/build_vpet_font.py --preview out.png  # 顺便预览一张样张
"""

import argparse
import glob
import os
import re
import sys

try:
    from PIL import Image, ImageDraw, ImageFont
except ImportError:  # pragma: no cover
    sys.stderr.write("需要 Pillow:pip3 install pillow\n")
    raise

SIZE = 16           # 字号
BPP = 4             # 4bpp = 每像素一个 nibble 覆盖率
LINE_HEIGHT = 20    # 行高(与旧字库一致,避免界面整体位移)
BASE_LINE = 5       # 基线距底部的像素
BASE_Y = 13         # 渲染时基线在画布里的 y(SIZE 附近,留出上伸部)
PAD = 6             # 画布内边距,防止左边距被裁掉

ASCII_START = 0x20
ASCII_END = 0x7E

HERE = os.path.dirname(os.path.abspath(__file__))
CACHE_FONT = os.path.join(HERE, ".cache", "NotoSansSC-Regular.otf")
CHARSET_FILE = os.path.join(HERE, "vpet_font_charset.txt")
# LVGL 默认 LV_FONT_FMT_TXT_LARGE=0 时 bitmap_index 为 20 位(见 lv_font_fmt_txt.h)。
MAX_BITMAP_BYTES = 1 << 20
FONT_DOWNLOAD_URL = ("https://github.com/notofonts/noto-cjk/raw/main/Sans/SubsetOTF/SC/"
                     "NotoSansSC-Regular.otf")

# 优先用 OFL 授权的 Noto Sans SC:字库位图会随固件一起发布,不能用系统商用字体。
# 最后两项是 macOS 自带中文字体,只在没有 Noto 时兜底(自用可以,发布前请换成 Noto)。
FONT_CANDIDATES = [
    os.environ.get("VPET_FONT_PATH", ""),
    CACHE_FONT,
    "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
    "/usr/share/fonts/opentype/noto/NotoSansCJKsc-Regular.otf",
    "/usr/share/fonts/truetype/wqy/wqy-microhei.ttc",
    "/System/Library/Fonts/Hiragino Sans GB.ttc",
    "/Library/Fonts/Arial Unicode.ttf",
]


def find_font():
    for path in FONT_CANDIDATES:
        if path and os.path.exists(path):
            if "Hiragino" in path or "Arial Unicode" in path:
                sys.stderr.write("警告: %s 是系统商用字体,生成的位图不宜随固件发布;"
                                 "请下载 Noto Sans SC 到 tools/.cache/ 或设 VPET_FONT_PATH\n" % path)
            return path
    raise SystemExit("找不到可用的中文字体:请下载 %s 到 %s,或用 --font 指定"
                     % (FONT_DOWNLOAD_URL, CACHE_FONT))


def collect_chars(paths):
    """只收字符串字面量里的字符:注释里的汉字不进字库。"""
    chars = set(chr(c) for c in range(ASCII_START, ASCII_END + 1))
    literal = re.compile(r'"((?:[^"\\\n]|\\.)*)"')
    for path in paths:
        try:
            text = open(path, encoding="utf-8").read()
        except OSError:
            continue
        text = re.sub(r"/\*.*?\*/", "", text, flags=re.S)
        text = re.sub(r"//[^\n]*", "", text)
        for body in literal.findall(text):
            i = 0
            while i < len(body):
                ch = body[i]
                if ch == "\\":
                    i += 2
                    continue
                if ch >= " ":
                    chars.add(ch)
                i += 1
    return chars


def load_charset(path=CHARSET_FILE):
    """读取通用规范汉字表 BMP 字集(每行一字,忽略 # 开头的注释行)。"""
    try:
        text = open(path, encoding="utf-8-sig").read()
    except OSError as error:
        raise SystemExit("读不到通用字集 %s: %s" % (path, error))
    chars = set()
    for line in text.splitlines():
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        chars.update(ch for ch in line if ch >= " ")
    if not chars:
        raise SystemExit("通用字集为空: %s" % path)
    return chars


def render_glyph(font, ch):
    canvas = Image.new("L", (SIZE * 2 + PAD * 2, SIZE * 2), 0)
    draw = ImageDraw.Draw(canvas)
    draw.text((PAD, BASE_Y), ch, font=font, fill=255, anchor="ls")
    bbox = canvas.getbbox()
    advance = font.getlength(ch)
    if bbox is None:
        return None, advance
    return canvas.crop(bbox), advance


def nibbles(image):
    """灰度 → 4bpp 覆盖率,按行优先塞进连续 nibble 流。"""
    width, height = image.size
    pixels = image.load()
    out = []
    for y in range(height):
        for x in range(width):
            alpha = pixels[x, y]
            out.append(min(15, (alpha * 15 + 127) // 255))
    return out


def build(chars, font_path, verbose=False):
    font = ImageFont.truetype(font_path, SIZE)
    ordered = sorted(chars, key=lambda c: ord(c))

    glyphs = []
    for ch in ordered:
        canvas = Image.new("L", (SIZE * 2 + PAD * 2, SIZE * 2), 0)
        draw = ImageDraw.Draw(canvas)
        draw.text((PAD, BASE_Y), ch, font=font, fill=255, anchor="ls")
        advance = font.getlength(ch)
        adv_w = int(round(advance * 16))
        bbox = canvas.getbbox()
        if bbox is None:
            glyphs.append((ch, adv_w, 0, 0, 0, 0, []))
            continue
        left, top, right, bottom = bbox
        width = right - left
        height = bottom - top
        ofs_x = left - PAD
        ofs_y = BASE_Y - bottom
        crop = canvas.crop(bbox)
        if (width * height) % 2:
            # 像素数为奇数时补一列透明像素,保证每个字形都从整字节开始
            padded = Image.new("L", (width + 1, height), 0)
            padded.paste(crop, (0, 0))
            crop = padded
            width += 1
        glyphs.append((ch, adv_w, width, height, ofs_x, ofs_y, nibbles(crop)))

    if verbose:
        missing = [c for c, _, w, h, _, _, _ in glyphs if w == 0 and c != " "]
        if missing:
            sys.stderr.write("警告:这些字符没有字形 → %r\n" % (missing,))
    return glyphs


def format_bytes(values, per_line=16):
    lines = []
    for i in range(0, len(values), per_line):
        chunk = values[i:i + per_line]
        lines.append("    " + ", ".join("0x%x" % v for v in chunk) + ",")
    return "\n".join(lines)


def emit(glyphs, out_path):
    ascii_glyphs = [g for g in glyphs if ASCII_START <= ord(g[0]) <= ASCII_END]
    other_glyphs = [g for g in glyphs if not (ASCII_START <= ord(g[0]) <= ASCII_END)]

    bitmap = []
    dsc = []
    # glyph 0:占位(找不到字时用它),空字形
    dsc.append((0, 0, 0, 0, 0, 0))
    for ch, adv_w, box_w, box_h, ofs_x, ofs_y, nibble_list in ascii_glyphs + other_glyphs:
        byte_index = len(bitmap)
        packed = []
        for i in range(0, len(nibble_list), 2):
            hi = nibble_list[i]
            lo = nibble_list[i + 1] if i + 1 < len(nibble_list) else 0
            packed.append((hi << 4) | lo)
        bitmap.extend(packed)
        dsc.append((byte_index, adv_w, box_w, box_h, ofs_x, ofs_y))

    # 先校验 LVGL 默认(LV_FONT_FMT_TXT_LARGE=0)的 20 位 bitmap_index 上限与
    # SPARSE_TINY cmap 的 uint16 偏移/长度上限,避免拼完整个 C 文本才发现超限。
    non_ascii_unicode = [ord(g[0]) for g in other_glyphs]
    if len(bitmap) > MAX_BITMAP_BYTES:
        raise SystemExit(
            "字库位图 %d B 超过 LVGL 默认 20 位 bitmap_index 上限 %d B;"
            "请减少字集或开启 CONFIG_LV_FONT_FMT_TXT_LARGE" %
            (len(bitmap), MAX_BITMAP_BYTES))
    if non_ascii_unicode:
        range_start = min(non_ascii_unicode)
        range_end = max(non_ascii_unicode)
        if range_end - range_start + 1 > 0xFFFF:
            # range_length 与相对 range_start 的偏移在 lv_font_fmt_txt_cmap_t 里
            # 都是 uint16_t,长度 65536 会溢出成 0;非 BMP 字符不进字库,这里兜底拦住。
            raise SystemExit(
                "非 ASCII 字符码位跨度 %d(含端点 +1)超过 LVGL uint16 上限 65535"
                % (range_end - range_start + 1))
    else:
        range_start, range_end = 0, 0

    parts = []
    parts.append("""/*******************************************************************************
 * Size: %d px
 * Bpp: %d
 * 由 tools/build_vpet_font.py 生成的子集字库(勿手改)。
 * 收录:ASCII 0x%02X-0x%02X + 源码字符串与 tools/vpet_font_charset.txt 去重后的 %d 个非 ASCII 字符。
 ******************************************************************************/

#ifdef LV_LVGL_H_INCLUDE_SIMPLE
#include "lvgl.h"
#else
#include "lvgl.h"
#endif

#ifndef VPET_FONT_16
#define VPET_FONT_16 1
#endif

#if VPET_FONT_16
""" % (SIZE, BPP, ASCII_START, ASCII_END, len(other_glyphs)))

    parts.append("/*-----------------\n *    BITMAPS\n *----------------*/\n\n"
                 "static LV_ATTRIBUTE_LARGE_CONST const uint8_t glyph_bitmap[] = {")
    index = 0
    all_glyphs = ascii_glyphs + other_glyphs
    for ch, adv_w, box_w, box_h, ofs_x, ofs_y, nibble_list in all_glyphs:
        count = (box_w * box_h) // 2
        if count == 0:
            continue
        parts.append("    /* U+%04X %s */" % (ord(ch), ('"%s"' % ch) if ch.isprintable() else ""))
        parts.append(format_bytes(bitmap[index:index + count]))
        index += count
    if not bitmap:
        parts.append("    0")
    parts.append("};\n")

    parts.append("\n/*---------------------\n *  GLYPH DESCRIPTION\n *--------------------*/\n\n"
                 "static const lv_font_fmt_txt_glyph_dsc_t glyph_dsc[] = {")
    for byte_index, adv_w, box_w, box_h, ofs_x, ofs_y in dsc:
        parts.append("    {.bitmap_index = %d, .adv_w = %d, .box_w = %d, .box_h = %d, "
                     ".ofs_x = %d, .ofs_y = %d}," % (byte_index, adv_w, box_w, box_h, ofs_x, ofs_y))
    parts.append("};\n")

    if non_ascii_unicode:
        parts.append("\n/*Collect the unicode lists*/\n\n"
                     "static const uint16_t unicode_list_1[] = {")
        offsets = [cp - range_start for cp in non_ascii_unicode]
        parts.append(format_bytes(offsets, per_line=12) if offsets else "    0")
        parts.append("};\n")

    parts.append("\n/*--------------------\n *    CMAPS\n *--------------------*/\n\n"
                 "static const lv_font_fmt_txt_cmap_t cmaps[] = {\n"
                 "    {\n"
                 "        .range_start = %d, .range_length = %d, .glyph_id_start = 1,\n"
                 "        .unicode_list = NULL, .glyph_id_ofs_list = NULL, .list_length = 0, "
                 ".type = LV_FONT_FMT_TXT_CMAP_FORMAT0_TINY\n"
                 "    }," % (ASCII_START, ASCII_END - ASCII_START + 1))

    if non_ascii_unicode:
        parts.append("    {\n"
                     "        .range_start = %d, .range_length = %d, .glyph_id_start = %d,\n"
                     "        .unicode_list = unicode_list_1, .glyph_id_ofs_list = NULL, "
                     ".list_length = %d, .type = LV_FONT_FMT_TXT_CMAP_SPARSE_TINY\n"
                     "    }" % (range_start, range_end - range_start + 1,
                               1 + len(ascii_glyphs), len(non_ascii_unicode)))
    parts.append("};\n")

    cmap_num = 2 if non_ascii_unicode else 1
    parts.append("""
/*--------------------
 *  ALL CUSTOM DATA
 *--------------------*/

static const lv_font_fmt_txt_dsc_t font_dsc = {
    .glyph_bitmap = glyph_bitmap,
    .glyph_dsc = glyph_dsc,
    .cmaps = cmaps,
    .kern_dsc = NULL,
    .kern_scale = 0,
    .cmap_num = %d,
    .bpp = %d,
    .kern_classes = 0,
    .bitmap_format = 0,
};

/*-----------------
 *  PUBLIC FONT
 *----------------*/

const lv_font_t vpet_font_16 = {
    .get_glyph_dsc = lv_font_get_glyph_dsc_fmt_txt,
    .get_glyph_bitmap = lv_font_get_bitmap_fmt_txt,
    .line_height = %d,
    .base_line = %d,
    .subpx = LV_FONT_SUBPX_NONE,
    .underline_position = -2,
    .underline_thickness = 1,
    .dsc = &font_dsc,
    .fallback = NULL,
    .user_data = NULL,
};

#endif /*#if VPET_FONT_16*/
""" % (cmap_num, BPP, LINE_HEIGHT, BASE_LINE))

    with open(out_path, "w", encoding="utf-8") as handle:
        handle.write("\n".join(parts))
    return len(bitmap)


def preview(glyphs, path):
    width = 480
    row_h = LINE_HEIGHT + 6
    rows = (len(glyphs) + 15) // 16
    sheet = Image.new("L", (width, max(row_h, rows * row_h)), 255)
    draw = ImageDraw.Draw(sheet)
    font = ImageFont.truetype(find_font(), SIZE)
    for i, (ch, _a, _w, _h, _x, _y, _n) in enumerate(glyphs):
        col = i % 16
        row = i // 16
        draw.text((col * 30 + 4, row * row_h + BASE_Y), ch, font=font, fill=0, anchor="ls")
    sheet.save(path)


def compiled_sources(root):
    """只扫 CMakeLists 里真正参与编译的 .c,外加 main 下的 .h。"""
    main_dir = os.path.join(root, "main")
    sources = sorted(glob.glob(os.path.join(main_dir, "*.h")))
    cmake = os.path.join(main_dir, "CMakeLists.txt")
    names = []
    if os.path.exists(cmake):
        text = open(cmake, encoding="utf-8").read()
        block = text.split("SRCS", 1)[-1].split("INCLUDE_DIRS", 1)[0]
        names = re.findall(r'"([^"]+\.c)"', block)
    if not names:
        names = [os.path.basename(p) for p in sorted(glob.glob(os.path.join(main_dir, "*.c")))]
    for name in names:
        sources.append(os.path.join(main_dir, name))
    return sources


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", default=os.path.join(os.path.dirname(__file__), ".."))
    parser.add_argument("--out", default=None)
    parser.add_argument("--font", default=None)
    parser.add_argument("--preview", default=None)
    args = parser.parse_args()

    root = os.path.abspath(args.root)
    out = args.out or os.path.join(root, "main", "vpet_font_16.c")
    font_path = args.font or find_font()
    sources = compiled_sources(root)

    chars = collect_chars(sources) | load_charset()
    glyphs = build(chars, font_path, verbose=True)
    size = emit(glyphs, out)
    print("font: %s → %s (%d 字符, 位图 %d B)" % (os.path.basename(font_path), out,
                                                 len(glyphs), size))
    if args.preview:
        preview(glyphs, args.preview)


if __name__ == "__main__":
    main()
