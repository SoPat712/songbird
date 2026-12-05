#!/usr/bin/env bash
# Regenerates the Swift clients from the specs in APIs/.
# Usage: scripts/generate-api-clients.sh [jellyfin|allstarr|all]   (default: all)
# Generated sources are committed, so normal builds never run the generator.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
tool_pkg="$root/Tools/OpenAPIGen"
build_dir="${SONGBIRD_TOOLS_BUILD:-$HOME/.local/share/songbird/tools-build}"
which="${1:-all}"

generate() {
  local spec_dir="$1" out_dir="$2" name
  name="$(basename "$spec_dir")"
  mkdir -p "$build_dir/specs"
  python3 "$root/scripts/sanitize-openapi.py" "$spec_dir/openapi.json" "$build_dir/specs/$name.json"
  rm -rf "$out_dir"
  mkdir -p "$out_dir"
  swift run --package-path "$tool_pkg" --scratch-path "$build_dir" -j "${SONGBIRD_JOBS:-1}" \
    swift-openapi-generator generate \
    --config "$spec_dir/openapi-generator-config.yaml" \
    --output-directory "$out_dir" \
    "$build_dir/specs/$name.json"
}

if [[ "$which" == "jellyfin" || "$which" == "all" ]]; then
  generate "$root/APIs/jellyfin" "$root/Modules/JellyfinAPI/Sources/Generated"
fi
if [[ "$which" == "allstarr" || "$which" == "all" ]]; then
  generate "$root/APIs/allstarr" "$root/Modules/AllstarrAPI/Sources/Generated"
fi
