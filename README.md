# Anio

Pure Dart packages workspace managed with [Dart pub workspaces](https://dart.dev/tools/pub/workspaces) and [Melos](https://melos.invertase.dev/).

## Packages

| Package | Version | Description |
| --- | --- | --- |
| [`anio`](packages/anio) | 3.1.0 | Pure Dart I/O library: byte strings, segmented buffers, sync/async sources and sinks, hashing |
| [`anfs`](packages/anfs) | 0.9.0 | Cross-platform asynchronous file system built on fs_shim, integrated with anio and anzip, with safe ZIP extraction (including sequential streams) |
| [`anzip`](packages/anzip) | 3.9.0 | Pure Dart ZIP archive reader and writer with streaming Store/Deflate, ZipCrypto/AES encryption and decryption, sequential (including multi-part) and multi-disk reads, multi-volume writes, ZIP64, safe path validation, anio integration, and VM adapters |
| [`disk_cache`](packages/disk_cache) | 2.0.0 | OkHttp-style asynchronous disk LRU cache for anfs/anio with multi-value entries, snapshots, editors, and a crash-safe journal |
| [`disk_cache_manager`](packages/disk_cache_manager) | 2.0.0 | OkHttp-style HTTP cache manager for anio/disk_cache with Cache-Control strategy, Fetcher integration, TTL and never-expiring entries |
| [`anepub`](packages/anepub) | 2.0.0 | Pure Dart cross-platform EPUB 2/3 reader and writer with VersOne.Epub-style schema parsing, navigation, content collections, lazy/eager reading, and EPUB generation |
| [`anio_example`](packages/anio_example) | 0.1.0 | Example package used to verify the workspace setup |

## Requirements

- Dart SDK `^3.12.0` (workspace glob support, Melos 8, and `fs_shim` 2.8)
- Melos is declared as a dev dependency in the root `pubspec.yaml`; no global activation required

## Commands

Run from the repository root:

```bash
# Install / resolve dependencies
dart pub get

# List workspace members
dart pub workspace list
dart run melos list

# Bootstrap the workspace (after changing workspace members)
dart run melos bootstrap

# Format check (use `dart format .` to fix)
dart run melos format --output none --set-exit-if-changed

# Static analysis
dart run melos analyze --fatal-infos --fatal-warnings

# Tests
dart run melos test

# Browser tests (-p chrome) must run with a package directory as cwd (e.g. `cd packages/anzip`),
# not `dart test packages/<name>` from the repo root: the leading `packages/` URL segment breaks
# package:test's relative `packages/test/dart.js` resolution via shelf_packages_handler.

# Publish dry run for one package
dart pub -C packages/anio_example publish --dry-run
```

## Publishing

Each package pubspec declares `homepage`, `repository`
(`https://github.com/sososdk/anio`), and `issue_tracker` links to GitHub.

Publishing is automated by `.github/workflows/publish.yml` using pub.dev
OIDC automated publishing. The workflow runs when a `<package>-v<version>` tag
is pushed (for example `anio-v3.1.0`), verifies the tag matches the package
name and `pubspec.yaml` version, runs analysis and tests for that package, and
publishes only that package to pub.dev. Packages with `publish_to: none` are
skipped; **`anepub` and `anio_example` are not published to pub.dev**
(`publish_to: none`) and Melos also skips them during publish.

One-time setup on pub.dev: for each package that already exists on pub.dev
(excluding `anepub` and `anio_example`), open `pub.dev/packages/<package>/admin` and enable
**Automated publishing** with GitHub repository `sososdk/anio` and tag pattern
`<package>-v{{version}}` (for example `anio-v{{version}}`). The `{{version}}`
placeholder is required by pub.dev. A package that has never been published
must be published manually once before its admin page can enable automated
publishing. The workflow skips packages with `publish_to: none` and versions
already present on pub.dev, so pushing release tags after a manual publish is
also safe. The workflow uses `id-token: write`; no pub.dev token secret is
required.

To release versions already written in `pubspec.yaml`, create and push matching
`<package>-v<version>` tags in dependency order (`anio`, `anzip`, `anfs`,
`disk_cache`, `disk_cache_manager`):

```bash
# Example for anio; repeat for each package tag
git tag anio-v3.1.0
git push origin anio-v3.1.0
```

After baseline release tags exist, later Conventional Commit releases can use
Melos to bump versions, changelogs, and tags:

```bash
dart run melos version
git push origin master
# Push release tags individually (or at most 3 tags per push):
git push origin <package>-v<version>
```

Do not push more than three tags in one `git push` command: GitHub does not
create `push` events for tag batches larger than three, so workflows would not
trigger.

## Adding a package

1. Create the package under `packages/<name>/` (automatically picked up by `packages/*`).
2. Add `resolution: workspace` and `environment.sdk` (`^3.6.0` or higher) to its `pubspec.yaml`.
3. Add `lints` and `test` to its `dev_dependencies`; do not create a package-level `analysis_options.yaml`.
4. Run `dart pub get` at the root.
