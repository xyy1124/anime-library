"""生成随包字体的子集（仅保留常用中日文、ASCII、标点与界面实际用到的字符），
原始完整字体保存在 assets/fonts/full/，不参与打包。

用法（在 flutter 目录）：python tool/subset_fonts.py
需要 fonttools：pip install fonttools
"""

import os
import sys

from fontTools import subset

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FONT_DIR = os.path.join(ROOT, "assets", "fonts")
FULL_DIR = os.path.join(FONT_DIR, "full")
LIB_DIR = os.path.join(ROOT, "lib")

TARGETS = [
    ("NotoSerifSC-Variable.ttf", "NotoSerifSC-Variable.ttf"),
    ("LXGWWenKaiMono-Regular.ttf", "LXGWWenKaiMono-Regular.ttf"),
]


def gb2312_chars():
    chars = set()
    for hi in range(0xA1, 0xF8):
        for lo in range(0xA1, 0xFF):
            try:
                chars.add(bytes([hi, lo]).decode("gb2312"))
            except UnicodeDecodeError:
                pass
    return chars


def jis_chars():
    chars = set()
    for hi in range(0x81, 0xF0):
        for lo in range(0x40, 0xFD):
            try:
                ch = bytes([hi, lo]).decode("cp932")
                if len(ch) == 1 and ord(ch) >= 0x3000:
                    chars.add(ch)
            except UnicodeDecodeError:
                pass
    return chars


def source_chars():
    chars = set()
    for dirpath, _dirnames, filenames in os.walk(LIB_DIR):
        for name in filenames:
            if not name.endswith(".dart"):
                continue
            path = os.path.join(dirpath, name)
            with open(path, encoding="utf-8") as f:
                for ch in f.read():
                    if ord(ch) > 0x7E:
                        chars.add(ch)
    return chars


def build_charset():
    base = {chr(i) for i in range(0x20, 0x7F)}
    base |= {chr(i) for i in range(0x2000, 0x2070)}
    base |= {chr(i) for i in range(0x3000, 0x3040)}
    base |= {chr(i) for i in range(0xFF00, 0xFFF0)}
    base |= {chr(i) for i in [0x00B7, 0x00D7, 0x00F7, 0x2190, 0x2191, 0x2192, 0x2193]}
    return base | gb2312_chars() | jis_chars() | source_chars()


def make_subset(src, dst, chars):
    opts = subset.Options()
    opts.layout_features = ["*"]
    opts.name_IDs = ["*"]
    opts.name_legacy = True
    opts.name_languages = ["*"]
    opts.notdef_outline = True
    opts.drop_tables += ["DSIG"]
    font = subset.load_font(src, opts)
    sub = subset.Subsetter(options=opts)
    sub.populate(unicodes=[ord(c) for c in chars])
    sub.subset(font)
    subset.save_font(font, dst, opts)
    font.close()


def main():
    chars = build_charset()
    print(f"charset: {len(chars)} characters")
    for src_name, dst_name in TARGETS:
        src = os.path.join(FULL_DIR, src_name)
        dst = os.path.join(FONT_DIR, dst_name)
        if not os.path.exists(src):
            print(f"missing full font: {src}", file=sys.stderr)
            return 1
        make_subset(src, dst, chars)
        print(f"{dst_name}: {os.path.getsize(dst) / 1e6:.2f} MB (from {os.path.getsize(src) / 1e6:.2f} MB)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
