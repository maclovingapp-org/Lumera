<p align="center">
  <a href="https://macloving.app/apps/lumera"><img src="Docs/icon.png" width="128" height="128" alt="Lumera app icon"></a>
</p>

<h1 align="center">Lumera for Mac</h1>

<p align="center"><strong>A layered image editor for photos, painting and design, with every edit kept changeable.</strong></p>

<p align="center">
  <img alt="macOS: 26+" src="https://img.shields.io/badge/macOS-26%2B-1f6feb">
  <img alt="Mac: Apple silicon" src="https://img.shields.io/badge/Mac-Apple%20silicon-444">
  <img alt="License: GPL-3.0" src="https://img.shields.io/badge/License-GPL--3.0-2ea043">
  <img alt="Price: Free" src="https://img.shields.io/badge/Price-Free-8957e5">
</p>

<p align="center">
  <a href="https://macloving.app/download/lumera"><strong>Download</strong></a> ·
  <a href="https://macloving.app/apps/lumera">Website</a> ·
  <a href="#features">Features</a> ·
  <a href="#questions">Questions</a> ·
  <a href="https://macloving.app/support">Support</a>
</p>

Edit photos, paint, retouch and design posters and mockups in layered documents, with adjustments and effects that stay editable.

<!-- screenshot: Docs/screenshot-light.png and Docs/screenshot-dark.png go here once they exist -->

## What it does

Lumera is an image editor for the Mac. Each document is a stack of layers: photos, paint, vector shapes, text, adjustments and groups. Adjustments, effects and masks stay editable, so you can change or remove any of them later without touching the pixels underneath.

Start from a blank canvas, an image, a Photoshop file, a PDF, an SVG or a video clip, or from one of the built-in templates and mockups. Paint with pressure-sensitive brushes, retouch with clone, heal and remove, make precise selections, draw paths and set type. Then export to the format you need, or save to Photos.

Everything runs on your Mac. Select Subject, Remove Background, Auto Enhance and object removal work on-device, and nothing you make is uploaded.

Use it to:

- Photos corrected with adjustment layers you can change at any time
- Posters, social posts and cards designed with shapes, type and templates
- Products and apparel shown in mockups with your artwork in place
- Backgrounds and unwanted objects removed without leaving your Mac

## Features

- **Layers that stay editable:** Pixel, shape, text, fill, adjustment, group and placed layers, with 28 blend modes, clipping and masks. Adjustments and effects never change the pixels underneath.
- **30 adjustments:** Exposure, curves, levels, white balance, hue and saturation and more, as adjustment layers or on a single layer, limited by a mask, a brightness range or a colour range. Apply .cube LUTs too.
- **75 live effects:** Blurs, sharpening, distortion, stylize, halftone, colour effects and layer styles, each with its own opacity, blend mode and mask, and presets you can save.
- **Painting and retouching:** Pressure-sensitive brushes with symmetry, plus clone, heal, remove, red-eye, dodge, burn, smudge and more. Mesh warp and liquify reshape any layer.
- **Precise selections:** Marquee, lasso, magnetic lasso, magic wand, quick select, colour range and Select Subject, refined in Select and Mask.
- **Vectors and type:** Shapes, the pen tool, node editing and path operations, with point, area and path text that uses OpenType features and variable fonts.
- **Templates and mockups:** Posters, social posts, business cards, title cards and product and apparel mockups, ready to fill with your own photos and words.
- **Opens the files you have:** PNG, JPEG, HEIC, TIFF, AVIF, OpenEXR, camera RAW, layered Photoshop files, PDF, SVG and MP4 or MOV video. Export to the same formats, with web export, artboards and slices.
- **On-device intelligence:** Select Subject, Remove Background, Auto Enhance, Auto Straighten, Super Resolution and object removal all run on your Mac.
- **Made for the Mac:** Quick Look previews of Lumera documents in Finder, autosave and version history, a Services menu item, light and dark mode, and support for increased contrast and reduced transparency.

## Install

1. [Download Lumera](https://macloving.app/download/lumera) from macloving.app.
2. Open the disk image and drag Lumera to Applications.
3. Open it. Lumera checks macloving.app for updates and installs them when you agree.

The download is signed and notarized by Apple. It's free, with no Macloving account.

## Requirements

- macOS 26 or later
- A Mac with Apple silicon
- Shape generation and Image Playground need Apple Intelligence to be available and turned on.
- Photoshop files open with their pixel layers, masks, groups and blend modes. Text, shape and effect layers come in as pixels.
- WebP files open but can't be exported, because macOS has no WebP encoder.

### Permissions

| Permission | Why |
| --- | --- |
| Files you choose | Lumera opens and saves only the files you pick in an open or save panel or drag onto it, and remembers linked files so a document can find them again. |
| Photos (add only) | Asked only when you choose Save to Photos, after Lumera explains why. It lets Lumera add images to your library; it can't see or change your existing photos. |

## Privacy

- **Network:** Lumera connects to the internet only to check macloving.app for updates and to download an update you accept.
- **Your data:** Your documents, images and file names stay on your Mac. There is no account, no tracking and no analytics. Diagnostics reports are saved only where you choose and never sent.
- **AI:** Select Subject, Remove Background, Auto Enhance, Super Resolution, object removal and shape generation run on your Mac using Apple's on-device frameworks. Nothing is uploaded.

Read the full [privacy policy](https://macloving.app/privacy).

## Questions

### Can Lumera open Photoshop files?

Yes. Layered PSD files open with their pixel layers, groups, masks, opacity, blend modes and clipping. Text, shape and effect layers come in as their stored pixels, and Lumera tells you which layers were affected.

### Do my images get uploaded for the smart tools?

No. Select Subject, Remove Background, Auto Enhance and the other smart tools run on your Mac. Lumera's only connection is the update check.

### Does Lumera need access to my Photos library?

No. New from Photos uses the system picker, which shares only the photos you choose. Lumera asks for add-only access the first time you use Save to Photos, and everything else works without it.

## Build from source

You need Xcode 27 or later.

```bash
git clone https://github.com/maclovingapp-org/Lumera.git
cd Lumera
open Lumera.xcodeproj
```

Pick the **Lumera** scheme, choose your own team under Signing & Capabilities, and press Run.

## Help and contributing

- Found a bug or have an idea? [Open an issue](https://github.com/maclovingapp-org/Lumera/issues).
- Want to send a change? Read [CONTRIBUTING.md](CONTRIBUTING.md) first.
- Found a security problem? Please report it privately. [SECURITY.md](SECURITY.md) explains how.

## More free Mac apps from Macloving

- [ColorStill](https://github.com/maclovingapp-org/ColorStill): Pick, tune and keep colors from anywhere on your screen.
- [Fontwell](https://github.com/maclovingapp-org/Fontwell): Every font, ready when needed.
- [IconSpace](https://macloving.app/apps/iconspace): Design app icons as editable layers with lit materials, then export everything Xcode needs.
- [Prismatica](https://github.com/maclovingapp-org/Prismatica): A color-palette studio for your Mac.

See [all apps](https://macloving.app/apps).

## License

Lumera is released under the [GPL-3.0 license](LICENSE). Third-party parts keep their own licenses.

The Macloving and Lumera names, logos and icons are not covered by that license. Please use your own if you publish a changed version.

© 2026 Macloving, a Space Cherries LLC product.
