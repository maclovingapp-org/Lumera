# Lumera Performance

All numbers were measured on this Mac and are not estimates. Other projects' builds and tests
were sometimes running at the same time, so treat single values as indicative; the budgets
below allow for that.

**Machine:** Apple M5 Pro (18 cores), 48 GB, macOS 27.0, Xcode 27.0. Lumera 1.0.0, Release
configuration unless noted.

## Engine benchmarks (automated)

`Tests/LumeraKitTests/PerformanceTests.swift` builds a 24-megapixel (6000 × 4000) document:
four full-canvas photographic-noise pixel layers (three at 50% Overlay), an exposure adjustment
layer and a large shape. Each benchmark asserts a budget; Debug builds get 15× the time budget,
because unoptimized loops are much slower.

Isolated run (`xcodebuild … test-without-building -only-testing:LumeraKitTests/PerformanceTests`,
Release):

| Benchmark | Measured | Release budget |
|---|---|---|
| Save 24 MP document, 4 pixel layers (`.lumera`, atomic) | 450 ms | 5 s |
| Open the same package (validate + parallel tile decode) | 48 ms | 3 s |
| First fit-to-window render after open (builds mip proxies) | 55 ms | 1.5 s |
| Package size on disk | 109 MB | 400 MB |
| Pan frame at 100% (1600 × 1000 viewport, rendered to a bitmap) | 9.3 ms | 100 ms |
| Zoom frame (average of 12.5%, 25%, 50%, 100%, 200%) | 15.2 ms | 250 ms |
| Long brush stroke: 2000 input samples, 60-px brush (total) | 322 ms | 4 s |
| Long brush stroke: per input sample | 0.16 ms | 2 ms |
| Adjustment slider step (edit + fit-to-window re-render) | 4.8 ms | 100 ms |
| Layer thumbnail (128 px from 24 MP) | 1.6 ms | 100 ms |
| Export 24 MP JPEG | 194 ms | 5 s |
| Export 24 MP PNG | 328 ms | 5 s |

Debug build, whole suite in one process (`build/logs/tests-debug.log`): first fit render 0.9 s,
pan frame 15 ms, stroke 2.4 ms per sample. All were within Debug budgets.

**Regression that was fixed:** before the proxy pyramid was parallelized, the first
fit-to-window render of a freshly opened 24 MP document took 11.3 s in Debug. It now takes
0.9 s in Debug and 20–55 ms in Release.

**Memory in the test process:** the test process holds Core Image caches shared by every
benchmark, so its absolute numbers (about 1.8–2.4 GB) overstate a single document. The test
instead asserts that three open–render–close cycles of a 24 MP document grow the footprint by
less than 600 MB (it passes). App-level memory is measured below.

## App measurements (staged Release build)

Measured on `build/stage/Lumera.app` (Release, ad-hoc signed, sandboxed). Launch time is from
`open -n` until the first Lumera window appears in the window server, polled every 10 ms, with
the app quit between runs.

| Measurement | Result | Conditions |
|---|---|---|
| Launch to first window (7 runs) | median **972 ms** (835–1212 ms) | Final build; system load average 22 on 18 cores from other projects' builds |
| Launch to first window (6 runs, earlier build) | median **774 ms** (664–792 ms) | Lighter system load |
| Launch to Welcome, measured inside the app (`applicationDidFinishLaunching` → Welcome shown) | 55–622 ms | Varies with load; shown in Settings ▸ Diagnostics |
| Memory, idle on the Welcome window | 116–122 MB | `footprint` phys_footprint |
| Memory, 67-layer poster document (60 shape layers) open | 193 MB | |
| Memory, 24 MP document with 4 full-canvas pixel layers open and rendered | 680–696 MB | Three readings, 10–15 s after opening |
| Build and open that 24 MP document in the app | 0.95–1.4 s | Includes generating the four noise layers |
| Core Image kernel compilation at launch (off the main thread) | about 40 ms | 27 kernels |

These numbers come from a busy development machine, not a controlled benchmark rig. The
automated budgets in the engine tests are the regression guard.

## Where the time goes, and why it's fast

- **Tiles and copy-on-write:** 256-px tiles are shared between the model, undo and snapshots,
  so a brush stroke copies only the tiles it touches, and background renders never block editing.
- **Mip proxies:** zoomed-out views sample a 2×2 box-filtered pyramid, rebuilt only where
  source tiles changed and built in parallel.
- **Region rendering:** vectors and text are rasterized only for the visible region at the
  current scale. `RenderCache` keeps recent layer images.
- **Parallel I/O:** tiles compress and decompress (LZFSE, CRC-32) concurrently. Saving writes a
  frozen snapshot on a background thread, so editing continues while it saves.
- **Kernels:** 27 Core Image kernels compile at launch off the main thread (about 40 ms).
- **Graceful degradation:** `QualityGovernor` lowers interactive quality and cache sizes under
  memory or thermal pressure, and caches are purged on memory warnings.

## Reproducing

```bash
script/build_and_run.sh --verify --no-launch
```

That runs the whole engine suite (Debug) with budgets. For isolated Release numbers:

```bash
xcodebuild -project Lumera.xcodeproj -scheme LumeraKit -configuration Release -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DDR ENABLE_TESTABILITY=YES test -only-testing:LumeraKitTests/PerformanceTests
```

`TEST_RUNNER_LUMERA_PERF_OUT=<file>` appends each result to a file. Signposts (subsystem
`com.macloving.lumera`) mark rendering, thumbnails, export, save and shape generation for
Instruments.
