#!/bin/zsh
# Lists the Swift files the project formats and lints: everything tracked except generated API clients and the
# copied-in SwiftSonic source, which keep the shape their generator or upstream gave them.
set -euo pipefail
cd "${0:A:h}/.."
git ls-files '*.swift' | grep -vE '^(Modules/(JellyfinAPI|AllstarrAPI)/Sources/Generated|Modules/SubsonicAPI)/'
