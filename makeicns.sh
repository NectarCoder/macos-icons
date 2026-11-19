#!/usr/bin/env bash
set -euo pipefail

SCRIPT_NAME="$(basename "$0")"

usage() {
  cat <<EOF
Usage: $SCRIPT_NAME [OPTIONS] <input.png> [output.icns]

Generate a macOS .icns icon file from a PNG image using macOS's built-in
'sips' and 'iconutil' tools. By default, scales the image to 824x824 and
pads it onto a 1024x1024 canvas to match macOS icon proportions.

Options:
  -p, --padding        Enable padding onto a 1024x1024 canvas (default).
  -n, --no-padding     Disable padding and use the input image directly.
  -s, --scale <px>     Scale inner icon to <px>x<px> before padding to
                       1024x1024 (default: 824; implies --padding).
      --scale=<px>     Same as --scale <px>.
  -h, --help           Show this help message and exit.

Examples:
  $SCRIPT_NAME icon.png
  $SCRIPT_NAME icon.png AppIcon.icns
  $SCRIPT_NAME --no-padding icon.png
  $SCRIPT_NAME --scale 900 icon.png AppIcon.icns
EOF
}

for cmd in sips iconutil; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: '$cmd' not found. This script requires macOS." >&2
    exit 1
  fi
done

pad=true
scale=824
args=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --no-padding|-n)
      pad=false
      shift
      ;;
    --padding|-p)
      pad=true
      shift
      ;;
    --scale|-s)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "Error: $1 requires a pixel size argument." >&2
        exit 1
      fi
      scale="$2"
      pad=true
      shift 2
      ;;
    --scale=*)
      scale="${1#*=}"
      if [[ -z "$scale" ]]; then
        echo "Error: --scale requires a pixel size argument." >&2
        exit 1
      fi
      pad=true
      shift
      ;;
    --)
      shift
      while [[ $# -gt 0 ]]; do
        args+=("$1")
        shift
      done
      ;;
    -*)
      echo "Error: Unknown option '$1'." >&2
      echo "Run '$SCRIPT_NAME --help' for usage." >&2
      exit 1
      ;;
    *)
      args+=("$1")
      shift
      ;;
  esac
done

if [[ ${#args[@]} -eq 0 ]]; then
  usage >&2
  exit 1
fi

if [[ ${#args[@]} -gt 2 ]]; then
  echo "Error: Too many arguments." >&2
  echo "Run '$SCRIPT_NAME --help' for usage." >&2
  exit 1
fi

if ! [[ "$scale" =~ ^[1-9][0-9]*$ ]] || [[ "$scale" -gt 1024 ]]; then
  echo "Error: --scale must be an integer between 1 and 1024 (got '$scale')." >&2
  exit 1
fi

input="${args[0]}"
if [[ ! -f "$input" ]]; then
  echo "Error: File not found: $input" >&2
  exit 1
fi

if [[ ${#args[@]} -ge 2 ]]; then
  output="${args[1]}"
else
  base="$(basename "$input")"
  dir="$(dirname "$input")"
  if [[ "$base" == *.* ]]; then
    stem="${base%.*}"
  else
    stem="$base"
  fi
  if [[ "$dir" == "." && "$input" != ./* ]]; then
    output="${stem}.icns"
  else
    output="${dir}/${stem}.icns"
  fi
fi

mkdir -p "$(dirname "$output")"

tmpdir="$(mktemp -d)"
cleanup() {
  rm -rf "$tmpdir"
}
trap cleanup EXIT

iconset="$tmpdir/AppIcon.iconset"
mkdir -p "$iconset"

if [[ "$pad" == true ]]; then
  sips -z "$scale" "$scale" "$input" --out "$iconset/padded_base.png" >/dev/null
  sips -p 1024 1024 "$iconset/padded_base.png" --out "$iconset/icon_512x512@2x.png" >/dev/null
  rm "$iconset/padded_base.png"
else
  cp "$input" "$iconset/icon_512x512@2x.png"
fi

sips -z 512 512 "$iconset/icon_512x512@2x.png" --out "$iconset/icon_512x512.png" >/dev/null
cp "$iconset/icon_512x512.png" "$iconset/icon_256x256@2x.png"
sips -z 256 256 "$iconset/icon_512x512@2x.png" --out "$iconset/icon_256x256.png" >/dev/null
cp "$iconset/icon_256x256.png" "$iconset/icon_128x128@2x.png"
sips -z 128 128 "$iconset/icon_512x512@2x.png" --out "$iconset/icon_128x128.png" >/dev/null
sips -z 64 64   "$iconset/icon_512x512@2x.png" --out "$iconset/icon_32x32@2x.png" >/dev/null
sips -z 32 32   "$iconset/icon_512x512@2x.png" --out "$iconset/icon_32x32.png" >/dev/null
cp "$iconset/icon_32x32.png" "$iconset/icon_16x16@2x.png"
sips -z 16 16   "$iconset/icon_512x512@2x.png" --out "$iconset/icon_16x16.png" >/dev/null

iconutil -c icns "$iconset" -o "$output"

if [[ "$pad" == true ]]; then
  echo "Created $output (padded to ${scale}x${scale} on 1024x1024)"
else
  echo "Created $output (no padding)"
fi
