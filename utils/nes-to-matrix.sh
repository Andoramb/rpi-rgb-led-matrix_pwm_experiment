#!/usr/bin/env bash

set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  ./nes-to-matrix.sh [options] [-- <video-viewer args>]

Local ROM mode:
  Launches FCEUX in a virtual X display, captures it with ffmpeg, scales/crops
  the NES frame to 128x64, and sends it to video-viewer.

Receiver-only mode:
  Skips the emulator and only listens for an incoming video stream, which is
  useful if the NES is running on another machine.

Options:
  --rom PATH              NES ROM or .zip containing a ROM.
                          Default: ~/mario.nes, then ~/mario.zip if present.
  --emulator NAME         Emulator backend: auto, nestopia, or fceux.
                          Default: auto (prefers nestopia if installed).
  --receiver-only         Do not launch the local emulator pipeline.
  --display DISPLAY       Virtual X display for local mode. Default: :99
  --xvfb-geometry GEOM    Xvfb geometry. Default: 512x480x24
  --xscale N              FCEUX X scale. Default: 2
  --yscale N              FCEUX Y scale. Default: 2
  --framerate N           Capture framerate. Default: 60
  --filter FILTER         ffmpeg video filter.
                          Default: scale=128:120:flags=neighbor,crop=128:64:0:28
  --send-url URL          ffmpeg output URL in local mode.
                          Default: udp://127.0.0.1:23000?pkt_size=1316
  --listen-url URL        video-viewer input URL.
                          Default: udp://@:23000?fifo_size=1000000&overrun_nonfatal=1
  --streamfile PATH       Ask video-viewer to write a preprocessed stream-file
                          instead of driving the matrix directly.
  --video-viewer PATH     Path to the video-viewer binary.
  -h, --help              Show this help.

Anything after -- is passed straight through to video-viewer.

Examples:
  ./nes-to-matrix.sh --rom ~/mario.nes -- --led-chain=4 --led-parallel=3
  ./nes-to-matrix.sh --streamfile /tmp/mario.stream
  ./nes-to-matrix.sh --receiver-only --listen-url 'udp://@:23000?fifo_size=1000000&overrun_nonfatal=1' -- --led-chain=4 --led-parallel=3
EOF
}

require_bin() {
  local binary="$1"
  if ! command -v "$binary" >/dev/null 2>&1; then
    echo "Missing required binary: $binary" >&2
    exit 1
  fi
}

resolve_bin() {
  local binary="$1"
  local candidate

  candidate="$(command -v "$binary" 2>/dev/null || true)"
  if [[ -n "$candidate" ]]; then
    printf '%s\n' "$candidate"
    return 0
  fi

  for candidate in \
    "/usr/bin/$binary" \
    "/usr/sbin/$binary" \
    "/usr/local/bin/$binary" \
    "/usr/games/$binary" \
    "/usr/local/games/$binary"
  do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done

  echo "Missing required binary: $binary" >&2
  exit 1
}

cleanup() {
  set +e
  if [[ -n "${ffmpeg_pid:-}" ]]; then
    kill "$ffmpeg_pid" >/dev/null 2>&1 || true
    wait "$ffmpeg_pid" >/dev/null 2>&1 || true
  fi
  if [[ -n "${fceux_pid:-}" ]]; then
    kill "$fceux_pid" >/dev/null 2>&1 || true
    wait "$fceux_pid" >/dev/null 2>&1 || true
  fi
  if [[ -n "${xvfb_pid:-}" ]]; then
    kill "$xvfb_pid" >/dev/null 2>&1 || true
    wait "$xvfb_pid" >/dev/null 2>&1 || true
  fi
  if [[ -n "${tmp_dir:-}" && -d "${tmp_dir:-}" ]]; then
    rm -rf "$tmp_dir"
  fi
}

ensure_tmp_dir() {
  if [[ -z "${tmp_dir:-}" ]]; then
    tmp_dir="$(mktemp -d)"
  fi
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

prepare_rom() {
  local source_path="$1"

  if [[ ! -f "$source_path" ]]; then
    echo "ROM not found: $source_path" >&2
    exit 1
  fi

  case "$source_path" in
    *.zip)
      require_bin unzip
      ensure_tmp_dir
      unzip -jo "$source_path" '*.nes' -d "$tmp_dir" >/dev/null
      rom_path="$(find "$tmp_dir" -maxdepth 1 -type f -name '*.nes' | head -n 1)"
      if [[ -z "$rom_path" ]]; then
        echo "No .nes file found inside $source_path" >&2
        exit 1
      fi
      ;;
    *)
      rom_path="$source_path"
      ;;
  esac
}

wait_for_display() {
  local attempt
  for attempt in $(seq 1 20); do
    if "$xdpyinfo_bin" -display "$display" >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.25
  done

  echo "Timed out waiting for X display $display" >&2
  exit 1
}

mode="local"
rom_path=""
emulator="auto"
display=":99"
xvfb_geometry="512x480x24"
xscale=2
yscale=2
framerate=60
filter="scale=128:120:flags=neighbor,crop=128:64:0:28"
send_url="udp://127.0.0.1:23000?pkt_size=1316"
listen_url="udp://@:23000?fifo_size=1000000&overrun_nonfatal=1"
streamfile=""
video_viewer_path="$(cd "$(dirname "$0")" && pwd)/video-viewer"
viewer_args=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    --rom)
      rom_path="$2"
      shift 2
      ;;
    --emulator)
      emulator="$2"
      shift 2
      ;;
    --receiver-only)
      mode="receiver"
      shift
      ;;
    --display)
      display="$2"
      shift 2
      ;;
    --xvfb-geometry)
      xvfb_geometry="$2"
      shift 2
      ;;
    --xscale)
      xscale="$2"
      shift 2
      ;;
    --yscale)
      yscale="$2"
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
    --send-url)
      send_url="$2"
      shift 2
      ;;
    --listen-url)
      listen_url="$2"
      shift 2
      ;;
    --streamfile)
      streamfile="$2"
      shift 2
      ;;
    --video-viewer)
      video_viewer_path="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      viewer_args=("$@")
      break
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

trap cleanup EXIT INT TERM HUP

if [[ ! -x "$video_viewer_path" ]]; then
  echo "video-viewer not found or not executable: $video_viewer_path" >&2
  exit 1
fi

if [[ -n "$streamfile" ]]; then
  viewer_args+=("-O${streamfile}")
fi

if [[ "$mode" == "local" ]]; then
  ffmpeg_bin="$(resolve_bin ffmpeg)"
  xvfb_bin="$(resolve_bin Xvfb)"
  xdpyinfo_bin="$(resolve_bin xdpyinfo)"
  ensure_tmp_dir
  xvfb_log="$tmp_dir/xvfb.log"
  emulator_log="$tmp_dir/emulator.log"
  ffmpeg_log="$tmp_dir/ffmpeg.log"

  case "$emulator" in
    auto)
      if command -v nestopia >/dev/null 2>&1 || [[ -x /usr/bin/nestopia ]]; then
        emulator="nestopia"
      else
        emulator="fceux"
      fi
      ;;
    nestopia|fceux)
      ;;
    *)
      echo "Unsupported emulator backend: $emulator" >&2
      exit 1
      ;;
  esac

  case "$emulator" in
    nestopia)
      emulator_bin="$(resolve_bin nestopia)"
      ;;
    fceux)
      emulator_bin="$(resolve_bin fceux)"
      ;;
  esac

  if [[ -z "$rom_path" ]]; then
    rom_path="$(find_default_rom || true)"
  fi

  if [[ -z "$rom_path" ]]; then
    echo "No ROM provided and no default ROM found at ~/mario.nes or ~/mario.zip" >&2
    exit 1
  fi

  prepare_rom "$rom_path"

  export DISPLAY="$display"
  "$xvfb_bin" "$display" -screen 0 "$xvfb_geometry" -ac -listen unix >"$xvfb_log" 2>&1 &
  xvfb_pid=$!
  wait_for_display

  case "$emulator" in
    nestopia)
      SDL_AUDIODRIVER=dummy DISPLAY="$display" "$emulator_bin" "$rom_path" >"$emulator_log" 2>&1 &
      ;;
    fceux)
      DISPLAY="$display" "$emulator_bin" --no-config 1 --sound 0 --noframe 1 --xscale "$xscale" --yscale "$yscale" "$rom_path" >"$emulator_log" 2>&1 &
      ;;
  esac
  fceux_pid=$!
  sleep 2

  "$ffmpeg_bin" -loglevel warning -nostdin -f x11grab -draw_mouse 0 -framerate "$framerate" -video_size "${xvfb_geometry%x*}" -i "${display}.0+0,0" -vf "$filter" -an -c:v mpeg1video -g 1 -bf 0 -q:v 2 -f mpegts "$send_url" >"$ffmpeg_log" 2>&1 &
  ffmpeg_pid=$!
fi

"$video_viewer_path" "${viewer_args[@]}" "$listen_url"