#!/usr/bin/env bash
# 重新生成中文字库 main/vpet_font_16.c
#
# 字库收录 main/ 里参与编译的源码"字符串字面量"中用到的字符,并合并
# tools/vpet_font_charset.txt 的《通用规范汉字表》BMP 字集(约 7900 字),
# 所以改完界面文案或需要支持新的标题用字时重跑一次即可。
# 源字体:Noto Sans SC(OFL),放 tools/.cache/ 或用 VPET_FONT_PATH 指定。
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
exec python3 tools/build_vpet_font.py "$@"
