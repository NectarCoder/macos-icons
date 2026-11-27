# macOS Icons

## End-to-End Workflow (Icon Composer → Shadowed PNG & ICNS)

Icon Composer exports edge-to-edge `1024×1024` PNGs without the macOS padding or drop shadow that Xcode normally bakes in when compiling an app. **Icon Studio** bridges that gap end-to-end with **zero third-party dependencies** (no Python `venv`, no `pip`, no Homebrew — built natively on macOS SwiftUI, CoreGraphics, and ImageIO):

1. Extracts only the pure drop shadow and exact tile geometry (`824×824` on `1024×1024`) from any shadowed template in `_templates/` (`.icns` or `.png`, zero old-artwork leakage, 16-bit Display P3 preserved).
2. Fits your shadowless Icon Composer export(s) cleanly onto that shadow (including automatic silhouette detection for translucent Clear / Liquid Glass exports).
3. Outputs ready-to-use **1024×1024 shadowed PNGs** (plus one-click **Copy PNG** to paste straight into Finder's Get Info panel with `⌘V`) and **multi-resolution `.icns` files** (with Apple's 16pt optical sizing).

### Option 1: Native macOS GUI App (`./icon-studio.sh`)

Launch the native macOS GUI app (compiles automatically on first run into `Icon Studio/build/Icon Studio.app`):

```bash
./icon-studio.sh
```

Or double-click `Icon Studio/build/Icon Studio.app` in Finder (you can also copy it to `/Applications` or drag it to your Dock — it bundles fallback copies of `_templates/` so it works completely standalone).

**What you can do in Icon Studio (v1.1):**
- Native macOS window & sidebars with Liquid Glass translucency, a native layered `Assets.car` app icon (macOS renders the OS-native squircle, corner highlights, shadow, and Light/Dark/Tinted modes automatically across Dock, Finder, and Spotlight), and **Glass**, **Light**, **Dark**, **Dock** (side-by-side scale check), and **Grid** preview backdrops.
- Drag & drop one or many Icon Composer PNGs/TIFFs (or entire folders), or paste from clipboard (`⌘V`).
- Live **Result**, **Compare** (Before/After), and **Shadow** inspection modes.
- Auto-loads templates from `_templates/` (including **Auto Match Light / Dark** by filename) or any custom `.icns`/`.png` template.
- One-click **Copy PNG (Get Info)** (`⌘C`) to paste directly into Finder's Get Info icon well.
- Batch **Export PNG & ICNS** into `PNGs/` & `ICNSs/` subfolders (matching this repo's layout), a single folder, or alongside each input file.

### Option 2: Command-Line Tool (`./icon-shadow.sh`)

Runs the exact same engine headlessly for scripting and batch automation:

```bash
./icon-shadow.sh [OPTIONS] <icon.png | folder> [more ...]
```

#### Common Examples

Convert a single export to shadowed PNG + ICNS next to it:
```bash
./icon-shadow.sh "FileZilla Light for macOS Tahoe.png"
```

Batch-convert a folder of Light & Dark exports into `FileZilla/PNGs/` and `FileZilla/ICNSs/`:
```bash
./icon-shadow.sh --split-folders -o FileZilla exports/
```

Use a specific template and write PNG only:
```bash
./icon-shadow.sh -t "_templates/Dark Icon Shadow Template.icns" --png-only icon.png
```

Run `./icon-shadow.sh --help` for all flags (`--template`, `--output`, `--split-folders`, `--png-only`, `--icns-only`, `--suffix`, `--fit`, `--shadow-opacity`, `--scale-adjust`, `--bit-depth`, `--no-16pt-boost`, `--force`).

#### Requirements
- **Supported macOS versions:** macOS 26 (Tahoe) and later.
- Apple Command Line Tools (`swiftc`, `iconutil`) — no virtualenvs, packages, or full Xcode IDE required.
- Built artifacts live in `Icon Studio/build/` (gitignored). Rebuild anytime with `./"Icon Studio"/build.sh`.

---

## Standalone Shell Utilities

### Creating ICNS from PNG (`makeicns.sh`)

`makeicns.sh` generates a macOS `.icns` icon file from a `.png` image using macOS's built-in `sips` and `iconutil` utilities (no external dependencies required). By default, it scales the image to `824x824` and pads it onto a `1024x1024` canvas to match standard macOS icon proportions, then generates all required iconset resolutions (`16x16` through `512x512@2x`).

#### Usage

```bash
./makeicns.sh [OPTIONS] <input.png> [output.icns]
```

#### Options

| Option | Description |
| --- | --- |
| `-p, --padding` | Scale and pad the icon onto a `1024x1024` canvas (default). |
| `-n, --no-padding` | Disable padding and use the input image directly as the `512x512@2x` (`1024x1024`) base. |
| `-s, --scale <px>` | Scale the inner icon to `<px>x<px>` (1–1024) before padding to `1024x1024`. Defaults to `824` and implies `--padding`. Also accepts `--scale=<px>`. |
| `-h, --help` | Show the help message and exit. |

#### Examples

Create an `.icns` file with default padding (`824x824` on `1024x1024`):
```bash
./makeicns.sh icon.png
```

Specify a custom output path:
```bash
./makeicns.sh icon.png AppIcon.icns
```

Create an `.icns` file without adding padding (for an image already padded to `1024x1024`):
```bash
./makeicns.sh --no-padding icon.png
```

Use a custom inner scale size:
```bash
./makeicns.sh --scale 900 icon.png AppIcon.icns
```

### Converting TIFF to PNG (`tiff2png.sh`)

`tiff2png.sh` converts one or more `.tif`/`.tiff` files to `.png` using macOS's built-in `sips` utility (no external dependencies required). It preserves transparency (alpha channel) and image dimensions.

#### Usage

```bash
./tiff2png.sh [OPTIONS] <file.tiff> [file2.tiff ...]
```

#### Options

| Option | Description |
| --- | --- |
| `-o, --output <path>` | Output file path (for a single input) or output directory (created automatically if it does not exist). Defaults to the same directory as each input file. |
| `-f, --force` | Overwrite existing `.png` files. |
| `-h, --help` | Show the help message and exit. |

#### Examples

Convert a single TIFF in place:
```bash
./tiff2png.sh icon.tiff
```

Convert a single TIFF to a custom filename:
```bash
./tiff2png.sh -o custom-name.png icon.tiff
```

Batch-convert multiple TIFFs into an output directory:
```bash
./tiff2png.sh -o ./pngs *.tiff
```

Overwrite an existing PNG:
```bash
./tiff2png.sh -f "FileZilla/raw sources/icon.tiff"
```
