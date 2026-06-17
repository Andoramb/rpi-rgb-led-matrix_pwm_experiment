#!/usr/bin/env bash

set -euo pipefail

usage() {
  cat <<'EOF'
Usage:
  ./nes-remote-send.sh [options]

Capture or generate frames on the sender machine, scale/crop them to 128x64,
and stream them over UDP to a Pi running nes-to-matrix.sh in receiver-only mode.

Options:
  --pi-host HOST          Destination Pi hostname or IP. Required unless
                          --send-url is given.
  --port PORT            Destination UDP port. Default: 23000
  --send-url URL         Full ffmpeg output URL. Overrides --pi-host/--port.

Input selection:
  --x11-display DISP     X11 display to capture, e.g. :0.0
  --geometry WxH+X,Y     Capture rectangle for x11grab. Required with
                         --x11-display.
  --input FILE           Read frames from a local video file instead.
  --testsrc              Generate a synthetic test pattern instead of capture.
  --testsrc-size WxH     Size for --testsrc. Default: 256x240

Transform:
  --framerate N          Output framerate. Default: 60
  --filter FILTER        ffmpeg filter chain.
                         Default: scale=128:120:flags=neighbor,crop=128:64:0:28

Examples:
  ./nes-remote-send.sh --pi-host 192.168.1.211 --x11-display :0.0 --geometry 512x480+0,0
  ./nes-remote-send.sh --pi-host 192.168.1.211 --input mario.mp4
  ./nes-remote-send.sh --pi-host 192.168.1.211 --testsrc
EOF
}

require_bin() {
  local binary="$1"
  if ! command -v "$binary" >/dev/null 2>&1; then
    echo "Missing required binary: $binary" >&2
    exit 1
  fi
}

pi_host=""
port=23000
send_url=""
x11_display=""
geometry=""
input_file=""
use_testsrc=0
testsrc_size="256x240"
framerate=60
filter="scale=128:120:flags=neighbor,crop=128:64:0:28"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --pi-host)
      pi_host="$2"
      shift 2
      ;;
    --port)
      port="$2"
      shift 2
      ;;
    --send-url)
      send_url="$2"
      shift 2
      ;;
    --x11-display)
      x11_display="$2"
      shift 2
      ;;
    --geometry)
      geometry="$2"
      shift 2
      ;;
    --input)
      input_file="$2"
      shift 2
      ;;
    --testsrc)
      use_testsrc=1
      shift
      ;;
    --testsrc-size)
      testsrc_size="$2"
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
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

require_bin ffmpeg

if [[ -z "$send_url" ]]; then
  if [[ -z "$pi_host" ]]; then
    echo "Either --pi-host or --send-url is required" >&2
    exit 1
  fi
  send_url="udp://${pi_host}:${port}?pkt_size=1316"
fi

selected_inputs=0
[[ -n "$x11_display" ]] && selected_inputs=$((selected_inputs + 1))
[[ -n "$input_file" ]] && selected_inputs=$((selected_inputs + 1))
[[ "$use_testsrc" -eq 1 ]] && selected_inputs=$((selected_inputs + 1))

if [[ "$selected_inputs" -ne 1 ]]; then
  echo "Choose exactly one input mode: --x11-display, --input, or --testsrc" >&2
  exit 1
fi

ffmpeg_args=(-loglevel warning -nostdin)

if [[ -n "$x11_display" ]]; then
  if [[ -z "$geometry" ]]; then
    echo "--geometry is required with --x11-display" >&2
    exit 1
  fi
  ffmpeg_args+=(-f x11grab -draw_mouse 0 -framerate "$framerate" -video_size "${geometry%%+*}" -i "${x11_display}+${geometry#*+}")
elif [[ -n "$input_file" ]]; then
  if [[ ! -f "$input_file" ]]; then
    echo "Input file not found: $input_file" >&2
    exit 1
  fi
  ffmpeg_args+=(-re -i "$input_file")
else
  ffmpeg_args+=(-re -f lavfi -i "testsrc=size=${testsrc_size}:rate=${framerate}")
fi

ffmpeg_args+=(-vf "$filter" -an -c:v mpeg1video -g 1 -bf 0 -q:v 2 -f mpegts "$send_url")

exec ffmpeg "${ffmpeg_args[@]}"