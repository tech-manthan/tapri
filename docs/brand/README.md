# Tapri logo options

Six original logo concepts for Tapri. **Chosen: `3-chai-from-above`** (see CHOSEN.md). The other five are unused options.


Each folder holds:
- `symbol.svg`, `symbol-dark.svg`: the mark alone, for light and dark backgrounds (100x100 viewBox)
- `logo-light.svg`, `logo-dark.svg`: horizontal logo, symbol plus wordmark (text already converted to outlines)
- `ic_launcher_foreground.svg`: Android adaptive icon foreground, 108x108 viewBox, content kept inside the 66dp safe zone
- `ic_launcher_monochrome.svg`: Android 13+ themed icon layer (single colour, even-odd fill, no masks)
- `app-icon-full.svg`: foreground on its background, full square
- `play-store-icon-512.png`: 512x512 Play Store icon

Adaptive icon background colours:
| Option | Background |
|---|---|
| 1-kulhad-talk | #5B3DF5 |
| 2-cheers | #16131F |
| 3-chai-from-above | #5B3DF5 |
| 4-stall | #FFF3E4 |
| 5-ta-bubble | #5B3DF5 |
| 6-two-voices | #16131F |

Palette (from the app design): primary #5B3DF5, primary on dark #8C76FF, saffron #FF8A2A, ink #16131F, dark ground #0F0D16.
Wordmark fonts (OFL): Plus Jakarta Sans ExtraBold (1, 3, 4, 6), Fredoka Bold (2), Baloo 2 ExtraBold (5, with टपरी).

Flutter: use `flutter_launcher_icons` with `adaptive_icon_foreground` (export the foreground SVG to PNG at 432x432) and `adaptive_icon_background` set to the colour above; `adaptive_icon_monochrome` from the monochrome SVG.
