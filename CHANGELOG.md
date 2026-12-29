# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Added dot-config support: `--init` creates `.config/spacelint.json` and `.config/spacelint.schema.json` from the embedded schema, and `.config/spacelint.json` is auto-loaded with priority over `.spacelintrc.json`.

### Changed

- The generic line scanner now builds its token start table from the file's language profile, so bytes that cannot start a comment or multiline string in that language skip the style dispatch.
- Indent analysis on languages without block or JSON nesting checks returns at once when a clean line already matches the target indentation, and skipped or disabled rule checks are no longer run.
- `timings` samples clock calls on large files so the timer overhead no longer inflates the scanner and indent rows.
- Indentation block and JSON nesting scans share one line pass with the comment and multiline-string scanner, and skip bytes that cannot change state.
- Brace-language, JSON, and generic line scanners are specialized. They step over short runs and use the byte-set vector search for long plain runs. Clang builds compile the file processor with `simd fn` versions (AVX2/AVX-512 on x86-64) and pick the widest one the CPU supports.
- Worker threads now run for all file-based commands, including single files and `timings`, instead of only large file sets.
- The fast brace scanner now handles `timings` and `--fix`. Trailing-space, indentation, fix, and timing logic is shared by both line scanners.
- `--fix` no longer builds unused diagnostics and copies runs of unchanged lines in one slice instead of once per line.
- Single-file lint writes formatted output directly from the worker instead of copying it through the worker queue and main buffer.
- The fast C-style scanner now also runs when block indentation checks or the indent rule are off.
- Timing totals and table output use shared helpers instead of repeated accumulation blocks. The shared line scanner is shown in its own "Shared scan" section below the rule table instead of as a rule row.
- Interactive mode reuses the scanner's line start table instead of scanning the file again to show source lines.
- Named scanner flags and size limits, shared config/formatter helpers, and separate stdin formatting and interactive prompt functions replace repeated inline blocks.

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
