#!/usr/bin/env bash
# One-command Sparkle release: build, zip, sign, add an appcast item, publish a GitHub Release, push the appcast.
#
#   scripts/release.sh <version> [--notes <file>] [--beta] [--github-run ID] [--dry-run]
#
# <version> is SemVer (betas are X.Y.Z-beta.N and need --beta; --beta needs one) and must be newer than every version in
# appcast.xml. By default, release notes are extracted and validated from CHANGELOG.md ('## [<version>]'); pass --notes
# <file> to override with a standalone Markdown file (still validated by scripts/changelog.py). Notes feed both the
# appcast item and the GitHub Release.
# --dry-run builds, zips, signs and verifies, then prints the new appcast item. It skips the branch and sync checks and every
# publish step (gh release, commit, push), and leaves appcast.xml and git untouched. The zip stays in dist/.
#
# Run it on your Mac, in a logged-in session: build-app.sh signs with the keychain identity, and sign_update reads
# the Sparkle EdDSA private key from the same login keychain (it may prompt). Needs xcodegen, python3, xmllint,
# and gh (authenticated) unless --dry-run.
set -euo pipefail

REPO="prabeshbhetwal/tessera"

usage() { echo "usage: scripts/release.sh <version> [--notes <file>] [--beta] [--github-run ID] [--dry-run]" >&2; exit 2; }
die() { echo "release: $*" >&2; exit 1; }
step() { echo "==> $*"; }

VERSION="" NOTES="" RUN_ID="" BETA=0 DRY=0
while (( $# )); do
  case "$1" in
    --github-run) (( $# >= 2 )) && [[ "$2" =~ ^[0-9]+$ ]] || usage; RUN_ID="$2"; shift 2 ;;
    --notes) (( $# >= 2 )) || usage; NOTES="$2"; shift 2 ;;
    --beta) BETA=1; shift ;;
    --dry-run) DRY=1; shift ;;
    -*) usage ;;
    *) [[ -z "$VERSION" ]] || usage; VERSION="$1"; shift ;;
  esac
done
[[ -n "$VERSION" ]] || usage
if [[ -n "$NOTES" ]]; then
  [[ -s "$NOTES" ]] || die "notes file missing or empty: $NOTES"
  NOTES="$(realpath "$NOTES")"
fi

cd "$(dirname "$0")/.."
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
SOURCE="$WORK/source"
DERIVED="$WORK/build"
if [[ -n "$NOTES" ]]; then
  cp "$NOTES" "$WORK/notes.md"
  NOTES="$WORK/notes.md"
fi

step "Checking working tree and branch"
[[ -z "$(git status --porcelain)" ]] || die "working tree is not clean; commit or stash first"
RELEASE_COMMIT="$(git rev-parse HEAD)"
if (( ! DRY )); then
  BRANCH="$(git branch --show-current)"
  [[ "$BRANCH" == main ]] || die "releases are cut from main (on '$BRANCH'); use --dry-run to rehearse elsewhere"
  # The release tag lands on origin's main, so what is built must be exactly what is pushed.
  git fetch --quiet origin main
  [[ "$RELEASE_COMMIT" == "$(git rev-parse origin/main)" ]] || die "local main differs from origin/main; push or pull first"
  command -v gh >/dev/null || die "gh (GitHub CLI) is not installed"
  gh auth status >/dev/null 2>&1 || die "gh is not authenticated; run 'gh auth login'"
  # gh release create would reuse an existing tag wherever it points. ls-remote exits 2 when no ref matches.
  rc=0; git ls-remote --exit-code --tags origin "refs/tags/v$VERSION" >/dev/null || rc=$?
  (( rc == 2 )) || die "tag v$VERSION already exists on origin (or origin is unreachable); pick a new version"
fi

step "Preparing tracked source from $RELEASE_COMMIT"
mkdir "$SOURCE"
git archive "$RELEASE_COMMIT" | /usr/bin/tar -x -C "$SOURCE"

step "Checking version $VERSION"
# Exits non-zero with a message unless it is SemVer and newer than everything in the appcast.
python3 "$SOURCE/scripts/appcast_add_item.py" --appcast "$SOURCE/appcast.xml" --version "$VERSION" --check-newer
if [[ "$VERSION" == *-* ]] && (( ! BETA )); then
  die "pre-release $VERSION needs --beta, otherwise it would reach every user"
fi
if [[ "$VERSION" != *-* ]] && (( BETA )); then
  die "--beta needs a pre-release version such as $VERSION-beta.1; stable $VERSION would reach only beta users"
fi

step "Validating release notes for $VERSION"
if [[ -n "$NOTES" ]]; then
  python3 "$SOURCE/scripts/changelog.py" --check-file "$NOTES" \
    || die "release notes failed validation: $NOTES"
else
  python3 "$SOURCE/scripts/changelog.py" --extract "$VERSION" "$SOURCE/CHANGELOG.md" > "$WORK/notes.md" \
    || die "add a valid '## [$VERSION]' entry to CHANGELOG.md (or pass --notes <file>)"
  NOTES="$WORK/notes.md"
fi

if [[ -n "$RUN_ID" ]]; then
  step "Retrieving the Release bundle built and tested by GitHub Actions"
  : "${TESSERA_SPARKLE_TOOLS:?Set TESSERA_SPARKLE_TOOLS to the pinned Sparkle signing tools directory}"
  # Only accept the passing push of this exact version and source from the repository's own CI.
  META="$(gh api "repos/$REPO/actions/runs/$RUN_ID" --jq '[.event,.conclusion,.head_repository.full_name,.head_branch,.head_sha,.path] | join("|")')"
  [[ "$META" == "push|success|$REPO|release/v$VERSION|$RELEASE_COMMIT|.github/workflows/ci.yml" ]] || die "unexpected CI run provenance or result"
  gh run download "$RUN_ID" --repo "$REPO" --name "tessera-release-$RELEASE_COMMIT" --dir "$WORK/ci"
  mkdir "$WORK/bundle"
  ditto -x -k "$WORK/ci/Tessera-ci.zip" "$WORK/bundle"
  APP="$WORK/bundle/Tessera.app"
  [[ -d "$APP" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")" == "$VERSION" ]] || die "unexpected CI bundle version"
  codesign --verify --deep --strict "$APP"
  step "Signing the downloaded bundle inside-out with the existing Tessera identity"
  bash "$SOURCE/scripts/sign-app.sh" "$APP" "${TESSERA_SIGN_IDENTITY:-Tessera Local Signing}"
  SIGN_UPDATE="$TESSERA_SPARKLE_TOOLS/sign_update"
else
step "Building Tessera $VERSION (Release)"
# build-app.sh prints the .app path on its last line; show the rest only if the build fails.
if ! CONFIGURATION=Release TESSERA_DERIVED_DATA="$DERIVED" TESSERA_VERSION="$VERSION" TESSERA_REGISTER_APP=0 \
    "$SOURCE/scripts/build-app.sh" >"$WORK/build.out"; then
  cat "$WORK/build.out" >&2
  die "build failed"
fi
APP="$(tail -1 "$WORK/build.out")"
  SIGN_UPDATE="$DERIVED/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update"
  bash "$SOURCE/scripts/verify-release-symbols.sh" "$APP" || die "the build's symbols do not match it"
  mkdir "$WORK/symbols"
  cp -R "$(dirname "$APP")/Tessera.app.dSYM" "$(dirname "$APP")/tessera.dSYM" "$WORK/symbols/"
fi
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Contents/Info.plist"; }
[[ "$(plist CFBundleShortVersionString)" == "$VERSION" ]] \
  || die "built app reports version $(plist CFBundleShortVersionString), expected $VERSION"
BUILD="$(plist CFBundleVersion)"
MIN_SYSTEM="$(plist LSMinimumSystemVersion)"
python3 - "$SOURCE/appcast.xml" "$BUILD" <<'PYBUILD'
import re, sys, xml.etree.ElementTree as ET
def number(value):
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+)*", value): raise SystemExit("Invalid Sparkle build number")
    return tuple(map(int, value.split(".")))
previous = ET.parse(sys.argv[1]).findall(".//{http://www.andymatuschak.org/xml-namespaces/sparkle}version")
if any(number(i.text) >= number(sys.argv[2]) for i in previous):
    raise SystemExit("CI build number must be newer than the published feed")
PYBUILD
# build-app.sh falls back to ad-hoc signing without a word, and Sparkle would still install that build: everyone
# who updated would lose Tessera's Accessibility grant. (No grep -q: exiting early could SIGPIPE codesign.)
IDENTITY="${TESSERA_SIGN_IDENTITY:-Tessera Local Signing}"
codesign -dvv "$APP" 2>&1 | grep -x "Authority=$IDENTITY" >/dev/null \
  || die "the build is not signed by \"$IDENTITY\" (ad-hoc fallback?), so updating would cost every user the" \
    "Accessibility grant; run this in a logged-in session whose login keychain has that identity"

bash "$SOURCE/scripts/verify-release-signature.sh" "$APP" || die "signing certificate changed; review permission continuity before releasing"

step "Archiving $APP"
ZIP="$WORK/Tessera-$VERSION.zip"
# --sequesterRsrc (as Sparkle's docs recommend) puts extended attributes under __MACOSX/ instead of ._ files inside
# the bundle, which a plain unzip would otherwise leave next to the signed code.
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP"

step "Verifying the archived app"
mkdir "$WORK/unzipped"
ditto -x -k "$ZIP" "$WORK/unzipped"
APP="$WORK/unzipped/Tessera.app"
[[ -d "$APP" ]] || die "archive does not contain Tessera.app"
bash "$SOURCE/scripts/verify-release-signature.sh" "$APP" || die "archived app did not pass signature verification"
bash "$SOURCE/scripts/verify-app-packaging.sh" --universal "$APP" || die "archived app did not pass packaging verification"
[[ "$(plist CFBundleShortVersionString)" == "$VERSION" &&
   "$(plist CFBundleVersion)" == "$BUILD" &&
   "$(plist LSMinimumSystemVersion)" == "$MIN_SYSTEM" ]] || die "archived app metadata differs from build"

step "Signing $ZIP"
[[ -x "$SIGN_UPDATE" ]] || die "sign_update not found at $SIGN_UPDATE; the build should have resolved Sparkle there"
GENERATE_KEYS="$(dirname "$SIGN_UPDATE")/generate_keys"
[[ -x "$GENERATE_KEYS" ]] || die "generate_keys not found alongside sign_update"
SIGNING_PUBLIC_KEY="$("$GENERATE_KEYS" -p)" || die "could not look up the existing Sparkle signing key"
[[ -n "$SIGNING_PUBLIC_KEY" && "$SIGNING_PUBLIC_KEY" == "$(plist SUPublicEDKey)" ]] \
  || die "the Sparkle signing key does not match the public key in the built app"
SIGNED="$("$SIGN_UPDATE" "$ZIP")" || die "could not sign the update archive"
# Output looks like: sparkle:edSignature="..." length="1234"
SIGNATURE="$(sed -n 's/.*sparkle:edSignature="\([^"]*\)".*/\1/p' <<<"$SIGNED")"
LENGTH="$(sed -n 's/.* length="\([0-9]*\)".*/\1/p' <<<"$SIGNED")"
[[ -n "$SIGNATURE" && -n "$LENGTH" ]] || die "could not parse sign_update output: $SIGNED"
"$SIGN_UPDATE" --verify "$ZIP" "$SIGNATURE" || die "the update archive did not pass signature verification"

step "Adding appcast item"
# Work on a copy: appcast.xml only changes once the release exists.
cp "$SOURCE/appcast.xml" "$WORK/appcast.xml"
ITEM_ARGS=(--appcast "$WORK/appcast.xml" --version "$VERSION" --build "$BUILD" --min-system "$MIN_SYSTEM"
  --url "https://github.com/$REPO/releases/download/v$VERSION/Tessera-$VERSION.zip"
  --length "$LENGTH" --signature "$SIGNATURE" --notes-file "$NOTES" --max-betas 30)
if (( BETA )); then ITEM_ARGS+=(--channel beta); fi
python3 "$SOURCE/scripts/appcast_add_item.py" "${ITEM_ARGS[@]}"
xmllint --nonet --noout "$WORK/appcast.xml"

step "Signing and verifying the appcast"
"$SIGN_UPDATE" "$WORK/appcast.xml" || die "could not sign the appcast"
"$SIGN_UPDATE" --verify "$WORK/appcast.xml" || die "the appcast did not pass signature verification"
xmllint --nonet --noout "$WORK/appcast.xml"

DIST_ZIP="dist/${ZIP##*/}"
[[ ! -L dist ]] || die "cannot write the release archive through a dist symlink"
mkdir -p dist
[[ ! -L "$DIST_ZIP" && ( ! -e "$DIST_ZIP" || -f "$DIST_ZIP" ) ]] || die "cannot write archive to $DIST_ZIP"
cp "$ZIP" "$DIST_ZIP"
if [[ -d "$WORK/symbols" ]]; then
  # Needed to read crash reports from this exact build. They name private paths, so they stay in git-ignored dist/ and
  # are never uploaded. A bundle built by GitHub Actions leaves none: its runner's dSYMs are not published either.
  # The build number ties them to this bundle: another build of the same version has different symbols.
  DIST_SYMBOLS="dist/Tessera-$VERSION-$BUILD-private-symbols.zip"
  [[ ! -L "$DIST_SYMBOLS" && ( ! -e "$DIST_SYMBOLS" || -f "$DIST_SYMBOLS" ) ]] || die "cannot write symbols to $DIST_SYMBOLS"
  ditto -c -k "$WORK/symbols" "$DIST_SYMBOLS"
  step "Private symbols kept at $DIST_SYMBOLS"
fi

if (( DRY )); then
  step "Dry run: new appcast item (appcast.xml and git untouched; archive left at $DIST_ZIP)"
  xmllint --xpath '(//item)[1]' "$WORK/appcast.xml"
  echo
  exit 0
fi

RECOVERY_DIR="$(mktemp -d "$PWD/dist/Tessera-$VERSION-release.XXXXXX")"
RECOVERY_ZIP="$RECOVERY_DIR/${ZIP##*/}"
DIST_FEED="$RECOVERY_DIR/appcast.xml"
cp "$ZIP" "$RECOVERY_ZIP"
cp "$WORK/appcast.xml" "$DIST_FEED"

step "Rechecking release base after the build"
git fetch --quiet origin main
[[ "$(git branch --show-current)" == main && "$(git rev-parse HEAD)" == "$RELEASE_COMMIT" &&
   "$(git rev-parse origin/main)" == "$RELEASE_COMMIT" && -z "$(git status --porcelain)" ]] \
  || die "local or remote main changed during the build; rerun from the updated main"

step "Publishing GitHub release v$VERSION"
# An empty lease permits a new tag only. Git can also report success for an identical existing tag,
# so require its new-ref status before uploading. --verify-tag prevents implicit tag creation by gh.
TAG="refs/tags/v$VERSION"
TAG_PUSH="$(LC_ALL=C git push --porcelain --no-follow-tags --force-with-lease="$TAG:" origin "$RELEASE_COMMIT:$TAG")" \
  || die "could not create v$VERSION at $RELEASE_COMMIT"
[[ "$TAG_PUSH" == *$'\t[new tag]'* ]] || die "tag v$VERSION appeared during the build"
RELEASE_ARGS=(--repo "$REPO" --verify-tag --target "$RELEASE_COMMIT" --title "Tessera $VERSION" --notes-file "$NOTES")
if (( BETA )); then RELEASE_ARGS+=(--prerelease); fi
gh release create "v$VERSION" "$ZIP" "${RELEASE_ARGS[@]}" \
  || die "check the release or draft at tag v$VERSION before retrying. Verified files are $RECOVERY_ZIP and $DIST_FEED"

step "Committing and pushing appcast.xml"
RECOVER="release v$VERSION is live, but its appcast has not reached origin/main."
RECOVER+=" The verified signed appcast is at $DIST_FEED. Reconcile main and the appcast before publishing it."
[[ "$(git branch --show-current)" == main && "$(git rev-parse HEAD)" == "$RELEASE_COMMIT" ]] &&
  cmp -s "$SOURCE/appcast.xml" appcast.xml || die "$RECOVER"
cp "$WORK/appcast.xml" appcast.xml || die "$RECOVER"
git commit -m "chore(release): Tessera $VERSION appcast" appcast.xml || die "$RECOVER"
# Sparkle validates the bytes served by GitHub, including whitespace.
FEED_COMMIT="$(git rev-parse HEAD)"
[[ "$(git rev-parse "$FEED_COMMIT^")" == "$RELEASE_COMMIT" ]] || die "$RECOVER"
git show "$FEED_COMMIT:appcast.xml" | cmp -s "$WORK/appcast.xml" - \
  || die "Git changed the signed appcast while committing it. $RECOVER"
git push --no-follow-tags --force-with-lease="refs/heads/main:$RELEASE_COMMIT" \
  origin "$FEED_COMMIT:refs/heads/main" || die "$RECOVER"
rm -rf "$RECOVERY_DIR"

step "Released Tessera $VERSION: https://github.com/$REPO/releases/tag/v$VERSION"
