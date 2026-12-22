#!/bin/bash
set -eu
cd "$(dirname "$0")"
app="$PWD/MARU WorkBench.app"
c="$app/Contents"
mkdir -p "$c"/{Resources,MacOS}
mkdir -p "$c/Resources/prototypes"
cp prototypes/fleet.py "$c/Resources/prototypes/"
cp Info.plist "$c/"
cp ./{security-report,network-check,code_graph.py,graph_clients.py} "$c/Resources/"
cp token_{tools,runtime,servers,agents,docs}.py "$c/Resources/"
cp project_{overview,trees,tasks,check}.py integrity.py deliverables.py doc_{export,evidence}.py agent_hub.py lab_history.py "$c/Resources/"
cp assistants.py brain_inventory.py egov_checks.py internet_accounts.py account_counts.py "$c/Resources/"
cp ops_{config,transport,worker}.py "$c/Resources/"
cp environment_choices.py runtime_checks.py ops_evidence.py model_library.py model_backup.py adapter_library.py "$c/Resources/"
cp lab.py lab_{cases,inference,search,runner,repair}.py lab_evidence.ts "$c/Resources/"
rm -f "$c/Resources/AppIcon.icns"
cp AppIcon.icns "$c/Resources/MaruMoon.icns"
cp container_tools.py splash_auth.py ssh-connect.command ssh-tools.command ssh_manage.py authorized_edit.py local_ai.py ax_agents.py ax_control.py ax_knowledge.py ax_security.py ax_delivery.py maru repositories github-check github-login.command readiness workbench.py antivirus.py network.py office.py ops.py runtime.py studio.py portfolio.py baseline.py ax_fleet.py "$c/Resources/"
if [[ -n "${MARU_POLICY_DIR:-}" ]]; then
    cp "$MARU_POLICY_DIR/maru-install-v1.json" "$c/Resources/"
    cp "$MARU_POLICY_DIR/maru-runtimes-v1.json" "$c/Resources/"
    cp "$MARU_POLICY_DIR/maru-studio-v1.json" "$c/Resources/"
    cp "$MARU_POLICY_DIR/maru-standards-v1.json" "$c/Resources/"
    cp "$MARU_POLICY_DIR/maru-environments-v3.json" "$c/Resources/"
    cp "$MARU_POLICY_DIR/maru-operations-v1.json" "$c/Resources/"
    cp "$MARU_POLICY_DIR/maru-delivery-v1.json" "$c/Resources/"
else
    rm -f "$c/Resources/maru-install-v1.json"
    rm -f "$c/Resources/maru-runtimes-v1.json"
    rm -f "$c/Resources/maru-studio-v1.json"
    rm -f "$c/Resources/maru-standards-v1.json"
    rm -f "$c/Resources/maru-environments-v3.json"
    rm -f "$c/Resources/maru-operations-v1.json"
    rm -f "$c/Resources/maru-delivery-v1.json"
fi
rm -f "$c/Resources/maru-environments-v"{1,2}.json
mkdir -p "$c/Helpers"
rm -f "$c/Helpers/MaruLabApple"
clang -Os -target arm64-apple-macosx14.0 -framework JavaScriptCore LabRunner.c -o "$c/Helpers/MaruLabRunner"
codesign --force --options runtime --sign "${MARU_SIGN_IDENTITY:--}" "$c/Helpers/MaruLabRunner"
swiftc -D MARU_KEY_HELPER -Osize -parse-as-library -target arm64-apple-macosx14.0 -module-cache-path "${TMPDIR:-/tmp}/maru-cache" ModelKey.swift -o "$c/Helpers/MaruKeyStore"
codesign --force --options runtime --sign "${MARU_SIGN_IDENTITY:--}" "$c/Helpers/MaruKeyStore"
swiftc -Osize -parse-as-library -target arm64-apple-macosx14.0 -module-cache-path "${TMPDIR:-/tmp}/maru-cache" DocPDF.swift -o "$c/Helpers/MaruDocPDF"
codesign --force --options runtime --sign "${MARU_SIGN_IDENTITY:--}" "$c/Helpers/MaruDocPDF"
swiftc -Osize -parse-as-library -target arm64-apple-macosx14.0 -module-cache-path "${TMPDIR:-/tmp}/maru-cache" Maru.swift Repos.swift Workspace.swift Antivirus.swift SecurityDashboard.swift Network.swift Office.swift Operations.swift OperationsSheet.swift Runtime.swift Studio.swift ModelKey.swift Access.swift Portfolio.swift Baseline.swift EnvironmentScope.swift ModelLibrarySheet.swift Assistants.swift Project{Settings,Detail,Trees,Tasks,Checks,Docs}.swift Integrity.swift DocExport.swift AgentHub.swift -o "$c/MacOS/MaruWorkbench"
if [[ -n "${MARU_SIGN_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$MARU_SIGN_IDENTITY" "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
