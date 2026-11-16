<!-- Created by Василий Маслов on 29.10.2026. -->
# Windows 95 typography

`ThirdPartyNotices/WineFonts/wine-ms-sans-serif.sfd` is the unmodified Wine MS Sans Serif source by Huw D M
Davies and Dmitry Timoshkov, from Wine revision
`66caeb46aea4aa8fe6f87b7a209e7867651c09dd`:
https://github.com/wine-mirror/wine/blob/66caeb46aea4aa8fe6f87b7a209e7867651c09dd/fonts/ms_sans_serif.sfd

It is licensed under LGPL-2.1-or-later. The original copyright and license are
retained in the SFD and [the bundled license](../../ThirdPartyNotices/Wine-fonts-LICENSE.txt).
This is Wine's implementation, not a redistribution of Microsoft font files.

`ThirdPartyNotices/WineFonts/build-retro-fonts.py` (fonttools 4.60.1, development only) converts the
13px strike to scalable pixel outlines and generates an explicit one-pixel bold
face. Both derivatives retain LGPL-2.1-or-later. No changes are made to the source
glyph drawings. The complete Russian alphabet, including Ё/ё, remains in both
faces. At the existing 11pt/px size, one source pixel is one logical pixel and the
ascent/descent fits the existing 14px line height. The family is renamed to
`Mimic Win95` to avoid collisions with installed fonts.

Complete font source and conversion code ship in the app's `ThirdPartyNotices/WineFonts`,
alongside `Wine-fonts-LICENSE.txt`. Run the converter with `--output <directory>`
to regenerate the TTFs outside a checkout. This font source is separate from the
application and remains replaceable without rebuilding Mimic.

Generated `mimic-win95-regular.ttf` and `mimic-win95-bold.ttf` live in
`Sources/Mimic/Resources`. Native code registers them for its process only. The
web build embeds the same bytes as data URLs, so neither surface needs local
font installation, external font requests, or runtime conversion tools.

Binary font authorship is recorded here and in their name tables. Upstream SFD
and license text retain their original authorship.
