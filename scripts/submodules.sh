#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 ArtizHub contributors
# SPDX-License-Identifier: AGPL-3.0-or-later
#
# Checks and updates the application submodules against release tags and the
# artiz.home version declared in version.php.

set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
APPS=(photos admincockpit circles groupfolders medi_cloud)

usage() {
	cat <<'EOF'
Usage: scripts/submodules.sh <command> [arguments]

  check                 Verify every app submodule against its release tag
  status                Show the pinned and the newest known release of each app
  update <app> [version]
                        Check out the release tag (newest or explicit) and
                        stage the gitlink in artiz.home

The check requires the pinned commit to be exactly on a vX.Y.Z tag, the
<version> in appinfo/info.xml to match that tag and the <artizhome> range to
cover the version from version.php.
EOF
}

die() {
	printf '%s\n' "$1" >&2
	exit 1
}

app_path() {
	printf '%s\n' "$ROOT/apps/$1"
}

is_app() {
	local candidate="$1" app
	for app in "${APPS[@]}"; do
		[[ "$app" == "$candidate" ]] && return 0
	done
	return 1
}

artiz_home_version() {
	awk -F"'" '/^\$OC_VersionString[ \t]*=/ { print $2; exit }' "$ROOT/version.php"
}

manifest_version() {
	sed -n 's:.*<version>\([^<]*\)</version>.*:\1:p' "$1/appinfo/info.xml" | head -1
}

artizhome_range() {
	local manifest="$1/appinfo/info.xml" tag
	tag="$(grep -o '<artizhome[^>]*>' "$manifest" | head -1)"
	[[ -n "$tag" ]] || return 1
	ARTIZHOME_MIN="$(printf '%s' "$tag" | sed -n 's/.*min-version="\([^"]*\)".*/\1/p')"
	ARTIZHOME_MAX="$(printf '%s' "$tag" | sed -n 's/.*max-version="\([^"]*\)".*/\1/p')"
	[[ -n "$ARTIZHOME_MIN" && -n "$ARTIZHOME_MAX" ]]
}

# Compares dotted numeric versions after truncating both to the number of
# components of the shorter one, the same way DependencyAnalyzer does.
version_cmp() {
	local a="$1" b="$2"
	local -a pa pb
	IFS=. read -r -a pa <<< "$a"
	IFS=. read -r -a pb <<< "$b"
	local n=$(( ${#pa[@]} < ${#pb[@]} ? ${#pa[@]} : ${#pb[@]} ))
	local i x y
	for ((i = 0; i < n; i++)); do
		x=$((10#${pa[i]}))
		y=$((10#${pb[i]}))
		if ((x < y)); then
			printf -- '-1\n'
			return
		fi
		if ((x > y)); then
			printf -- '1\n'
			return
		fi
	done
	printf -- '0\n'
}

release_tags() {
	git -C "$1" tag --list 'v*' --sort=-v:refname \
		| grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' || true
}

pinned_tag() {
	git -C "$1" tag --points-at HEAD \
		| grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -1 || true
}

cmd_check() {
	local current errors=0 app path head tag version manifest_ver min max cmp
	current="$(artiz_home_version)"
	[[ -n "$current" ]] || die "Could not read OC_VersionString from version.php"

	printf 'artiz.home version: %s\n\n' "$current"
	for app in "${APPS[@]}"; do
		path="$(app_path "$app")"
		if ! git -C "$path" rev-parse --git-dir >/dev/null 2>&1; then
			printf 'FAIL %-14s submodule is not checked out\n' "$app"
			errors=$((errors + 1))
			continue
		fi

		head="$(git -C "$path" rev-parse --short HEAD)"
		tag="$(pinned_tag "$path")"
		if [[ -z "$tag" ]]; then
			printf 'FAIL %-14s %s is not on a vX.Y.Z release tag\n' "$app" "$head"
			errors=$((errors + 1))
			continue
		fi
		version="${tag#v}"

		manifest_ver="$(manifest_version "$path")"
		if [[ "$manifest_ver" != "$version" ]]; then
			printf 'FAIL %-14s %s: info.xml version %s does not match tag %s\n' \
				"$app" "$head" "${manifest_ver:-<empty>}" "$tag"
			errors=$((errors + 1))
			continue
		fi

		if ! artizhome_range "$path"; then
			printf 'FAIL %-14s %s: no <artizhome> dependency in info.xml\n' "$app" "$head"
			errors=$((errors + 1))
			continue
		fi
		min="$ARTIZHOME_MIN"
		max="$ARTIZHOME_MAX"

		cmp="$(version_cmp "$current" "$min")"
		if [[ "$cmp" == "-1" ]]; then
			printf 'FAIL %-14s %s: artiz.home %s is below min-version %s\n' "$app" "$head" "$current" "$min"
			errors=$((errors + 1))
			continue
		fi
		cmp="$(version_cmp "$current" "$max")"
		if [[ "$cmp" == "1" ]]; then
			printf 'FAIL %-14s %s: artiz.home %s is above max-version %s\n' "$app" "$head" "$current" "$max"
			errors=$((errors + 1))
			continue
		fi

		printf 'OK   %-14s %s %s (artizhome %s..%s)\n' "$app" "$head" "$tag" "$min" "$max"
	done

	if ((errors > 0)); then
		printf '\n%d submodule check(s) failed.\n' "$errors" >&2
		exit 1
	fi
	printf '\nAll submodule checks passed.\n'
}

cmd_status() {
	local current app path head tag version latest min max
	current="$(artiz_home_version)"
	printf 'artiz.home version: %s\n\n' "$current"
	printf '%-14s %-10s %-12s %-12s %-18s %s\n' \
		'APP' 'COMMIT' 'PINNED TAG' 'INFO VERSION' 'ARTIZHOME RANGE' 'NEWEST TAG'
	for app in "${APPS[@]}"; do
		path="$(app_path "$app")"
		if ! git -C "$path" rev-parse --git-dir >/dev/null 2>&1; then
			printf '%-14s %s\n' "$app" 'not checked out'
			continue
		fi
		head="$(git -C "$path" rev-parse --short HEAD)"
		tag="$(pinned_tag "$path")"
		[[ -n "$tag" ]] || tag='-'
		version="$(manifest_version "$path")"
		[[ -n "$version" ]] || version='-'
		if artizhome_range "$path"; then
			min="$ARTIZHOME_MIN"
			max="$ARTIZHOME_MAX"
		else
			min='-'
			max='-'
		fi
		latest="$(release_tags "$path" | head -1)"
		[[ -n "$latest" ]] || latest='none'
		printf '%-14s %-10s %-12s %-12s %-18s %s\n' \
			"$app" "$head" "$tag" "$version" "${min}..${max}" "$latest"
	done
}

# Verifies that a tag is an artiz.home release of the app: the manifest
# version matches the tag and the app declares an <artizhome> dependency.
# Upstream tags without that dependency are not selected by update.
tag_is_release() {
	local path="$1" tag="$2" version="${tag#v}"
	local manifest manifest_ver
	manifest="$(git -C "$path" show "$tag:appinfo/info.xml" 2>/dev/null)" || return 1
	manifest_ver="$(printf '%s' "$manifest" \
		| sed -n 's:.*<version>\([^<]*\)</version>.*:\1:p' | head -1)"
	[[ "$manifest_ver" == "$version" ]] || return 1
	printf '%s' "$manifest" | grep -q '<artizhome'
}

cmd_update() {
	[[ $# -ge 1 ]] || { usage >&2; exit 2; }
	local app="$1" version="${2:-}"
	is_app "$app" || die "Unknown app: $app. Expected one of: ${APPS[*]}"

	local path tag candidate manifest_ver
	path="$(app_path "$app")"
	git -C "$path" rev-parse --git-dir >/dev/null 2>&1 || die "Not a Git checkout: $path"
	if [[ -n "$(git -C "$path" status --porcelain)" ]]; then
		die "The working tree in $path is not clean. Commit or stash the changes first."
	fi

	if [[ -z "$version" ]]; then
		git -C "$path" fetch --tags --quiet origin \
			|| die "Could not fetch tags from origin in $path"
		version=""
		while IFS= read -r candidate; do
			[[ -n "$candidate" ]] || continue
			if tag_is_release "$path" "$candidate"; then
				version="${candidate#v}"
				break
			fi
		done < <(release_tags "$path")
		[[ -n "$version" ]] \
			|| die "No release tag with a matching info.xml version and an <artizhome> dependency in $path"
	else
		version="${version#v}"
		[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Invalid version: $version"
		# A locally present tag does not need a fetch; a missing one does.
		if ! git -C "$path" rev-parse -q --verify "refs/tags/v$version" >/dev/null; then
			git -C "$path" fetch --tags --quiet origin || true
		fi
	fi

	tag="v$version"
	git -C "$path" rev-parse -q --verify "refs/tags/$tag" >/dev/null \
		|| die "Tag $tag does not exist in $path"
	if ! tag_is_release "$path" "$tag"; then
		manifest_ver="$(git -C "$path" show "$tag:appinfo/info.xml" 2>/dev/null \
			| sed -n 's:.*<version>\([^<]*\)</version>.*:\1:p' | head -1)"
		if [[ "$manifest_ver" != "$version" ]]; then
			die "Tag $tag declares version ${manifest_ver:-<empty>} in info.xml"
		fi
		die "Tag $tag has no <artizhome> dependency in info.xml"
	fi

	git -C "$path" checkout --detach "$tag"
	git -C "$ROOT" add "apps/$app"
	printf 'Updated %s to %s; the gitlink is staged.\n' "$app" "$tag"
	printf 'Commit it with: git commit -m "chore(%s): update the app submodule to %s"\n' \
		"$app" "$version"
}

if [[ $# -lt 1 ]]; then
	usage >&2
	exit 2
fi

case "$1" in
	check) cmd_check ;;
	status) cmd_status ;;
	update)
		shift
		cmd_update "$@"
		;;
	-h|--help|help) usage ;;
	*) usage >&2; exit 2 ;;
esac