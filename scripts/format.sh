#!/bin/zsh
# Formats the project's Swift files in place with swift-format (settings in .swift-format).
set -euo pipefail
cd "${0:A:h}/.."
scripts/swift-sources.sh | xargs swift format format --in-place --parallel
