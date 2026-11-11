#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 ArtizHub contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Cuts a release of one of the sibling projects: bumps the manifest version,
# moves the CHANGELOG entry out of [Unreleased], commits, tags and archives.

set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="${ARTIZ_RELEASE_DIR:-$ROOT/../artiz.releases}"

usage() {
	cat <<'EOF'
Usage: scripts/release.sh <app> <version> [--push] [--dry-run] [--dist DIR]

  app       lab_results, mail_importer or artiz.lab
  version   semantic version such as 1.2.0

The command updates the manifest version, moves the CHANGELOG entry from
[Unreleased] to a dated section, commits, creates the v<version> tag and
writes a tarball. With --push the commit and the tag are pushed to origin.

Projects are expected at apps/lab_results, ../artiz.mail-importer and
../artiz.lab next to this checkout. Tarballs go to ../artiz.releases unless
--dist or ARTIZ_RELEASE_DIR says otherwise.
EOF
}

die() {
	printf '%s\n' "$1" >&2
	exit 1
}

if [[ $# -lt 2 ]]; then
	usage >&2
	exit 2
fi

app="$1"
version="$2"
shift 2

push=0
dry_run=0
while [[ $# -gt 0 ]]; do
	case "$1" in
		--push) push=1 ;;
		--dry-run) dry_run=1 ;;
		--dist)
			[[ $# -ge 2 ]] || die "--dist requires a directory."
			DIST_DIR="$2"
			shift
			;;
		*) usage >&2; exit 2 ;;
	esac
	shift
done

[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Invalid version: $version"

case "$app" in
	lab_results)
		repo="$ROOT/apps/lab_results"
		manifest="$repo/appinfo/info.xml"
		kind="nextcloud"
		;;
	mail_importer)
		repo="$ROOT/../artiz.mail-importer"
		manifest="$repo/appinfo/info.xml"
		kind="nextcloud"
		;;
	artiz.lab)
		repo="$ROOT/../artiz.lab"
		manifest="$repo/pyproject.toml"
		kind="python"
		;;
	*) usage >&2; exit 2 ;;
esac

git -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || die "Not a Git checkout: $repo"
[[ -f "$manifest" ]] || die "Manifest not found: $manifest"
[[ -f "$repo/CHANGELOG.md" ]] || die "CHANGELOG.md not found in $repo"

current_version() {
	if [[ "$kind" = "nextcloud" ]]; then
		sed -n 's:.*<version>\([^<]*\)</version>.*:\1:p' "$manifest" | head -1
	else
		sed -n 's/^version = "\([^"]*\)"/\1/p' "$manifest" | head -1
	fi
}

if [[ -n "$(git -C "$repo" status --porcelain)" ]]; then
	die "The working tree in $repo is not clean. Commit or stash the changes first."
fi

if git -C "$repo" rev-parse -q --verify "refs/tags/v$version" >/dev/null; then
	die "Tag v$version already exists in $repo."
fi

unreleased="$(awk '
	/^## \[Unreleased\]$/ { inside = 1; next }
	inside && /^## \[/ { exit }
	inside { print }
' "$repo/CHANGELOG.md" | grep -v '^[[:space:]]*$' || true)"
[[ -n "$unreleased" ]] || die "The [Unreleased] section in $repo/CHANGELOG.md is empty."

previous="$(current_version)"
[[ -n "$previous" ]] || die "Could not read the current version from $manifest."

if [[ "$dry_run" = "1" ]]; then
	echo "Would release $app $version (current manifest version: $previous)"
	echo "Would move the [Unreleased] section to [$version] - $(date -u +%Y-%m-%d)"
	echo "Would commit, tag v$version and write $DIST_DIR/$app-$version.tar.gz"
	exit 0
fi

if [[ "$previous" = "$version" ]]; then
	echo "The manifest already declares $version; keeping it."
elif [[ "$kind" = "nextcloud" ]]; then
	sed -i.bak "s|<version>[^<]*</version>|<version>$version</version>|" "$manifest"
	rm -f "$manifest.bak"
else
	sed -i.bak "s/^version = \"[^\"]*\"/version = \"$version\"/" "$manifest"
	rm -f "$manifest.bak"
fi
[[ "$(current_version)" = "$version" ]] || die "Could not update the version in $manifest."

today="$(date -u +%Y-%m-%d)"
tmp="$(mktemp)"
awk -v version="$version" -v date="$today" '
	/^## \[Unreleased\]$/ {
		print
		print ""
		print "## [" version "] - " date
		next
	}
	{ print }
' "$repo/CHANGELOG.md" > "$tmp"
mv "$tmp" "$repo/CHANGELOG.md"

if [[ -n "$(git -C "$repo" status --porcelain)" ]]; then
	git -C "$repo" add -A
	git -C "$repo" commit -q -m "chore(release): $version

Assisted-by: Koda:koda-pro"
fi

git -C "$repo" tag -a "v$version" -m "$app $version"

mkdir -p "$DIST_DIR"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/$app"

excludes=(
	--exclude '.git'
	--exclude '.github'
	--exclude 'node_modules'
	--exclude 'vendor'
	--exclude '__pycache__'
	--exclude '.ruff_cache'
	--exclude 'data'
	--exclude 'exports'
)
if [[ "$kind" = "nextcloud" ]]; then
	excludes+=(
		--exclude 'tests'
		--exclude 'phpunit.xml'
		--exclude 'composer.json'
		--exclude 'composer.lock'
		--exclude '.php-cs-fixer.dist.php'
		--exclude '.php-cs-fixer.cache'
		--exclude 'REUSE.toml'
		--exclude 'package.json'
		--exclude 'package-lock.json'
		--exclude '.gitignore'
	)
fi

tar -cf - -C "$repo" "${excludes[@]}" . | tar -xf - -C "$work/$app"
tar -czf "$DIST_DIR/$app-$version.tar.gz" -C "$work" "$app"

echo "Released $app $version"
echo "  tag:     v$version"
echo "  archive: $DIST_DIR/$app-$version.tar.gz"

if [[ "$push" = "1" ]]; then
	git -C "$repo" push origin HEAD
	git -C "$repo" push origin "v$version"
else
	echo "Push with:"
	echo "  git -C $repo push origin HEAD"
	echo "  git -C $repo push origin v$version"
fi

if [[ "$app" = "lab_results" ]]; then
	echo "Pin the new commit in artiz.home: git add apps/lab_results"
fi
