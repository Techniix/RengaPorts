#!/bin/bash
# Adds packages to the RengaPorts package repository (or removes them) and
# publishes it.
#
#   tools/update-repo.sh [--no-push] [--force] [--allow-non-recipe=<name>[,<name>...]]
#                        [--init] <package.hpkg>...
#   tools/update-repo.sh --remove [--no-push] [--force] [--backup-dir=<dir>]
#                        <file-or-name-version>...
#   tools/update-repo.sh --info <package.hpkg>...   name version arch vendor marker
#   tools/update-repo.sh --vercmp <a> <b>           <, = or > (Haiku order)
#
# The repository lives on the "packages" branch (served by GitHub Pages at
# https://techniix.github.io/RengaPorts/x86_64/current). Each package
# replaces the published versions of the same package name; the index is
# rebuilt with package_repo; the branch is then pushed as one parentless
# commit, so its history does not grow with every package version. The
# recipes on "main" are not touched.
#
# Guards (HaikuPorter or a stray run must never replace Renga's work):
#   - the current packages branch must be fetched; if that fails the script
#     stops. Only --init starts a repository from nothing, and only when
#     origin has no packages branch at all.
#   - each package's name, version, revision, architecture and vendor are
#     read from the .hpkg itself (package_repo), not from its file name.
#     Refused: a name outside [a-z0-9_.+] (Haiku allows more, but the name
#     goes into file names here); a vendor other than "Techniix" (always); a version-revision
#     lower than or equal to the published one of that name; a package with
#     no recipe on origin/main (<category>/<port>/<port>-<version>.recipe
#     that is the package or declares it as PROVIDES_<sub>), or whose
#     revision is not that recipe's REVISION. --force overrides only the
#     version and revision checks, with a warning.
#   - the Renga package marker (Techniix/haiku docs/design/
#     renga-package-boundary.md, M-4): a package must provide
#     "renga_package" (marker "marked" in --info), which is what makes it a
#     Renga package for Renga's package tools. Refused: a package from a
#     recipe without it, and any package that requires it ("requires-marker":
#     nothing may require the marker, it must never affect solving). A
#     package made outside RengaPorts (NON_RECIPE) without it only gets a
#     warning until MARKER_STRICT_FROM, so the OpenCE import keeps working
#     until OpenCE's packaging adds the marker; from that date on it is
#     refused too (RENGA_MARKER_TODAY moves "today" in test mode only).
#     --force overrides none of these.
#   - packages that have no recipe by design need --allow-non-recipe=<name>
#     naming each of them, and only names in NON_RECIPE below can be named.
#   - a "replaces: old -> new" line for every package and a "removes:" line
#     for every file taken out of the repository.
#   - the push is --force-with-lease against the packages commit fetched at
#     the start: a push by the import workflow or another run in between
#     makes this one fail instead of being overwritten. Run it again then.
#
# --remove takes published packages out through the same path (fetch,
# lease, index rebuild). Each argument is a published file name (with or
# without .hpkg, or a path ending in one) or <name>-<version>-<revision>, as
# the package's contents say. Refused: an argument that matches no published
# package; removing the last published version of a package that has a
# recipe on origin/main (once published, a recipe package stays published;
# --force overrides with a warning). Packages made outside RengaPorts
# (NON_RECIPE) and packages with no recipe may be removed entirely. Every
# file gets a "removes:" line. Before the push, the removed files are saved
# to a backup directory (--backup-dir, else $RENGA_REPO_BACKUP, else
# ~/renga-repo-removed/<YYYY-MM-DD>), and the push happens only once every
# copy compares equal; publishing them again undoes the removal (--force if
# a newer version of the name is published). --no-push removes nothing from
# origin and makes no backup.
#
# package_repo: on Renga it is in the PATH; on a Linux host, tools/host/
# package_repo (or PACKAGE_REPO pointing at the one from a Renga build tree,
# generated.x86_64/objects/linux/x86_64/release/tools/package_repo/).
set -euo pipefail

die() { echo "ERROR: $*" >&2; exit 1; }
warn() { echo "WARNING: $*" >&2; }

# Packages that are not built from a RengaPorts recipe, with where they come
# from. Accepted only when named in --allow-non-recipe=<name>,... (and still
# checked for vendor and version), so that publishing them is always a
# deliberate step for exactly those names.
NON_RECIPE=(
  # The Renga system packages, made by the Renga build (build/jam/packages/
  # in Techniix/haiku: Haiku, HaikuDevel, HaikuLoader, HaikuDataTranslators,
  # HaikuExtras, HaikuSource) for the system update path. The bootstrap
  # build's package (build/jam/packages/HaikuBootstrap) is also named
  # "haiku"; this script does not tell it apart, so never pass one (publish
  # only the packages of a renga-* image build). Not listed on purpose, so they
  # stay refused: haiku_unittests, haiku_cross_devel*, the secondary-
  # architecture packages (haiku_<arch>, haiku_<arch>_devel; x86_64 Renga
  # builds none), and webpositive, netfs, userland_fs and makefile_engine
  # (they ship inside the image, not through this repository).
  "haiku"
  "haiku_devel"
  "haiku_loader"
  "haiku_datatranslators"
  "haiku_extras"
  "haiku_source"
  # Renga's Wayland compatibility package (build/jam/packages/RengaWayland).
  "renga_wayland"
  # OpenCE, imported from the releases of Techniix/OpenCE_HaikuOS by
  # .github/workflows/import-opence.yml (checked against SHA256SUMS there).
  "opence"
)
VENDOR="Techniix"
# From this date (UTC, YYYY-MM-DD) a NON_RECIPE package without the marker is
# refused instead of warned about. Only in test mode (RENGA_UPDATE_REPO_TEST=1,
# set by tools/tests/test-update-repo.sh) does RENGA_MARKER_TODAY override
# "today"; a normal run always uses the real date.
MARKER_STRICT_FROM="2027-01-15"
today="$(date -u +%Y-%m-%d)"
if [ "${RENGA_UPDATE_REPO_TEST:-}" = 1 ] && [ -n "${RENGA_MARKER_TODAY:-}" ]; then
  today="$RENGA_MARKER_TODAY"
fi

top="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
push=1 force=0 init=0 mode=publish
backup="${RENGA_REPO_BACKUP:-$HOME/renga-repo-removed/$(date +%Y-%m-%d)}"
declare -A allowed=()
while [ $# -gt 0 ]; do
  case "$1" in
    --no-push) push=0 ;;
    --force) force=1 ;;
    --allow-non-recipe=*)
      IFS=, read -r -a list <<< "${1#*=}"
      for a in "${list[@]}"; do
        [ -n "$a" ] || continue
        known=0
        for p in "${NON_RECIPE[@]}"; do [ "$a" = "$p" ] && known=1; done
        [ "$known" = 1 ] || die "--allow-non-recipe: $a is not a package made outside RengaPorts (NON_RECIPE: ${NON_RECIPE[*]})."
        allowed[$a]=1
      done ;;
    --allow-non-recipe) die "--allow-non-recipe needs the names: --allow-non-recipe=<name>[,<name>...]" ;;
    --init) init=1 ;;
    --info) mode=info ;;
    --remove) mode=remove ;;
    --backup-dir=*) backup="${1#*=}"; [ -n "$backup" ] || die "--backup-dir= needs a directory" ;;
    --vercmp) mode=vercmp ;;
    --) shift; break ;;
    -*) die "unknown option $1" ;;
    *) break ;;
  esac
  shift
done
[ $# -gt 0 ] || die "usage: $0 [--no-push] [--force] [--allow-non-recipe=<name>,...] [--init] <package.hpkg>... | --remove [--no-push] [--force] [--backup-dir=<dir>] <file-or-name-version>..."
if [ "$mode" = remove ]; then
  [ "$init" = 0 ] || die "--remove and --init do not go together."
  [ ${#allowed[@]} -eq 0 ] || die "--allow-non-recipe is for publishing, not --remove."
fi

# natural <a> <b>: -1, 0 or 1, numeric-aware (runs of digits by value, so
# "01" equals "1"), as Haiku's NaturalCompare (a numeric-sorting collator).
# vercmp <a> <b>: <, = or > for Haiku versions, as BPackageVersion::Compare:
# [<major>[.<minor>[.<micro>]]][~<pre-release>][-<revision>], lowercased;
# major, minor, micro, then pre-release (none is greater than any), then the
# revision (0 when there is no "-").
vercmp() {
  awk -v a="$1" -v b="$2" '
    function natural(x, y,   cx, cy, nx, ny) {
      while (x != "" || y != "") {
        if (x == "") return -1
        if (y == "") return 1
        if (match(x, /^[0-9]+/)) { cx = substr(x, 1, RLENGTH); x = substr(x, RLENGTH + 1); nx = 1 }
        else { match(x, /^[^0-9]+/); cx = substr(x, 1, RLENGTH); x = substr(x, RLENGTH + 1); nx = 0 }
        if (match(y, /^[0-9]+/)) { cy = substr(y, 1, RLENGTH); y = substr(y, RLENGTH + 1); ny = 1 }
        else { match(y, /^[^0-9]+/); cy = substr(y, 1, RLENGTH); y = substr(y, RLENGTH + 1); ny = 0 }
        if (nx && ny) {
          sub(/^0+/, "", cx); sub(/^0+/, "", cy)
          if (length(cx) != length(cy)) return length(cx) < length(cy) ? -1 : 1
          if (cx != cy) return cx < cy ? -1 : 1
        } else if (nx != ny) return nx ? -1 : 1
        else if (cx != cy) return cx < cy ? -1 : 1
      }
      return 0
    }
    function parse(v, r,   i) {
      v = tolower(v)
      r["rev"] = 0
      if ((i = match(v, /-[^-]*$/))) { r["rev"] = substr(v, i + 1) + 0; v = substr(v, 1, i - 1) }
      r["pre"] = ""
      if ((i = match(v, /~[^~]*$/))) { r["pre"] = substr(v, i + 1); v = substr(v, 1, i - 1) }
      r["major"] = v; r["minor"] = ""; r["micro"] = ""
      if ((i = index(v, "."))) {
        r["major"] = substr(v, 1, i - 1); v = substr(v, i + 1)
        if ((i = index(v, "."))) { r["minor"] = substr(v, 1, i - 1); r["micro"] = substr(v, i + 1) }
        else r["minor"] = v
      }
    }
    function cmp(   d) {
      if ((d = natural(A["major"], B["major"]))) return d
      if ((d = natural(A["minor"], B["minor"]))) return d
      if ((d = natural(A["micro"], B["micro"]))) return d
      if (A["pre"] == "" && B["pre"] != "") return 1
      if (A["pre"] != "" && B["pre"] == "") return -1
      if ((d = natural(A["pre"], B["pre"]))) return d
      return A["rev"] < B["rev"] ? -1 : A["rev"] > B["rev"] ? 1 : 0
    }
    BEGIN { parse(a, A); parse(b, B); d = cmp(); print (d < 0 ? "<" : (d > 0 ? ">" : "=")) }'
}
if [ "$mode" = vercmp ]; then
  [ $# -eq 2 ] || die "usage: $0 --vercmp <a> <b>"
  vercmp "$1" "$2"
  exit 0
fi

package_repo="${PACKAGE_REPO:-package_repo}"
command -v "$package_repo" >/dev/null || die "package_repo not found (set PACKAGE_REPO)."

tmp="$(mktemp -d)"
work="$tmp/packages"
cleanup() {
  git -C "$top" worktree remove --force "$work" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT

# meta <file>: "name version architecture vendor marker" from the package
# itself (marker: marked, unmarked or requires-marker)
# (a one-package repository made with package_repo, then listed). The
# repository is written next to its repo.info, hence the copy.
# (Called in $(...): each call gets its own directory and removes it.)
meta() {
  local d
  d="$(mktemp -d "$tmp/meta.XXXXXX")" || die "mktemp failed"
  cp "$tmp/repo.info" "$d/repo.info" || die "cannot copy repo.info"
  if ! "$package_repo" create -q "$d/repo.info" "$1" >/dev/null 2>"$d/err"; then
    # package_repo itself takes only packages of the repository's vendor
    if grep -q "unexpected vendor" "$d/err"; then
      echo "REFUSED: $1: $(grep -m 1 "unexpected vendor" "$d/err") (built with HaikuPorts' settings, or not built by Renga)." >&2
      die "nothing published (see REFUSED above)."
    fi
    die "$1: package_repo cannot read it: $(tail -n 1 "$d/err")"
  fi
  "$package_repo" list -v "$d/repo" | awk '
    /^packages:/ { p = 1 }
    p && /^\tname: / { n = $2 }
    p && /^\tversion: / && v == "" { v = $2 }
    p && /^\tarchitecture: / && a == "" { a = $2 }
    p && /^\tvendor: / && ven == "" { sub(/^\tvendor: /, ""); ven = $0 }
    p && /^\tprovides: renga_package( |$)/ { mk = 1 }
    p && /^\trequires: renga_package([ <>=!]|$)/ { rq = 1 }
    END { if (n == "" || v == "" || a == "") exit 1; gsub(/ /, "_", ven)
      print n, v, a, ven, (rq ? "requires-marker" : (mk ? "marked" : "unmarked")) }' ||
    die "$1: no name, version or architecture in it"
  rm -rf "$d"
}

# valid_name <name>: package names go into file and path names here
valid_name() { [[ "$1" =~ ^[a-z0-9_][a-z0-9_.+]*$ ]]; }

if [ "$mode" = info ]; then
  cp "$top/repository/x86_64/repo.info" "$tmp/repo.info"
  for f; do meta "$f" || exit 1; done
  exit 0
fi

# The recipes: origin/main as it is now, not the local checkout.
git -C "$top" fetch -q origin main || die "fetching origin main failed; not publishing."
main="$(git -C "$top" rev-parse FETCH_HEAD)"
git -C "$top" show "$main:repository/x86_64/repo.info" > "$tmp/repo.info" ||
  die "origin/main has no repository/x86_64/repo.info"

# The published repository: its current commit, which the push leases.
if [ "$init" = 1 ]; then
  rc=0; git -C "$top" ls-remote --exit-code -q origin refs/heads/packages >/dev/null || rc=$?
  case $rc in
    2) ;;
    0) die "--init: origin already has a packages branch; never start it over." ;;
    *) die "--init: cannot reach origin (git ls-remote exit $rc)." ;;
  esac
  lease="refs/heads/packages:"
  git -C "$top" worktree add -q --force --detach "$work" "$main"
  git -C "$work" checkout -q --orphan packages-init
  git -C "$work" rm -rq --cached . >/dev/null 2>&1 || true
  find "$work" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
  warn "--init: starting a new, empty repository."
else
  git -C "$top" fetch -q origin packages ||
    die "fetching the packages branch failed; not publishing (a repository built from nothing would drop every published package; --init is only for a first publish)."
  base="$(git -C "$top" rev-parse FETCH_HEAD)"
  lease="refs/heads/packages:$base"
  git -C "$top" worktree add -q --force --detach "$work" "$base"
fi

repo_dir="$work/x86_64/current"
mkdir -p "$repo_dir/packages"
cp "$tmp/repo.info" "$repo_dir/repo.info"

# recipe_for <name> <version>: the recipe on origin/main that makes this
# package: <port>-<version>.recipe for name <port>, or one that declares
# PROVIDES_<sub> for name <port>_<sub>.
main_recipes="$(git -C "$top" ls-tree -r --name-only "$main" |
  awk -F/ 'NF == 3 && $1 ~ /-/ && $1 !~ /^\./ && $3 ~ /\.recipe$/')"
recipe_for() {
  local name="$1" version="$2" r base sub
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    base="${r##*/}"; base="${base%.recipe}"
    [ "${base#*-}" = "$version" ] || continue
    base="${base%%-*}"
    if [ "$name" = "$base" ]; then echo "$r"; return 0; fi
    case "$name" in
      "${base}_"*)
        sub="${name#"${base}"_}"
        if git -C "$top" show "$main:$r" | grep -q "^PROVIDES_${sub}="; then echo "$r"; return 0; fi ;;
    esac
  done <<< "$main_recipes"
  return 1
}

non_recipe() {
  local p
  for p in "${NON_RECIPE[@]}"; do [ "$1" = "$p" ] && return 0; done
  return 1
}

# The published packages, by name (from their contents).
declare -A pub_file pub_version pub_meta
shopt -s nullglob
for f in "$repo_dir"/packages/*.hpkg; do
  m="$(meta "$f")" || exit 1
  read -r n v _ _ <<< "$m"
  valid_name "$n" || die "published $(basename "$f") has an invalid package name \"$n\"; fix the repository by hand."
  pub_file[$n]="${pub_file[$n]:+${pub_file[$n]}$'\n'}$(basename "$f")"
  pub_meta[$(basename "$f")]="$n $v"
  if [ -z "${pub_version[$n]:-}" ] || [ "$(vercmp "$v" "${pub_version[$n]}")" = ">" ]; then
    pub_version[$n]="$v"
  fi
done

# has_recipe <name>: does any recipe on origin/main make a package of this
# name (any version)?
has_recipe() {
  local r base
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    base="${r##*/}"; base="${base%%-*}"
    [ "$1" = "$base" ] && return 0
    case "$1" in
      "${base}_"*) git -C "$top" show "$main:$r" | grep -q "^PROVIDES_${1#"${base}"_}=" && return 0 ;;
    esac
  done <<< "$main_recipes"
  return 1
}

refused=0
refuse() { echo "REFUSED: $*" >&2; refused=1; }
added=()
removed=()
if [ "$mode" = remove ]; then
  declare -A gone gone_names
  for a in "$@"; do
    b="$(basename "$a")"; b="${b%.hpkg}"
    f=""
    for p in "${!pub_meta[@]}"; do
      read -r n v <<< "${pub_meta[$p]}"
      if [ "$p" = "$b.hpkg" ] || [ "$b" = "$n-$v" ]; then f="$p"; break; fi
    done
    if [ -z "$f" ]; then
      refuse "$a: no such package in the repository (give a published file name or <name>-<version>-<revision>)."
      continue
    fi
    gone[$f]=1
    read -r n _ <<< "${pub_meta[$f]}"
    gone_names[$n]=1
  done
  for n in "${!gone_names[@]}"; do
    left=0
    while IFS= read -r f; do [ -n "${gone[$f]:-}" ] || left=$((left + 1)); done <<< "${pub_file[$n]}"
    [ "$left" = 0 ] || continue
    if non_recipe "$n"; then
      echo "note: every version of $n goes (made outside RengaPorts, NON_RECIPE)."
    elif has_recipe "$n"; then
      if [ "$force" = 1 ]; then
        warn "--force: removing the last published version of $n, which has a recipe on main."
      else
        refuse "$n: this would remove its last published version, and it has a recipe on main (a recipe package stays published; --force to remove it anyway)."
      fi
    else
      echo "note: every version of $n goes (no recipe on main)."
    fi
  done
  [ "$refused" = 0 ] || die "nothing removed (see REFUSED above)."
  mkdir -p "$tmp/removed"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    cp "$repo_dir/packages/$f" "$tmp/removed/$f"
    rm -f "$repo_dir/packages/$f"
    echo "removes: x86_64/current/packages/$f (${pub_meta[$f]})"
    removed+=("$f")
  done < <(printf '%s\n' "${!gone[@]}" | sort)
fi

if [ "$mode" = publish ]; then
# Check every package before changing anything.
declare -A seen
names=() files=() targets=() ports=()
for pkg in "$@"; do
  [ -f "$pkg" ] || die "no such file: $pkg"
  m="$(meta "$pkg")" || exit 1
  read -r name version arch vendor marker <<< "$m"
  label="$(basename "$pkg") ($name $version $arch)"
  if ! valid_name "$name"; then
    refuse "$(basename "$pkg"): package name \"$name\" is not [a-z0-9_.+] only."
    continue
  fi
  case "$arch" in
    x86_64|any) ;;
    *) refuse "$label: architecture $arch; only x86_64 or any packages belong in this repository." ;;
  esac
  [ "$vendor" = "$VENDOR" ] || refuse "$label: vendor \"${vendor//_/ }\", not \"$VENDOR\" (built with HaikuPorts' settings, or not built by Renga)."
  case "$marker" in
    marked) ;;
    requires-marker) refuse "$label: requires renga_package; nothing may require the Renga package marker (it must never affect solving)." ;;
    *)
      if non_recipe "$name" && [[ "$today" < "$MARKER_STRICT_FROM" ]]; then
        warn "$label: does not provide renga_package (the Renga package marker); a package made outside RengaPorts is accepted without it until $MARKER_STRICT_FROM."
      else
        refuse "$label: does not provide renga_package, the Renga package marker (add \"renga_package = 1\" to every PROVIDES of its recipe; docs/PORTING-TO-RENGA.md)."
      fi ;;
  esac
  [ -z "${seen[$name]:-}" ] || refuse "$label: $name is given twice."
  seen[$name]=1
  old="${pub_version[$name]:-}"
  if [ -n "$old" ]; then
    c="$(vercmp "$version" "$old")"
    if [ "$c" != ">" ]; then
      if [ "$force" = 1 ]; then
        warn "--force: $label is $([ "$c" = "=" ] && echo "the same version as" || echo "OLDER than") the published $name $old; publishing it anyway."
      else
        refuse "$label: not newer than the published $name $old (--force to publish it anyway)."
      fi
    fi
  fi
  port=""
  if recipe="$(recipe_for "$name" "${version%-*}")"; then
    port="${recipe##*/}"; port="${port%%-*}"	# the recipe's port name
    want="$(git -C "$top" show "$main:$recipe" | sed -n 's/^REVISION="\{0,1\}\([0-9]*\)"\{0,1\}[[:space:]]*$/\1/p' | head -n 1)"
    if [ "$want" != "${version##*-}" ]; then
      if [ "$force" = 1 ]; then
        warn "--force: $label has revision ${version##*-}, main's $recipe has REVISION $want; publishing it anyway."
      else
        refuse "$label: revision ${version##*-}, but main's $recipe has REVISION \"$want\" (not built from main's recipe; --force to publish it anyway)."
      fi
    fi
  elif non_recipe "$name"; then
    [ -n "${allowed[$name]:-}" ] ||
      refuse "$label: no recipe on RengaPorts main; $name is made outside RengaPorts (NON_RECIPE), publish it with --allow-non-recipe=$name."
  else
    refuse "$label: no recipe for $name ${version%-*} on RengaPorts main (<category>/<port>/<port>-${version%-*}.recipe); never publish a package built from another tree's recipe."
  fi
  names+=("$name"); files+=("$pkg"); targets+=("$name-$version-$arch.hpkg"); ports+=("$port")
done
[ "$refused" = 0 ] || die "nothing published (see REFUSED above)."

for i in "${!names[@]}"; do
  name="${names[$i]}" target="${targets[$i]}"
  if [ -n "${pub_file[$name]:-}" ]; then
    while IFS= read -r f; do
      echo "replaces: $f -> $target"
      rm -f "$repo_dir/packages/$f"
      echo "removes: x86_64/current/packages/$f"
    done <<< "${pub_file[$name]}"
  else
    echo "replaces: (none; first $name in the repository) -> $target"
  fi
  cp "${files[$i]}" "$repo_dir/packages/$target"
  added+=("$name")
done
# A port's other published packages that this run leaves at their old version.
for i in "${!names[@]}"; do
  port="${ports[$i]}"; [ -n "$port" ] || continue
  for n in "${!pub_file[@]}"; do
    [ -z "${seen[$n]:-}" ] || continue
    case "$n" in "$port"|"${port}_"*) warn "$n ${pub_version[$n]} of the same port is not in this run; it stays published as it is." ;; esac
  done
done 2>&1 | sort -u >&2
fi

packages=("$repo_dir"/packages/*.hpkg)
[ ${#packages[@]} -gt 0 ] || die "the repository has no packages."
rm -f "$repo_dir/repo" "$repo_dir/repo.sha256"
"$package_repo" create -q "$repo_dir/repo.info" "${packages[@]}"
[ -f "$repo_dir/repo" ] || die "package_repo didn't write $repo_dir/repo."
sha256sum "$repo_dir/repo" | cut -d' ' -f1 > "$repo_dir/repo.sha256"

# Plain package list for browsers (GitHub Pages has no directory listings).
{
  echo "<!DOCTYPE html><meta charset=utf-8><title>RengaPorts packages (x86_64)</title>"
  echo "<h1>RengaPorts packages (x86_64)</h1>"
  echo "<p>For Renga. Add this repository with:<br><code>pkgman add-repo https://techniix.github.io/RengaPorts/x86_64/current</code></p><ul>"
  for p in "${packages[@]}"; do
    f="$(basename "$p")"
    echo "<li><a href=\"packages/$f\">$f</a></li>"
  done
  echo "</ul>"
} > "$repo_dir/index.html"
touch "$work/.nojekyll"

if [ "$mode" = remove ]; then
  if [ "$push" = 0 ]; then
    echo "backup: none with --no-push (a real run saves the ${#removed[@]} removed files to $backup first)."
  else
    mkdir -p "$backup" || die "cannot create the backup directory $backup; nothing removed."
    for f in "${removed[@]}"; do
      if [ -e "$backup/$f" ]; then
        cmp -s "$tmp/removed/$f" "$backup/$f" ||
          die "$backup/$f exists and differs; nothing removed (choose another --backup-dir)."
      else
        cp "$tmp/removed/$f" "$backup/$f"
      fi
      cmp -s "$tmp/removed/$f" "$backup/$f" || die "the backup of $f in $backup does not compare equal; nothing removed."
    done
    echo "backup: $backup (${#removed[@]} files; publish them again with tools/update-repo.sh to undo)"
  fi
fi

if [ "$push" = 0 ]; then
  out="$(mktemp -d)"
  cp -a "$work/." "$out/"
  rm -rf "$out/.git"
  echo "Repository updated in $out (not pushed)."
  exit 0
fi

git -C "$work" add -A
tree="$(git -C "$work" write-tree)"
if [ "$mode" = remove ]; then msg="Remove ${removed[*]}"; else msg="Update ${added[*]}"; fi
commit="$(git -C "$work" commit-tree "$tree" -m "$msg")"
git -C "$top" push -q --force-with-lease="$lease" origin "$commit:refs/heads/packages" ||
  die "push refused: the packages branch changed since it was fetched (the import workflow or another run published meanwhile), or origin cannot be reached. Nothing was overwritten; run this again."
if [ "$mode" = remove ]; then
  echo "Published the removal. Renga sees it on the next 'pkgman refresh'; the files are in $backup."
else
  echo "Published. Renga picks it up on the next 'pkgman refresh' or update."
fi
