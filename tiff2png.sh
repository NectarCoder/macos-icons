#!/usr/bin/env bash
set -euo pipefail

SCRIPT_NAME="$(basename "$0")"

usage() {
  cat <<EOF
Usage: $SCRIPT_NAME [OPTIONS] <file.tiff> [file2.tiff ...]

Convert one or more TIFF images to PNG using macOS's built-in 'sips' tool.
Preserves transparency (alpha channel) and image dimensions.

Options:
  -o, --output <path>   Output file path (single input) or output directory
                        (created automatically if it does not exist).
                        Defaults to the same directory as each input file.
  -f, --force           Overwrite existing PNG files.
  -h, --help            Show this help message and exit.

Examples:
  $SCRIPT_NAME icon.tiff
  $SCRIPT_NAME -o ./pngs *.tiff
  $SCRIPT_NAME -o custom-name.png icon.tiff
  $SCRIPT_NAME -f "FileZilla/raw sources/icon.tiff"

Note:
  For multi-page / multi-resolution TIFFs (e.g. HiDPI TIFFs created with
  tiffutil), 'sips' exports the first image in the file.
EOF
}

if ! command -v sips >/dev/null 2>&1; then
  echo "Error: 'sips' not found. This script requires macOS." >&2
  exit 1
fi

output_arg=""
force=false
inputs=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    -f|--force)
      force=true
      shift
      ;;
    -o|--output)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "Error: $1 requires a path argument." >&2
        exit 1
      fi
      output_arg="$2"
      shift 2
      ;;
    --)
      shift
      while [[ $# -gt 0 ]]; do
        inputs+=("$1")
        shift
      done
      ;;
    -*)
      echo "Error: Unknown option '$1'." >&2
      echo "Run '$SCRIPT_NAME --help' for usage." >&2
      exit 1
      ;;
    *)
      inputs+=("$1")
      shift
      ;;
  esac
done

if [[ ${#inputs[@]} -eq 0 ]]; then
  usage >&2
  exit 1
fi

output_is_dir=false
if [[ -n "$output_arg" ]]; then
  if [[ ${#inputs[@]} -gt 1 ]]; then
    if [[ -e "$output_arg" && ! -d "$output_arg" ]]; then
      echo "Error: Output path '$output_arg' exists and is not a directory (required for multiple inputs)." >&2
      exit 1
    fi
    output_is_dir=true
  elif [[ -d "$output_arg" || "$output_arg" == */ ]]; then
    output_is_dir=true
  fi

  if [[ "$output_is_dir" == true ]]; then
    mkdir -p "$output_arg"
  else
    mkdir -p "$(dirname "$output_arg")"
  fi
fi

errors=0

for input in "${inputs[@]}"; do
  if [[ ! -f "$input" ]]; then
    echo "Error: File not found: $input" >&2
    errors=$((errors + 1))
    continue
  fi

  base="$(basename "$input")"
  if [[ "$base" == *.* ]]; then
    stem="${base%.*}"
  else
    stem="$base"
  fi

  if [[ -z "$output_arg" ]]; then
    dir="$(dirname "$input")"
    output="$dir/$stem.png"
  elif [[ "$output_is_dir" == true ]]; then
    clean_dir="${output_arg%/}"
    output="$clean_dir/$stem.png"
  else
    output="$output_arg"
  fi

  if [[ -e "$output" && "$force" != true ]]; then
    echo "Skipped: $output already exists (use -f to overwrite)" >&2
    errors=$((errors + 1))
    continue
  fi

  if sips -s format png "$input" --out "$output" >/dev/null; then
    echo "Converted: $input -> $output"
  else
    echo "Error: Failed to convert '$input'." >&2
    errors=$((errors + 1))
  fi
done

if [[ $errors -gt 0 ]]; then
  exit 1
fi
