# Lumera Capability Matrix

Lumera 1.0.0, macOS 26.0+ on Apple silicon. This page records what works, how it was
checked, and what is partial or unavailable, with reasons. A menu item existing is never taken
as evidence that a feature works.

**How each row was checked**

| Mark | Meaning |
|---|---|
| **T** | Covered by an automated engine test in `Tests/LumeraKitTests` (87 tests, all passing). |
| **V** | Exercised in the running app and inspected in a screenshot under `Artifacts/VisualQA/`. |
| **S** | Exercised end to end on this Mac outside the test suite (for example, a sandboxed Release build opening a file, or a Quick Look request through the system). |
| **I** | Implemented and compiled, but not exercised end to end here; the reason is given. |

Machine used: Apple M5 Pro, 48 GB, macOS 27.0, Xcode 27.0 (SDK: macOS 27.0; deployment target: macOS 26.0).

## Documents

| Capability | Status | Notes |
|---|---|---|
| `.lumera` package (manifest JSON, tiled rasters with LZFSE and CRC-32 per tile, assets, Quick Look images) | T, S | Round trip preserves layers, masks, effects, text, vectors, swatches and selections. |
| Atomic save (the original survives a failed write) | T | `overwriteIsAtomicAndKeepsOriginalOnFailure` |
| Autosave in place and version browsing (File ▸ Revert To) | I | Uses NSDocument autosave and versions. Only the background-write path is unit-tested; no Versions UI session was recorded. |
| Crash recovery for untitled work | I | Relies on NSDocument autosave of untitled documents, offered on the Welcome window. It was not exercised by force-quitting during this session. |
| Compact undo (tile deltas, coalesced slider drags, bounded memory) | T | Brush strokes store only touched tiles; each slider drag is one undo step. |
| Schema migration v1 → v2 → v3 | T | Uses fixtures in `Fixtures/`. Newer schemas are refused without modifying the file. |
| Unknown fields from newer versions are preserved | T | |
| Damaged-file repair (truncated rasters, dangling references, corrupt manifest) | T | Damaged tiles are dropped with a warning; a corrupt manifest raises a typed error. |
| Opening from Finder or Open panel in the sandboxed Release build | S | Verified for `.lumera` and PNG (`Artifacts/VisualQA/open-*-sandboxed.png`). |

## Rendering

| Capability | Status | Notes |
|---|---|---|
| GPU compositor (Core Image on Metal; 256-px tiles, render cache, mip proxies for zoomed-out views) | T, V | 27 custom Core Image kernels are compiled at launch from bundled source (see Limits). |
| 28 blend modes (W3C formulas), clipping, pass-through and isolated groups, bitmap and vector masks | T | Golden-value tests per blend mode. |
| Perceptual (gamma) or linear-light blending, chosen per document | T | `normalOpacityMixesInDocumentBlendingSpace` |
| Zoomed-out rendering matches full resolution | T | Tested at 50%, 25%, 10% and 5%. |
| Bit depth | T | 8-bit and 16-bit half-float documents. 32-bit float sources (EXR) are imported at 16-bit half float; there is no 32-bit document mode. |

## Layers and editing

| Capability | Status | Notes |
|---|---|---|
| Layer types: pixel, shape, text, fill, adjustment, group, artboard, placed (embedded or linked), RAW, video | T, V | |
| Layer operations: duplicate, merge down, flatten, rasterize, convert to outlines, align and distribute, link, lock | T | |
| 30 adjustments (as adjustment layers or per-layer stacks), limited by mask, luminosity range or color range | T, V | Every adjustment renders and keeps opaque pixels opaque; golden checks cover curves, exposure and invert. Curves editor: `11-curves-1.png`. |
| `.cube` 3D LUTs | T | Hostile input is rejected. |
| 75 effects in 10 categories, nondestructive, with per-effect opacity, blend mode, mask limit and presets | T, V | Every effect renders; blurs preserve flat color; opacity cross-fades linearly. |
| Painting: 41 tools, 20 built-in brushes, pressure, symmetry, pixel-perfect pencil, eraser, fill, gradient, color replace | T, V | `07-painting-1.png`, `13-brushes-1.png` |
| Retouching: clone, heal, remove (content-aware fill), red-eye, dodge, burn, sponge, sharpen, soften, smudge | T (clone, dodge/burn), I (others) | Remove uses Lumera's own PatchMatch inpainting. |
| Selections: rectangle, ellipse, row, column, lasso, polygon, magnetic, magic wand, quick select, color range, Select Subject, Select and Mask | T, V | Boolean operations, morphology and edge-guided refinement are tested. Select and Mask: `15-selectMask-1.png`. |
| Vector: shapes, smart shapes, pen, freeform pen, node editing, booleans, outline stroke | T, V | `08-vector-1.png` |
| Typography (Core Text): point, area, path and circle text; OpenType features; variable axes; missing-font warning | T, V | `14-text-1.png` |
| Crop and straighten, suggested crop, image size, canvas size, rotate and flip, artboards, slices, guides, grid | T, V | `16-crop-1.png`, `21-imageSize-1.png` |
| Mesh warp and liquify | T, V | `17-warp-1.png`, `18-liquify-1.png`. Unmoved warp edges keep their colors (regression test). |
| Mockups (template slots, corner pin) | V | Product and apparel templates. |
| Before/after compare (split, side by side) | V | `27-compare-1.png` |

## Color and RAW

| Capability | Status | Notes |
|---|---|---|
| Profiles: sRGB, Display P3, Adobe RGB, ProPhoto RGB, Rec. 2020, linear sRGB, gray, plus embedded ICC | T | Embedded ICC profiles are recognized on import. |
| Assign or convert profile, rendering intents, soft proof, gamut warning | I | Implemented through Core Image color spaces and a gamut kernel; no golden test. |
| Camera RAW (system `CIRAWFilter`) with nondestructive development settings | I | The system decoder reports 917 supported camera models. No RAW sample file was available, and ImageIO cannot write DNG, so the RAW path was not exercised with a real camera file. |

## Video

| Capability | Status | Notes |
|---|---|---|
| Video layers: import, timeline scrubbing, trim, poster frame | T, V | A real H.264 clip generated on-device plays in `19-video-1.png`. |
| MP4 and MOV export (H.264, HEVC, ProRes 422), optional audio | T | `videoExportAndReimport` (H.264). HEVC and ProRes use the same writer path but aren't exercised separately. |

## On-device intelligence (nothing is uploaded)

| Capability | Status | Notes |
|---|---|---|
| Select Subject and Remove Background (Vision) | V | `15-selectMask-1.png` session |
| Auto Enhance (Lumera statistics feeding editable adjustment layers) | I | |
| Auto Straighten, Suggest Crop (Vision horizon and saliency) | I | |
| Super Resolution (MetalFX spatial scaler) | I | |
| Remove Object (Lumera PatchMatch) | I | |
| Shape generation (Foundation Models, structured output) | T | A live test against the on-device model passes on this Mac. Output is validated and clamped; hostile values are tested. Unavailable models are reported, and generation is disabled. |
| Image Playground | I | Offered only when `supportsImagePlayground` and `ImagePlaygroundViewController.isAvailable` are true. Not launched in this session. |

## Import and export (verified on this Mac)

Raster formats go through ImageIO, which Lumera queries at runtime, so unsupported encoders show
as unavailable instead of failing.

| Format | Open | Export | Notes |
|---|---|---|---|
| PNG, JPEG, HEIC, TIFF, GIF, BMP, TGA | ✅ T | ✅ T | Round trip checks pixels and alpha. |
| AVIF, JPEG 2000, OpenEXR | ✅ T | ✅ T | AVIF quality is capped at 0.99 (the encoder rejects 1.0). |
| WebP | ✅ | ❌ | macOS provides no WebP encoder, so Export lists WebP as "not available on this Mac". |
| Animated GIF | ✅ (frames) | ✅ I | |
| Camera RAW | ✅ I | — | See Color and RAW. |
| SVG | ✅ T | ✅ T | Import supports paths, basic shapes, colors, transforms and text. Scripts, external references and CSS style sheets are never executed or fetched. Export warns about simplifications (for example, non-linear gradients). |
| PDF | ✅ T | ✅ T | Vector shapes and text stay vector; other layers are embedded as images. |
| Adobe Illustrator (.ai) | ✅ partial, T | — | Only files saved with a PDF-compatible stream open; others are refused with an explanation. |
| EPS | ✅ preview only | — | macOS no longer includes a PostScript interpreter, so only the embedded TIFF preview is imported. |
| Photoshop (.psd) | ✅ T | ✅ T | Layered raster level: pixel layers, groups, masks, opacity, blend modes, clipping, 8/16-bit, ICC. Text, shape, smart-object and effect data are not interpreted: stored pixels are imported and each affected layer is named in a warning. Export rasterizes non-pixel layers. |
| MP4, MOV | ✅ T | ✅ T | See Video. |

## System integration

| Capability | Status | Notes |
|---|---|---|
| Quick Look thumbnails | S | A thumbnail generated through `QLThumbnailGenerator` renders the Grid Poster correctly (`Artifacts/VisualQA/quicklook-thumbnail.png`). Packages without a stored thumbnail are rendered (tested). See Limits for the one-time enablement. |
| Quick Look preview | I | Shares the tested rendering fallback. The preview panel was not opened. |
| Photos: import via the system picker (no permission) and Save to Photos (add-only, after Lumera's explainer) | V | Explainer and denied-recovery screens: `22-permission-1.png`, `23-permissionDenied-1.png`. The actual system prompt was not triggered. |
| Share menu (`NSSharingServicePicker`) | I | |
| Services: "New Lumera Document from Image" | I | Declared in Info.plist and implemented. |
| Updates | I | Sparkle through MaclovingKit, from macloving.app (Lumera ▸ Check for Updates…, Settings ▸ Updates). The feed is live only after the first release. |

## Accessibility and appearance

| Capability | Status | Notes |
|---|---|---|
| Light and dark appearance | V | `30-welcome-dark-1.png`, `31-design-dark-1.png` |
| Increased contrast, reduced transparency, reduced motion | V (contrast, transparency), I (motion) | Follows system settings; QA launch arguments simulate them without changing settings. |
| VoiceOver labels and identifiers on controls, canvas description, tool-change announcements | I | Labels exist throughout; no VoiceOver session was recorded. |
| Narrow windows, full screen, 60+ layers | V | `24-narrow-1.png`, `25-fullscreen-1.png`, `26-manyLayers-1.png` |

## Unavailable or partial, with reasons

- **Developer ID signing and notarization:** done by the shared Macloving release script at release time. Builds sign with your team and the hardened runtime on.
- **Photos editing extension:** not provided. Lumera edits copies it imports; it doesn't edit Photos assets in place.
- **Offline shader compilation:** the Metal toolchain component isn't installed, and installing it requires a download. The 27 Core Image kernels ship as source and compile at launch, off the main thread (about 40 ms on this Mac).
- **WebP export:** no system encoder (see above).
- **EPS vectors and non-PDF Illustrator files:** no PostScript interpreter on macOS.
- **PSD text, shape and effect editability:** proprietary descriptors are not read or written.
- **32-bit float documents:** 8-bit and 16-bit half float only.
- **UI test execution:** the XCUITest suite compiles, but running it needs a one-time UI automation authorization from the user (it timed out here). Run it with `script/build_and_run.sh --ui-tests` after allowing automation.
- **Quick Look enablement:** macOS may not use the ad-hoc-signed thumbnail extension until it's enabled once in System Settings (Login Items & Extensions ▸ Quick Look), or with `pluginkit -e use -i com.macloving.lumera.thumbnail`. That was needed here.
- **Cloud AI:** intentionally absent. All intelligence is on-device, with no API keys and no uploads.
