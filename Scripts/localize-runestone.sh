#!/bin/bash
set -euo pipefail

framework="$TARGET_BUILD_DIR/$FRAMEWORKS_FOLDER_PATH/Runestone.framework"
changed=false
for source in "$SRCROOT"/Packaging/Runestone/*.lproj/Localizable.strings; do
    locale_dir="$(basename "$(dirname "$source")")"
    destination="$framework/$locale_dir/Localizable.strings"
    if ! cmp -s "$source" "$destination"; then
        plutil -lint -s "$source"
        mkdir -p "$framework/$locale_dir"
        install -m 644 "$source" "$destination"
        changed=true
    fi
done

if [[ "$changed" == true && "${CODE_SIGNING_ALLOWED:-NO}" == YES ]]; then
    /usr/bin/codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" --timestamp=none "$framework"
fi
