# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Added dot-config support: `--init` creates `.config/spacelint.json` and `.config/spacelint.schema.json` from the embedded schema, and `.config/spacelint.json` is auto-loaded with priority over `.spacelintrc.json`.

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
