#!/bin/bash
# Checks that each cask in Casks/ installs its repository's latest release:
#   - the cask's version is the latest GitHub release (not a prerelease);
#   - the cask's sha256 is the one in that release's SHA256SUMS for the file
#     the cask downloads;
#   - when that release has an appcast.xml (the feed installed copies update
#     from), its newest sparkle:shortVersionString is the cask's version.
# Reports every mismatch, then exits 1 if there was one. A GitHub call that
# fails counts as a mismatch. Needs gh, signed in or with GH_TOKEN set.
#
# At a release: publish the product's GitHub release first, then open the cask
# pull request here, so the check on that pull request sees the new release.
# A cask pull request opened before its release is published fails until the
# check runs again: rerun it with `gh run rerun <run id> -R
# AgentC-Consulting/homebrew-tap` once the release is published. The daily run
# and every push to main check all casks again.
#
#   bash scripts/casks_are_current.sh [Casks/name.rb ...]
set -uo pipefail

problems=0
fail() {
  echo "FAIL $1: $2"
  problems=$((problems + 1))
}

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

if [ $# -eq 0 ]; then set -- Casks/*.rb; fi

for cask in "$@"; do
  name=$(basename "$cask" .rb)
  version=$(sed -n 's/^  version "\(.*\)"$/\1/p' "$cask")
  sha256=$(sed -n 's/^  sha256 "\(.*\)"$/\1/p' "$cask")
  url=$(sed -n 's/^  url "\(.*\)"$/\1/p' "$cask" | head -n 1)
  repo=$(printf '%s\n' "$url" | sed -n 's#^https://github.com/\([^/]*/[^/]*\)/releases/download/.*#\1#p')
  file=$(basename "${url//\#\{version\}/$version}")
  if [ -z "$version" ] || [ -z "$sha256" ] || [ -z "$repo" ]; then
    fail "$name" "could not read version, sha256 or a GitHub release url from $cask"
    continue
  fi

  latest=$(gh api "repos/$repo/releases/latest" --jq .tag_name) || latest=""
  echo "$name: cask $version, latest release of $repo: ${latest:-unreadable}"
  if [ "v$version" != "$latest" ]; then
    fail "$name" "the cask installs $version; the latest release of $repo is ${latest:-unreadable}"
    continue
  fi

  if gh release download "$latest" -R "$repo" --pattern SHA256SUMS --output "$work/$name.sums" 2>/dev/null; then
    released=$(awk -v f="$file" '$2 == f || $2 == "*" f { print $1 }' "$work/$name.sums")
    if [ "$released" != "$sha256" ]; then
      fail "$name" "the cask's sha256 is $sha256; SHA256SUMS of $latest gives ${released:-no line} for $file"
    fi
  else
    fail "$name" "$latest of $repo has no readable SHA256SUMS"
  fi

  if ! assets=$(gh release view "$latest" -R "$repo" --json assets --jq '.assets[].name'); then
    fail "$name" "could not list the assets of $latest of $repo"
    continue
  fi
  if printf '%s\n' "$assets" | grep -qx 'appcast.xml'; then
    if gh release download "$latest" -R "$repo" --pattern appcast.xml --output "$work/$name.appcast" 2>/dev/null; then
      offered=$(sed -n 's:.*<sparkle\:shortVersionString>\(.*\)</sparkle\:shortVersionString>.*:\1:p' "$work/$name.appcast" | head -n 1)
      echo "$name: appcast of $latest offers ${offered:-nothing}"
      [ "$offered" = "$version" ] || fail "$name" "the appcast of $latest offers ${offered:-nothing}; the cask installs $version"
    else
      fail "$name" "the appcast of $latest could not be downloaded"
    fi
  fi
done

if [ "$problems" -gt 0 ]; then
  echo "$problems problem(s)"
  exit 1
fi
echo "Every cask installs its repository's latest release."
