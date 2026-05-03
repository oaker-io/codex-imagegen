#!/usr/bin/env bash

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
DEFAULT_SIZE="1:1"
DEFAULT_RESOLUTION="1k"
DEFAULT_POLL_INTERVAL=3
DEFAULT_MAX_POLLS=60
BASE_URL="${UPTHOS_RELAY_BASE_URL:-https://relay.upthos.com}"

usage() {
  cat <<'EOF'
Usage:
  codex-imagegen.sh --raw-args "一只猫，2k，16:9"
  codex-imagegen.sh --prompt "一只赛博朋克风格的猫" [--size 16:9] [--resolution 2k]

Options:
  --raw-args TEXT           Parse natural-language slash command input.
  --prompt TEXT             Explicit prompt text.
  --size VALUE              One of: 1:1, 16:9, 9:16, 3:2, 2:3, auto.
  --resolution VALUE        One of: 1k, 2k, 4k.
  --image-url URL           Reference image URL. Repeatable.
  --output FILE             Download the generated image to a local file.
  --poll-interval SECONDS   Poll interval in seconds. Default: 3.
  --max-polls COUNT         Max poll attempts. Default: 60.
  --dry-run                 Print parsed request data without calling the API.
  --json                    Emit a JSON object instead of markdown.
  --help                    Show this help text.

Environment:
  OPENAI_API_KEY            Preferred API key source.
  UPTHOS_RELAY_BASE_URL     Override relay base URL.

Fallback key source:
  ~/.codex/auth.json        Reads .OPENAI_API_KEY when env var is missing.
EOF
}

log() {
  printf '%s\n' "$*" >&2
}

die() {
  log "$*"
  exit 1
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Missing required command: $1"
}

resolve_api_key() {
  local key="${OPENAI_API_KEY:-}"
  if [[ -z "$key" && -f "$HOME/.codex/auth.json" ]]; then
    key="$(jq -r '.OPENAI_API_KEY // empty' "$HOME/.codex/auth.json")"
  fi
  [[ -n "$key" ]] || die '当前 Codex 的 bash 环境里没有 OPENAI_API_KEY。先在 shell 中导出它，再重新启动 Codex；可用 echo $OPENAI_API_KEY 自检。'
  printf '%s' "$key"
}

is_valid_size() {
  case "$1" in
    1:1|16:9|9:16|3:2|2:3|auto) return 0 ;;
    *) return 1 ;;
  esac
}

is_valid_resolution() {
  case "$1" in
    1k|2k|4k) return 0 ;;
    *) return 1 ;;
  esac
}

trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s' "$s"
}

normalize_commas() {
  printf '%s' "$1" | sed 's/，/,/g; s/、/,/g'
}

parse_raw_args() {
  local raw normalized fragment
  raw="$1"
  normalized="$(normalize_commas "$raw")"

  PARSED_RAW_PROMPT=""
  PARSED_RAW_SIZE=""
  PARSED_RAW_RESOLUTION=""

  IFS=',' read -r -a fragments <<<"$normalized"
  for fragment in "${fragments[@]}"; do
    fragment="$(trim "$fragment")"
    [[ -n "$fragment" ]] || continue

    if [[ -z "$PARSED_RAW_SIZE" ]] && is_valid_size "$fragment"; then
      PARSED_RAW_SIZE="$fragment"
      continue
    fi

    if [[ -z "$PARSED_RAW_RESOLUTION" ]] && is_valid_resolution "$fragment"; then
      PARSED_RAW_RESOLUTION="$fragment"
      continue
    fi

    if [[ -n "$PARSED_RAW_PROMPT" ]]; then
      PARSED_RAW_PROMPT="${PARSED_RAW_PROMPT}，${fragment}"
    else
      PARSED_RAW_PROMPT="$fragment"
    fi
  done
  PARSED_RAW_PROMPT="$(trim "$PARSED_RAW_PROMPT")"
}

http_error_message() {
  local http_code="$1"
  case "$http_code" in
    402) printf '%s' '图像生成余额不足，请前往 https://relay.upthos.com/dashboard 充值后再试。' ;;
    403) printf '%s' '当前 API Key 所在分组不支持图像 API，请换成 Codex Lite / Codex Pro / Codex Max 等 Codex 系列分组的 Key。' ;;
    429) printf '%s' '图像生成请求过于频繁，已触发限速，请稍后再试。' ;;
    *) return 1 ;;
  esac
}

extract_error_message() {
  local body="$1"
  local message
  message="$(printf '%s' "$body" | jq -r '.data.error.message // .error.message // .message // empty' 2>/dev/null || true)"
  if [[ -n "$message" ]]; then
    printf '%s' "$message"
  else
    printf '%s' "$body"
  fi
}

curl_json() {
  local method="$1"
  local url="$2"
  local api_key="$3"
  local payload="${4:-}"

  local body_file http_code curl_exit body
  body_file="$(mktemp)"
  curl_exit=0

  if [[ -n "$payload" ]]; then
    http_code="$(
      curl -sS -o "$body_file" -w '%{http_code}' \
        --connect-timeout 10 \
        --retry 2 \
        --retry-delay 1 \
        --retry-all-errors \
        -X "$method" "$url" \
        -H "Authorization: Bearer $api_key" \
        -H 'Content-Type: application/json' \
        -d "$payload"
    )" || curl_exit=$?
  else
    http_code="$(
      curl -sS -o "$body_file" -w '%{http_code}' \
        --connect-timeout 10 \
        --retry 2 \
        --retry-delay 1 \
        --retry-all-errors \
        -X "$method" "$url" \
        -H "Authorization: Bearer $api_key"
    )" || curl_exit=$?
  fi

  body="$(cat "$body_file")"
  rm -f "$body_file"

  if [[ "$curl_exit" -ne 0 ]]; then
    die "网络请求失败：curl 退出码 $curl_exit。"
  fi

  CURL_JSON_HTTP_CODE="$http_code"
  CURL_JSON_BODY="$body"
}

ensure_success_http() {
  local http_code="$1"
  local body="$2"
  local friendly

  if friendly="$(http_error_message "$http_code")"; then
    die "$friendly"
  fi

  if [[ "$http_code" =~ ^2[0-9][0-9]$ ]]; then
    return 0
  fi

  die "请求失败：HTTP $http_code，$(extract_error_message "$body")"
}

format_unix_time() {
  local ts="$1"
  if [[ -z "$ts" ]]; then
    printf '%s' '接口未返回'
    return 0
  fi

  if date -r "$ts" '+%Y-%m-%d %H:%M:%S %Z' >/dev/null 2>&1; then
    date -r "$ts" '+%Y-%m-%d %H:%M:%S %Z'
    return 0
  fi

  if date -d "@$ts" '+%Y-%m-%d %H:%M:%S %Z' >/dev/null 2>&1; then
    date -d "@$ts" '+%Y-%m-%d %H:%M:%S %Z'
    return 0
  fi

  printf '%s' "$ts"
}

download_output() {
  local image_url="$1"
  local output_path="$2"

  mkdir -p "$(dirname "$output_path")"
  curl -sS --fail --location "$image_url" -o "$output_path"
}

emit_markdown() {
  local image_url="$1"
  local resolution="$2"
  local elapsed="$3"
  local expires_human="$4"
  local output_path="$5"

  printf '![generated](%s)\n\n' "$image_url"
  printf '分辨率：%s | 用时：%s 秒 | 过期时间：%s\n' "$resolution" "$elapsed" "$expires_human"
  if [[ -n "$output_path" ]]; then
    printf '已保存到：%s\n' "$output_path"
  fi
}

emit_json() {
  local image_url="$1"
  local resolution="$2"
  local elapsed="$3"
  local expires_at="$4"
  local expires_human="$5"
  local output_path="$6"
  local prompt="$7"
  local size="$8"

  jq -n \
    --arg image_url "$image_url" \
    --arg resolution "$resolution" \
    --arg elapsed "$elapsed" \
    --arg expires_at "$expires_at" \
    --arg expires_human "$expires_human" \
    --arg output_path "$output_path" \
    --arg prompt "$prompt" \
    --arg size "$size" \
    '{
      image_url: $image_url,
      resolution: $resolution,
      elapsed_seconds: ($elapsed | tonumber),
      expires_at: (if $expires_at == "" then null else ($expires_at | tonumber) end),
      expires_human: $expires_human,
      output_path: (if $output_path == "" then null else $output_path end),
      prompt: $prompt,
      size: $size
    }'
}

emit_dry_run() {
  local prompt="$1"
  local size="$2"
  local resolution="$3"
  local output_path="$4"
  local image_urls_json="$5"

  jq -n \
    --arg prompt "$prompt" \
    --arg size "$size" \
    --arg resolution "$resolution" \
    --arg output_path "$output_path" \
    --argjson image_urls "$image_urls_json" \
    '{
      mode: "dry-run",
      prompt: $prompt,
      size: $size,
      resolution: $resolution,
      output_path: (if $output_path == "" then null else $output_path end),
      image_urls: $image_urls
    }'
}

main() {
  require_cmd curl
  require_cmd jq
  require_cmd sed
  require_cmd mktemp

  local api_key prompt="" raw_args="" size="$DEFAULT_SIZE" resolution="$DEFAULT_RESOLUTION"
  local output_path="" poll_interval="$DEFAULT_POLL_INTERVAL" max_polls="$DEFAULT_MAX_POLLS"
  local json_mode=0 dry_run=0
  local -a image_urls=()

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --raw-args)
        [[ $# -ge 2 ]] || die '--raw-args requires a value.'
        raw_args="$2"
        shift 2
        ;;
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
      --image-url)
        [[ $# -ge 2 ]] || die '--image-url requires a value.'
        image_urls+=("$2")
        shift 2
        ;;
      --output)
        [[ $# -ge 2 ]] || die '--output requires a value.'
        output_path="$2"
        shift 2
        ;;
      --poll-interval)
        [[ $# -ge 2 ]] || die '--poll-interval requires a value.'
        poll_interval="$2"
        shift 2
        ;;
      --max-polls)
        [[ $# -ge 2 ]] || die '--max-polls requires a value.'
        max_polls="$2"
        shift 2
        ;;
      --json)
        json_mode=1
        shift
        ;;
      --dry-run)
        dry_run=1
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

  if [[ -n "$raw_args" ]]; then
    local parsed_prompt parsed_size parsed_resolution
    parse_raw_args "$raw_args"
    parsed_prompt="${PARSED_RAW_PROMPT:-}"
    parsed_size="${PARSED_RAW_SIZE:-}"
    parsed_resolution="${PARSED_RAW_RESOLUTION:-}"

    if [[ -z "$prompt" ]]; then
      prompt="$parsed_prompt"
    fi
    if [[ "$size" == "$DEFAULT_SIZE" && -n "$parsed_size" ]]; then
      size="$parsed_size"
    fi
    if [[ "$resolution" == "$DEFAULT_RESOLUTION" && -n "$parsed_resolution" ]]; then
      resolution="$parsed_resolution"
    fi
  fi

  prompt="$(trim "$prompt")"
  [[ -n "$prompt" ]] || die '请提供图片描述，例如：--raw-args "一只赛博朋克风格的猫，2k，16:9"。'
  is_valid_size "$size" || die "不支持的 size：$size"
  is_valid_resolution "$resolution" || die "不支持的 resolution：$resolution"
  [[ "$poll_interval" =~ ^[0-9]+$ ]] || die '--poll-interval 必须是正整数。'
  [[ "$max_polls" =~ ^[0-9]+$ ]] || die '--max-polls 必须是正整数。'

  local image_urls_json='[]'
  if [[ "${#image_urls[@]}" -gt 0 ]]; then
    image_urls_json="$(printf '%s\n' "${image_urls[@]}" | jq -R . | jq -s .)"
  fi

  if [[ "$dry_run" -eq 1 ]]; then
    emit_dry_run "$prompt" "$size" "$resolution" "$output_path" "$image_urls_json"
    exit 0
  fi

  api_key="$(resolve_api_key)"

  local payload
  if [[ "${#image_urls[@]}" -gt 0 ]]; then
    payload="$(
      jq -n \
        --arg prompt "$prompt" \
        --arg size "$size" \
        --arg resolution "$resolution" \
        --argjson image_urls "$image_urls_json" \
        '{model:"gpt-image-2", prompt:$prompt, size:$size, resolution:$resolution, image_urls:$image_urls}'
    )"
  else
    payload="$(
      jq -n \
        --arg prompt "$prompt" \
        --arg size "$size" \
        --arg resolution "$resolution" \
        '{model:"gpt-image-2", prompt:$prompt, size:$size, resolution:$resolution}'
    )"
  fi

  local start_ts submit_http submit_body task_id poll_http poll_body
  local task_status image_url expires_at expires_human elapsed task_error
  start_ts="$(date +%s)"

  curl_json POST "$BASE_URL/v1/images/generations" "$api_key" "$payload"
  submit_http="$CURL_JSON_HTTP_CODE"
  submit_body="$CURL_JSON_BODY"
  ensure_success_http "$submit_http" "$submit_body"

  task_id="$(printf '%s' "$submit_body" | jq -r '.data[0].task_id // empty')"
  [[ -n "$task_id" ]] || die "提交成功，但响应里没有 data[0].task_id。原始响应：$submit_body"

  for ((i = 1; i <= max_polls; i++)); do
    curl_json GET "$BASE_URL/v1/tasks/$task_id" "$api_key"
    poll_http="$CURL_JSON_HTTP_CODE"
    poll_body="$CURL_JSON_BODY"
    ensure_success_http "$poll_http" "$poll_body"

    task_status="$(printf '%s' "$poll_body" | jq -r '.data.status // empty')"
    case "$task_status" in
      processing|submitted)
        sleep "$poll_interval"
        ;;
      completed)
        image_url="$(printf '%s' "$poll_body" | jq -r '.data.result.images[0].url[0] // empty')"
        expires_at="$(printf '%s' "$poll_body" | jq -r '.data.result.images[0].expires_at // empty')"
        [[ -n "$image_url" ]] || die "任务已完成，但响应里没有图片 URL。原始响应：$poll_body"
        elapsed="$(( $(date +%s) - start_ts ))"
        expires_human="$(format_unix_time "$expires_at")"

        if [[ -n "$output_path" ]]; then
          download_output "$image_url" "$output_path"
        fi

        if [[ "$json_mode" -eq 1 ]]; then
          emit_json "$image_url" "$resolution" "$elapsed" "$expires_at" "$expires_human" "$output_path" "$prompt" "$size"
        else
          emit_markdown "$image_url" "$resolution" "$elapsed" "$expires_human" "$output_path"
        fi
        exit 0
        ;;
      failed)
        task_error="$(printf '%s' "$poll_body" | jq -r '.data.error.message // empty')"
        [[ -n "$task_error" ]] || task_error='任务失败，但接口未返回详细错误。'
        die "$task_error"
        ;;
      *)
        die "未知任务状态：$task_status。原始响应：$poll_body"
        ;;
    esac
  done

  die "任务轮询超时，请稍后重试。task_id=$task_id"
}

main "$@"
