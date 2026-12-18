#!/bin/zsh
# Runs the same checks as CI: formatting (swift-format) and lint (SwiftLint, settings in .swiftlint.yml). Findings
# recorded in .swiftlint-baseline.json, which predate the linter, are reported only when new ones are added.
set -euo pipefail
cd "${0:A:h}/.."
scripts/swift-sources.sh | xargs swift format lint --strict --parallel
mise exec -- swiftlint lint --strict --quiet --baseline .swiftlint-baseline.json
