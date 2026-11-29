#!/usr/bin/env bash
set -euo pipefail

REF="${GITHUB_REF:-refs/heads/main}"
SHA="HEAD"
OVERRIDE=""
INITIAL_VERSION="1.0.0"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ref)
      if [[ $# -lt 2 ]]; then
        echo "Error: --ref requires a value" >&2
        exit 1
      fi
      REF="$2"
      shift 2
      ;;
    --sha)
      if [[ $# -lt 2 ]]; then
        echo "Error: --sha requires a value" >&2
        exit 1
      fi
      SHA="$2"
      shift 2
      ;;
    --override)
      if [[ $# -lt 2 ]]; then
        echo "Error: --override requires a value" >&2
        exit 1
      fi
      OVERRIDE="$2"
      shift 2
      ;;
    --initial-version)
      if [[ $# -lt 2 ]]; then
        echo "Error: --initial-version requires a value" >&2
        exit 1
      fi
      INITIAL_VERSION="$2"
      shift 2
      ;;
    -h|--help)
      echo "Usage: bash scripts/next-release-version.sh [--ref <git-ref>] [--sha <commit>] [--override <ver>] [--initial-version <x.y.z>]"
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 1
      ;;
  esac
done

list_semver_tags() {
  git tag -l 'v*' --sort=-v:refname | awk '/^v[0-9]+\.[0-9]+\.[0-9]+$/ { print }'
}

prev_semver_tag_for() {
  local current_tag="$1"
  local tags
  tags="$(list_semver_tags)"
  if [[ -z "$tags" ]]; then
    return 0
  fi
  if printf '%s\n' "$tags" | grep -Fxq "$current_tag"; then
    printf '%s\n' "$tags" | awk -v cur="$current_tag" 'found { print; found=0 } $0 == cur { found=1 }'
  else
    printf '%s\n' "$tags" | awk 'NR == 1 { print }'
  fi
}

TARGET_SHA="$(git rev-parse "$SHA")"
SHORT_SHA="$(git rev-parse --short=7 "$TARGET_SHA")"
LAST_TAG="$(list_semver_tags | awk 'NR == 1 { print }')"
REUSED_TAG="false"
PREV_TAG=""

if [[ "$REF" == refs/tags/v* ]]; then
  TAG="${REF#refs/tags/}"
  VERSION="${TAG#v}"
  PREV_TAG="$(prev_semver_tag_for "$TAG")"
elif [[ -n "$OVERRIDE" ]]; then
  VERSION="${OVERRIDE#v}"
  if [[ -z "$VERSION" ]] || [[ "$VERSION" =~ [[:space:]] ]]; then
    echo "Error: invalid --override version '$OVERRIDE'" >&2
    exit 1
  fi
  TAG="v${VERSION}"
  PREV_TAG="$(prev_semver_tag_for "$TAG")"
else
  EXISTING_TAG="$(git tag --points-at "$TARGET_SHA" --sort=-v:refname | awk '/^v[0-9]+\.[0-9]+\.[0-9]+$/ { if (!seen) { print; seen=1 } }')"
  if [[ -n "$EXISTING_TAG" ]]; then
    TAG="$EXISTING_TAG"
    VERSION="${TAG#v}"
    PREV_TAG="$(prev_semver_tag_for "$TAG")"
    REUSED_TAG="true"
  elif [[ -z "$LAST_TAG" ]]; then
    VERSION="${INITIAL_VERSION#v}"
    TAG="v${VERSION}"
    PREV_TAG=""
  else
    BASE_VER="${LAST_TAG#v}"
    IFS='.' read -r MAJOR MINOR PATCH <<< "$BASE_VER"

    SUBJECTS="$(git log "${LAST_TAG}..${TARGET_SHA}" --no-merges --format='%s' || true)"
    BODIES="$(git log "${LAST_TAG}..${TARGET_SHA}" --no-merges --format='%b' || true)"

    if printf '%s\n' "$SUBJECTS" | grep -Eq '^[a-zA-Z]+(\([^)]+\))?!:' || \
       printf '%s\n' "$BODIES" | grep -Eq '(^|[[:space:]])BREAKING[ -]CHANGE:'; then
      MAJOR=$((MAJOR + 1))
      MINOR=0
      PATCH=0
    elif printf '%s\n' "$SUBJECTS" | grep -Eq '^feat(\([^)]+\))?:'; then
      MINOR=$((MINOR + 1))
      PATCH=0
    else
      PATCH=$((PATCH + 1))
    fi

    VERSION="${MAJOR}.${MINOR}.${PATCH}"
    TAG="v${VERSION}"
    PREV_TAG="$LAST_TAG"
  fi
fi

echo "version=${VERSION}"
echo "tag=${TAG}"
echo "prev_tag=${PREV_TAG}"
echo "short_sha=${SHORT_SHA}"
echo "reused_tag=${REUSED_TAG}"
