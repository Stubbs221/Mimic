<!-- Created by Василий Маслов on 29.10.2026. -->
# Mimic Win95 corresponding font source

The bundled Regular/Bold pixel fonts are derived from Wine MS Sans Serif by
Huw D M Davies and Dmitry Timoshkov, LGPL-2.1-or-later. The complete original
license is included in `../Wine-fonts-LICENSE.txt`.

`wine-ms-sans-serif.sfd` is the unmodified source from Wine revision
`66caeb46aea4aa8fe6f87b7a209e7867651c09dd`:
https://github.com/wine-mirror/wine/blob/66caeb46aea4aa8fe6f87b7a209e7867651c09dd/fonts/ms_sans_serif.sfd

Changes by Василий Маслов on 29.10.2026: convert the 13px bitmap strike to
scalable pixel outlines, generate a one-pixel bold face, retain Latin/Cyrillic
coverage and rename the family to Mimic Win95. The derivative fonts remain
LGPL-2.1-or-later. Mimic application code is licensed separately under MIT.

With Python and `fonttools==4.60.1` installed in a development environment,
regenerate both fonts using:

```sh
python3 build-retro-fonts.py --output /absolute/output/directory
```

These tools are not needed to run Mimic. The TTFs are replaceable resources
inside `Mimic_Mimic.bundle`; Codex embeds the same TTFs when its panel is built.
