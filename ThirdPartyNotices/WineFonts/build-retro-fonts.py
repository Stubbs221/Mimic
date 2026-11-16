#!/usr/bin/env python3
# Created by Василий Маслов on 29.10.2026.
"""Build scalable pixel outlines from Wine's redistributable MS Sans Serif strike.

Development only: requires fonttools==4.60.1. Runtime and app packaging use the
checked-in TTFs and need neither Python packages nor fonts installed in macOS.
"""
import argparse
import base64
import pathlib
import re

from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

ROOT = pathlib.Path(__file__).resolve().parents[2]
SOURCE = pathlib.Path(__file__).with_name('wine-ms-sans-serif.sfd')
OUTPUT = ROOT / 'Sources/Mimic/Resources'


def strike():
    """Read the 13-pixel UI strike, including its original Cyrillic glyphs."""
    text = SOURCE.read_text()
    bitmap = text.split('BitmapFont: 13 ', 1)[1].split('EndBitmapFont', 1)[0]
    glyphs = {}
    for match in re.finditer(r'BDFChar: (\d+) (\d+) (\d+) (-?\d+) (-?\d+) (-?\d+) (-?\d+)\n(.*?)(?=\nBDFChar:|\Z)', bitmap, re.S):
        _, codepoint, advance, left, right, bottom, top = map(int, match.groups()[:7])
        width, height = right - left + 1, top - bottom + 1
        row_bytes = (width + 7) // 8
        data = base64.a85decode(''.join(match[8].split()))
        pixels = {(left + x, top - y) for y in range(height) for x in range(width)
                  if data[y * row_bytes + x // 8] & (128 >> (x % 8))}
        glyphs[codepoint] = (advance, pixels)
    required = set(range(32, 127)) | set(range(0x410, 0x450)) | {0x401, 0x451}
    if not required <= glyphs.keys():
        raise ValueError('The source strike must cover ASCII and the complete Russian alphabet')
    return glyphs


def build(glyphs, bold):
    # At the existing 11 pt/px UI size each 100 font units remains one pixel.
    # The strike's 11-pixel ascent + 2-pixel descent fits the existing 14px line.
    style = 'Bold' if bold else 'Regular'
    names = {codepoint: f'uni{codepoint:04X}' for codepoint in sorted(glyphs)}
    builder = FontBuilder(1100, isTTF=True)
    builder.setupGlyphOrder(['.notdef', *names.values()])
    builder.setupCharacterMap(names)
    outlines = {'.notdef': TTGlyphPen(None).glyph()}
    metrics = {'.notdef': (600, 0)}
    for codepoint, (advance, original) in sorted(glyphs.items()):
        # Win95's raster bold expands to the right by one pixel. Union pixels
        # before outlining so contours do not overlap or cancel in web renderers.
        pixels = original | {(x + 1, y) for x, y in original} if bold else original
        pen = TTGlyphPen(None)
        for y in sorted({y for _, y in pixels}):
            row = sorted(x for x, row_y in pixels if row_y == y)
            start = previous = row[0]
            for x in [*row[1:], row[-1] + 2]:
                if x != previous + 1:
                    pen.moveTo((start * 100, y * 100))
                    pen.lineTo((start * 100, (y + 1) * 100))
                    pen.lineTo(((previous + 1) * 100, (y + 1) * 100))
                    pen.lineTo(((previous + 1) * 100, y * 100))
                    pen.closePath()
                    start = x
                previous = x
        name = names[codepoint]
        outlines[name] = pen.glyph()
        metrics[name] = ((advance + int(bold)) * 100, min((x for x, _ in pixels), default=0) * 100)
    builder.setupGlyf(outlines)
    builder.setupHorizontalMetrics(metrics)
    builder.setupHorizontalHeader(ascent=1100, descent=-200)
    builder.setupNameTable({
        'familyName': 'Mimic Win95', 'styleName': style,
        'uniqueFontIdentifier': f'MimicWin95-{style}-1.000',
        'fullName': f'Mimic Win95 {style}', 'psName': f'MimicWin95-{style}',
        'version': 'Version 1.000',
        'copyright': 'Copyright (C) 2004 Huw D M Davies, Dmitry Timoshkov. '
                     'Pixel outline conversion by Василий Маслов, 29.10.2026.',
        'licenseDescription': 'Derived from Wine MS Sans Serif. GNU Lesser General Public License 2.1 or later. '
                              'Source and conversion are included in ThirdPartyNotices/WineFonts in Mimic.',
        'licenseInfoURL': 'https://www.gnu.org/licenses/old-licenses/lgpl-2.1.html',
    })
    builder.setupOS2(sTypoAscender=1100, sTypoDescender=-200, sTypoLineGap=0,
                     usWinAscent=1100, usWinDescent=200, usWeightClass=700 if bold else 400,
                     fsSelection=0x20 if bold else 0x40, fsType=0)
    builder.setupPost()
    builder.font['head'].macStyle = 1 if bold else 0
    builder.font['head'].created = builder.font['head'].modified = 3876076800  # 29.10.2026 UTC
    builder.font.recalcTimestamp = False
    builder.save(OUTPUT / f'mimic-win95-{style.lower()}.ttf')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=pathlib.Path, default=OUTPUT)
    OUTPUT = parser.parse_args().output
    OUTPUT.mkdir(parents=True, exist_ok=True)
    glyphs = strike()
    for bold in (False, True):
        build(glyphs, bold)
    print(f'Built Regular/Bold with {len(glyphs)} glyphs each')
