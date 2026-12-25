#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

require() {
    if ! grep -Fq "$2" "$1"; then
        echo "::error::Composer retention check failed: $1 must retain $2"
        exit 1
    fi
}
require Tinycast/Features/QuickActions/UI/QuickActionCoordinator.swift 'history.loadOnFirstUse()'
require Tinycast/App/AppCore.swift 'quickActionCoordinator'
require Tinycast/Features/QuickActions/UI/QuickActionCoordinator.swift 'composerModel'
require Tinycast/Features/QuickActions/Service/RewriteHistoryStore.swift 'AES.GCM.open'
require Tinycast/Features/QuickActions/Service/RewriteHistoryKey.swift 'KeychainSecretStore'
require Tinycast/Features/Updates/Model/ReleaseFeed.swift 'fallbackRepository = "tehss1/tinycast"'
project=Tinycast.xcodeproj/project.pbxproj
require "$project" 'TINYCAST_UPDATE_REPOSITORY = tehss1/tinycast;'
# Each configuration sets its own feed, so one that slipped back upstream must fail too.
if grep -F 'TINYCAST_UPDATE_REPOSITORY = ' "$project" | grep -Fvq '= tehss1/tinycast;'; then
    echo "::error::Composer retention check failed: $project points a configuration at another update feed"
    exit 1
fi

if [ -n "${1:-}" ]; then
    deleted="$(git diff --name-only --diff-filter=D "$1" HEAD -- Tinycast/Features/QuickActions)"
    if [ -n "$deleted" ]; then
        echo "::error::An upstream merge removed Composer files; review it manually: $deleted"
        exit 1
    fi
fi
echo "Composer source, ownership, encryption and fork feed retained."
