#!/usr/bin/env bash

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PROMPTS_DIR="${HOME}/.codex/prompts"
TARGET_PROMPT="${PROMPTS_DIR}/imagegen.md"
SOURCE_PROMPT="${REPO_ROOT}/codex-prompts/imagegen.md"
SCRIPT_PATH="${REPO_ROOT}/scripts/codex-imagegen.sh"

mkdir -p "$PROMPTS_DIR"

if [[ ! -f "$SOURCE_PROMPT" ]]; then
  printf 'Missing prompt template: %s\n' "$SOURCE_PROMPT" >&2
  exit 1
fi

if [[ ! -f "$SCRIPT_PATH" ]]; then
  printf 'Missing script: %s\n' "$SCRIPT_PATH" >&2
  exit 1
fi

ESCAPED_SCRIPT_PATH="$(printf '%s' "$SCRIPT_PATH" | sed 's/[&|]/\\&/g')"
sed "s|__CODEX_IMAGEGEN_SCRIPT__|$ESCAPED_SCRIPT_PATH|g" "$SOURCE_PROMPT" >"$TARGET_PROMPT"
chmod +x "$SCRIPT_PATH"

printf 'Installed slash command prompt to %s\n' "$TARGET_PROMPT"
printf 'Script path: %s\n' "$SCRIPT_PATH"
printf 'Try in Codex: /imagegen 一只赛博朋克风格的猫，霓虹背光，2k，16:9\n'
