#!/bin/bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CI_WORKFLOW="$REPO_ROOT/.github/workflows/build.yml"
CANDIDATE_WORKFLOW="$REPO_ROOT/.github/workflows/release-candidate.yml"
PUBLISH_WORKFLOW="$REPO_ROOT/.github/workflows/publish-release.yml"
SPARKLE_PAGES_WORKFLOW="$REPO_ROOT/.github/workflows/sparkle-pages.yml"
RELEASE_SCRIPT="$REPO_ROOT/scripts/release.sh"
DMG_SETTINGS="$REPO_ROOT/scripts/dmg-settings.py"
DMG_BACKGROUND="$REPO_ROOT/assets/dmg/background.png"
DMG_BACKGROUND_RETINA="$REPO_ROOT/assets/dmg/background@2x.png"

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

PACKAGE_LOCK="$REPO_ROOT/IconChanger.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
[[ -f "$PACKAGE_LOCK" ]] || fail "release dependency versions must be locked"
if git -C "$REPO_ROOT" check-ignore -q "$PACKAGE_LOCK"; then
    fail "the release dependency lock must not be ignored"
fi
python3 - "$PACKAGE_LOCK" <<'PY'
import json
import sys

with open(sys.argv[1], encoding="utf-8") as handle:
    lock = json.load(handle)
pins = {pin["identity"]: pin["state"] for pin in lock["pins"]}
assert pins["sqlite.swift"]["version"] == "0.15.3", "SQLite must retain the tested macOS-compatible version"
assert all(len(pin["revision"]) == 40 for pin in pins.values()), "dependencies must pin exact commits"
PY
for workflow in "$CI_WORKFLOW" "$CANDIDATE_WORKFLOW"; do
    /usr/bin/grep -Fq -- '-onlyUsePackageVersionsFromResolvedFile' "$workflow" ||
        fail "CI and release builds must enforce the dependency lock"
done

[[ -f "$CANDIDATE_WORKFLOW" ]] || fail "release candidate workflow is missing"
[[ -f "$PUBLISH_WORKFLOW" ]] || fail "manual publish workflow is missing"
[[ -f "$SPARKLE_PAGES_WORKFLOW" ]] ||
    fail "public Sparkle feed deployment workflow is missing"
[[ -f "$DMG_SETTINGS" ]] || fail "deterministic DMG settings are missing"
[[ -f "$DMG_BACKGROUND" ]] || fail "DMG background asset is missing"
[[ -f "$DMG_BACKGROUND_RETINA" ]] || fail "Retina DMG background asset is missing"

if /usr/bin/grep -Fq "tags:" "$CI_WORKFLOW" ||
   /usr/bin/grep -Fq "action-gh-release" "$CI_WORKFLOW"; then
    fail "ordinary CI must not publish releases from a pushed tag"
fi
python3 - "$REPO_ROOT" <<'PY'
import sys
from pathlib import Path

root = Path(sys.argv[1])
workflows = root / ".github/workflows"
ci = (workflows / "build.yml").read_text()
candidate = (workflows / "release-candidate.yml").read_text()
publish = (workflows / "publish-release.yml").read_text()
sign = (root / "scripts/sign-release.sh").read_text()
validate = (root / "scripts/validate-release-artifact.sh").read_text()

assert "bash tests/signing-selection.sh" in ci, "ordinary CI must exercise disposable signing"
assert "secrets." not in ci, "ordinary CI must never need signing credentials"
assert "workflow_dispatch:" in candidate and "environment: release-signing" in candidate
assert '.path == ".github/workflows/release-candidate.yml"' in publish
assert '.conclusion == "success"' in publish
assert "signing_mode:" not in candidate and "CERTIFICATE_P12" not in candidate
assert "git merge-base --is-ancestor HEAD" in candidate
for workflow in (candidate, publish):
    assert "github.ref == 'refs/heads/main'" in workflow
    assert "scripts/validate-release-artifact.sh" in workflow
    assert "certificate_sha256" in workflow and "scripts/release-certificate.sha256" in workflow
for key in ("ICONCHANGER_SIGNING_P12", "ICONCHANGER_SIGNING_PASSWORD"):
    assert candidate.count("secrets." + key) == 2, "only the app and DMG signing steps require the key"
    assert key not in publish, "promotion must reuse the signed artifact"
steps = ["Build candidate app", 'scripts/sign-release.sh "$APP_PATH"',
         "validate-launchable-executable.sh", "scripts/create-dmg.sh",
         'scripts/sign-release.sh "$DMG_PATH"', "scripts/validate-release-artifact.sh",
         "sign_update", "actions/upload-artifact@"]
positions = [candidate.index(step) for step in steps]
assert positions == sorted(positions), "sign before validation and before Sparkle"
assert "select-signing-identity.py" in sign and "-checkend 0" in sign
assert "--options runtime" in sign and "--entitlements" in sign
assert "--sign -" not in sign and "--sign -" not in candidate, "no ad-hoc fallback"
for target in ("DMG_PATH", "APP_PATH"):
    assert 'verify-release-signature.sh" "$' + target + '"' in validate
PY

if /usr/bin/grep -Fq "hide_extensions" "$DMG_SETTINGS"; then
    fail "DMG layout must not add FinderInfo metadata to the signed app"
fi

if /usr/bin/grep -Eq \
    'notarytool|stapler|APPLE_ID|APPLE_TEAM_ID|Developer ID|spctl' \
    "$CANDIDATE_WORKFLOW"; then
    fail "candidate workflow must not require a paid Apple developer account"
fi

/usr/bin/grep -Fq "workflow_dispatch:" "$PUBLISH_WORKFLOW" ||
    fail "publishing must require a manual dispatch"
/usr/bin/grep -Fq "actions: write" "$PUBLISH_WORKFLOW" ||
    fail "publishing must be allowed to dispatch the docs workflow"
/usr/bin/grep -Fq "workflow run sparkle-pages.yml" "$PUBLISH_WORKFLOW" ||
    fail "publishing must dispatch the public Sparkle feed deployment"
if /usr/bin/grep -Fq "pages/builds" "$PUBLISH_WORKFLOW"; then
    fail "workflow-based Pages sites must not use the legacy Pages build API"
fi
/usr/bin/grep -Fq "candidate_run_id" "$PUBLISH_WORKFLOW" ||
    fail "publishing must promote a specific tested candidate"
/usr/bin/grep -Fq "I_APPROVE_RELEASE" "$PUBLISH_WORKFLOW" ||
    fail "publishing must require explicit confirmation"
/usr/bin/grep -Fq "actions/download-artifact@" "$PUBLISH_WORKFLOW" ||
    fail "publishing must download the exact candidate artifact"
/usr/bin/grep -Fq "jq -er '.prerelease | tostring'" "$PUBLISH_WORKFLOW" ||
    fail "publishing must accept a stable candidate with prerelease=false"
/usr/bin/grep -Fq "gh auth setup-git" "$PUBLISH_WORKFLOW" ||
    fail "Homebrew publishing must configure Git authentication"
/usr/bin/grep -Fq "releases/download/\${TAG}/IconChanger.dmg" "$PUBLISH_WORKFLOW" ||
    fail "appcast validation must check the published download URL"

/usr/bin/grep -Fq "workflow_dispatch:" "$SPARKLE_PAGES_WORKFLOW" ||
    fail "the public Sparkle feed deployment must support explicit dispatch"
/usr/bin/grep -Fq "pages: write" "$SPARKLE_PAGES_WORKFLOW" ||
    fail "the Sparkle Pages deployment needs Pages write permission"
/usr/bin/grep -Fq "id-token: write" "$SPARKLE_PAGES_WORKFLOW" ||
    fail "the Sparkle Pages deployment needs OIDC permission"
/usr/bin/grep -Fq "actions/upload-pages-artifact@" "$SPARKLE_PAGES_WORKFLOW" ||
    fail "the Sparkle Pages deployment must upload a Pages artifact"
/usr/bin/grep -Fq "actions/deploy-pages@" "$SPARKLE_PAGES_WORKFLOW" ||
    fail "the Sparkle Pages deployment must deploy the Pages artifact"

if /usr/bin/grep -Eq 'git (tag|push)|gh release create' "$RELEASE_SCRIPT"; then
    fail "local candidate preparation must not tag, push, or publish"
fi

dimensions="$(sips -g pixelWidth -g pixelHeight "$DMG_BACKGROUND" 2>/dev/null)"
[[ "$dimensions" == *"pixelWidth: 660"* &&
   "$dimensions" == *"pixelHeight: 420"* ]] ||
    fail "DMG background must be 660x420"

retina_dimensions="$(
    sips -g pixelWidth -g pixelHeight "$DMG_BACKGROUND_RETINA" 2>/dev/null
)"
[[ "$retina_dimensions" == *"pixelWidth: 1320"* &&
   "$retina_dimensions" == *"pixelHeight: 840"* ]] ||
    fail "Retina DMG background must be 1320x840"

echo "PASS: release automation separates tested candidates from manual publishing"
