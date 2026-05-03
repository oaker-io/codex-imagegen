#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IMAGEGEN_SCRIPT="${SCRIPT_DIR}/codex-imagegen.sh"

usage() {
  cat <<'EOF'
Usage:
  benchmark-codex-imagegen.sh --prompt "一只赛博朋克风格的猫，霓虹背光"

Options:
  --prompt TEXT         Prompt to benchmark.
  --size VALUE          Default: 1:1.
  --resolution VALUE    Default: 1k.
  --json                Emit JSON instead of markdown summary.
  --help                Show this help text.

Notes:
  For a fair comparison, use ratios that both modes support.
EOF
}

die() {
  printf '%s\n' "$*" >&2
  exit 1
}

prompt=""
size="1:1"
resolution="1k"
json_mode=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --prompt)
      [[ $# -ge 2 ]] || die '--prompt requires a value.'
      prompt="$2"
      shift 2
      ;;
    --size)
      [[ $# -ge 2 ]] || die '--size requires a value.'
      size="$2"
      shift 2
      ;;
    --resolution)
      [[ $# -ge 2 ]] || die '--resolution requires a value.'
      resolution="$2"
      shift 2
      ;;
    --json)
      json_mode=1
      shift
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
done

[[ -n "$prompt" ]] || die '请提供 --prompt。'
[[ -x "$IMAGEGEN_SCRIPT" ]] || die "Missing executable script: $IMAGEGEN_SCRIPT"

timestamp="$(date '+%Y%m%d-%H%M%S')"
output_dir="$(pwd)/generated/benchmarks/${timestamp}"
mkdir -p "$output_dir"

async_json="$(
  bash "$IMAGEGEN_SCRIPT" \
    --mode async \
    --prompt "$prompt" \
    --size "$size" \
    --resolution "$resolution" \
    --output "${output_dir}/async.png" \
    --json
)"

responses_json="$(
  bash "$IMAGEGEN_SCRIPT" \
    --mode responses \
    --prompt "$prompt" \
    --size "$size" \
    --resolution "$resolution" \
    --output "${output_dir}/responses.png" \
    --json
)"

summary_json="$(
  jq -n \
    --arg prompt "$prompt" \
    --arg size "$size" \
    --arg resolution "$resolution" \
    --argjson async "$async_json" \
    --argjson responses "$responses_json" \
    '{
      prompt: $prompt,
      size: $size,
      resolution: $resolution,
      async: $async,
      responses: $responses,
      delta_seconds: ($async.elapsed_seconds - $responses.elapsed_seconds)
    }'
)"

if [[ "$json_mode" -eq 1 ]]; then
  printf '%s\n' "$summary_json"
  exit 0
fi

async_time="$(printf '%s' "$summary_json" | jq -r '.async.elapsed_seconds')"
responses_time="$(printf '%s' "$summary_json" | jq -r '.responses.elapsed_seconds')"
delta="$(printf '%s' "$summary_json" | jq -r '.delta_seconds')"
async_path="$(printf '%s' "$summary_json" | jq -r '.async.output_path')"
responses_path="$(printf '%s' "$summary_json" | jq -r '.responses.output_path')"

printf 'Benchmark complete\n\n'
printf 'Prompt: %s\n' "$prompt"
printf 'Size: %s | Resolution: %s\n' "$size" "$resolution"
printf 'async: %s 秒 | %s\n' "$async_time" "$async_path"
printf 'responses: %s 秒 | %s\n' "$responses_time" "$responses_path"
printf 'delta(async-responses): %s 秒\n' "$delta"
