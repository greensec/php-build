# php-build

PHP packages for suites [sury](https://packages.sury.org/php/) stopped
building (currently: **Debian buster + bullseye, Ubuntu noble, amd64**),
published as an apt repository via GitHub Pages:

```
deb [signed-by=/usr/share/keyrings/greensec-php-build.key arch=amd64] \
    https://greensec.github.io/php-build/repo bullseye main
```

`./add-repository.sh` on a host wires it up (or let the ansible
`repositories` role manage it).

## Freexian Extended LTS required (Debian only)

The Debian dists are EOL - Debian publishes no more security updates for them.
Our builds link against the libraries from
[Freexian Extended LTS](https://www.freexian.com/lts/extended/) (`o=Freexian`
variants take precedence over the frozen archive ones), so hosts **must
have the ELTS repo configured** to satisfy runtime dependencies and keep
receiving base-system fixes:

```
wget -O /usr/share/keyrings/freexian-elts.gpg \
    https://deb.freexian.com/extended-lts/archive-key.gpg
echo "deb [signed-by=/usr/share/keyrings/freexian-elts.gpg] \
    https://deb.freexian.com/extended-lts $(. /etc/os-release; echo "$VERSION_CODENAME")-lts \
    main contrib non-free" >/etc/apt/sources.list.d/freexian-elts.list
```

`./add-repository.sh` sets this up automatically alongside our repo.
Ubuntu noble is still a supported LTS - its own `-security` updates cover
the base system, so no ELTS repo is configured there.

## How it works

Two source strategies per branch (`conf/branches.map`):

| type | branches | source |
|---|---|---|
| `phpnet` | 8.1-8.6 | sury's newest `SRC_DIST` (bookworm) **source** package - it already contains the current php.net tarball plus packaging; rebuilt unmodified for `$DIST` |
| `security` | 5.6-8.0 | [remicollet/php-src-security](https://github.com/remicollet/php-src-security) `PHP-<b>-security-backports` checkout (`buildconf` bootstrap) + newest available packaging (`SRC_DIST` → ondrej Ubuntu PPA `PPA_SUITE` → frozen `$DIST`) |

Packages are versioned `<upstream>-<rev*1000+1>~<dist>1` - above any sury
build hosts have installed - and carry the dist marker the publisher
(`version_by_filename`) needs.

Build-deps come from `dpkg-checkbuilddeps` on the extracted source's own
`debian/control` (not `apt-get build-dep`). Bullseye binaries can't come
from sury upstream - the whole bullseye pool was deleted (index intact,
every `.deb` 404s) - so `SURY_BIN` defaults to the greensec mirror,
which still serves the last builds.

## Building

GitHub Actions → `build php packages` → pick branch + dist, tick
`release` to publish to gh-pages. Choosing `all` fans out to one matrix
job per `phpnet` branch from `conf/branches.map`; choosing `all` (or
`both`) as the dist includes every suite in `conf/dists.map` (all
serialized on the runner). Artifact-only runs leave the .debs as a
workflow artifact.

Every built cell is then smoke-tested in a clean suite container:
`scripts/test-debs.sh` installs all produced packages (resolving deps
against the dist + Freexian ELTS like a real host) and checks the
runtime - version/`~<dist>` marker, clean module startup, every
`mods-available` extension loading, script execution, and real
end-to-end requests through each installed SAPI (`cli` script run,
`cgi-fcgi` request against a running `php-fpm` socket, CGI request with
`REDIRECT_STATUS`, `curl` against Apache + `libapache2-mod-php`).

On top of that the build ships `run-tests.php` plus a curated subset of
upstream test dirs as `php<branch>-tests.tar.xz`, and the test job runs
that `.phpt` suite against the installed packages - so what gets
verified is exactly what hosts install. Environment-dependent failures
(ftp:// streams, TTY tests, Debian config differences like
`expose_php=Off`) are allowlisted per branch in
`tests/expected-failures/php<branch>.txt`; anything beyond the list
fails the cell. Only cells that pass re-upload their debs as
`tested-*` artifacts, which is all the publish job sees - a failed
build or test publishes nothing for that cell.
Local equivalent:

```sh
docker run --rm -v "$PWD:/php-build" -e PHP_BRANCH=8.2 -e DIST=bullseye \
    debian:bullseye /php-build/scripts/test-debs.sh
```

The `ci` workflow runs cheap checks on every push/PR: bash syntax,
shellcheck, and validation of `conf/*.map` and the workflow YAML.

The runner's uplink is slow, so downloaded debs and repo indices persist
in the actions cache (`cache/apt/<dist>/`) across runs. For heavier reuse
set the repo variable `APT_PROXY` (e.g. `http://192.168.1.5:3142` for an
apt-cacher-ng instance on the LAN) - build.sh then routes plain-HTTP repos
through it and rewrites HTTPS sources to the proxy's `HTTPS///` scheme so
their payloads cache too. `SEC_GIT_MIRROR` (e.g.
`git://192.168.1.5/php-src-security.git`) swaps the ~150MB
php-src-security clone for a LAN `git daemon` mirror - build.sh only uses
it when the mirror's branch tip matches upstream, so a stale mirror falls
back to GitHub instead of silently building an old commit.

Locally:

```sh
docker build -f docker/Dockerfile.bullseye -t php-build-bullseye .
docker run --rm -v "$PWD:/php-build" -e PHP_BRANCH=8.2 -e DIST=bullseye php-build-bullseye
# (docker/Dockerfile.<dist> + DIST=<dist> for buster/noble)
# or directly on a matching host:
PHP_BRANCH=8.2 DIST=bullseye ./scripts/build.sh
```

`check-upstream.sh` (daily cron workflow) compares php.net with all
published suites. When a `phpnet` branch is behind and sury's source
repository already carries the matching upstream release, the workflow
automatically builds exactly those branches for every suite and
publishes them. If php.net is ahead but sury has not packaged the release
yet, the run reports `WAIT-SURY` and retries on the next schedule instead
of wasting a build that would still produce the old version.

## Patches and packaging overlays

- `patches/<pkg>/*.patch` - appended to `debian/patches/series` of the
  fetched source before building (`legacy_*` files only apply when a
  distro overlay is in use).
- `debian.<dist>/` - when present, replaces the source's `debian/`
  wholesale; upstream quilt patches are carried over.

`security` builds apply sury's last `debian/` onto the backport tree. If
`debian/patches` stop applying, `build.sh` aborts (exit 2) with the
failing patch - refresh it and add a fixed copy under `patches/<pkg>/`.

`patches/php<ver>/pr<N>-*.patch` files are upstream PRs from
remicollet/php-src-security carried locally until they merge
(currently: php5.6 PR31 PHP2Shell backport, php7.2 PR44 and php7.3 PR43
backport fixes). Remove each once the corresponding PR lands upstream.

## Repo signing

`scripts/gen-signing-key.sh` creates a dedicated keypair, stores the
private half in gitignored `.secret/`, exports `public.key` and (with
`gh` auth) uploads `secrets.APT_SIGNING_KEY` + `vars.APT_PUBLIC_KEY`.
The action publishes `public.key` + `repo/` onto the `gh-pages` branch -
enable Pages (source: `gh-pages`, `/`) once after the first publish.
