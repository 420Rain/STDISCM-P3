#!/usr/bin/env bash
set -Eeuo pipefail

# Generate six one-minute MP4 test files inside the Ubuntu Producer VM.
# Reads p from producer/config.properties and writes to producer/videos/.
# No Windows shared folder is needed.
# Usage from the repository root: bash scripts/generate-vm-test-videos.sh [--force]

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
CONFIG_FILE="$PROJECT_ROOT/producer/config.properties"
OUTPUT_ROOT="$PROJECT_ROOT/producer/videos"
FORCE_FLAG="${1:-}"

if [[ "$FORCE_FLAG" != "" && "$FORCE_FLAG" != "--force" ]]; then
  echo "Unknown argument: $FORCE_FLAG (expected --force)" >&2
  exit 2
fi

if [[ ! -f "$CONFIG_FILE" ]]; then
  echo "Config file not found: $CONFIG_FILE" >&2
  exit 1
fi
if ! command -v ffmpeg >/dev/null 2>&1; then
  echo "FFmpeg was not found. Install it first, e.g. on Ubuntu: sudo apt update && sudo apt install -y ffmpeg" >&2
  exit 1
fi

# Read p case-insensitively, while ignoring blank lines and full-line comments.
P_VALUE="$(awk -F= '
  /^[[:space:]]*#/ || /^[[:space:]]*$/ { next }
  {
    key=$1
    gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
    if (tolower(key) == "p") {
      value=$2
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", value)
      count++
      found=value
    }
  }
  END {
    if (count != 1) exit 1
    print found
  }
' "$CONFIG_FILE")" || {
  echo "Could not read exactly one p=<number> entry from $CONFIG_FILE" >&2
  exit 1
}

if [[ ! "$P_VALUE" =~ ^[0-9]+$ ]] || (( P_VALUE < 1 || P_VALUE > 64 )); then
  echo "Invalid p value '$P_VALUE'. Expected an integer between 1 and 64." >&2
  exit 1
fi

mkdir -p "$OUTPUT_ROOT"

# Check all generated names first, so a no-force run cannot partially overwrite files.
if [[ "$FORCE_FLAG" != "--force" ]]; then
  for ((producer=1; producer<=P_VALUE; producer++)); do
    for video in {1..6}; do
      target="$OUTPUT_ROOT/producer-$producer/video-$(printf '%02d' "$video").mp4"
      if [[ -e "$target" ]]; then
        echo "Refusing to overwrite existing generated file: $target" >&2
        echo "Re-run with --force to overwrite only video-01.mp4 through video-06.mp4." >&2
        exit 1
      fi
    done
  done
fi

mkdir -p "$OUTPUT_ROOT/producer-1"

# Each seed creates visually different test-pattern video and a different audio tone.
generate_clip() {
  local seed="$1"
  local output_file="$2"
  local hue=$(((seed * 47) % 360))
  local frequency=$((300 + seed * 73))

  echo "  Generating $(basename "$output_file") (seed=$seed, hue=$hue, tone=${frequency}Hz, 60s)"
  if ! ffmpeg -hide_banner -loglevel error -y \
      -f lavfi -i 'testsrc2=size=640x360:rate=24' \
      -f lavfi -i "sine=frequency=${frequency}:sample_rate=44100" \
      -t 60 -vf "hue=h=${hue}" \
      -map 0:v:0 -map 1:a:0 \
      -c:v libx264 -preset ultrafast -crf 30 -pix_fmt yuv420p \
      -c:a aac -b:a 96k -shortest -movflags +faststart \
      "$output_file"; then
    rm -f "$output_file"
    echo "FFmpeg failed while creating $output_file" >&2
    exit 1
  fi
}

next_seed=1

echo "Config: $CONFIG_FILE"
echo "p=$P_VALUE; output root: $OUTPUT_ROOT"
echo "Generating six 60-second MP4 files per producer folder."

# Producer 1 gets six unique clips when there are multiple producers.
# With p=1, generate only five originals because the sixth will be a duplicate of the first.
if (( P_VALUE == 1 )); then
  LAST_ORIGINAL=5
else
  LAST_ORIGINAL=6
fi
for ((video=1; video<=LAST_ORIGINAL; video++)); do
  target="$OUTPUT_ROOT/producer-1/video-$(printf '%02d' "$video").mp4"
  generate_clip "$next_seed" "$target"
  next_seed=$((next_seed + 1))
done

if (( P_VALUE == 1 )); then
  # With one producer, make its sixth file a duplicate of its first file.
  cp -f "$OUTPUT_ROOT/producer-1/video-01.mp4" "$OUTPUT_ROOT/producer-1/video-06.mp4"
  echo "  Replaced producer-1/video-06.mp4 with an exact duplicate of video-01.mp4"
else
  # Each additional producer gets two byte-identical copies of producer 1's first two clips,
  # plus four new clips. Copies are exact, so their SHA-1 hashes are guaranteed to match.
  for ((producer=2; producer<=P_VALUE; producer++)); do
    folder="$OUTPUT_ROOT/producer-$producer"
    mkdir -p "$folder"
    cp -f "$OUTPUT_ROOT/producer-1/video-01.mp4" "$folder/video-01.mp4"
    cp -f "$OUTPUT_ROOT/producer-1/video-02.mp4" "$folder/video-02.mp4"
    echo "  producer-$producer/video-01.mp4 duplicates producer-1/video-01.mp4"
    echo "  producer-$producer/video-02.mp4 duplicates producer-1/video-02.mp4"

    for video in {3..6}; do
      target="$folder/video-$(printf '%02d' "$video").mp4"
      generate_clip "$next_seed" "$target"
      next_seed=$((next_seed + 1))
    done
  done
fi

echo
echo "Done. Generated file counts:"
for ((producer=1; producer<=P_VALUE; producer++)); do
  count=$(find "$OUTPUT_ROOT/producer-$producer" -maxdepth 1 -type f -name 'video-*.mp4' | wc -l | tr -d ' ')
  printf '  producer-%s: %s video-*.mp4 files\n' "$producer" "$count"
done

echo
echo "Duplicate check (matching SHA-1 groups):"
if command -v sha1sum >/dev/null 2>&1; then
  find "$OUTPUT_ROOT" -mindepth 2 -maxdepth 2 -type f -name 'video-*.mp4' -print0 \
    | sort -z \
    | xargs -0 sha1sum \
    | sort \
    | awk 'BEGIN{last=""; n=0} {if ($1==last) {if(n==0) print prev; print $0; n++} else {last=$1; prev=$0; n=0}}'
fi
