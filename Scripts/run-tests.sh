#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

if [ "${1:-}" = release-pipeline-test ]; then
    exec ./Tests/release-pipeline-test.sh
fi

if [ "$#" -eq 0 ]; then
    test_options=()
    IFS=" " read -r -a skipped <<< "${TINYCAST_TEST_SKIP:-}"
    for suite in ${skipped[@]+"${skipped[@]}"}; do
        test_options+=("-skip-testing:TinycastTests/$suite")
    done
    xcodebuild test -project Tinycast.xcodeproj -scheme Tinycast -configuration Debug \
        -destination "platform=macOS,arch=$(uname -m)" \
        -derivedDataPath "${TINYCAST_TEST_DERIVED_DATA:-build/DerivedData}" \
        CODE_SIGNING_ALLOWED=NO -quiet ${test_options[@]+"${test_options[@]}"}
fi

scratch="$(mktemp -d "${TMPDIR:-/tmp}/tinycast-tests.XXXXXXXX")"
trap 'rm -rf "$scratch"' EXIT
selected="${1:-}"
ran=0
run() {
    local name="$1"
    shift
    if [ -n "$selected" ] && [ "$selected" != "$name" ]; then return 0; fi
    ran=1
    case " ${TINYCAST_TEST_SKIP:-} " in *" $name "*) return 0;; esac
    printf '\n%s\n' "$name"
    swiftc -swift-version 6 -target "$(uname -m)-apple-macos26.0" "$@" "Tests/$name.swift" -o "$scratch/$name"
    "$scratch/$name" &
    local pid=$! ticks=0 timeout="${TINYCAST_TEST_TIMEOUT:-300}"
    while kill -0 "$pid" 2>/dev/null; do
        if [ "$ticks" -ge $((timeout * 5)) ]; then
            pkill -KILL -P "$pid" 2>/dev/null || true
            kill -KILL "$pid" 2>/dev/null || true
            wait "$pid" 2>/dev/null || true
            printf '%s timed out after %ss\n' "$name" "$timeout" >&2
            return 1
        fi
        ticks=$((ticks + 1))
        sleep 0.2
    done
    wait "$pid"
}

run update-coordinator-test Tinycast/Features/Updates/Model/*.swift \
                           Tinycast/Features/Updates/Service/UpdateCheckStore.swift \
                           Tinycast/Features/Updates/Service/UpdateInstaller.swift \
                           Tinycast/Features/Updates/Service/UpdateDownloader.swift \
                           Tinycast/Features/Updates/Service/UpdateFailure.swift \
                           Tinycast/Features/Updates/Service/BundleSignature.swift \
                           Tinycast/Features/Updates/Service/UpdateSignature.swift \
                           Tinycast/Features/Updates/Service/Quarantine.swift \
                           Tinycast/Features/Updates/Service/ToolRunner.swift \
                           Tinycast/Features/Updates/UI/UpdateCoordinator.swift \
                           Tinycast/Features/Updates/UI/UpdateWorkWindow.swift \
                           Tinycast/Platform/Files/AppPaths.swift \
                           Tinycast/Platform/Localization/AppDisplayName.swift \
                           Tests/update-coordinator-stubs.swift

run rewrite-history-key-test Tinycast/Platform/KeychainSecretStore.swift \
                             Tinycast/Features/QuickActions/Service/RewriteHistoryKey.swift

run update-installer-test  Tinycast/Features/Updates/Model/*.swift \
                           Tinycast/Features/Updates/Service/UpdateInstaller.swift \
                           Tinycast/Features/Updates/Service/UpdateDownloader.swift \
                           Tinycast/Features/Updates/Service/UpdateFailure.swift \
                           Tinycast/Features/Updates/Service/BundleSignature.swift \
                           Tinycast/Features/Updates/Service/UpdateSignature.swift \
                           Tinycast/Features/Updates/Service/Quarantine.swift \
                           Tinycast/Features/Updates/Service/ToolRunner.swift

run composer-screenshot-test Tinycast/DesignSystem/Interaction/Motion.swift \
                           Tinycast/DesignSystem/Interaction/AnimatedPanel.swift \
                           Tinycast/Features/Settings/AppSettingsKey.swift \
                           Tinycast/Features/AI/Providers/Model/AIConnection.swift \
                           Tinycast/Features/AI/Providers/Model/AppleIntelligence.swift \
                           Tinycast/Features/AI/Providers/Model/ChatGPTSubscription.swift \
                           Tinycast/Features/AI/Providers/Installed/Model/InstalledAI.swift \
                           Tinycast/Features/AI/Providers/Model/AIRequest.swift \
                           Tinycast/Features/AI/Tools/Model/AITool.swift \
                           Tinycast/Platform/JSONValue.swift \
                           Tinycast/Features/AI/Providers/Service/AIProvider.swift \
                           Tinycast/Features/QuickActions/Model/*.swift \
                           Tinycast/Features/QuickActions/Service/QuickActionRunner.swift \
                           Tinycast/Features/Updates/Model/UpdateWindowKind.swift \
                           Tinycast/Features/Updates/UI/UpdateWorkWindow.swift \
                           Tinycast/Features/QuickActions/UI/QuickActionPanel.swift \
                           Tinycast/Platform/Localization/LocalizedResource.swift \
                           Tinycast/Platform/Input/PasteboardFiles.swift

run composer-test          Tinycast/Platform/JSONValue.swift \
                           Tinycast/Features/AI/Tools/Model/AITool.swift \
                           Tinycast/Features/AI/Providers/Model/AIRequest.swift \
                           Tinycast/Features/QuickActions/Model/BuiltInQuickAction.swift \
                           Tinycast/Features/QuickActions/Model/QuickAction.swift \
                           Tinycast/Features/QuickActions/Model/CustomQuickAction.swift \
                           Tinycast/Features/QuickActions/Model/ComposerAudience.swift \
                           Tinycast/Features/QuickActions/Model/EmailAddressPattern.swift \
                           Tinycast/Features/QuickActions/Model/TextFingerprint.swift \
                           Tinycast/Features/QuickActions/Model/QuickActionContext.swift \
                           Tinycast/Features/QuickActions/Model/ComposerDraftAnchor.swift \
                           Tinycast/Features/QuickActions/Model/ComposerPanelPlacement.swift \
                           Tinycast/Features/QuickActions/Model/QuickActionPrompt.swift \
                           Tinycast/Features/QuickActions/Model/RewriteConversationMessage.swift \
                           Tinycast/Features/QuickActions/Model/RewriteHistoryRecord.swift \
                           Tinycast/Features/QuickActions/Service/RewriteHistoryStore.swift \
                           Tinycast/Platform/NotificationToken.swift \
                           Tinycast/Features/QuickActions/Model/TextDiffEngine.swift \
                           Tinycast/Features/QuickActions/UI/QuickActionPanelState.swift \
                           Tinycast/Platform/Localization/LocalizedResource.swift

if [ "$ran" -eq 0 ]; then
    printf 'Unknown standalone test %s\n' "$selected" >&2
    exit 2
fi
