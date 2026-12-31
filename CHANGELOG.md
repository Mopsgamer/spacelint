# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Piped input can set its language with an extension after `-`, for example `spacelint - css` reads stdin as `.css` for language detection and config overrides.

## [0.4.1] - 2026-12-30

### Changed

- Directory scanning now uses parallel workers to read and scan files faster. File reading and directory listing use a small native helper, and the main thread walks directories while workers scan queued files.
- Directory scans now skip reading empty files and avoid copying their paths, reuse precomputed scan tables, and use larger work chunks. On Windows, directory listing uses direct NT queries with plain find fallbacks, file reads open relative to the scan root through NT calls with standard fallbacks, and path conversion has a fast path for ASCII paths.
- Line scanning now adapts its run probe to file density and skips false `*` and `\` stops in plain code, speeding up sparse and ordinary source files.
- Builds now use Goose v2026.8.

## [0.4.0] - 2026-12-29

### Added

- Added dot-config support: `--init` creates `.config/spacelint.json` and `.config/spacelint.schema.json` from the embedded schema, and `.config/spacelint.json` is auto-loaded with priority over `.spacelintrc.json`.

### Changed

- Performance improvements across scanning, fixing, interactive mode, and diagnostic output, with the largest gains on large files and files with many warnings.
- `timings` now reports the shared line scanner in its own section and samples timing on large files.

### Fixed

- Interactive mode now applies only the fixes you accept. `y` fixes that issue, `n` skips it, `a` accepts the remaining issues in this file (not issues already skipped), and `q` saves the fixes accepted so far in this file, prints the summary, and stops without asking about other files. Answers are read line by line, so prompts also work with piped input.
- `--fix` now detects fixes that keep the same byte length, such as replacing a tab and trailing spaces with spaces.

## [0.3.1] - 2026-12-13

### Changed

- Line scanning derives each file's language profile once and skips comment/string dispatch for bytes that cannot start one.
- Diagnostics reference source lines in place instead of copying them, and the `files` subcommand batches its output.

### Fixed

- `timings` now reports real per-rule and shared-scanner measurements instead of splitting each file's total four ways.

## [0.3.0] - 2026-12-02

### Added

- Command-line version flag to display the current `spacelint` version.

### Changed

- Performance optimizations for faster file processing and reduced runtime overhead.

### Fixed

- Indentation diagnostics and fixes now follow bracket nesting, configurable with the `indent` rule's `blocks` option.

## [0.2.1] - 2026-11-07

### Added

- Support for Windows ARM64 build target (`spacelint-windows-arm64.exe`).
- Terminal TTY detection to automatically enable color output only when connected to a terminal.
- Support for `NO_COLOR` environment variable and `--no-color` command-line flag to disable colored output.

## [0.2.0] - 2026-11-06

### Added

- Support for `-f` and `--format` output option with `agent`, `stylish`, and `default` modes.
- Command-line `--rules` option to list registered whitespace rules with categories, defaults, and fixability statuses in Markdown table format.
- Support for rule configuration options via `-C`, `-W`/`--warn`, `-A`/`--allow`, `-D`/`--deny`, and `-c`/`--config`.
- Support for `.spacelintrc.json`: rules and overrides.
- Comprehensive test fixtures and automated regression tests across all supported file formats.
