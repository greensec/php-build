# expected .phpt failures

`scripts/test-debs.sh` runs an upstream test subset (`run-tests.php`)
against the installed packages. `php<branch>.txt` lists test paths that
may fail without failing the build - for environment/config differences
(Debian's `expose_php=Off`, no TTY in containers, network-dependent
tests) and for the `security` backport branches, which are not release
tarballs and can legitimately diverge from upstream expectations.

Format: one relative `.phpt` path per line, `#` comments allowed.
Tests listed here that unexpectedly *pass* are reported as a hint to
prune the list (not a failure).
