#!/usr/bin/env bash
# #1065: the settings of the dobby-api://streaming/dub lane as the app's resource dub.conf (KEY=value lines), after the
# resources and before Xcode signs the app. The text comes from DOBBY_DUB_CONF (CI: a repo secret) or, when that is
# empty, from the git-ignored file linux/dub-apple.local.conf of the private sibling dobby checkout, which that repo's
# linux/make-dub-apple-conf.sh writes. Neither: no resource and the lane is off. Never prints a value.
set -euo pipefail
cd "${SRCROOT:-$(dirname "$0")/..}"

OUT="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/dub.conf"
LOCAL="$PWD/../dobby/linux/dub-apple.local.conf"
mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"   # an incremental build that lost its settings must not keep the old ones
if [ -n "${DOBBY_DUB_CONF:-}" ]; then
  printf '%s\n' "$DOBBY_DUB_CONF" > "$OUT"
  echo "copy-dub-conf: dub.conf written from DOBBY_DUB_CONF"
elif [ -f "$LOCAL" ]; then
  cat "$LOCAL" > "$OUT"
  echo "copy-dub-conf: dub.conf written from the local file"
else
  echo "copy-dub-conf: no settings (DOBBY_DUB_CONF or the local file); this build has no such lane"
fi
