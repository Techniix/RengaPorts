# RengaPorts

Build recipes and the package repository for software built for **Renga**,
the Haiku-based operating system developed at
[Techniix/haiku](https://github.com/Techniix/haiku) (branch `ce/main`).

## What belongs here

| Repository | Holds | Runs on |
| --- | --- | --- |
| [HaikuPorts](https://github.com/haikuports/haikuports) | The official ports for Haiku | Haiku and Renga |
| [Techniix/haiku-packages](https://github.com/Techniix/haiku-packages) | Techniix ports built for stock Haiku | Haiku (and Renga) |
| **RengaPorts** (this repository) | Ports built for Renga: programs that use Renga's own APIs (for example `epoll`, `inotify`, `signalfd`, `memfd` and the other interfaces listed in the Renga porting guide), and Renga builds of programs that also exist for Haiku | Renga only |

A program can have a Haiku version (in its project's own recipe and
`haiku-packages`) and a Renga version (here) at the same time. The two are
kept apart so that neither build is mixed into the other's repository.

## Porting a program

Start with [docs/PORTING-TO-RENGA.md](docs/PORTING-TO-RENGA.md): deciding between a Haiku and a Renga
port, using Renga's APIs, native integration, building, testing and
packaging. The API reference is
[PORTING.md](https://github.com/Techniix/haiku/blob/ce/main/3rdparty/ce/PORTING.md)
in the Renga tree.

## Layout

```
<category>/<port>/<port>-<version>.recipe   HaikuPorter recipes, same layout as HaikuPorts
<category>/<port>/patches/                  patches, as in HaikuPorts
repository/x86_64/repo.info                 description of the published package repository
tools/update-repo.sh                        adds built packages and publishes the repository
tools/tests/                                tests of update-repo.sh (test-update-repo.sh)
```

Recipes use the HaikuPorts recipe format and conventions
([HaikuPorter guidelines](https://github.com/haikuports/haikuports/wiki)).
Dependencies that are not Renga-specific come from HaikuPorts.

### Packages that need Renga

A package that uses Renga-only APIs can declare that it needs Renga:

```
REQUIRES="
	haiku
	renga >= 1
	...
	"
```

Renga's system package provides `renga`, so `pkgman` and HaikuDepot refuse
to install such a package on stock Haiku instead of failing at run time.
Not every package here does (haikuwebkit, libglvnd, cubeb and the
sub-packages don't); `renga` is not what makes a package Renga's, the marker
below is.

### The Renga package marker

Every package and sub-package built here also provides the Renga package
marker, in each `PROVIDES` block (`PROVIDES`, `PROVIDES_devel`, ...):

```
PROVIDES="
	program = $portVersion
	renga_package = 1
	...
	"
```

The marker is the identity of a Renga package (Techniix/haiku
`docs/design/renga-package-boundary.md`, M-4). Renga's package tools are
being taught to keep a package from another source (HaikuPorts, Haiku, a
local file) from replacing or shadowing a package that carries it without
the user's confirmation. That protection comes with the boundary's later
pull requests (the solver check and pkgman, then the package_daemon
backstop); until they are merged the marker only identifies the package.
`REQUIRES renga` means "needs Renga to run"; `renga_package` means "is
Renga's". Nothing may
require `renga_package`. Adding the marker to an existing recipe needs a
revision bump.

### Replacing HaikuPorts packages

A Renga build of a package HaikuPorts also has (same name, for example
`libsdl3` or `ffmpeg6`) keeps HaikuPorts' version and uses a **revision
from 100 up** (`REVISION="100"`, then 101, ...). The Renga repository has
priority on Renga, but `pkgman update` only replaces an installed package
with a newer version or revision, so a Renga build with the same revision
as HaikuPorts' would never replace one already installed. HaikuPorts'
revisions stay far below 100.

## Using the repository

Renga images come with this repository configured. To add it by hand:

```sh
pkgman add-repo https://techniix.github.io/RengaPorts/x86_64/current
```

Renga images give it precedence over HaikuPorts (priority 1 against
HaikuPorts' 2; the lower number wins), so where a program exists in both,
the Renga build is installed.

## Publishing packages

Packages are built with HaikuPorter on Renga. `tools/update-repo.sh` then
adds them to the repository:

```sh
tools/update-repo.sh path/to/<package>-<version>-<revision>-x86_64.hpkg ...
```

It replaces older versions of the same package, rebuilds the repository
index with `package_repo`, and publishes the result as a single commit on
the `packages` branch, which GitHub Pages serves. The `main` branch, with
the recipes, keeps its normal history.

It reads each package's name, version, revision and vendor from the
package itself and refuses, before changing anything:

- a vendor other than `Techniix` (a package built with HaikuPorts' settings);
- a version-revision not newer than the published one of that name
  (`--force` publishes it anyway, with a warning);
- a package with no recipe on `origin/main` (`<port>-<version>.recipe`, or a
  `PROVIDES_<sub>` in it for `<port>_<sub>`), or with a revision other than
  that recipe's `REVISION` (`--force` overrides the revision check only);
  merge the recipe to `main` first;
- packages made outside this repository (the Renga system packages
  `haiku*` and `renga_wayland`, and `opence`, imported by
  `.github/workflows/import-opence.yml`) unless named with
  `--allow-non-recipe=<name>[,<name>]`; other names cannot be named;
- a package name outside `[a-z0-9_.+]`;
- a package without the marker (`renga_package` in its provides), and any
  package that requires it. Packages made outside this repository (`opence`)
  only get a warning until `MARKER_STRICT_FROM` in the script (2027-01-15),
  so the OpenCE import keeps working until OpenCE's packages carry it.

Versions compare as Haiku's `BPackageVersion::Compare` does
(`tools/update-repo.sh --vercmp <a> <b>` shows the order).

It stops if the `packages` branch cannot be fetched (only `--init` starts an
empty repository, and only when there is no `packages` branch), prints
`replaces: old -> new` and `removes:` for every change, and pushes with a
lease on the commit it fetched, so a concurrent publish makes it fail
instead of being overwritten. `tools/tests/test-update-repo.sh` tests these
guards against a local stand-in repository.

Published packages are taken out through the same path:

```sh
tools/update-repo.sh --remove [--no-push] <file-or-name-version-revision>...
```

It refuses names it cannot find and the removal of the last published
version of a package that has a recipe on `main` (`--force` overrides);
packages made outside this repository may go entirely. It prints a
`removes:` line for every file, saves the removed files to
`~/renga-repo-removed/<date>/` (`--backup-dir=<dir>`) before it pushes, and
pushes with the same lease. Publishing the saved files again undoes it.

## Licences

Each port keeps the licence of the software it packages; recipes and
patches state theirs. The recipes and tools in this repository are under
the MIT licence (see `LICENSE`).
