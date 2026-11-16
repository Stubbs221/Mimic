<!-- Created by Василий Маслов on 12.10.2026. -->
# Approved R1 assets

Figma file JV8M5FNn84pch8LvBk4sXv, R1 main windows 293:450 and 293:1969. Icons are the editable 16px R1 illustrations; SVG root geometry stays unchanged. Win95 folder is placed at (1,3), build at (5,1), screen/list at (1,1) in a 16px slot. Win95 caption source geometry starts at (3,2), pressed at (4,3); the bevel is separate. XP caption assets are 21×21; the exported top contour is clipped at its left/right ends without resizing.

Captions come from the R1 audit 03 components and XP.css geometry. The original MIT notice is in ThirdPartyNotices/XP-css-LICENSE.txt. Disabled XP artwork is the approved R1 adaptation; exact historical Windows behavior is not claimed.

Win95 uses bundled `Mimic Win95` Regular/Bold, pixel-outline derivatives of Wine's MS Sans Serif under LGPL-2.1-or-later, with Cyrillic support. `Artwork/Fonts/README.md` records the pinned source and conversion. `Web/build.mjs` embeds the exact native TTF bytes into the panel; no font installation or external requests are needed. XP uses local Tahoma and Trebuchet MS. The picker checks that the required faces load before saving a retro theme and reports resource errors without replacing the current theme. All SVGs are embedded into the generated panel resource; there are no temporary Figma URLs at runtime.
