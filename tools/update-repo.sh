#!/bin/bash
# Adds packages to the RengaPorts package repository and publishes it.
#
#   tools/update-repo.sh [--no-push] [--force] [--allow-non-recipe] [--init]
#                        <package.hpkg>...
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
#     Refused: a vendor other than "Techniix" (always); a version-revision
#     lower than or equal to the published one of that name; a package with
#     no recipe on origin/main (<category>/<port>/<port>-<version>.recipe
#     that is the package or declares it as PROVIDES_<sub>), or whose
#     revision is not that recipe's REVISION. --force overrides only the
#     version and revision checks, with a warning.
#   - packages that have no recipe by design need --allow-non-recipe, and
#     even then only the names in NON_RECIPE below are accepted.
#   - a "replaces: old -> new" line for every package and a "removes:" line
#     for every file taken out of the repository.
#   - the push is --force-with-lease against the packages commit fetched at
#     the start: a push by the import workflow or another run in between
#     makes this one fail instead of being overwritten. Run it again then.
#
# package_repo: on Renga it is in the PATH; on a Linux host, tools/host/
# package_repo (or PACKAGE_REPO pointing at the one from a Renga build tree,
# generated.x86_64/objects/linux/x86_64/release/tools/package_repo/).
set -euo pipefail

die() { echo "ERROR: $*" >&2; exit 1; }
warn() { echo "WARNING: $*" >&2; }

# Packages that are not built from a RengaPorts recipe, with where they come
# from. Accepted only with --allow-non-recipe (and still checked for vendor
# and version), so that publishing them is always a deliberate step.
NON_RECIPE=(
  # The Renga system packages, made by the Renga build (jam, build/jam in
  # Techniix/haiku) for the system update path.
  "haiku"
  "haiku_*"
  # Renga's Wayland compatibility package, made by the same build.
  "renga_wayland"
  # OpenCE, imported from the releases of Techniix/OpenCE_HaikuOS by
  # .github/workflows/import-opence.yml (checked against SHA256SUMS there).
  "opence"
)
VENDOR="Techniix"

top="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
push=1 force=0 allow_non_recipe=0 init=0
while [ $# -gt 0 ]; do
  case "$1" in
    --no-push) push=0 ;;
    --force) force=1 ;;
    --allow-non-recipe) allow_non_recipe=1 ;;
    --init) init=1 ;;
    --) shift; break ;;
    -*) die "unknown option $1" ;;
    *) break ;;
  esac
  shift
done
[ $# -gt 0 ] || die "usage: $0 [--no-push] [--force] [--allow-non-recipe] [--init] <package.hpkg>..."
package_repo="${PACKAGE_REPO:-package_repo}"
command -v "$package_repo" >/dev/null || die "package_repo not found (set PACKAGE_REPO)."

tmp="$(mktemp -d)"
work="$tmp/packages"
cleanup() {
  git -C "$top" worktree remove --force "$work" 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT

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

# meta <file>: "name version architecture vendor" from the package itself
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
    END { if (n == "" || v == "" || a == "") exit 1; gsub(/ /, "_", ven); print n, v, a, ven }' ||
    die "$1: no name, version or architecture in it"
  rm -rf "$d"
}

# vercmp <a> <b>: prints <, = or > for Haiku version-revision strings
# (<version>-<revision>). Versions compare as GNU sort -V does (numbers by
# value, "~" before anything, as Haiku's pre-release); equal versions by
# revision as a number.
vercmp() {
  local av="${1%-*}" ar="${1##*-}" bv="${2%-*}" br="${2##*-}"
  if [ "$av" = "$bv" ]; then
    if [ "$ar" -lt "$br" ]; then echo "<"; elif [ "$ar" -gt "$br" ]; then echo ">"; else echo "="; fi
  elif [ "$(printf '%s\n%s\n' "$av" "$bv" | sort -V | head -n 1)" = "$av" ]; then echo "<"
  else echo ">"; fi
}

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
  for p in "${NON_RECIPE[@]}"; do
    # shellcheck disable=SC2053	# a pattern on purpose
    [[ "$1" == $p ]] && return 0
  done
  return 1
}

# The published packages, by name (from their contents).
declare -A pub_file pub_version
shopt -s nullglob
for f in "$repo_dir"/packages/*.hpkg; do
  m="$(meta "$f")" || exit 1
  read -r n v _ _ <<< "$m"
  pub_file[$n]="${pub_file[$n]:+${pub_file[$n]} }$(basename "$f")"
  if [ -z "${pub_version[$n]:-}" ] || [ "$(vercmp "$v" "${pub_version[$n]}")" = ">" ]; then
    pub_version[$n]="$v"
  fi
done

# Check every package before changing anything.
refused=0
refuse() { echo "REFUSED: $*" >&2; refused=1; }
declare -A seen
names=() files=() targets=() ports=()
for pkg in "$@"; do
  [ -f "$pkg" ] || die "no such file: $pkg"
  m="$(meta "$pkg")" || exit 1
  read -r name version arch vendor <<< "$m"
  label="$(basename "$pkg") ($name $version $arch)"
  case "$arch" in
    x86_64|any) ;;
    *) refuse "$label: architecture $arch; only x86_64 or any packages belong in this repository." ;;
  esac
  [ "$vendor" = "$VENDOR" ] || refuse "$label: vendor \"${vendor//_/ }\", not \"$VENDOR\" (built with HaikuPorts' settings, or not built by Renga)."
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
    port="${recipe%/*}"
    want="$(git -C "$top" show "$main:$recipe" | sed -n 's/^REVISION="\{0,1\}\([0-9]*\)"\{0,1\}[[:space:]]*$/\1/p' | head -n 1)"
    if [ "$want" != "${version##*-}" ]; then
      if [ "$force" = 1 ]; then
        warn "--force: $label has revision ${version##*-}, main's $recipe has REVISION $want; publishing it anyway."
      else
        refuse "$label: revision ${version##*-}, but main's $recipe has REVISION \"$want\" (not built from main's recipe; --force to publish it anyway)."
      fi
    fi
  elif non_recipe "$name"; then
    [ "$allow_non_recipe" = 1 ] ||
      refuse "$label: no recipe on RengaPorts main; $name is made outside RengaPorts (NON_RECIPE), publish it with --allow-non-recipe."
  else
    refuse "$label: no recipe for $name ${version%-*} on RengaPorts main (<category>/<port>/<port>-${version%-*}.recipe); never publish a package built from another tree's recipe."
  fi
  names+=("$name"); files+=("$pkg"); targets+=("$name-$version-$arch.hpkg"); ports+=("$port")
done
[ "$refused" = 0 ] || die "nothing published (see REFUSED above)."

added=()
for i in "${!names[@]}"; do
  name="${names[$i]}" target="${targets[$i]}"
  if [ -n "${pub_file[$name]:-}" ]; then
    for f in ${pub_file[$name]}; do
      echo "replaces: $f -> $target"
      rm -f "$repo_dir/packages/$f"
      echo "removes: x86_64/current/packages/$f"
    done
  else
    echo "replaces: (none; first $name in the repository) -> $target"
  fi
  cp "${files[$i]}" "$repo_dir/packages/$target"
  added+=("$name")
done
# A port's other published packages that this run leaves at their old version.
for i in "${!names[@]}"; do
  port="${ports[$i]}"; [ -n "$port" ] || continue
  base="${names[$i]%%_*}"
  for n in "${!pub_file[@]}"; do
    [ -z "${seen[$n]:-}" ] || continue
    case "$n" in "$base"|"${base}_"*) warn "$n ${pub_version[$n]} of the same port is not in this run; it stays published as it is." ;; esac
  done
done 2>&1 | sort -u >&2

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

if [ "$push" = 0 ]; then
  out="$(mktemp -d)"
  cp -a "$work/." "$out/"
  rm -rf "$out/.git"
  echo "Repository updated in $out (not pushed)."
  exit 0
fi

git -C "$work" add -A
tree="$(git -C "$work" write-tree)"
commit="$(git -C "$work" commit-tree "$tree" -m "Update ${added[*]}")"
git -C "$top" push -q --force-with-lease="$lease" origin "$commit:refs/heads/packages" ||
  die "push refused: the packages branch changed since it was fetched (the import workflow or another run published meanwhile), or origin cannot be reached. Nothing was overwritten; run this again."
echo "Published. Renga picks it up on the next 'pkgman refresh' or update."
