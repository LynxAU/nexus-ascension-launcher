# Third-party material

## Google "G" logo (trademark of Google LLC)

The multicolour Google "G" in the "Sign in with Google" and "Sign up with Google" buttons is Google's trademark.
It is used under Google's [Sign in with Google branding guidelines](https://developers.google.com/identity/branding-guidelines)
and is **not** covered by this project's licence. It may not be reused, altered or redistributed outside those
guidelines.

- `src/NexusAscension.Launcher/Views/GoogleGlyph.axaml` holds the logo: Google's own outline, colour blobs and angular
  gradient, taken unchanged from the "Android + Web", dark theme, rectangular button SVG in Google's download.
- The button itself (`NxGoogleButton` in `src/NexusAscension.Launcher/Styles/Ascension.axaml`) follows Google's published
  button spec: 40 high, corner radius 4, fill #131314, 1px inside stroke #8E918F, text #E3E3E3, 12 padding,
  20 x 20 logo, 10 between logo and text.

## Roboto Medium

`src/NexusAscension.Launcher/Assets/Fonts/Roboto-Medium.ttf` is Roboto Medium, Copyright Google LLC, under the
Apache License 2.0 (`src/NexusAscension.Launcher/Assets/Fonts/Roboto-LICENSE.txt`). It is used only for the Google button text.

## Launcher artwork and controls

The orbital W emblem (`Assets/Brand/nexus.png`, `Assets/icon.png`, `Assets/nexus-ascension.ico`, `Assets/Brand/sigil.webp`) is Matt's original Nexus Ascension logo.
The HUD, wordmark and three news illustrations in `Assets/Brand` come from the Nexus Ascension website concept.
The Home panorama is a new illustration generated with ImageGen for this launcher.
Navigation, addon and control icons are rasterized from Lucide. See [Lucide license](lucide-license.txt).
