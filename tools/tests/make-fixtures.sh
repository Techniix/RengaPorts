#!/bin/bash
# Makes the small test packages in fixtures/ for test-update-repo.sh. They
# are committed, so the test needs only tools/host/package_repo; run this
# only to change them, with PACKAGE pointing at the "package" tool of a Renga
# build tree (generated.x86_64/objects/linux/x86_64/release/tools/package/
# package; it needs that tree's objects/linux/lib in LD_LIBRARY_PATH).
#
#   PACKAGE=<package tool> tools/tests/make-fixtures.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
package="${PACKAGE:?set PACKAGE to the Haiku package tool}"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# mkpkg <file name> <name> <version-revision> <vendor> [<marker>]
# <marker>: "marked" (default: provides renga_package = 1, as every RengaPorts
# recipe does), "unmarked", or "requires" (marked, and requires the marker)
mkpkg() {
  local provides="$2 = $3" requires=""
  case "${5:-marked}" in
    marked) provides="$provides renga_package = 1" ;;
    requires) provides="$provides renga_package = 1"; requires="requires		{ renga_package }" ;;
    unmarked) ;;
  esac
  local d="$tmp/$1"
  mkdir -p "$d/root/data/fixture"
  echo "$2 $3" > "$d/root/data/fixture/$2"
  cat > "$d/info" <<INFO
name			$2
version			$3
architecture	x86_64
summary			"update-repo.sh test package"
description		"A package for tools/tests/test-update-repo.sh."
packager		"$4"
vendor			"$4"
copyrights		{ "2026 Techniix" }
licenses		{ "MIT" }
provides		{ $provides }
$requires
INFO
  rm -f "$here/fixtures/$1"
  (cd "$d/root" && "$package" create -q -i "$d/info" "$here/fixtures/$1")
}

mkdir -p "$here/fixtures"
mkpkg testport-1.0-100-x86_64.hpkg testport 1.0-100 Techniix
mkpkg testport-1.0-99-x86_64.hpkg testport 1.0-99 Techniix
mkpkg testport-1.0-101-x86_64.hpkg testport 1.0-101 Techniix
mkpkg testport-1.0-102-x86_64.hpkg testport 1.0-102 Techniix
mkpkg testport_devel-1.0-101-x86_64.hpkg testport_devel 1.0-101 Techniix
mkpkg testport_extra-1.0-101-x86_64.hpkg testport_extra 1.0-101 Techniix
# the vendor HaikuPorter writes with HaikuPorts' settings; the test gives it
# testport's file name, so only the package's contents can tell
mkpkg vendor-testport-1.0-101-x86_64.hpkg testport 1.0-101 "Haiku Project"
mkpkg orphan-1.0-1-x86_64.hpkg orphan 1.0-1 Techniix
# OpenCE's release assets carry no marker yet (NON_RECIPE: a warning until
# MARKER_STRICT_FROM in update-repo.sh)
mkpkg opence-13-1-x86_64.hpkg opence 13-1 Techniix unmarked
mkpkg opence-14-1-x86_64.hpkg opence 14-1 Techniix unmarked
# an "opence" release asset that is really a system package
mkpkg fake-opence-haiku_loader.hpkg haiku_loader r1~beta6_hrev60381_999-1 Techniix unmarked
# the Renga package marker (M-4): a recipe package built without it (from a
# recipe before the marker), and one that requires it
mkpkg unmarked-testport-1.0-101-x86_64.hpkg testport 1.0-101 Techniix unmarked
mkpkg requires-marker-testport-1.0-101-x86_64.hpkg testport 1.0-101 Techniix requires
# a name outside [a-z0-9_.+] that Haiku accepts (it lowercases names)
mkpkg badname-1.0-101-x86_64.hpkg "test@port" 1.0-101 Techniix
ls -l "$here/fixtures"
