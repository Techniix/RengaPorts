#!/bin/bash
# Tests for tools/update-repo.sh, on Linux, against a local bare "origin"
# (never the real repository) with the small packages in fixtures/ and
# tools/host/package_repo.
#
#   tools/tests/test-update-repo.sh [<update-repo.sh to test>]
#
# Default: this tree's tools/update-repo.sh. To see the old script fail:
#   git show <old commit>:tools/update-repo.sh > /tmp/old.sh
#   tools/tests/test-update-repo.sh /tmp/old.sh
#
# Each case states what must happen; a refusal must leave origin's packages
# branch exactly as it was. Exit status: 0 when every case passed.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
top="$(cd "$here/../.." && pwd)"
script="$(readlink -f "${1:-$top/tools/update-repo.sh}")"
fx="$here/fixtures"
export PACKAGE_REPO="$top/tools/host/package_repo"
real_git="$(command -v git)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
# test mode: update-repo.sh honours RENGA_MARKER_TODAY only with this
export RENGA_UPDATE_REPO_TEST=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
# "mktemp -d" of the script and of package_repo stay under $tmp
export TMPDIR="$tmp/t"
mkdir -p "$TMPDIR"
# --remove's default backup goes under $HOME: keep it in $tmp
export HOME="$tmp/home"
mkdir -p "$HOME"

passed=0 failed=0
ok() { echo "PASS $1"; passed=$((passed + 1)); }
bad() { echo "FAIL $1: $2"; failed=$((failed + 1)); }

# origin: main with a recipe tree and repo.info; packages with testport
# 1.0-100 and opence 13-1, as update-repo.sh publishes them.
setup() {
  rm -rf "$tmp/origin.git" "$tmp/seed" "$tmp/clone"
  git init -q --bare -b main "$tmp/origin.git"
  git init -q -b main "$tmp/seed"
  mkdir -p "$tmp/seed/repository/x86_64" "$tmp/seed/media-libs/testport"
  cp "$top/repository/x86_64/repo.info" "$tmp/seed/repository/x86_64/"
  cat > "$tmp/seed/media-libs/testport/testport-1.0.recipe" <<'EOF'
SUMMARY="test port"
REVISION="101"
PROVIDES="testport = $portVersion"
PROVIDES_devel="testport_devel = $portVersion"
EOF
  git -C "$tmp/seed" add -A && git -C "$tmp/seed" commit -qm main
  git -C "$tmp/seed" push -q "$tmp/origin.git" main
  git -C "$tmp/seed" checkout -q --orphan packages
  git -C "$tmp/seed" rm -rq --cached .
  rm -rf "${tmp:?}/seed/repository" "${tmp:?}/seed/media-libs"
  local d="$tmp/seed/x86_64/current"
  mkdir -p "$d/packages"
  cp "$top/repository/x86_64/repo.info" "$d/"
  cp "$fx/testport-1.0-100-x86_64.hpkg" "$fx/opence-13-1-x86_64.hpkg" "$d/packages/"
  "$PACKAGE_REPO" create -q "$d/repo.info" "$d"/packages/*.hpkg
  git -C "$tmp/seed" add -A && git -C "$tmp/seed" commit -qm packages
  git -C "$tmp/seed" push -q "$tmp/origin.git" packages
  git clone -q "$tmp/origin.git" "$tmp/clone"
  mkdir -p "$tmp/clone/tools"
  cp "$script" "$tmp/clone/tools/update-repo.sh"
  chmod +x "$tmp/clone/tools/update-repo.sh"
}

pkgs_head() { git -C "$tmp/origin.git" rev-parse -q --verify refs/heads/packages || echo none; }
published() { git -C "$tmp/origin.git" ls-tree --name-only refs/heads/packages x86_64/current/packages/ 2>/dev/null | sed 's|.*/||' | sort | tr '\n' ' '; }

# run <args...>: update-repo.sh in the clone; sets out and rc
run() {
  out="$(cd "$tmp/clone" && tools/update-repo.sh "$@" 2>&1)" && rc=0 || rc=$?
}

# refused <case> <reason pattern> <args...>: must fail, print a line
# matching the pattern (grep -E) and leave origin's packages untouched
refused() {
  local name="$1" why="$2"; shift 2
  setup
  local before; before="$(pkgs_head)"
  run "$@"
  if [ "$rc" != 0 ] && [ "$(pkgs_head)" = "$before" ] && grep -qE "$why" <<< "$out"; then ok "$name"
  else bad "$name" "exit $rc, packages $( [ "$(pkgs_head)" = "$before" ] && echo unchanged || echo "CHANGED to: $(published)"); $(echo "$out" | tail -n 1)"; fi
}

vendor_pkg="$tmp/vendor/testport-1.0-101-x86_64.hpkg"
mkdir -p "$tmp/vendor" && cp "$fx/vendor-testport-1.0-101-x86_64.hpkg" "$vendor_pkg"

# 1. vendor: a package HaikuPorter made with HaikuPorts' vendor, under a
#    Renga-looking name, is refused (also with --force)
refused vendor "^REFUSED: .*vendor 'Haiku Project'" "$vendor_pkg"
refused vendor-force "^REFUSED: .*vendor 'Haiku Project'" --force "$vendor_pkg"
# 2. version: lower and equal revisions are refused
refused lower-revision '^REFUSED: .*not newer than the published testport 1.0-100' "$fx/testport-1.0-99-x86_64.hpkg"
refused same-revision '^REFUSED: .*not newer than the published testport 1.0-100' "$fx/testport-1.0-100-x86_64.hpkg"
refused same-opence '^REFUSED: .*not newer than the published opence 13-1' --allow-non-recipe=opence "$fx/opence-13-1-x86_64.hpkg"
# 3. recipe: no recipe on main, a subpackage the recipe does not declare,
#    a revision other than the recipe's
refused no-recipe '^REFUSED: .*no recipe for orphan 1.0' "$fx/orphan-1.0-1-x86_64.hpkg"
refused no-recipe-even-allowed 'orphan is not a package made outside RengaPorts' --allow-non-recipe=orphan "$fx/orphan-1.0-1-x86_64.hpkg"
refused undeclared-subpackage '^REFUSED: .*no recipe for testport_extra 1.0' "$fx/testport_extra-1.0-101-x86_64.hpkg"
refused recipe-revision '^REFUSED: .*revision 102, but main.s .*testport-1.0.recipe has REVISION "101"' "$fx/testport-1.0-102-x86_64.hpkg"
# 4. non-recipe packages need --allow-non-recipe
refused non-recipe-without-flag '^REFUSED: .*--allow-non-recipe' "$fx/opence-14-1-x86_64.hpkg"
# 4b. the permission is per name: an "opence" asset that is really
#    haiku_loader is refused with --allow-non-recipe=opence; the bare flag
#    and names outside NON_RECIPE are refused; --info shows the real name
#    (the import workflow checks it before calling the script)
fake_opence="$tmp/vendor/opence-14-1-x86_64.hpkg"
cp "$fx/fake-opence-haiku_loader.hpkg" "$fake_opence"
refused non-recipe-name-scoped '^REFUSED: .*haiku_loader.*--allow-non-recipe=haiku_loader' --allow-non-recipe=opence "$fake_opence"
refused non-recipe-bare-flag 'needs the names' --allow-non-recipe "$fx/opence-14-1-x86_64.hpkg"
refused non-recipe-unlisted 'webpositive is not a package made outside RengaPorts' --allow-non-recipe=webpositive "$fx/opence-14-1-x86_64.hpkg"
info="$(cd "$tmp/clone" && tools/update-repo.sh --info "$fake_opence" 2>&1)"
if [ "${info%% *}" = haiku_loader ]; then ok info-real-name; else bad info-real-name "--info gave: $info"; fi
# 4c. a package name outside [a-z0-9_.+] is refused
refused invalid-name 'package name "test@port" is not' "$fx/badname-1.0-101-x86_64.hpkg"

# 4d. the Renga package marker (M-4): a recipe package without it is refused
#    (also with --force), and so is any package that requires it; --info
#    shows it; a NON_RECIPE package without it is warned about until
#    MARKER_STRICT_FROM and refused from then on
unmarked_pkg="$tmp/unmarked/testport-1.0-101-x86_64.hpkg"
requires_pkg="$tmp/requires/testport-1.0-101-x86_64.hpkg"
mkdir -p "$tmp/unmarked" "$tmp/requires"
cp "$fx/unmarked-testport-1.0-101-x86_64.hpkg" "$unmarked_pkg"
cp "$fx/requires-marker-testport-1.0-101-x86_64.hpkg" "$requires_pkg"
refused marker-missing '^REFUSED: .*does not provide renga_package' "$unmarked_pkg"
refused marker-missing-force '^REFUSED: .*does not provide renga_package' --force "$unmarked_pkg"
refused marker-required '^REFUSED: .*requires renga_package' "$requires_pkg"
info="$(cd "$tmp/clone" && tools/update-repo.sh --info "$fx/testport-1.0-101-x86_64.hpkg" "$unmarked_pkg" "$requires_pkg" 2>&1 | awk '{ print $5 }' | tr '\n' ' ')"
if [ "$info" = "marked unmarked requires-marker " ]; then ok info-marker; else bad info-marker "--info markers: $info"; fi
export RENGA_MARKER_TODAY=2027-01-15
refused marker-non-recipe-strict '^REFUSED: .*opence.*does not provide renga_package' --allow-non-recipe=opence "$fx/opence-14-1-x86_64.hpkg"
# outside test mode the variable does nothing: today's real date applies
setup
RENGA_UPDATE_REPO_TEST=0 run --allow-non-recipe=opence "$fx/opence-14-1-x86_64.hpkg"
if [ "$(date -u +%Y-%m-%d)" \< 2027-01-15 ]; then want_rc=0; else want_rc=1; fi
if [ "$rc" = "$want_rc" ]; then ok marker-today-test-mode-only
else bad marker-today-test-mode-only "exit $rc (want $want_rc with the real date); $(echo "$out" | tail -n 1)"; fi
unset RENGA_MARKER_TODAY

# 5. one bad package stops the whole run
refused all-or-nothing '^REFUSED: .*orphan' "$fx/testport-1.0-101-x86_64.hpkg" "$fx/orphan-1.0-1-x86_64.hpkg"

# 6. fetch failure: fetching the packages branch fails (fetch URL broken),
#    pushing would work; nothing may be published from an empty repository
setup
git -C "$tmp/clone" config remote.origin.pushurl "$tmp/origin.git"
before="$(pkgs_head)"
# main is fetched first: give it a working fetch for main only
git -C "$tmp/clone" config remote.origin.url "$tmp/missing.git"
run "$fx/testport-1.0-101-x86_64.hpkg"
if [ "$rc" != 0 ] && [ "$(pkgs_head)" = "$before" ] && grep -q "^ERROR: fetching" <<< "$out"; then ok fetch-failure-main
else bad fetch-failure-main "exit $rc; packages now: $(published)"; fi
# the same with main reachable and only packages failing: a fake "git"
# that fails "fetch ... packages"
setup
mkdir -p "$tmp/bin"
cat > "$tmp/bin/git" <<EOF
#!/bin/sh
for a; do [ "\$a" = fetch ] && f=1; [ "\$a" = packages ] && p=1; done
[ -n "\${f:-}" ] && [ -n "\${p:-}" ] && { echo "fatal: unable to access (simulated)" >&2; exit 128; }
exec "$real_git" "\$@"
EOF
chmod +x "$tmp/bin/git"
before="$(pkgs_head)"
out="$(cd "$tmp/clone" && PATH="$tmp/bin:$PATH" tools/update-repo.sh "$fx/testport-1.0-101-x86_64.hpkg" 2>&1)" && rc=0 || rc=$?
if [ "$rc" != 0 ] && [ "$(pkgs_head)" = "$before" ] && grep -q "^ERROR: fetching the packages branch failed" <<< "$out"; then ok fetch-failure-packages
else bad fetch-failure-packages "exit $rc; packages now: $(published) (was: testport-1.0-100 opence-13-1)"; fi
rm -rf "${tmp:?}/bin"

# 7. --init: refused while origin has a packages branch; on an origin
#    without one it makes the first repository
refused init-existing 'already has a packages branch' --init --allow-non-recipe=opence "$fx/opence-14-1-x86_64.hpkg"
setup
git -C "$tmp/origin.git" update-ref -d refs/heads/packages
run --init "$fx/testport-1.0-101-x86_64.hpkg"
if [ "$rc" = 0 ] && [ "$(published)" = "testport-1.0-101-x86_64.hpkg " ]; then ok init-new
else bad init-new "exit $rc, published: $(published); $(echo "$out" | tail -n 1)"; fi

# 8. lease: another publish lands between the fetch and the push (a fake
#    "git" pushes a concurrent commit to origin first); it must survive
setup
cat > "$tmp/race-git" <<EOF
#!/bin/sh
for a; do
  if [ "\$a" = push ] && [ ! -e "$tmp/raced" ]; then
    touch "$tmp/raced"
    t=\$("$real_git" -C "$tmp/origin.git" rev-parse refs/heads/packages^{tree})
    c=\$(echo concurrent | "$real_git" -C "$tmp/origin.git" commit-tree "\$t")
    "$real_git" -C "$tmp/origin.git" update-ref refs/heads/packages "\$c"
    echo "\$c" > "$tmp/concurrent"
  fi
done
exec "$real_git" "\$@"
EOF
mkdir -p "$tmp/bin" && mv "$tmp/race-git" "$tmp/bin/git" && chmod +x "$tmp/bin/git"
rm -f "$tmp/raced" "$tmp/concurrent"
out="$(cd "$tmp/clone" && PATH="$tmp/bin:$PATH" tools/update-repo.sh "$fx/testport-1.0-101-x86_64.hpkg" 2>&1)" && rc=0 || rc=$?
if [ "$rc" != 0 ] && [ -f "$tmp/concurrent" ] && [ "$(pkgs_head)" = "$(cat "$tmp/concurrent")" ] && grep -q "^ERROR: push refused" <<< "$out"; then ok lease
else bad lease "exit $rc; the concurrent publish was $( [ -f "$tmp/concurrent" ] && [ "$(pkgs_head)" = "$(cat "$tmp/concurrent")" ] && echo kept || echo OVERWRITTEN)"; fi
rm -rf "${tmp:?}/bin"

# 9. a good publish: testport and testport_devel 1.0-101 replace testport
#    1.0-100, opence stays; every replacement and removal is printed
setup
run "$fx/testport-1.0-101-x86_64.hpkg" "$fx/testport_devel-1.0-101-x86_64.hpkg"
want="opence-13-1-x86_64.hpkg testport-1.0-101-x86_64.hpkg testport_devel-1.0-101-x86_64.hpkg "
if [ "$rc" = 0 ] && [ "$(published)" = "$want" ] &&
  grep -qxF "replaces: testport-1.0-100-x86_64.hpkg -> testport-1.0-101-x86_64.hpkg" <<< "$out" &&
  grep -qxF "removes: x86_64/current/packages/testport-1.0-100-x86_64.hpkg" <<< "$out" &&
  grep -q "^replaces: .* -> testport_devel-1.0-101-x86_64.hpkg$" <<< "$out"; then ok publish
else bad publish "exit $rc, published: $(published); output: $(echo "$out" | tr '\n' '|')"; fi
# the published index lists exactly these packages
git -C "$tmp/origin.git" show refs/heads/packages:x86_64/current/repo > "$tmp/repo" 2>/dev/null
idx="$("$PACKAGE_REPO" list "$tmp/repo" 2>/dev/null | awk '/^packages:/ { p = 1; next } p && /^\t/ { print $1 }' | sort | tr '\n' ' ')"
if [ "$rc" = 0 ] && [ "$idx" = "opence testport testport_devel " ]; then ok publish-index
else bad publish-index "index lists: $idx"; fi

# 10. --force publishes an equal version, with a loud warning
setup
run --force "$fx/testport-1.0-100-x86_64.hpkg"
if [ "$rc" = 0 ] && grep -q "^WARNING: --force: .*the same version" <<< "$out"; then ok force-warns
else bad force-warns "exit $rc; $(echo "$out" | tr '\n' '|')"; fi

# 11. non-recipe package with --allow-non-recipe: published
setup
RENGA_MARKER_TODAY=2026-11-29 run --allow-non-recipe=opence "$fx/opence-14-1-x86_64.hpkg"
if [ "$rc" = 0 ] && grep -qxF "replaces: opence-13-1-x86_64.hpkg -> opence-14-1-x86_64.hpkg" <<< "$out"; then ok non-recipe-allowed
else bad non-recipe-allowed "exit $rc; $(echo "$out" | tail -n 1)"; fi
# (OpenCE's asset has no marker yet: published, with a warning, until
# MARKER_STRICT_FROM; the case above runs with a date before it)
if [ "$rc" = 0 ] && grep -q "^WARNING: .*opence.*does not provide renga_package.*accepted without it until" <<< "$out"; then ok marker-non-recipe-warns
else bad marker-non-recipe-warns "exit $rc; $(echo "$out" | tr '\n' '|')"; fi

# 13. --remove
# add_published <fixture...>: put more packages on origin's packages branch
add_published() {
  local d="$tmp/seed/x86_64/current" f
  for f; do cp "$fx/$f" "$d/packages/"; done
  rm -f "$d/repo"
  "$PACKAGE_REPO" create -q "$d/repo.info" "$d"/packages/*.hpkg
  git -C "$tmp/seed" add -A && git -C "$tmp/seed" commit -qm more &&
    git -C "$tmp/seed" push -q "$tmp/origin.git" packages
}
# removed_refused <case> <reason pattern> <args...>: as refused, for --remove
removed_refused() {
  local name="$1" why="$2"; shift 2
  setup; add_published orphan-1.0-1-x86_64.hpkg
  local before; before="$(pkgs_head)"
  run --remove --backup-dir="$tmp/bk-$name" "$@"
  if [ "$rc" != 0 ] && [ "$(pkgs_head)" = "$before" ] && grep -qE "$why" <<< "$out" && [ ! -e "$tmp/bk-$name" ]; then ok "$name"
  else bad "$name" "exit $rc, packages $( [ "$(pkgs_head)" = "$before" ] && echo unchanged || echo "CHANGED to: $(published)"); $(echo "$out" | tail -n 1)"; fi
}
removed_refused remove-unknown '^REFUSED: testport-1.0-99: no such package' testport-1.0-99
removed_refused remove-unknown-among-good '^REFUSED: nope.hpkg: no such package' orphan-1.0-1 nope.hpkg
removed_refused remove-last-recipe-version '^REFUSED: testport: this would remove its last published version' orphan-1.0-1 testport-1.0-100-x86_64.hpkg
removed_refused remove-with-init 'do not go together' --init orphan-1.0-1

# (package_repo takes one version per name, so a published name has one
# file: a recipe package can only lose its last version, a package without
# a recipe may go.)
# a package without a recipe, by file name (a path): removed (with a note),
# backed up, index rebuilt
setup; add_published orphan-1.0-1-x86_64.hpkg
run --remove --backup-dir="$tmp/bk1" "/somewhere/orphan-1.0-1-x86_64.hpkg"
git -C "$tmp/origin.git" show refs/heads/packages:x86_64/current/repo > "$tmp/repo" 2>/dev/null
idx="$("$PACKAGE_REPO" list "$tmp/repo" 2>/dev/null | awk '/^packages:/ { p = 1; next } p && /^\t/ { print $1 }' | sort | tr '\n' ' ')"
if [ "$rc" = 0 ] && [ "$(published)" = "opence-13-1-x86_64.hpkg testport-1.0-100-x86_64.hpkg " ] &&
  grep -qxF "removes: x86_64/current/packages/orphan-1.0-1-x86_64.hpkg (orphan 1.0-1)" <<< "$out" &&
  grep -qxF "backup: $tmp/bk1 (1 files; publish them again with tools/update-repo.sh to undo)" <<< "$out" &&
  cmp -s "$tmp/bk1/orphan-1.0-1-x86_64.hpkg" "$fx/orphan-1.0-1-x86_64.hpkg" &&
  grep -q "every version of orphan goes (no recipe on main)" <<< "$out" &&
  [ "$idx" = "opence testport " ]; then ok remove-no-recipe-package
else bad remove-no-recipe-package "exit $rc, published: $(published), index: $idx; $(echo "$out" | tr '\n' '|')"; fi

# by name-version, the default backup directory
setup; add_published orphan-1.0-1-x86_64.hpkg
run --remove orphan-1.0-1
bk="$HOME/renga-repo-removed/$(date +%Y-%m-%d)"
if [ "$rc" = 0 ] && cmp -s "$bk/orphan-1.0-1-x86_64.hpkg" "$fx/orphan-1.0-1-x86_64.hpkg" &&
  grep -q "^backup: $bk " <<< "$out"; then ok remove-default-backup
else bad remove-default-backup "exit $rc; $(echo "$out" | tail -n 2 | tr '\n' '|')"; fi

# a non-recipe package may go entirely
setup
run --remove --backup-dir="$tmp/bk2" opence-13-1
if [ "$rc" = 0 ] && [ "$(published)" = "testport-1.0-100-x86_64.hpkg " ] && grep -q "every version of opence goes" <<< "$out"; then ok remove-non-recipe-entirely
else bad remove-non-recipe-entirely "exit $rc, published: $(published)"; fi

# --force removes the last version of a recipe package, with a warning
setup
run --remove --force --backup-dir="$tmp/bk3" testport-1.0-100
if [ "$rc" = 0 ] && [ "$(published)" = "opence-13-1-x86_64.hpkg " ] && grep -q "^WARNING: --force: removing the last published version of testport" <<< "$out"; then ok remove-force-last
else bad remove-force-last "exit $rc, published: $(published)"; fi

# --no-push: nothing pushed, no backup
setup; add_published orphan-1.0-1-x86_64.hpkg
before="$(pkgs_head)"
run --remove --no-push --backup-dir="$tmp/bk4" orphan-1.0-1
if [ "$rc" = 0 ] && [ "$(pkgs_head)" = "$before" ] && [ ! -e "$tmp/bk4" ] && grep -q "^backup: none with --no-push" <<< "$out"; then ok remove-no-push
else bad remove-no-push "exit $rc; $(echo "$out" | tail -n 1)"; fi

# fetch failure of the packages branch: abort
setup; add_published orphan-1.0-1-x86_64.hpkg
mkdir -p "$tmp/bin"
cat > "$tmp/bin/git" <<EOF
#!/bin/sh
for a; do [ "\$a" = fetch ] && f=1; [ "\$a" = packages ] && p=1; done
[ -n "\${f:-}" ] && [ -n "\${p:-}" ] && { echo "fatal: unable to access (simulated)" >&2; exit 128; }
exec "$real_git" "\$@"
EOF
chmod +x "$tmp/bin/git"
before="$(pkgs_head)"
out="$(cd "$tmp/clone" && PATH="$tmp/bin:$PATH" tools/update-repo.sh --remove --backup-dir="$tmp/bk5" orphan-1.0-1 2>&1)" && rc=0 || rc=$?
if [ "$rc" != 0 ] && [ "$(pkgs_head)" = "$before" ] && grep -q "^ERROR: fetching the packages branch failed" <<< "$out"; then ok remove-fetch-failure
else bad remove-fetch-failure "exit $rc; $(echo "$out" | tail -n 1)"; fi
rm -rf "${tmp:?}/bin"

# lease: a concurrent publish between fetch and push survives; the backup
# was made before the push
setup; add_published orphan-1.0-1-x86_64.hpkg
mkdir -p "$tmp/bin"
cat > "$tmp/bin/git" <<EOF
#!/bin/sh
for a; do
  if [ "\$a" = push ] && [ ! -e "$tmp/raced2" ]; then
    touch "$tmp/raced2"
    t=\$("$real_git" -C "$tmp/origin.git" rev-parse refs/heads/packages^{tree})
    c=\$(echo concurrent | "$real_git" -C "$tmp/origin.git" commit-tree "\$t")
    "$real_git" -C "$tmp/origin.git" update-ref refs/heads/packages "\$c"
    echo "\$c" > "$tmp/concurrent2"
  fi
done
exec "$real_git" "\$@"
EOF
chmod +x "$tmp/bin/git"
out="$(cd "$tmp/clone" && PATH="$tmp/bin:$PATH" tools/update-repo.sh --remove --backup-dir="$tmp/bk6" orphan-1.0-1 2>&1)" && rc=0 || rc=$?
if [ "$rc" != 0 ] && [ -f "$tmp/concurrent2" ] && [ "$(pkgs_head)" = "$(cat "$tmp/concurrent2")" ] &&
  grep -q "^ERROR: push refused" <<< "$out" && [ -f "$tmp/bk6/orphan-1.0-1-x86_64.hpkg" ]; then ok remove-lease
else bad remove-lease "exit $rc; $(echo "$out" | tail -n 1)"; fi
rm -rf "${tmp:?}/bin"

# 12. version order as BPackageVersion::Compare
setup
while read -r a want b; do
  got="$(cd "$tmp/clone" && tools/update-repo.sh --vercmp "$a" "$b" 2>&1)"
  if [ "$got" = "$want" ]; then ok "vercmp $a $want $b"; else bad "vercmp $a $want $b" "got $got"; fi
done <<'EOF'
1.0~RC1 > 1.0~beta1
1.2a > 1.2.1
1.01 = 1.1
3.4.16-106 > 3.4.16-99
1.10.0 > 1.9.19
0.2~git20261022 < 0.2
1.0 = 1.0-0
r1~beta6_hrev60381_305-1 > r1~beta6_hrev60381_273-1
EOF

echo "$passed passed, $failed failed"
[ "$failed" = 0 ]
