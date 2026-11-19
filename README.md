# macOS Icons

## General Workflow

Create a PNG through Image Composer (or other software).

Then, use `makeicns.sh` to generate an `.icns` file from the PNG.  
The PNG can then be used in the 'Get Info' panel in Finder for an application, a folder, or a disk.  

But the original PNG oftentimes doesn't have enough padding so if you want a proper sized PNG then it's best to open the ICNS in Preview, drag out the first icon (which will become a TIFF), and then use `tiff2png.sh` to convert the TIFF to a PNG.  
This will give you a properly sized PNG with padding that can be used in Finder.  

## Creating ICNS from PNG (`makeicns.sh`)

`makeicns.sh` generates a macOS `.icns` icon file from a `.png` image using macOS's built-in `sips` and `iconutil` utilities (no external dependencies required). By default, it scales the image to `824x824` and pads it onto a `1024x1024` canvas to match standard macOS icon proportions, then generates all required iconset resolutions (`16x16` through `512x512@2x`).

### Usage

```bash
./makeicns.sh [OPTIONS] <input.png> [output.icns]
```

### Options

| Option | Description |
| --- | --- |
| `-p, --padding` | Scale and pad the icon onto a `1024x1024` canvas (default). |
| `-n, --no-padding` | Disable padding and use the input image directly as the `512x512@2x` (`1024x1024`) base. |
| `-s, --scale <px>` | Scale the inner icon to `<px>x<px>` (1–1024) before padding to `1024x1024`. Defaults to `824` and implies `--padding`. Also accepts `--scale=<px>`. |
| `-h, --help` | Show the help message and exit. |

### Examples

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

### Notes

- Requires macOS (uses `/usr/bin/sips` and `/usr/bin/iconutil`).
- If `[output.icns]` is omitted, the output file is written alongside the input file with a `.icns` extension.


## Converting TIFF to PNG (`tiff2png.sh`)

`tiff2png.sh` converts one or more `.tif`/`.tiff` files to `.png` using macOS's built-in `sips` utility (no external dependencies required). It preserves transparency (alpha channel) and image dimensions.

### Usage

```bash
./tiff2png.sh [OPTIONS] <file.tiff> [file2.tiff ...]
```

### Options

| Option | Description |
| --- | --- |
| `-o, --output <path>` | Output file path (for a single input) or output directory (created automatically if it does not exist). Defaults to the same directory as each input file. |
| `-f, --force` | Overwrite existing `.png` files. |
| `-h, --help` | Show the help message and exit. |

### Examples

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

### Notes

- Requires macOS (uses `/usr/bin/sips`).
- For multi-page / multi-resolution TIFFs (such as HiDPI TIFFs created with `tiffutil`), `sips` exports the first image in the file.
