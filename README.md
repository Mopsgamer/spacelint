# spacelint

A fast, language-aware whitespace linter and fixer CLI written in the [Goose programming language](https://github.com/aardappel/goose).

See also [editorlint](https://github.com/editorlint/editorlint).

## Quick Start

```bash
spacelint --init                            # create config and schema
spacelint .                                 # lint the current directory
spacelint --fix .                           # fix issues in place
spacelint -c .config/spacelint.json .       # use an explicit config
spacelint -C 'indent=["warn", 2]' .         # set a rule option from the CLI
spacelint -A all -C 'indent=["error", 2]' . # disable all rules, enable only indent
```

## Features

- **Language aware**: Supports the languages and file formats listed in [Supported Languages](#supported-languages).
- **Output formats**:
  - `-f default` / `--format default`: Visual diagnostics with code snippets and caret underlines.
  - `-f agent` / `--format agent`: Compact, uncolored output for tools and agents. Groups repeated line ranges and multi-file issues.
  - `-f stylish` / `--format stylish`: ESLint-style output with aligned columns and a summary.
- **Rules and categories**:
  - `correctness`: `no-trailing-spaces`, `no-carriage-return`, `no-mixed-spaces-and-tabs`.
  - `style`: `indent` (default: tabs).
- **Configuration**: Use `-c` / `--config` for `.config/spacelint.json` with JSON Schema support and per-file overrides, or configure rules from the CLI with `-A`, `-W`, `-D`, and `-C`.
- **Multiline awareness**: Handles block comments, JSDoc/TSDoc `*` alignment, and multiline strings or raw literals.
- **Pipes**: Works with stdin and stdout, for example `cat file.js | spacelint --fix - > fixed.js`. Add an extension after `-` to set the language, for example `cat style.css | spacelint - css`.

## Supported Languages

- **Web and config**: TypeScript, JavaScript, JSON, YAML, XML, CSS, GraphQL, Vue, Svelte, Astro, Markdown, MDX, PROPS, INI, TOML.
- **Systems and compiled**: C, C++, Rust, Zig, Go, Vlang, D, Nim, Crystal, Odin, Assembly, AssemblyScript, Fortran, Ada, Pascal, Solidity, Vala, Verilog, VHDL.
- **JVM, .NET, and functional**: Java, Kotlin, C#, F#, Scala, Groovy, Clojure, Swift, Dart, Haskell, Elm, PureScript, Erlang, Elixir, OCaml, Haxe, Apex, Ballerina, Ceylon, Chapel, ReasonML, Rescript, Xtend.
- **Scripting and shell**: Python, Ruby, Perl, Julia, R, Lua, PHP, PowerShell, Shell, Tcl, Awk, CoffeeScript, Mojo, Raku, MoonScript, Hack, Wolfram.
- **Build and infrastructure**: Dockerfile, Makefile, CMake, Nix, Terraform, Starlark, GoTemplate.
- **Data and configuration languages**: SQL, CSV, TSV, Protobuf, Jsonnet, Dhall, KDL, CUE, Rego, Typst, QML.
- **Shaders**: GLSL, HLSL, WGSL, Metal, Cg, OpenCL, Godot Shaders.
- **Game scripts**: GameMaker GML, Wren, Squirrel, UnrealScript, QuakeC, Bethesda Papyrus, Godot GDScript.
- **Other**: Goose, Cobol, Smalltalk.

## Installation

`spacelint` ships as signed, standalone executables for Linux, macOS, Windows, and Termux/Android.

### Install With mise or packslip

With [mise](https://mise.jdx.dev) (recommended, mise 2026.9.2 or newer):

```bash
mise use -g packslip:github.com/Mopsgamer/spacelint
```

This uses mise's `packslip:` backend with the GitHub project identifier. It verifies the signed release manifest and manages the binary through mise. The packslip CLI is not needed with mise.

With [packslip](https://packslip.dev):

```bash
packslip install github.com/Mopsgamer/spacelint
```

Packslip verifies the same sigstore attestation (`packslip.sigstore.json`), downloads the binary for your OS and CPU, and links it into `~/.local/bin/`.

### Direct Download

Download the matching binary from the [Releases page](https://github.com/Mopsgamer/spacelint/releases):

| Platform | Architecture | Binary |
|---|---|---|
| Linux | x86_64 | [`spacelint-linux-x64`](https://github.com/Mopsgamer/spacelint/releases/latest/download/spacelint-linux-x64) |
| Linux / Android (Termux) | ARM64 | [`spacelint-linux-arm64`](https://github.com/Mopsgamer/spacelint/releases/latest/download/spacelint-linux-arm64) |
| macOS | Intel | [`spacelint-darwin-x64`](https://github.com/Mopsgamer/spacelint/releases/latest/download/spacelint-darwin-x64) |
| macOS | Apple Silicon | [`spacelint-darwin-arm64`](https://github.com/Mopsgamer/spacelint/releases/latest/download/spacelint-darwin-arm64) |
| Windows | x86_64 | [`spacelint-windows-x64.exe`](https://github.com/Mopsgamer/spacelint/releases/latest/download/spacelint-windows-x64.exe) |
| Windows | ARM64 | [`spacelint-windows-arm64.exe`](https://github.com/Mopsgamer/spacelint/releases/latest/download/spacelint-windows-arm64.exe) |

On Linux or macOS:

```bash
mkdir -p "$HOME/.local/bin"
curl -fsSL -o "$HOME/.local/bin/spacelint" https://github.com/Mopsgamer/spacelint/releases/latest/download/spacelint-linux-x64
chmod +x "$HOME/.local/bin/spacelint"
```

Make sure `$HOME/.local/bin` is in your `PATH`.

On Termux (Android):

```bash
curl -fsSL -o "$PREFIX/bin/spacelint" https://github.com/Mopsgamer/spacelint/releases/latest/download/spacelint-linux-arm64
chmod +x "$PREFIX/bin/spacelint"
```

### Build From Source

Install `goose` and put it in your `PATH`; for Clang SIMD builds on x86-64, also install `clang`. With [mise](https://mise.jdx.dev), both are pinned in `mise.toml`:

```bash
git clone https://github.com/Mopsgamer/spacelint.git
cd spacelint
mise install
mise exec -- python build.py build spacelint.goose --cc clang
./spacelint --help
```

Clang compiles the file processor as `simd fn` versions and selects AVX2 or AVX-512 at run time when the CPU supports it. The brace, JSON, and generic line scanners use that vector search for long plain runs and byte steps for short runs. Other compilers use the baseline path that Goose provides for `simd fn`. The build embeds the version from `git describe`. Release builds use the release tag. On Windows, the build creates `spacelint.exe`; run `spacelint.exe --help`.

Run the tests with:

```bash
python3 tests/run_tests.py
```

## Configuration

Spacelint uses `.config/spacelint.json` by default, following the [dot-config](https://dot-config.github.io/) layout.

When `-c` / `--config` is not given, spacelint loads config in this order:

1. `.config/spacelint.json`
2. `.spacelintrc.json` in the project root, if the first file is missing

Use `-c <path>` or `--config <path>` to load a specific file.

### Initialize Configuration

Run:

```bash
spacelint --init
```

This creates `.config/spacelint.json` and `.config/spacelint.schema.json`. The schema is packed into the binary, and the generated config references it with `"$schema": "./spacelint.schema.json"`:

```json
{
  "$schema": "./spacelint.schema.json",
  "categories": {
    "correctness": "warn",
    "style": "warn"
  },
  "rules": {
    "no-trailing-spaces": "warn",
    "no-carriage-return": "warn",
    "no-mixed-spaces-and-tabs": "warn",
    "indent": "warn"
  },
  "overrides": []
}
```

Editors use the schema for validation, autocomplete, and documentation. If you use the optional root `.spacelintrc.json` file, you can point `$schema` to the published [configuration_schema.json](configuration_schema.json) URL.

### Categories and Rules

- **`correctness`**: Catches whitespace errors.
  - `no-trailing-spaces`: Disallows trailing whitespace.
  - `no-carriage-return`: Disallows carriage returns (`\r`).
  - `no-mixed-spaces-and-tabs`: Disallows mixed indentation.
- **`style`**: Controls formatting preferences.
  - `indent`: Enforces consistent space or tab indentation and bracket nesting.
- **`all`**: Targets every rule.

### Severity Levels

- `"off"` / `"allow"` / `0`: Turn off the rule or category.
- `"warn"` / `1`: Report issues without failing the exit code.
- `"error"` / `"deny"` / `2`: Report issues as errors and return exit code `1`.

### Indentation

The `indent` rule accepts:

- **Off**: `"off"`.
- **Spaces**: `["warn", 2]`, `["error", 4]`, or simply `2` / `4`.
- **Tabs**: `["warn", "tabs"]` or `"tabs"`.
- **Auto-detection**: `["warn", "auto"]` or `"auto"`.
- **Block nesting**: Enabled by default. Set the third option to `{"blocks": "off"}` to disable it, or `"on"` to enable it.

Block nesting checks `{}`, `()`, and `[]` according to the file's language. `--fix` uses the same expected depth.

### Overrides

Use `overrides` to apply different rules to files or folders. This is useful for mixed conventions and ignored fixtures or vendor files:

```json
{
  "$schema": "./spacelint.schema.json",
  "categories": {
    "correctness": "warn"
  },
  "rules": {
    "indent": ["warn", 4]
  },
  "overrides": [
    {
      "files": ["*.json", "*.md", "*.yml", "*.yaml"],
      "rules": {
        "indent": ["warn", 2]
      }
    },
    {
      "files": ["vendor/**", "fixtures/**"],
      "categories": {
        "all": "off"
      }
    }
  ]
}
```
