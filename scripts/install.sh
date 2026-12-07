#!/bin/bash

set -euo pipefail

script_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repository_directory="$(dirname "$script_directory")"
legacy_derived_data="$repository_directory/DerivedData-Install"
derived_data_directory="$(mktemp -d "${TMPDIR:-/tmp}/ai-usage-install.XXXXXX")"
install_directory="${AI_USAGE_INSTALL_DIR:-/Applications}"
built_application="$derived_data_directory/Build/Products/Release/AI Usage.app"
installed_application="$install_directory/AI Usage.app"
legacy_user_application="${HOME}/Applications/AI Usage.app"

cleanup() {
    rm -rf "$derived_data_directory"
}
trap cleanup EXIT

if ! command -v xcodebuild >/dev/null 2>&1; then
    printf 'AI Usage requires Xcode 27 or newer.\n' >&2
    exit 1
fi

printf 'Building AI Usage…\n'
xcodebuild \
    -quiet \
    -project "$repository_directory/AIUsage.xcodeproj" \
    -scheme AIUsage \
    -configuration Release \
    -destination 'platform=macOS' \
    -derivedDataPath "$derived_data_directory" \
    ENABLE_HARDENED_RUNTIME=NO \
    build

if pgrep -x "AI Usage" >/dev/null 2>&1; then
    printf 'Stopping running AI Usage…\n'
    killall "AI Usage" 2>/dev/null || true
    for _ in {1..20}; do
        if ! pgrep -x "AI Usage" >/dev/null 2>&1; then
            break
        fi
        sleep 0.1
    done
fi

rm -rf "$legacy_derived_data"
if [[ "$installed_application" != "$legacy_user_application" && -d "$legacy_user_application" ]]; then
    rm -rf "$legacy_user_application"
fi

mkdir -p "$install_directory"
rm -rf "$installed_application"
/usr/bin/ditto "$built_application" "$installed_application"

if [[ "${AI_USAGE_SKIP_OPEN:-0}" != "1" ]]; then
    open "$installed_application"
fi

printf 'Installed AI Usage at %s\n' "$installed_application"
