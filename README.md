<p align="center"><img src="docs/images/icon.png" alt="Granular app icon" width="160"></p>

<h1 align="center">Granular</h1>

Granular is a native macOS app for giving still images a more photographic, film-like finish—quickly. It combines film tone, light shaping, lens diffusion, halation, and light-responsive grain in a focused workflow built for macOS.

<p align="center"><img src="docs/images/instant.png" alt="Granular Instant mode: a Classic 35 film canister beside a film strip with a drop zone for images" width="600"></p>

## What it does

- **Instant mode** — a film-back interface: pick a recipe from the canister, drop images onto the film strip, and each one is processed and saved right away. An exposure counter tracks the frames you've shot.
- **Edit mode** — open an image, fine-tune the look with a live preview, inspect details at any zoom level, hold the eye button to compare against the original, then export. Switch between Instant and Edit from the toolbar.
- **Watched folders** — automatically process new images placed in a selected folder.
- **Recipes** — start with a small set of built-in looks, then save, rename, reorder, and share your own as `.granularrecipe` files in the Recipe Library (⌥⌘R).
- **Film tone** — choose from curated color stocks and adjust exposure, contrast, saturation, vibrance, and warmth with a photographic response.
- **Optical and finishing effects** — shape the frame with vignette, imperfect edge-focused lens blur and prismatic RGB separation, Black Pro-Mist-style diffusion, restrained halation, detail-preserving landscape glow, and signal-dependent grain.

<p align="center"><img src="docs/images/edit.png" alt="Granular Edit mode with live preview and adjustment panels" width="700"></p>

Granular processes JPEG, HEIC, PNG, TIFF, WebP, and AVIF images. The rendering order is fixed:

`film tone → spotlight/vignette → lens blur → diffusion → halation → landscape glow → grain`

## Keyboard shortcuts

| Keys | Action |
|---|---|
| ⌘O | Open Image… in Edit mode, Process Images… in Instant mode |
| ⌘E | Export… the image open in Edit mode |
| ⇧⌘R | Reveal Last Output in the Finder |
| ⌘1 / ⌘2 | Switch to Instant / Edit mode |
| ⌥⌘I | Show or hide the adjustments inspector |
| \\ | Switch between the original and the processed image |
| Space (held) | Show the original while the canvas has focus |
| ⌘C | Copy the processed image while the canvas has focus |
| ⌘= / ⌘- | Zoom in / out |
| ⌘0 / ⌘9 | Actual Size / Zoom to Fit |
| ⌘Z / ⇧⌘Z | Undo / Redo |
| ⇧⌘C / ⇧⌘V | Copy / Paste Settings |
| ⌥⌘1 to ⌥⌘9 | Choose the recipe in that position in the Recipe menu |
| ⌥⌘R | Open the Recipe Library |
| ⌃⌘S | Show or hide the Recipe Library's sidebar |
| ⌘Y or Space | Quick Look the frame selected on Instant mode's film strip |
| ← / → | Select the previous / next frame on the film strip |
| ⌘Delete | Move the selected frame's output to the Trash |
| ⌘. | Cancel Processing |
| ⌘? | Granular Help |

In the inspector, double-click a slider or its name to put back the recipe's value, click the value to type one, and press ← or → to nudge a focused slider (⇧ for ten steps).

## Requirements

- macOS 26 or later
- Apple Silicon or an Intel Mac capable of running macOS 26

## Build from source

Granular currently ships as source. Building requires the full Xcode 26 application, including Icon Composer.

The easiest route is to double-click **Build Granular.command** in Finder. It creates the app at `dist/Granular.app` and reveals it when finished.

Or build from Terminal:

```sh
swift test
./Scripts/build-app.sh
open -R dist/Granular.app
```

Detailed setup and troubleshooting instructions are in [BUILDING.md](BUILDING.md).

## Credits and attribution

The three cinema stocks are baked from the MIT-licensed [spectral_film_lut](https://github.com/JanLohse/spectral_film_lut) model; the rest are parametric looks fitted to the author's own reference renderings. See [THIRD_PARTY_NOTICES.txt](Resources/THIRD_PARTY_NOTICES.txt) for details.

Film-stock and manufacturer names are descriptive only. Granular is not endorsed by or affiliated with their trademark owners.

## Releasing

Mac releases are Developer ID–signed, notarized DMGs that update through Sparkle 2 from `https://apps.danielm.cc/granular/appcast.xml`.

The releasing Mac needs:

- the Developer ID Application certificate for team 6RTKH54L72 (`release.sh` signs with it; set `SIGN_IDENTITY` to use another)
- a `notarytool` keychain profile named `notary`
- the Sparkle EdDSA private key in the login keychain, matching the app's `SUPublicEDKey`
- `wrangler` signed in to the Cloudflare account that owns the `danielm-apps` R2 bucket
- DMKit checked out next to this repo

To release:

1. Raise the version: `CFBundleShortVersionString` in `Resources/Info.plist`, as X.Y.Z.
2. Add a `## X.Y.Z` section to the top of [RELEASE_NOTES.md](RELEASE_NOTES.md). It becomes the notes in the update window.
3. Commit, then run `scripts/release.sh` from a clean working tree.

`release.sh` raises the build number by 1 and commits it, then builds `Granular.app` with `scripts/build-app.sh` and signs it with Developer ID and the hardened runtime into `dist/`. It hands the app to `../DMKit/tools/release-app.sh`, which notarizes and staples `dist/Granular-X.Y.Z.dmg`, signs it for Sparkle, adds an appcast item with the release notes, and uploads the DMG (also as `granular/latest.dmg`) and the appcast. Last, `release.sh` tags the build commit `vX.Y.Z`. It never pushes. `PUBLISH=0 scripts/release.sh` builds and notarizes without uploading.

## License

Copyright (c) 2026 Daniel McCullum.

Granular is free software: you can redistribute it and/or modify it under the terms of the [GNU General Public License](LICENSE) as published by the Free Software Foundation, either version 3 of the License, or (at your option) any later version. It is distributed in the hope that it will be useful, but without any warranty; see the license for details.

Bundled third-party components keep their original licenses.
