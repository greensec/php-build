# Published versions

Repo: `https://greensec.github.io/php-build/repo` - suites `bullseye` +
`buster`, arch `amd64`, component `main`. Both dists are EOL: hosts must
also have the Freexian Extended LTS repo configured (`<dist>-lts` on
`deb.freexian.com/extended-lts`) - it is the only remaining source of
base-system security fixes and our builds link against its libraries.

## phpnet branches (rebuilt sury security releases)

### bullseye

| branch | version | built | fixes |
|---|---|---|---|
| 8.6 | 8.6.1-1001~bullseye50113530842 | 2026-12-17 | Dec-16 upstream security batch (apache UAF, temp-file races, FPM XSS, mysqlnd, soap, session, multibyte, firebird) via sury quilt |
| 8.5 | 8.5.14-1001~bullseye50113530842 | 2026-12-17 | same synchronized security batch |
| 8.4 | 8.4.29-1001~bullseye50113530842 | 2026-12-17 | same synchronized security batch |
| 8.3 | 8.3.38-1001~bullseye50113530842 | 2026-12-17 | same synchronized security batch |
| 8.2 | 8.2.37-1001~bullseye50186694120 | 2026-12-17 | same synchronized security batch |
| 8.1 | 8.1.34-20001~bullseye50192937477 | 2026-12-18 | sury -20 packaging carries the Dec-16 batch incl. Remi's 8.1 backports + GHSA-2cjx |

### buster

| branch | version | built | fixes |
|---|---|---|---|
| 8.6 | 8.6.1-1001~buster50113530842 | 2026-12-17 | Dec-16 upstream security batch (apache UAF, temp-file races, FPM XSS, mysqlnd, soap, session, multibyte, firebird) via sury quilt |
| 8.5 | 8.5.14-1001~buster50113530842 | 2026-12-17 | same synchronized security batch |
| 8.4 | 8.4.29-1001~buster50113530842 | 2026-12-17 | same synchronized security batch |
| 8.3 | 8.3.38-1001~buster50113530842 | 2026-12-17 | same synchronized security batch |
| 8.2 | 8.2.37-1001~buster50186694120 | 2026-12-17 | same synchronized security batch |
| 8.1 | 8.1.34-20001~buster50192937477 | 2026-12-18 | sury -20 packaging carries the Dec-16 batch incl. Remi's 8.1 backports + GHSA-2cjx |

### noble (ubuntu 24.04)

| branch | version | built | fixes |
|---|---|---|---|
| 8.6 | 8.6.1-1001~noble50210985104 | 2026-12-18 | Dec-16 upstream security batch via sury quilt |
| 8.5 | 8.5.14-1001~noble50208802199 | 2026-12-18 | same synchronized security batch |
| 8.4 | 8.4.29-1001~noble50206833626 | 2026-12-18 | same synchronized security batch |
| 8.3 | 8.3.38-1001~noble50205131420 | 2026-12-18 | same synchronized security batch |
| 8.2 | 8.2.37-1001~noble50201389504 | 2026-12-18 | same synchronized security batch |
| 8.1 | 8.1.34-20001~noble50203448080 | 2026-12-18 | sury -20 packaging carries the Dec-16 batch incl. Remi's 8.1 backports + GHSA-2cjx |

All suites also publish `php-common` + the `php-*` metapackages from a
per-dist rebuild of sury's `php-defaults` (needed for `php-common >= 2:95~`
which no EOL dist ships).

Versions above sury's last bullseye builds (8.2.35 / 8.3.36 / 8.4.27 /
8.5.12, frozen 2026-10-21), so apt upgrades to them.

## security branches (EOL, php-src-security backports)

`conf/branches.map` maps 5.6, 7.0-7.4, 8.0 to the `security`
strategy (remicollet/php-src-security + last sury packaging). The `all`
matrix only covers `phpnet` branches; security builds run individually
via `workflow_dispatch`.

### security builds

bullseye:

| branch | version | built | notes |
|---|---|---|---|
| 8.0 | 1:8.0.30-37001~bullseye50106896348 | 2026-12-17 | 8.0.30 + Remi backports incl. Dec-16 batch (all 13 GHSAs + opcache + JIT fixes); ~89 packaging quilt entries only |
| 7.4 | 1:7.4.33-42001~bullseye50091546833 | 2026-12-17 | 7.4.33 + Remi backports incl. Dec-16 batch; ~100 duplicate quilt entries skipped |
| 7.3 | 7.3.33-47001~bullseye50189796033 | 2026-12-18 | 7.3.33 + Remi backports incl. Dec-16 batch; carried pr43 patch dropped (merged upstream) |
| 7.2 | 7.2.34-76001~bullseye50177532408 | 2026-12-17 | 7.2.34 + Remi backports incl. Dec-16 batch |
| 7.1 | 7.1.33-91001~bullseye50183648717 | 2026-12-17 | 7.1.33 + Remi backports incl. Dec-16 batch |
| 7.0 | 7.0.33-102001~bullseye50196033599 | 2026-12-18 | 7.0.33 + Remi backports incl. Dec-16 batch; GH-25628 via sury quilt 0376 |
| 5.6 | 5.6.40-110001~bullseye63 | 2026-11-20 | 5.6.40 + Remi backports; pre.d fuzz-patches for OpenSSL 1.1 compat + php2shell backport; rebuilt against distro libpcre3 8.39 |

buster:

| branch | version | built | notes |
|---|---|---|---|
| 8.0 | 1:8.0.30-37001~buster50106896348 | 2026-12-17 | 8.0.30 + Remi backports incl. Dec-16 batch |
| 7.4 | 1:7.4.33-42001~buster50091546833 | 2026-12-17 | 7.4.33 + Remi backports incl. Dec-16 batch |
| 7.3 | 7.3.33-47001~buster50189796033 | 2026-12-18 | 7.3.33 + Remi backports incl. Dec-16 batch |
| 7.2 | 7.2.34-76001~buster50177532408 | 2026-12-17 | 7.2.34 + Remi backports incl. Dec-16 batch |
| 7.1 | 7.1.33-91001~buster50183648717 | 2026-12-17 | 7.1.33 + Remi backports incl. Dec-16 batch |
| 7.0 | 7.0.33-102001~buster50196033599 | 2026-12-18 | 7.0.33 + Remi backports incl. Dec-16 batch; GH-25628 via sury quilt 0376 |
| 5.6 | 5.6.40-110001~buster71 | 2026-11-20 | 5.6.40 + Remi backports; pre.d fuzz-patches for OpenSSL 1.1 compat + php2shell backport; installs on stock buster |

## Version scheme

`<upstream>-<sury-revision*1000+1>~<dist><BUILD_ID>` where `BUILD_ID` is
the GitHub run ID - rebuilt versions stay monotonic and unique across
manual and automated workflows for the publisher's dedupe.
