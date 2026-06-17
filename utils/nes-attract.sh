#!/usr/bin/env bash

set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  ./nes-attract.sh [options] [-- <led args>]

Generate a cached NES attract-mode stream with nes-to-matrix.sh, then play it
efficiently with led-image-viewer.

Options:
  --rom PATH              NES ROM or .zip containing a ROM.
                          Default: ~/mario.nes, then ~/mario.zip.
  --streamfile PATH       Cached stream path.
                          Default: /dev/shm/nes-attract.stream
  --frame-count N         Number of frames to bake into the stream.
                          Default: 300
  --display DISPLAY       Virtual X display used during generation.
                          Default: :130
  --port N                UDP port used during generation.
                          Default: 23020
  --emulator NAME         Emulator backend: auto, nestopia, or fceux.
                          Default: auto
  --framerate N           Capture framerate during generation.
                          Default: 60
  --filter FILTER         ffmpeg filter used during generation.
  --force-regenerate      Always rebuild the cached stream.
  --generate-only         Generate the stream and exit.
  --play-only             Skip generation and only play an existing stream.
  --led-image-viewer PATH Path to led-image-viewer.
  --nes-to-matrix PATH    Path to nes-to-matrix.sh.
  -h, --help              Show this help.

Anything after -- is passed to led-image-viewer and nes-to-matrix.sh as LED
matrix flags, e.g. --led-rows=64 --led-cols=128 ...

Examples:
  ./nes-attract.sh --rom ~/mario.nes -- \
    --led-rows=64 --led-cols=128 --led-gpio-mapping=adafruit-hat

  ./nes-attract.sh --force-regenerate --frame-count 600 -- \
    --led-rows=64 --led-cols=128 --led-gpio-mapping=adafruit-hat

  ./nes-attract.sh --play-only --streamfile /dev/shm/nes-attract.stream -- \
    --led-rows=64 --led-cols=128 --led-gpio-mapping=adafruit-hat
EOF
}

resolve_bin() {
  local candidate="$1"
  if [[ -x "$candidate" ]]; then
    printf '%s\n' "$candidate"
    return 0
  fi

  candidate="$(command -v "$candidate" 2>/dev/null || true)"
  if [[ -n "$candidate" ]]; then
    printf '%s\n' "$candidate"
    return 0
  fi

  echo "Required executable not found: $1" >&2
  exit 1
}

find_default_rom() {
  local candidate
  for candidate in "$HOME/mario.nes" "$HOME/mario.zip"; do
    if [[ -f "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

script_dir="$(cd "$(dirname "$0")" && pwd)"
rom_path=""
streamfile="/dev/shm/nes-attract.stream"
frame_count=300
display=":130"
port=23020
emulator="auto"
framerate=60
filter=""
force_regenerate=0
generate_only=0
play_only=0
led_image_viewer_path="$script_dir/led-image-viewer"
nes_to_matrix_path="$script_dir/nes-to-matrix.sh"
led_args=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rom)
      rom_path="$2"
      shift 2
      ;;
    --streamfile)
      streamfile="$2"
      shift 2
      ;;
    --frame-count)
      frame_count="$2"
      shift 2
      ;;
    --display)
      display="$2"
      shift 2
      ;;
    --port)
      port="$2"
      shift 2
      ;;
    --emulator)
      emulator="$2"
      shift 2
      ;;
    --framerate)
      framerate="$2"
      shift 2
      ;;
    --filter)
      filter="$2"
      shift 2
      ;;
    --force-regenerate)
      force_regenerate=1
      shift
      ;;
    --generate-only)
      generate_only=1
      shift
      ;;
    --play-only)
      play_only=1
      shift
      ;;
    --led-image-viewer)
      led_image_viewer_path="$2"
      shift 2
      ;;
    --nes-to-matrix)
      nes_to_matrix_path="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      led_args=("$@")
      break
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ "$generate_only" == 1 && "$play_only" == 1 ]]; then
  echo "--generate-only and --play-only are mutually exclusive" >&2
  exit 1
fi

led_image_viewer_path="$(resolve_bin "$led_image_viewer_path")"
nes_to_matrix_path="$(resolve_bin "$nes_to_matrix_path")"

if [[ -z "$rom_path" && "$play_only" != 1 ]]; then
  rom_path="$(find_default_rom || true)"
fi

if [[ -z "$rom_path" && "$play_only" != 1 ]]; then
  echo "No ROM provided and no default ROM found at ~/mario.nes or ~/mario.zip" >&2
  exit 1
fi

send_url="udp://127.0.0.1:${port}?pkt_size=1316"
listen_url="udp://@:${port}?fifo_size=1000000&overrun_nonfatal=1"

if [[ "$play_only" != 1 ]]; then
  if [[ "$force_regenerate" == 1 || ! -f "$streamfile" ]]; then
    rm -f "$streamfile"

    generate_cmd=(
      "$nes_to_matrix_path"
      --display "$display"
      --send-url "$send_url"
      --listen-url "$listen_url"
      --rom "$rom_path"
      --emulator "$emulator"
      --framerate "$framerate"
      --streamfile "$streamfile"
    )

    if [[ -n "$filter" ]]; then
      generate_cmd+=(--filter "$filter")
    fi

    generate_cmd+=(-- -c "$frame_count" "${led_args[@]}")
    "${generate_cmd[@]}"
  fi
fi

if [[ "$generate_only" == 1 ]]; then
  exit 0
fi

if [[ ! -f "$streamfile" ]]; then
  echo "Stream file not found: $streamfile" >&2
  exit 1
fi

exec "$led_image_viewer_path" -f "$streamfile" "${led_args[@]}"