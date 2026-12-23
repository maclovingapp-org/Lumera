# Lumera Architecture

Lumera is a native macOS 26 image editor written in Swift 6 with strict concurrency. The project
is generated from `project.yml` by XcodeGen, and all versioning comes from `Config/Version.xcconfig`.
There are no third-party dependencies.

```
┌──────────────────────── Lumera.app (AppKit + SwiftUI) ────────────────────────┐
│ App: AppDelegate, menus, NSDocument, window controllers, Welcome, Settings,    │
│      Help, permissions, QA harness                                             │
│ Editor: EditorState (@Observable, per window), docks, tool rail, strips        │
│ Canvas: MTKView + CIRenderDestination, overlay view, tool interaction          │
│ Inspectors & sheets: layers, properties, adjust, effects, color, brushes,      │
│      history, export, navigator                                                │
├───────────────────── LumeraKit.framework (no UI, Sendable) ────────────────────┤
│ Core      colors, profiles, parameters, errors, render device, signposts       │
│ Raster    256-px copy-on-write tiles, RasterImage, CIImage tile provider       │
│ Document  layer model, DocumentModel, history, package I/O, migration, assets  │
│ Render    compositor, 27 CI kernels, 30 adjustments, 75 effects, caches,       │
│           proxy pyramid, vector and text rasterization, document operations    │
│ Tools     brush engine, selections, text engine (Core Text), liquify, warp     │
│ Codecs    ImageIO, RAW, SVG, PDF/AI/EPS, PSD, video, importer, exporter        │
│ Intelligence  Vision, auto-adjust, MetalFX upscaling, inpainting,              │
│               Foundation Models shape generation                               │
│ Content   18 original templates                                                │
├────────────────────────────── Extensions ──────────────────────────────────────┤
│ LumeraQuickLook.appex (preview)   LumeraThumbnail.appex (Finder thumbnails)     │
│ Both link LumeraKit from the host app's Frameworks folder.                      │
└─────────────────────────────────────────────────────────────────────────────────┘
```

## Targets

| Target | Kind | Purpose |
|---|---|---|
| `LumeraKit` | framework | The UI-free engine, shared by the app and both extensions. Everything in it is `Sendable` or main-actor isolated. |
| `Lumera` | application | UI, document lifecycle and system integration. Bundle ID `com.macloving.lumera`. |
| `LumeraQuickLook` | app extension | Data-based Quick Look preview (PNG). |
| `LumeraThumbnail` | app extension | Finder and Quick Look thumbnails. |
| `LumeraKitTests` | unit tests (Swift Testing) | Engine, golden-image, round-trip, malformed-input, performance and on-device-model tests. |
| `LumeraUITests` | UI tests (XCTest) | End-to-end flows and launch metric. |

## Document model

- **`Layer`** holds identity, name, visibility, locks, opacity, blend mode, transform, mask,
  warp and liquify fields, adjustments, effects and `LayerContent`. Content is one of: raster,
  vector, text, fill, adjustment, group, artboard, placed, RAW or video. Decoding preserves
  unknown JSON fields, so files from newer versions keep their data.
- **`DocumentModel`** (`@MainActor`, `@Observable`) owns the layer tree, the raster store,
  assets, canvas settings, selection and history. Every mutation happens inside
  `perform(name, coalesce:)`, which records `DocumentChange`s. A key passed to `coalesce` merges a
  continuous gesture (such as a slider drag) into one undo step, and a failing transaction rolls back.
- **Undo** stores changes, not snapshots. Brush strokes open a `RasterEditSession` that saves only
  the tiles a stroke touched. History memory is bounded.
- **Snapshots:** `snapshot()` returns an immutable `DocumentSnapshot`. Rendering, thumbnails,
  saving and export all run from snapshots off the main actor.

### Rasters

`RasterImage` is a sparse map of 256×256 `TileBuffer`s. Frozen tiles are never mutated
(copy-on-write), so snapshots, undo and background renders can share tiles. Core Image reads
tiles through `RasterTileProvider` (`CIImageProvider` with `providerTileSize`).

### Package format (`.lumera`, schema v3)

```
Document.lumera/
  manifest.json          versioned JSON: canvas, layers, assets, swatches, selections, metadata
  Rasters/<uuid>.lrt     header + tile index + LZFSE-compressed tiles, each with a CRC-32
  Assets/…               embedded placed files (linked files use security-scoped bookmarks)
  QuickLook/Thumbnail.png, Preview.png
```

- **Writing** happens on a background thread from a frozen snapshot into a temporary location,
  then replaces the file atomically.
- **Reading** validates dimensions and index bounds, then decodes tiles in parallel. Damaged
  tiles are dropped with a warning instead of failing the whole document.
- **Migration:** `Migration.swift` upgrades v1 and v2 manifests. Newer schemas are refused
  without modifying the file.

## Rendering pipeline

1. `Compositor.render(snapshot, RenderRequest)` walks the layer tree bottom to top in canvas
   space (y-down, top-left origin). The request carries scale, visible region, solo and hidden
   layers, the before/after bypass and the video time.
2. Each layer becomes a `CIImage`:
   - Rasters come from tiles; at zoom levels below 50% they come from `ProxyPyramid` mip
     levels, rebuilt incrementally and in parallel.
   - Vectors and text are rasterized at the render scale for the visible region only.
   - Placed, RAW and video content is resolved through cached providers.
3. Per-layer processing, in order: liquify and mesh warp, then the adjustment stack, then the
   effect stack (each effect has opacity and blend mode), then the bitmap and vector mask.
4. The result is blended with custom kernels that implement the W3C blend formulas, in the
   document's blending space:
   - Perceptual (gamma), the default, converts through `CILinearToSRGBToneCurve`.
   - Linear light composites directly in the working space.
   - Clipping groups use the base layer's alpha. Pass-through groups blend their children into the
     backdrop; isolated groups composite first.
5. **Display:** `CanvasView` (an `MTKView`) renders through a `CIRenderDestination` in extended
   linear Display P3. `RenderCache` (an LRU) reuses layer images between frames, and
   `QualityGovernor` lowers interactive quality under memory or thermal pressure.

Custom kernels live in `Render/LumeraKernels.cimetal` as `[[ stitchable ]]` Core Image Metal
functions. They are compiled at launch with `CIKernel.kernels(withMetalString:)`, because the
offline Metal toolchain isn't installed on the build machine (see CapabilityMatrix ▸ Limits).

## Concurrency

- UI state and `DocumentModel` are `@MainActor`.
- Engine types are `Sendable` structs, or final classes guarded by `Mutex` (Synchronization).
  The few `@unchecked Sendable` types carry comments that justify them.
- Heavy work runs off the main actor: rendering, thumbnails, export, save, Vision, the language
  model and PatchMatch. It uses `@concurrent` functions or `Task.detached` with ownership comments.
- NSDocument reads run on the main thread (`canConcurrentlyReadDocuments` returns false). Main-actor
  document state isn't touched from AppKit's background queue, and tiles still decode in parallel
  inside the reader.

## App layer

- **Documents:** `LumeraDocument` is the NSDocument for `.lumera`.
  `LumeraDocumentController` opens other formats (JPEG, PSD, RAW, SVG, PDF, movies) as new
  untitled documents, so originals are never overwritten.
- **Windows:** `EditorWindowController` hosts SwiftUI `EditorView` in a unified-toolbar window
  and bridges ⌘Z to `ModelUndoManager`. Menu items dispatch the typed `MenuCommand` enum.
- **Editor state:** `EditorState` holds tool, zoom and pan, workspace (dock layout), sheets,
  toasts and long-running tasks. Each window has its own state.
- **Design:** `DesignSystem.swift` defines Lumera's tokens and Liquid Glass chrome, and honors
  Reduce Transparency, Increase Contrast and Reduce Motion.
- **Permissions:** `Permissions.swift` implements the Photos add-only flow: explainer, then
  system prompt, then result or recovery (see Permissions.md).
- **Settings:** `SettingsView` has General, Performance, Permissions & Privacy, Shortcuts,
  Updates (Sparkle through MaclovingKit: automatic checks, beta versions, Check for Updates…) and
  Diagnostics.
- **Macloving:** `AppDelegate` creates `Macloving(appSlug: "lumera", access: .free)`. About Lumera
  opens the shared `MaclovingAbout` window. `Onboarding.swift` holds the first-run pages
  (`MaclovingOnboarding`), shown once and reopened from Help › Welcome to Lumera.

## Quality tooling

- **`script/build_and_run.sh`** builds Release for arm64, stages `build/stage/Lumera.app`,
  verifies the bundle and runs a startup smoke test (`-LumeraSmokeTest YES`: loads the
  framework, compiles kernels, renders a template, exits).
- **`script/visual_qa.sh`** launches `-LumeraQAScenario <name>` states in the background and
  captures only Lumera's own windows by window ID into `Artifacts/VisualQA/`. Appearance and
  accessibility variants are simulated with launch arguments; system settings are never changed.
- **`script/release_local.sh`** handles semantic-version validation (no rollback), the build
  number, the commit stamp, tests, the Release build, release notes, checksums and the local
  release folder. Nothing is uploaded.
