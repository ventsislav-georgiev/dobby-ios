#!/usr/bin/env bash
# #1065: writes Generated/DubAnswers.swift, the lookup behind dobby-api://streaming/dub (Dobby/Web/OnDeviceLane.swift), from
# the private sibling dobby checkout, whose server compiles the same files. Never committed here: this repo is public.
# A pre-build phase; project.yml lists the one fixed file name, so nothing has to run before xcodegen.
#
# No dobby checkout beside this one (or one from before these files): a WARNING and a stand-in that is never on, the same
# degrade-don't-fail rule as scripts/copy-app-shell.sh. DUB_SOURCE_DIR points at another checkout's Sources/DobbyServer.
set -euo pipefail
cd "${SRCROOT:-$(dirname "$0")/..}"

DUB_SOURCE_DIR="${DUB_SOURCE_DIR:-$PWD/../dobby/Sources/DobbyServer}"
FILES=(HTTPHop.swift DubLane.swift DubFilms.swift DubAnswers.swift)
OUT="$PWD/Generated/DubAnswers.swift"

mkdir -p "$PWD/Generated"
trap 'rm -f "$OUT.part"' EXIT
missing=""
for f in "${FILES[@]}"; do [ -f "$DUB_SOURCE_DIR/$f" ] || missing="$missing $f"; done
if [ -z "$missing" ]; then
  for f in "${FILES[@]}"; do cat "$DUB_SOURCE_DIR/$f"; echo; done > "$OUT.part"
else
  echo "warning: copy-dub-source: no$missing at $DUB_SOURCE_DIR (set DUB_SOURCE_DIR); this build ships without that lane." >&2
  cat > "$OUT.part" <<'SWIFT'
import Foundation

/// Stand-in: this build has no dobby checkout beside it (scripts/copy-dub-source.sh).
struct DubAnswers: Sendable {
    var hasPlayers: Bool { false }
    init?(conf: URL, copy: URL) { nil }
    func answer(_ path: String, _ query: (_ name: String) -> String?) async -> (status: Int, body: String) { (404, "{}") }
}
SWIFT
fi
# Written only when it changed, or every build would compile it again.
cmp -s "$OUT.part" "$OUT" || mv "$OUT.part" "$OUT"
echo "copy-dub-source: Generated/DubAnswers.swift is current"
