# shared-git-pin

Check a consumer's declared GitHub dependency across Stack and npm.
Run from the consumer checkout with the repository identity, npm
package name, and four input paths.

~~~sh
shared-git-pin black-belt-badger/tui-mockup-kit \
  @black-belt-badger/tui-mockup-kit \
  stack.yaml stack.yaml.lock mockup/package.json mockup/package-lock.json
~~~

The check supports one HTTPS GitHub Stack extra-dependency declaration,
including multiple subdirectories, and the corresponding original and
completed lock records. It compares both lock records for every
declared subdirectory. npm uses a GitHub codeload tarball with a full
40-digit commit in the manifest, the lock's root dependency, and the
installed package's locked URL. Each consumer chooses its own pin.
Version numbers remain package-specific.

The command reads local files, reports missing or conflicting fields,
and exits nonzero on drift. Keep each package manager's own lockfile
and integrity checks. Pin the tool in an external Stack project using
the `archive-inventory`, `cabal-origin`, and `shared-git-pin` subdirs.
See the [bounded replay](../checks/shared-git-pin/README.md).
