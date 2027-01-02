#!/usr/bin/env bash
# #1250: writes Generated/TvLane.swift, the built-in live channels and how their pages are read, from the private sibling
# dobby checkout (Sources/DobbyServer/Tv). Never committed here: this repo is public. As scripts/copy-dub-source.sh: a
# pre-build phase, a WARNING and a stand-in without channels when there is no such checkout. DUB_SOURCE_DIR points at another
# checkout's Sources/DobbyServer, for both.
set -euo pipefail
cd "${SRCROOT:-$(dirname "$0")/..}"

DUB_SOURCE_DIR="${DUB_SOURCE_DIR:-$PWD/../dobby/Sources/DobbyServer}"
IN="$DUB_SOURCE_DIR/Tv/TvLane.swift"
OUT="$PWD/Generated/TvLane.swift"

mkdir -p "$PWD/Generated"
trap 'rm -f "$OUT.part"' EXIT
if [ -f "$IN" ]; then
  cat "$IN" > "$OUT.part"
else
  echo "warning: copy-tv-source: no TvLane.swift at $DUB_SOURCE_DIR/Tv (set DUB_SOURCE_DIR); this build ships without live channels." >&2
  cat > "$OUT.part" <<'SWIFT'
import Foundation

/// Stand-in: this build has no dobby checkout beside it (scripts/copy-tv-source.sh).
enum TvLane {
    struct Channel: Sendable, Equatable {
        let id: String
        let title: String
        let page: URL
        let printed: Bool
        var guides: @Sendable (Date) -> [URL] = { _ in [] }
        static func == (a: Channel, b: Channel) -> Bool { a.id == b.id }
    }
    struct Show: Sendable, Equatable { let title: String; let from: Date; var to: Date? }
    static let channels: [Channel] = []
    static let adverts: [String] = []
    static func title(_ c: Channel, language: String?) -> String { c.title }
    static func shows(_ c: Channel, _ text: String, at wall: Date) -> [Show]? { nil }
    static func clock(_ date: Date) -> String { "" }
}
SWIFT
fi
# Written only when it changed, or every build would compile it again.
cmp -s "$OUT.part" "$OUT" || mv "$OUT.part" "$OUT"
echo "copy-tv-source: Generated/TvLane.swift is current"
