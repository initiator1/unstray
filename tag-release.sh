#!/bin/bash
# Checks the approved download before creating a local release tag.
#
# Run this from main, with everything committed, immediately before publishing.
# It does local work only. It never pushes and never publishes.
#
# Why each check exists:
#
#   ancestor    v0.1 was tagged on a commit that history rewriting later
#               replaced, so the tag ended up on a parallel line and
#               `git log v0.1..main` listed the entire project. A report built
#               on that range was wrong by 34 commits.
#   annotated   v0.1 was lightweight, which is part of why the drift was
#               invisible. Annotated tags carry a date, an author and a message.
#   dated       the 0.1 changelog heading said "unreleased" for three weeks
#               after 0.1 shipped, so a later entry landed inside a version
#               that was already out.
set -euo pipefail

fail() { echo "error: $1" >&2; exit 1; }

MODE=tag
case "${1:-}" in
  --check) MODE=check; shift ;;
  --check-signed) MODE=check-signed; shift ;;
esac

if [ "$MODE" = check-signed ]; then
  [ "$#" -eq 2 ] || fail "usage: $0 --check-signed SIGNED_ZIP SIGNING_RECEIPT"
  [ -f "$2" ] || fail "the signing receipt does not exist."
  RECEIPT=$(cat -- "$2")
  CANDIDATE_REF=$(sed -n 's/^Source //p' <<< "$RECEIPT")
  EXPECTED_SHA256=$(sed -n 's/^SHA-256 //p' <<< "$RECEIPT")
  [[ "$CANDIDATE_REF" =~ ^([[:xdigit:]]{40}|[[:xdigit:]]{64})$ ]] || \
    fail "the signing receipt must give one full source commit."
else
  [ "$#" -eq 3 ] || fail "usage: $0 [--check] APPROVED_ZIP SHA256 CANDIDATE_COMMIT"
  EXPECTED_SHA256="$2"
  CANDIDATE_REF="$3"
fi

# Resolve the caller's path before changing directories.
[ -f "$1" ] || fail "the ZIP does not exist."
ZIP="$(cd -- "$(dirname -- "$1")" && pwd -P)/$(basename -- "$1")"
[[ "$EXPECTED_SHA256" =~ ^[[:xdigit:]]{64}$ ]] || fail "use one SHA-256 from the signing or approval record."
EXPECTED_SHA256=$(printf '%s' "$EXPECTED_SHA256" | tr '[:upper:]' '[:lower:]')

cd "$(dirname "$0")"
CANDIDATE=$(git rev-parse --verify --end-of-options "$CANDIDATE_REF^{commit}") || fail "the candidate commit is unknown."
RELEASE_COMMIT=$(git rev-parse --verify HEAD)
BUILD_INPUTS=(build.sh unstray assets LICENSE)
git merge-base --is-ancestor "$CANDIDATE" "$RELEASE_COMMIT" || \
  fail "the candidate commit is not in the current history."
git diff --quiet "$CANDIDATE" "$RELEASE_COMMIT" -- "${BUILD_INPUTS[@]}" || \
  fail "committed app build inputs differ from the reviewed candidate."
git diff --quiet "$RELEASE_COMMIT" -- "${BUILD_INPUTS[@]}" || \
  fail "the checkout has uncommitted changes to app build inputs."

BUILD_SCRIPT=$(git show "$RELEASE_COMMIT:build.sh")
VERSION=$(sed -n 's/.*CFBundleShortVersionString<\/key><string>\(.*\)<\/string>.*/\1/p' <<< "$BUILD_SCRIPT")
[ -n "$VERSION" ] || { echo "error: cannot read the version from build.sh" >&2; exit 1; }
BUILD=$(sed -n 's/.*CFBundleVersion<\/key><string>\(.*\)<\/string>.*/\1/p' <<< "$BUILD_SCRIPT")
[ -n "$BUILD" ] || fail "cannot read the build number from build.sh."
TAG="v$VERSION"

# Verify a temporary copy so the exact bytes checked here are also extracted.
VERIFY_DIR=$(mktemp -d)
trap 'rm -rf -- "$VERIFY_DIR"' EXIT
cp -- "$ZIP" "$VERIFY_DIR/download.zip"
ACTUAL_SHA256=$(shasum -a 256 < "$VERIFY_DIR/download.zip")
[ "${ACTUAL_SHA256%% *}" = "$EXPECTED_SHA256" ] || fail "the ZIP does not match the recorded SHA-256."
ditto -x -k "$VERIFY_DIR/download.zip" "$VERIFY_DIR/extracted"
APP="$VERIFY_DIR/extracted/unstray.app"
PLIST="$APP/Contents/Info.plist"
[ -f "$PLIST" ] || fail "the approved ZIP has no unstray.app at its root."
[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$PLIST")" = llc.initiator.unstray ] || \
  fail "the ZIP contains the wrong app."
[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$PLIST")" = "$VERSION" ] && \
  [ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$PLIST")" = "$BUILD" ] || \
  fail "the ZIP's version or build number does not match build.sh."

# The team has personal and organization certificates. Require the organization.
REQUIREMENT='identifier "llc.initiator.unstray" and anchor apple generic
  and certificate 1[field.1.2.840.113635.100.6.2.6] exists
  and certificate leaf[field.1.2.840.113635.100.6.1.13] exists
  and certificate leaf[subject.OU] = "MDWFZC6396"
  and certificate leaf[subject.CN] = "Developer ID Application: INITIATOR LLC (MDWFZC6396)"'
codesign --verify --deep --strict --all-architectures "$APP"
for ARCH in arm64 x86_64; do
  SIGNATURE=$(LC_ALL=C codesign -dv --verbose=4 --arch "$ARCH" "$APP" 2>&1) || \
    fail "the ZIP app has no valid $ARCH signature."
  codesign --verify --arch "$ARCH" -R="$REQUIREMENT" "$APP" || \
    fail "the $ARCH slice does not have the INITIATOR LLC Developer ID signature."
  grep -Eq '^CodeDirectory .*flags=0x[[:xdigit:]]+\([^)]*runtime' <<< "$SIGNATURE" || \
    fail "the $ARCH slice does not use the hardened runtime."
  grep -Eq '^Timestamp=.+$' <<< "$SIGNATURE" || fail "the $ARCH slice has no secure timestamp."
done

if [ "$MODE" = check-signed ]; then
  echo "Verified signed candidate: Unstray $VERSION build $BUILD"
  echo "Source recorded at signing: $CANDIDATE"
  echo "ZIP: $ZIP"
  echo "SHA-256: $EXPECTED_SHA256"
  exit 0
fi

xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=4 "$APP"
echo "Verified: Unstray $VERSION build $BUILD from candidate $CANDIDATE"
echo "ZIP: $ZIP"
echo "SHA-256: $EXPECTED_SHA256"
if [ "$MODE" = check ]; then
  exit 0
fi

[ -z "$(git status --porcelain)" ] || fail "the working tree is not clean."

BRANCH=$(git rev-parse --abbrev-ref HEAD)
[ "$BRANCH" = "main" ] || fail "you are on '$BRANCH', not main."
[ "$(git rev-parse --verify refs/heads/main)" = "$RELEASE_COMMIT" ] || \
  fail "main changed while verifying the ZIP. Run the check again."

git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && \
  fail "$TAG already exists. Moving a published tag can draft its GitHub release."

CHANGELOG=$(git show "$RELEASE_COMMIT:CHANGELOG.md")
grep -q "^## $VERSION — unreleased" <<< "$CHANGELOG" && \
  fail "the CHANGELOG heading for $VERSION still says 'unreleased'. Date it first."

grep -q "^## $VERSION — [0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}" <<< "$CHANGELOG" || \
  fail "no dated '## $VERSION — YYYY-MM-DD' heading found in CHANGELOG.md."

git tag -a "$TAG" "$RELEASE_COMMIT" -m "unstray $VERSION"

git merge-base --is-ancestor "$TAG" main || {
  git tag -d "$TAG"
  fail "$TAG is not an ancestor of main. Tag removed. This is the v0.1 failure."
}

DESCRIBED=$(git describe --tags "$RELEASE_COMMIT")
[ "$DESCRIBED" = "$TAG" ] || { git tag -d "$TAG"; fail "git describe returned '$DESCRIBED'. Tag removed."; }

echo "tagged: $TAG on $(git rev-parse --short "$RELEASE_COMMIT")"
echo "git describe agrees: $DESCRIBED"
echo
echo "Local tag created. After publication approval:"
echo "  1. Push main and the $TAG tag."
echo "  2. Upload the verified ZIP to the GitHub release for $TAG."
echo "  3. Download the published ZIP and verify its SHA-256 before changing the product page."
