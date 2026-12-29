// spacelint: fast, language-aware whitespace linter and fixer CLI in Goose
import std;
import os;
import src.options;
import src.lang;
import src.rules;
import src.formatter;

// Process a single text buffer, either linting or fixing.
// Returns:
//   was_modified: bool
fn process_buffer(
    text: const u8[:],
    file_path: const u8[:],
    fix: bool,
    rules: const FileRules&,
    out_fixed: u8[>..]&,
    out_diags: Diagnostic[>..]&
) -> bool {
    var timings = zero_rule_timings();
    return process_buffer_with_rules(text, file_path, fix, rules, out_fixed, out_diags, timings, false);
}

// Same scan with real per-rule timing. Only the `timings` subcommand uses it,
// so normal lint runs never pay for the clock calls.
fn process_buffer_timed(
    text: const u8[:],
    file_path: const u8[:],
    fix: bool,
    rules: const FileRules&,
    out_fixed: u8[>..]&,
    out_diags: Diagnostic[>..]&,
    timings: RuleTimings&
) -> bool {
    return process_buffer_with_rules(text, file_path, fix, rules, out_fixed, out_diags, timings, true);
}

fn uses_brace_nesting_indent(language: Lang) -> bool {
    return language == Lang.TypeScript || language == Lang.JavaScript ||
        language == Lang.CPP || language == Lang.C || language == Lang.Rust ||
        language == Lang.Zig || language == Lang.Goose || language == Lang.Vlang ||
        language == Lang.D || language == Lang.AssemblyScript || language == Lang.Kotlin ||
        language == Lang.Java || language == Lang.Dart || language == Lang.Odin ||
        language == Lang.Go || language == Lang.Swift || language == Lang.CSharp ||
        language == Lang.Scala || language == Lang.PHP || language == Lang.Solidity ||
        language == Lang.Protobuf || language == Lang.Shader || language == Lang.Groovy ||
        language == Lang.Haxe || language == Lang.Typst || language == Lang.KDL ||
        language == Lang.CUE || language == Lang.Verilog || language == Lang.Apex ||
        language == Lang.Ballerina || language == Lang.Ceylon || language == Lang.Chapel ||
        language == Lang.Hack || language == Lang.QML || language == Lang.ReasonML ||
        language == Lang.Rescript || language == Lang.Vala || language == Lang.Xtend ||
        language == Lang.GameDev;
}

// Per-file language profile. The line scanner used to re-derive these from
// `Lang` on every byte; computing them once turns dozens of enum comparisons
// per byte into a single small-enum switch.
enum CommentStyle {
    None,
    HtmlLike,
    HaskellLike,
    MlLike,
    NimStyle,
    PowerShellStyle,
    LuaStyle,
    SqlLike,
    CStyle,
    PapyrusStyle,
    HashLike,
    CobolStyle,
    SmalltalkStyle,
    ErlangStyle,
    FortranStyle,
    AsmCljStyle
}

enum MultiStrStyle {
    None,
    Backtick,
    CsvQuote,
    TripleDouble,
    TripleBoth,
    RustRaw,
    LuaLong
}

struct LangProfile {
    comment: CommentStyle,
    multiline: MultiStrStyle,
    fsharp_pascal: bool,
    php_hack: bool,
    ini_style: bool,
    terraform_jsonnet: bool,
    sql_dhall: bool,
    assembly: bool,
    json_file: bool,
    brace_nesting: bool
}

fn comment_style(language: Lang) -> CommentStyle {
    if language == Lang.XML || language == Lang.Markdown || language == Lang.MDX ||
        language == Lang.Vue || language == Lang.Svelte || language == Lang.Astro ||
        language == Lang.GoTemplate {
        return CommentStyle.HtmlLike;
    }
    if language == Lang.Haskell || language == Lang.Elm || language == Lang.PureScript {
        return CommentStyle.HaskellLike;
    }
    if language == Lang.OCaml || language == Lang.FSharp || language == Lang.Pascal ||
        language == Lang.Wolfram {
        return CommentStyle.MlLike;
    }
    if language == Lang.Nim { return CommentStyle.NimStyle; }
    if language == Lang.PowerShell { return CommentStyle.PowerShellStyle; }
    if language == Lang.Lua { return CommentStyle.LuaStyle; }
    if language == Lang.SQL || language == Lang.Ada || language == Lang.VHDL ||
        language == Lang.Dhall {
        return CommentStyle.SqlLike;
    }
    if language == Lang.TypeScript || language == Lang.JavaScript || language == Lang.CPP ||
        language == Lang.C || language == Lang.Rust || language == Lang.Zig ||
        language == Lang.JSON || language == Lang.Goose || language == Lang.Vlang ||
        language == Lang.D || language == Lang.AssemblyScript || language == Lang.Kotlin ||
        language == Lang.Java || language == Lang.Dart || language == Lang.Odin ||
        language == Lang.Go || language == Lang.Swift || language == Lang.CSharp ||
        language == Lang.Scala || language == Lang.CSS || language == Lang.PHP ||
        language == Lang.Solidity || language == Lang.Protobuf || language == Lang.Shader ||
        language == Lang.Groovy || language == Lang.Haxe || language == Lang.Typst ||
        language == Lang.KDL || language == Lang.CUE || language == Lang.Verilog ||
        language == Lang.Apex || language == Lang.Ballerina || language == Lang.Ceylon ||
        language == Lang.Chapel || language == Lang.Hack || language == Lang.QML ||
        language == Lang.ReasonML || language == Lang.Rescript || language == Lang.Vala ||
        language == Lang.Xtend || language == Lang.GameDev {
        return CommentStyle.CStyle;
    }
    if language == Lang.Papyrus { return CommentStyle.PapyrusStyle; }
    if language == Lang.YAML || language == Lang.INI || language == Lang.TOML ||
        language == Lang.PROPS || language == Lang.Python || language == Lang.Ruby ||
        language == Lang.Shell || language == Lang.R || language == Lang.Julia ||
        language == Lang.Perl || language == Lang.Elixir || language == Lang.GraphQL ||
        language == Lang.Dockerfile || language == Lang.Makefile || language == Lang.Nix ||
        language == Lang.Terraform || language == Lang.Crystal || language == Lang.CMake ||
        language == Lang.Tcl || language == Lang.Awk || language == Lang.CoffeeScript ||
        language == Lang.Mojo || language == Lang.Jsonnet || language == Lang.Rego ||
        language == Lang.GDScript || language == Lang.MoonScript || language == Lang.Raku ||
        language == Lang.Starlark {
        return CommentStyle.HashLike;
    }
    if language == Lang.Cobol { return CommentStyle.CobolStyle; }
    if language == Lang.Smalltalk { return CommentStyle.SmalltalkStyle; }
    if language == Lang.Erlang { return CommentStyle.ErlangStyle; }
    if language == Lang.Fortran { return CommentStyle.FortranStyle; }
    if language == Lang.Assembly || language == Lang.Clojure { return CommentStyle.AsmCljStyle; }
    return CommentStyle.None;
}

fn multi_str_style(language: Lang) -> MultiStrStyle {
    if language == Lang.TypeScript || language == Lang.JavaScript || language == Lang.Goose ||
        language == Lang.Go || language == Lang.Markdown || language == Lang.MDX ||
        language == Lang.AssemblyScript || language == Lang.Vue || language == Lang.Svelte ||
        language == Lang.Astro || language == Lang.Nix {
        return MultiStrStyle.Backtick;
    }
    if language == Lang.CSV || language == Lang.TSV { return MultiStrStyle.CsvQuote; }
    if language == Lang.Python || language == Lang.Elixir { return MultiStrStyle.TripleBoth; }
    if language == Lang.TOML || language == Lang.Kotlin || language == Lang.Julia ||
        language == Lang.GraphQL {
        return MultiStrStyle.TripleDouble;
    }
    if language == Lang.Rust { return MultiStrStyle.RustRaw; }
    if language == Lang.Lua { return MultiStrStyle.LuaLong; }
    return MultiStrStyle.None;
}

fn lang_profile(language: Lang) -> LangProfile {
    return LangProfile {
        comment: comment_style(language),
        multiline: multi_str_style(language),
        fsharp_pascal: language == Lang.FSharp || language == Lang.Pascal,
        php_hack: language == Lang.PHP || language == Lang.Hack,
        ini_style: language == Lang.INI,
        terraform_jsonnet: language == Lang.Terraform || language == Lang.Jsonnet,
        sql_dhall: language == Lang.SQL || language == Lang.Dhall,
        assembly: language == Lang.Assembly,
        json_file: language == Lang.JSON,
        brace_nesting: uses_brace_nesting_indent(language)
    };
}

fn update_brace_nesting_depth(
    line: const u8[:],
    depth: i32,
    in_block_comment: bool&,
    quote: u8&,
    escaped: bool&,
    in_extern_c_block: bool&,
    is_preprocessor_line: bool,
    is_extern_c_open_line: bool
) -> i32 {
    var result = depth;
    if is_preprocessor_line {
        return result;
    }

    if in_extern_c_block {
        var first = 0;
        while first < line.len && (line[first] == ' ' || line[first] == '\t') { first++; }
        if first < line.len && line[first] == '}' {
            in_extern_c_block = false;
        }
        return result;
    }
    if is_extern_c_open_line {
        in_extern_c_block = true;
        return result;
    }

    var idx = 0;
    while idx < line.len {
        let c = line[idx];
        if in_block_comment {
            if idx + 1 < line.len && c == '*' && line[idx + 1] == '/' {
                in_block_comment = false;
                idx += 2;
                continue;
            }
        } else if quote != 0 {
            if escaped {
                escaped = false;
            } else if c == '\\' {
                escaped = true;
            } else if c == quote {
                quote = 0;
            }
        } else if idx + 1 < line.len && c == '/' && line[idx + 1] == '/' {
            break;
        } else if idx + 1 < line.len && c == '/' && line[idx + 1] == '*' {
            in_block_comment = true;
            idx += 2;
            continue;
        } else if c == '"' || c == '\'' || c == '`' {
            quote = c;
        } else if c == '{' || c == '(' || c == '[' {
            result++;
        } else if c == '}' || c == ')' || c == ']' {
            result--;
            if result < 0 { result = 0; }
        }
        idx++;
    }
    escaped = false;
    return result;
}

// Bytes that can open a comment or a multiline string in any supported
// language. The scanner uses this table to skip the per-byte style dispatch
// for the far more common bytes that cannot start one.
fn build_start_byte_table() -> bool[256] {
    var table: bool[256] = [false; 256];
    table[47] = true; // '/'
    table[35] = true; // '#'
    table[59] = true; // ';'
    table[60] = true; // '<'
    table[123] = true; // '{'
    table[45] = true; // '-'
    table[40] = true; // '('
    table[42] = true; // '*'
    table[91] = true; // '['
    table[96] = true; // '`'
    table[34] = true; // '"'
    table[39] = true; // '\''
    table[114] = true; // 'r'
    table[37] = true; // '%'
    table[33] = true; // '!'
    return table;
}

fn process_buffer_with_rules(
    text: const u8[:],
    file_path: const u8[:],
    fix: bool,
    rules: const FileRules&,
    out_fixed: u8[>..]&,
    out_diags: Diagnostic[>..]&,
    timings: RuleTimings&,
    collect_timings: bool
) -> bool {
    let language = detect_lang(file_path);

    // Determine target indentation for this file. The extension/global choice
    // was already resolved in main, so workers only see flat rule values.
    var target_indent_spaces = false;
    var indent_step: i32 = 4;
    var indent_disabled = (rules.indent_sev == RuleSeverity.Off);

    match rules.indent_kind {
        Tabs => {
            target_indent_spaces = false;
            indent_step = 4;
            indent_disabled = false;
        },
        Spaces s => {
            target_indent_spaces = true;
            indent_step = s.n;
            indent_disabled = false;
        },
        Auto => {
            let sp, st = autodetect_spaces(text);
            target_indent_spaces = sp;
            indent_step = st;
            indent_disabled = false;
        },
        Off => {
            indent_disabled = true;
        }
    }

    if rules.indent_sev == RuleSeverity.Off {
        indent_disabled = true;
    }

    let profile = lang_profile(language);
    let start_bytes = build_start_byte_table();
    let json_indent_enabled = rules.indent_blocks && !indent_disabled && profile.json_file;
    let brace_indent_enabled = rules.indent_blocks && !indent_disabled &&
        !profile.json_file && profile.brace_nesting;
    let need_leading_scan = !indent_disabled ||
        rules.mixed_spaces_tabs_sev != RuleSeverity.Off || brace_indent_enabled;

    // State for tracking multiline block comments and multiline strings
    var in_block_comment = false;
    var in_multiline_str = false;
    var str_delimiter: u8 = 0; // '`', '"', '\'', ']'
    var str_delimiter_len: i32 = 1; // 1 for `, 2 for ]], 3 for """ or '''
    var json_indent_depth: i32 = 0;
    var json_in_block_comment = false;
    var brace_indent_depth: i32 = 0;
    var brace_in_block_comment = false;
    var brace_quote: u8 = 0;
    var brace_escaped = false;
    var brace_in_extern_c_block = false;
    var was_modified = false;

    // Scan lines
    var pos = 0;
    var line_num: i32 = 1;

    while pos < text.len {
        let line_start = pos;
        while pos < text.len && text[pos] != '\n' {
            pos++;
        }
        let line_end = pos; // pos points to '\n' or EOF
        if pos < text.len && text[pos] == '\n' {
            pos++; // advance past newline for next line
        }

        let raw_line = text[line_start..line_end];

        // 1. Check for carriage return or trailing whitespace
        var t_trail_start: i64 = 0;
        if collect_timings { t_trail_start = clock_ns(); }
        let trailing_len = get_trailing_ws_len(raw_line);
        let line_has_cr_suffix = raw_line.len > 0 && raw_line[raw_line.len - 1] == '\r';
        let is_cr_only = trailing_len == 1 && line_has_cr_suffix;
        if collect_timings {
            let dt = clock_ns() - t_trail_start;
            if is_cr_only { timings.carriage_ns += dt; } else { timings.trailing_ns += dt; }
        }

        let content_len = raw_line.len - trailing_len;
        let trimmed_line = raw_line[0..content_len];

        // 2. Multiline string / comment state tracking before line processing
        var line_is_in_multiline_str = in_multiline_str;
        var line_is_in_block_comment = in_block_comment;

        // Inspect trimmed_line characters to update multiline state
        var t_scan_start: i64 = 0;
        if collect_timings { t_scan_start = clock_ns(); }
        var idx = 0;
        while idx < trimmed_line.len {
            let c = trimmed_line[idx];
            if in_multiline_str {
                // Look for ending delimiter
                if str_delimiter_len == 3 {
                    if idx + 2 < trimmed_line.len && trimmed_line[idx] == str_delimiter && trimmed_line[idx + 1] == str_delimiter && trimmed_line[idx + 2] == str_delimiter {
                        if idx == 0 || trimmed_line[idx - 1] != '\\' {
                            in_multiline_str = false;
                            idx += 2;
                        }
                    }
                } else if str_delimiter_len == 2 {
                    if idx + 1 < trimmed_line.len && trimmed_line[idx] == ']' && trimmed_line[idx + 1] == ']' {
                        in_multiline_str = false;
                        idx += 1;
                    }
                } else {
                    if c == str_delimiter {
                        // Check for escape
                        if idx == 0 || trimmed_line[idx - 1] != '\\' {
                            in_multiline_str = false;
                        }
                    }
                }
            } else if in_block_comment {
                match profile.comment {
                    HtmlLike => {
                        if idx + 2 < trimmed_line.len && trimmed_line[idx] == '-' && trimmed_line[idx + 1] == '-' && trimmed_line[idx + 2] == '>' {
                            in_block_comment = false;
                            idx += 2;
                        } else if idx + 1 < trimmed_line.len && trimmed_line[idx] == '*' && trimmed_line[idx + 1] == '/' {
                            in_block_comment = false;
                            idx += 1;
                        } else if idx + 2 < trimmed_line.len && trimmed_line[idx] == '*' && trimmed_line[idx + 1] == '/' && trimmed_line[idx + 2] == '}' {
                            in_block_comment = false;
                            idx += 2;
                        }
                    },
                    HaskellLike => {
                        if idx + 1 < trimmed_line.len && trimmed_line[idx] == '-' && trimmed_line[idx + 1] == '}' {
                            in_block_comment = false;
                            idx += 1;
                        }
                    },
                    MlLike => {
                        if idx + 1 < trimmed_line.len && trimmed_line[idx] == '*' && trimmed_line[idx + 1] == ')' {
                            in_block_comment = false;
                            idx += 1;
                        }
                    },
                    NimStyle => {
                        if idx + 1 < trimmed_line.len && trimmed_line[idx] == ']' && trimmed_line[idx + 1] == '#' {
                            in_block_comment = false;
                            idx += 1;
                        }
                    },
                    PowerShellStyle => {
                        if idx + 1 < trimmed_line.len && trimmed_line[idx] == '#' && trimmed_line[idx + 1] == '>' {
                            in_block_comment = false;
                            idx += 1;
                        }
                    },
                    LuaStyle => {
                        if idx + 1 < trimmed_line.len && trimmed_line[idx] == ']' && trimmed_line[idx + 1] == ']' {
                            in_block_comment = false;
                            idx += 1;
                        }
                    },
                    _ => {
                        if idx + 1 < trimmed_line.len && trimmed_line[idx] == '*' && trimmed_line[idx + 1] == '/' {
                            in_block_comment = false;
                            idx += 1;
                        }
                    }
                }
            } else {
                // Not in multiline string or comment. Only a handful of
                // bytes can begin a comment or string token, so skip the
                // style dispatch for everything else.
                if !start_bytes[c] {
                    idx++;
                    continue;
                }
                // Check for block comment start
                match profile.comment {
                    HtmlLike => {
                        if idx + 3 < trimmed_line.len && trimmed_line[idx] == '<' && trimmed_line[idx + 1] == '!' && trimmed_line[idx + 2] == '-' && trimmed_line[idx + 3] == '-' {
                            in_block_comment = true;
                            idx += 3;
                        } else if idx + 3 < trimmed_line.len && trimmed_line[idx] == '{' && trimmed_line[idx + 1] == '{' && trimmed_line[idx + 2] == '/' && trimmed_line[idx + 3] == '*' {
                            in_block_comment = true;
                            idx += 3;
                        } else if idx + 1 < trimmed_line.len && trimmed_line[idx] == '/' && trimmed_line[idx + 1] == '*' {
                            in_block_comment = true;
                            idx += 1;
                        } else if idx + 1 < trimmed_line.len && trimmed_line[idx] == '/' && trimmed_line[idx + 1] == '/' {
                            break;
                        }
                    },
                    HaskellLike => {
                        if idx + 1 < trimmed_line.len && trimmed_line[idx] == '{' && trimmed_line[idx + 1] == '-' {
                            in_block_comment = true;
                            idx += 1;
                        } else if idx + 1 < trimmed_line.len && trimmed_line[idx] == '-' && trimmed_line[idx + 1] == '-' {
                            break;
                        }
                    },
                    MlLike => {
                        if idx + 1 < trimmed_line.len && trimmed_line[idx] == '(' && trimmed_line[idx + 1] == '*' {
                            in_block_comment = true;
                            idx += 1;
                        } else if profile.fsharp_pascal && idx + 1 < trimmed_line.len && trimmed_line[idx] == '/' && trimmed_line[idx + 1] == '/' {
                            break;
                        }
                    },
                    NimStyle => {
                        if idx + 1 < trimmed_line.len && trimmed_line[idx] == '#' && trimmed_line[idx + 1] == '[' {
                            in_block_comment = true;
                            idx += 1;
                        } else if c == '#' {
                            break;
                        }
                    },
                    PowerShellStyle => {
                        if idx + 1 < trimmed_line.len && trimmed_line[idx] == '<' && trimmed_line[idx + 1] == '#' {
                            in_block_comment = true;
                            idx += 1;
                        } else if c == '#' {
                            break;
                        }
                    },
                    LuaStyle => {
                        if idx + 3 < trimmed_line.len && trimmed_line[idx] == '-' && trimmed_line[idx + 1] == '-' && trimmed_line[idx + 2] == '[' && trimmed_line[idx + 3] == '[' {
                            in_block_comment = true;
                            idx += 3;
                        } else if idx + 1 < trimmed_line.len && trimmed_line[idx] == '-' && trimmed_line[idx + 1] == '-' {
                            // Lua line comment to end of line
                            break;
                        }
                    },
                    SqlLike => {
                        if profile.sql_dhall && idx + 1 < trimmed_line.len && trimmed_line[idx] == '/' && trimmed_line[idx + 1] == '*' {
                            in_block_comment = true;
                            idx += 1;
                        } else if idx + 1 < trimmed_line.len && trimmed_line[idx] == '-' && trimmed_line[idx + 1] == '-' {
                            break;
                        }
                    },
                    CStyle => {
                        if idx + 1 < trimmed_line.len && trimmed_line[idx] == '/' && trimmed_line[idx + 1] == '*' {
                            in_block_comment = true;
                            idx += 1;
                        } else if idx + 1 < trimmed_line.len && trimmed_line[idx] == '/' && trimmed_line[idx + 1] == '/' {
                            // Line comment to end of line
                            break;
                        } else if profile.php_hack && c == '#' {
                            break;
                        }
                    },
                    PapyrusStyle => {
                        if c == ';' {
                            break;
                        }
                    },
                    HashLike => {
                        if profile.terraform_jsonnet && idx + 1 < trimmed_line.len && trimmed_line[idx] == '/' && trimmed_line[idx + 1] == '*' {
                            in_block_comment = true;
                            idx += 1;
                        } else if profile.terraform_jsonnet && idx + 1 < trimmed_line.len && trimmed_line[idx] == '/' && trimmed_line[idx + 1] == '/' {
                            break;
                        } else if c == '#' || (profile.ini_style && c == ';') {
                            // Line comment to end of line
                            break;
                        }
                    },
                    CobolStyle => {
                        if idx + 1 < trimmed_line.len && trimmed_line[idx] == '*' && trimmed_line[idx + 1] == '>' {
                            break;
                        }
                    },
                    SmalltalkStyle => {
                        if c == '"' {
                            break;
                        }
                    },
                    ErlangStyle => {
                        if c == '%' {
                            break;
                        }
                    },
                    FortranStyle => {
                        if c == '!' {
                            break;
                        }
                    },
                    AsmCljStyle => {
                        if c == ';' || (profile.assembly && c == '#') {
                            // Line comment to end of line
                            break;
                        }
                    },
                    _ => {}
                }

                // Check for multiline string start
                if !in_block_comment {
                    match profile.multiline {
                        Backtick => {
                            if c == '`' {
                                in_multiline_str = true;
                                str_delimiter = '`';
                                str_delimiter_len = 1;
                            }
                        },
                        CsvQuote => {
                            if c == '"' {
                                in_multiline_str = true;
                                str_delimiter = '"';
                                str_delimiter_len = 1;
                            }
                        },
                        TripleDouble => {
                            if idx + 2 < trimmed_line.len && c == '"' && trimmed_line[idx + 1] == '"' && trimmed_line[idx + 2] == '"' {
                                in_multiline_str = true;
                                str_delimiter = '"';
                                str_delimiter_len = 3;
                                idx += 2;
                            }
                        },
                        TripleBoth => {
                            if idx + 2 < trimmed_line.len && c == '"' && trimmed_line[idx + 1] == '"' && trimmed_line[idx + 2] == '"' {
                                in_multiline_str = true;
                                str_delimiter = '"';
                                str_delimiter_len = 3;
                                idx += 2;
                            } else if idx + 2 < trimmed_line.len && c == '\'' && trimmed_line[idx + 1] == '\'' && trimmed_line[idx + 2] == '\'' {
                                in_multiline_str = true;
                                str_delimiter = '\'';
                                str_delimiter_len = 3;
                                idx += 2;
                            }
                        },
                        RustRaw => {
                            if idx + 2 < trimmed_line.len && c == 'r' && trimmed_line[idx + 1] == '#' && trimmed_line[idx + 2] == '"' {
                                in_multiline_str = true;
                                str_delimiter = '"';
                                str_delimiter_len = 1;
                                idx += 2;
                            }
                        },
                        LuaLong => {
                            if idx + 1 < trimmed_line.len && c == '[' && trimmed_line[idx + 1] == '[' {
                                in_multiline_str = true;
                                str_delimiter = ']';
                                str_delimiter_len = 2;
                                idx += 1;
                            }
                        },
                        _ => {}
                    }
                }
            }
            idx++;
        }
        if collect_timings {
            timings.scanner_ns += clock_ns() - t_scan_start;
            timings.scanner_calls++;
        }

        // Report trailing whitespace / carriage return if not in multiline string
        if !line_is_in_multiline_str {
            if collect_timings {
                if rules.trailing_spaces_sev != RuleSeverity.Off { timings.trailing_calls++; }
                if rules.carriage_return_sev != RuleSeverity.Off { timings.carriage_calls++; }
            }
            if trailing_len > 0 {
                let rule_sev = if is_cr_only { rules.carriage_return_sev } else { rules.trailing_spaces_sev };

                if rule_sev != RuleSeverity.Off {
                    var t_diag_start: i64 = 0;
                    if collect_timings { t_diag_start = clock_ns(); }
                    let d = Diagnostic {
                        line: line_num,
                        col: (content_len + 1) as! i32,
                        end_col: (raw_line.len + 1) as! i32,
                        rule: if is_cr_only { "no-carriage-return" } else { "no-trailing-spaces" },
                        message: if is_cr_only { "Unexpected carriage return found at end of line" } else { "Trailing whitespace found" },
                        severity: rule_sev
                    };
                    out_diags.push(d);
                    if collect_timings {
                        let dt = clock_ns() - t_diag_start;
                        if is_cr_only { timings.carriage_ns += dt; } else { timings.trailing_ns += dt; }
                    }
                }
            }
        }

        // 3. Indentation analysis & fixing
        // Examine leading whitespace
        let is_empty_line = trimmed_line.len == 0;
        var leading_spaces: i32 = 0;
        var leading_tabs: i32 = 0;
        var lead_idx = 0;
        var t_lead_start: i64 = 0;
        if collect_timings { t_lead_start = clock_ns(); }
        if need_leading_scan {
            while lead_idx < trimmed_line.len && (trimmed_line[lead_idx] == ' ' || trimmed_line[lead_idx] == '\t') {
                if trimmed_line[lead_idx] == ' ' {
                    leading_spaces++;
                } else {
                    leading_tabs++;
                }
                lead_idx++;
            }
        }
        if collect_timings {
            let dt = clock_ns() - t_lead_start;
            if rules.mixed_spaces_tabs_sev != RuleSeverity.Off {
                timings.mixed_ns += dt;
                if !is_empty_line && !line_is_in_multiline_str { timings.mixed_calls++; }
            } else if !indent_disabled && rules.indent_sev != RuleSeverity.Off {
                timings.indent_ns += dt;
            }
        }

        var t_indent_start: i64 = 0;
        if collect_timings { t_indent_start = clock_ns(); }

        var json_tab_indent: i32 = 0;
        if json_indent_enabled {
            var expected_depth = json_indent_depth;
            if !json_in_block_comment {
                var prefix_idx = lead_idx;
                while prefix_idx < trimmed_line.len && (trimmed_line[prefix_idx] == '}' || trimmed_line[prefix_idx] == ']') {
                    expected_depth--;
                    prefix_idx++;
                }
            }
            if expected_depth < 0 {
                expected_depth = 0;
            }
            json_tab_indent = expected_depth;

            var in_json_string = false;
            var json_escape = false;
            var in_json_line_comment = false;
            var json_idx = 0;
            while json_idx < trimmed_line.len {
                let c = trimmed_line[json_idx];
                if in_json_line_comment {
                    break;
                } else if json_in_block_comment {
                    if json_idx + 1 < trimmed_line.len && c == '*' && trimmed_line[json_idx + 1] == '/' {
                        json_in_block_comment = false;
                        json_idx += 2;
                        continue;
                    }
                } else if in_json_string {
                    if json_escape {
                        json_escape = false;
                    } else if c == '\\' {
                        json_escape = true;
                    } else if c == '"' {
                        in_json_string = false;
                    }
                } else if c == '"' {
                    in_json_string = true;
                } else if json_idx + 1 < trimmed_line.len && c == '/' && trimmed_line[json_idx + 1] == '/' {
                    in_json_line_comment = true;
                } else if json_idx + 1 < trimmed_line.len && c == '/' && trimmed_line[json_idx + 1] == '*' {
                    json_in_block_comment = true;
                    json_idx += 2;
                    continue;
                } else if c == '{' || c == '[' {
                    json_indent_depth++;
                } else if c == '}' || c == ']' {
                    json_indent_depth--;
                    if json_indent_depth < 0 {
                        json_indent_depth = 0;
                    }
                }
                json_idx++;
            }
        }

        var brace_expected_indent = brace_indent_depth;
        var brace_line_is_closer = false;
        let brace_is_preprocessor_line = brace_indent_enabled &&
            lead_idx < trimmed_line.len && trimmed_line[lead_idx] == '#';
        var brace_is_extern_c_open_line = false;
        var brace_line_is_code = false;
        if brace_indent_enabled {
            let brace_code = trimmed_line[lead_idx..];
            brace_is_extern_c_open_line = language == Lang.CPP && brace_code.len >= 12 &&
                brace_code[0..12] == "extern \"C\" {";
            brace_line_is_code = !brace_in_block_comment &&
                brace_quote == 0 && !brace_in_extern_c_block && !brace_is_preprocessor_line;
            if brace_line_is_code && brace_indent_depth == 0 &&
                (lead_idx >= trimmed_line.len || trimmed_line[lead_idx] != '}') {
                brace_line_is_code = false;
            }
        }
        if brace_line_is_code {
            var closing_idx = lead_idx;
            while closing_idx < trimmed_line.len &&
                (trimmed_line[closing_idx] == '}' || trimmed_line[closing_idx] == ')' || trimmed_line[closing_idx] == ']') {
                brace_expected_indent--;
                closing_idx++;
            }
            brace_line_is_closer = closing_idx > lead_idx;
            let code = trimmed_line[lead_idx..];
            if !brace_line_is_closer &&
                ((code.len >= 4 && code[0..4] == "case") ||
                 (code.len >= 8 && code[0..8] == "default:")) {
                brace_expected_indent--;
            }
            if brace_expected_indent < 0 {
                brace_expected_indent = 0;
            }
        }

        let is_mixed = leading_spaces > 0 && leading_tabs > 0;
        var brace_indent_mismatch = false;
        if brace_line_is_code {
            if target_indent_spaces {
                if brace_line_is_closer {
                    brace_indent_mismatch = leading_spaces != brace_expected_indent * indent_step;
                } else {
                    brace_indent_mismatch = leading_spaces < brace_expected_indent * indent_step;
                }
            } else if brace_line_is_closer {
                brace_indent_mismatch = leading_tabs != brace_expected_indent;
            } else {
                brace_indent_mismatch = leading_tabs < brace_expected_indent;
            }
        }

        // Check for JSDoc / TSDoc exception:
        // Inside a block comment, a line starting with tabs and spaces aligning '*' (e.g. `\t * ...`)
        var is_jsdoc_star_line = false;
        if line_is_in_block_comment && lead_idx < trimmed_line.len && trimmed_line[lead_idx] == '*' {
            is_jsdoc_star_line = true;
        }

        // Check indentation mismatch if not inside multiline string and not an empty line
        if !line_is_in_multiline_str && !is_empty_line {
            if is_mixed && !is_jsdoc_star_line && rules.mixed_spaces_tabs_sev != RuleSeverity.Off {
                let d = Diagnostic {
                    line: line_num,
                    col: 1,
                    end_col: (lead_idx + 1) as! i32,
                    rule: "no-mixed-spaces-and-tabs",
                    message: "Mixed spaces and tabs found in indentation",
                    severity: rules.mixed_spaces_tabs_sev
                };
                out_diags.push(d);
            } else if !indent_disabled && rules.indent_sev != RuleSeverity.Off {
                if target_indent_spaces && leading_tabs > 0 {
                    let d = Diagnostic {
                        line: line_num,
                        col: 1,
                        end_col: (lead_idx + 1) as! i32,
                        rule: "indent",
                        message: "Expected space indentation but found tabs",
                        severity: rules.indent_sev
                    };
                    out_diags.push(d);
                } else if target_indent_spaces && json_indent_enabled &&
                    leading_spaces != json_tab_indent * indent_step {
                    let d = Diagnostic {
                        line: line_num,
                        col: 1,
                        end_col: (lead_idx + 1) as! i32,
                        rule: "indent",
                        message: "Indentation does not match JSON nesting depth",
                        severity: rules.indent_sev
                    };
                    out_diags.push(d);
                } else if target_indent_spaces && brace_indent_mismatch {
                    let d = Diagnostic {
                        line: line_num,
                        col: 1,
                        end_col: (lead_idx + 1) as! i32,
                        rule: "indent",
                        message: "Indentation does not match block nesting depth",
                        severity: rules.indent_sev
                    };
                    out_diags.push(d);
                } else if !target_indent_spaces && leading_spaces > 0 && !is_jsdoc_star_line {
                    let d = Diagnostic {
                        line: line_num,
                        col: 1,
                        end_col: (lead_idx + 1) as! i32,
                        rule: "indent",
                        message: "Expected tab indentation but found spaces",
                        severity: rules.indent_sev
                    };
                    out_diags.push(d);
                } else if !target_indent_spaces && json_indent_enabled &&
                    leading_tabs != json_tab_indent {
                    let d = Diagnostic {
                        line: line_num,
                        col: 1,
                        end_col: (lead_idx + 1) as! i32,
                        rule: "indent",
                        message: "Indentation does not match JSON nesting depth",
                        severity: rules.indent_sev
                    };
                    out_diags.push(d);
                } else if !target_indent_spaces && brace_indent_mismatch {
                    let d = Diagnostic {
                        line: line_num,
                        col: 1,
                        end_col: (lead_idx + 1) as! i32,
                        rule: "indent",
                        message: "Indentation does not match block nesting depth",
                        severity: rules.indent_sev
                    };
                    out_diags.push(d);
                }
            }
        }

        if brace_indent_enabled {
            brace_indent_depth = update_brace_nesting_depth(
                trimmed_line,
                brace_indent_depth,
                brace_in_block_comment,
                brace_quote,
                brace_escaped,
                brace_in_extern_c_block,
                brace_is_preprocessor_line,
                brace_is_extern_c_open_line
            );
        }

        if collect_timings {
            timings.indent_ns += clock_ns() - t_indent_start;
            if !is_empty_line && !line_is_in_multiline_str && !indent_disabled &&
                rules.indent_sev != RuleSeverity.Off {
                timings.indent_calls++;
            }
        }

        // 4. Construct fixed line
        if fix {
            if is_empty_line {
                if raw_line.len > 0 {
                    was_modified = true;
                }
            } else if line_is_in_multiline_str {
                // Preserve multiline strings verbatim, only strip \r at end if carriage-return rule not off
                if raw_line.len > 0 && raw_line[raw_line.len - 1] == '\r' && rules.carriage_return_sev != RuleSeverity.Off {
                    out_fixed.append(raw_line[0..raw_line.len - 1]);
                    was_modified = true;
                } else {
                    out_fixed.append(raw_line);
                }
            } else {
                let rest_of_line = trimmed_line[lead_idx..];
                if indent_disabled || rules.indent_sev == RuleSeverity.Off {
                    out_fixed.append(trimmed_line);
                } else {
                    // Indentation conversion
                    if json_indent_enabled && !target_indent_spaces {
                        for t in json_tab_indent { out_fixed.push('\t'); }
                        out_fixed.append(rest_of_line);
                    } else if brace_line_is_code {
                        if target_indent_spaces {
                            let indent_spaces = if brace_line_is_closer || leading_spaces < brace_expected_indent * indent_step {
                                brace_expected_indent * indent_step
                            } else {
                                leading_tabs * indent_step + leading_spaces
                            };
                            for s in indent_spaces { out_fixed.push(' '); }
                        } else {
                            let indent_tabs = if brace_line_is_closer || leading_tabs < brace_expected_indent {
                                brace_expected_indent
                            } else {
                                leading_tabs
                            };
                            for t in indent_tabs { out_fixed.push('\t'); }
                        }
                        out_fixed.append(rest_of_line);
                    } else if is_jsdoc_star_line {
                        if !target_indent_spaces {
                            for t in leading_tabs { out_fixed.push('\t'); }
                            out_fixed.push(' ');
                            out_fixed.append(rest_of_line);
                        } else {
                            let total_spaces = leading_tabs * indent_step + leading_spaces;
                            for s in total_spaces { out_fixed.push(' '); }
                            out_fixed.append(rest_of_line);
                        }
                    } else if target_indent_spaces {
                        let total_spaces = leading_tabs * indent_step + leading_spaces;
                        for s in total_spaces { out_fixed.push(' '); }
                        out_fixed.append(rest_of_line);
                    } else {
                        let tabs_from_spaces = (leading_spaces + indent_step - 1) / indent_step;
                        let total_tabs = leading_tabs + tabs_from_spaces;
                        for t in total_tabs { out_fixed.push('\t'); }
                        out_fixed.append(rest_of_line);
                    }
                }

                if raw_line.len != (out_fixed.len - line_start) {
                    was_modified = true;
                }
            }

            // Always add standard LF newline
            out_fixed.push('\n');
        }

        line_num++;
    }

    return was_modified;
}

// Formats every diagnostic for one file into `out`. The same formatter is used
// by the single-threaded path and by worker threads, so output is identical.
fn format_file_diagnostics(
    out: u8[>..]&,
    file_name: const u8[:],
    file_bytes: const u8[:],
    diags: Diagnostic[>..]&,
    fmt: FormatOption
) -> i32, i32 {
    var warnings: i32 = 0;
    var errors: i32 = 0;
    if diags.len == 0 {
        return warnings, errors;
    }

    match fmt {
        Agent => {
            let agent_warnings, agent_errors = format_agent_diagnostics(out, file_name, diags);
            warnings += agent_warnings;
            errors += agent_errors;
        },
        Stylish => {
            var max_line_col_len: i32 = 0;
            var max_msg_len: i32 = 0;
            for d in diags {
                match d.severity {
                    Error => { errors++; },
                    _ => { warnings++; }
                }
                let lc_len = get_num_digits(d.line) + 1 + get_num_digits(d.col);
                if lc_len > max_line_col_len { max_line_col_len = lc_len; }
                if (d.message.len as! i32) > max_msg_len { max_msg_len = d.message.len as! i32; }
            }
            format_stylish_file_header(out, file_name);
            for d in diags {
                format_stylish_diagnostic(out, d.line, d.col, max_line_col_len, d.rule, d.message, max_msg_len, d.severity);
            }
        },
        Default => {
            // Precompute line offsets in single pass: O(file_len)
            var line_starts: i32[>..] = [];
            line_starts.push(0);
            var p = 0;
            while p < file_bytes.len {
                if file_bytes[p] == '\n' {
                    line_starts.push((p + 1) as! i32);
                }
                p++;
            }

            for d in diags {
                match d.severity {
                    Error => { errors++; },
                    _ => { warnings++; }
                }
                let l_idx = d.line - 1;
                var ls: i32 = 0;
                var le: i32 = 0;
                if l_idx >= 0 && l_idx < line_starts.len {
                    ls = line_starts[l_idx];
                    le = ls;
                    while le < file_bytes.len && file_bytes[le] != '\n' && file_bytes[le] != '\r' {
                        le++;
                    }
                }
                let line_cnt = if le > ls { file_bytes[ls..le] } else { "" };

                format_diagnostic(out, file_name, d.line, d.col, d.end_col, d.rule, d.message, line_cnt, d.severity);
            }
        }
    }

    return warnings, errors;
}

// A unit of work for a lint worker. The path is copied into the queue message;
// the compact resolved rules ride along with it.
struct LintJob {
    idx: i32, // -1 asks the worker to exit
    path: u8[],
    rules: FileRules
}

// A worker's completed file. `status` is 0 for linted, 1 for a read error and
// 2 for a skipped binary file. `output` is already formatted for stdout.
struct LintResult {
    idx: i32,
    status: i32,
    modified: bool,
    warnings: i32,
    errors: i32,
    output: u8[]
}

thread_fn lint_worker(fix: bool, fmt: FormatOption, summarize_agent: bool) {
    var file_bytes: u8[>..] = [];
    var fixed_buf: u8[>..] = [];
    var diags: Diagnostic[>..] = [];

    loop {
        let job = qget<LintJob>();
        guard job.idx >= 0 else { break; }

        file_bytes.clear();
        if !read_file(job.path, file_bytes) {
            qput(LintResult {
                    idx: job.idx, status: 1, modified: false,
                    warnings: 0, errors: 0, output: []
            });
            continue;
        }

        if is_binary(file_bytes) {
            qput(LintResult {
                    idx: job.idx, status: 2, modified: false,
                    warnings: 0, errors: 0, output: []
            });
            continue;
        }

        fixed_buf.clear();
        diags.clear();

        let modified = process_buffer(file_bytes, job.path, fix, job.rules, fixed_buf, diags);

        if fix {
            if modified {
                write_file(job.path, fixed_buf);
            }
            qput(LintResult {
                    idx: job.idx, status: 0, modified: modified,
                    warnings: 0, errors: 0, output: []
            });
        } else {
            var out: u8[>..] = [];
            var warnings: i32 = 0;
            var errors: i32 = 0;
            if summarize_agent {
                var agent_issues: AgentIssueGroup[>..] = [];
                warnings, errors = collect_agent_file_issues(job.path, diags, agent_issues);
                serialize_agent_file_issues(out, job.path, diags, agent_issues);
            } else {
                warnings, errors = format_file_diagnostics(out, job.path, file_bytes, diags, fmt);
            }
            qput(LintResult {
                    idx: job.idx, status: 0, modified: modified,
                    warnings: warnings, errors: errors,
                    output: copy(out)
            });
        }
    }
}

fn is_binary(buf: const u8[:]) -> bool {
    let check_len = if buf.len < 1024 { buf.len } else { 1024 };
    var i = 0;
    while i < check_len {
        if buf[i] == 0 {
            return true;
        }
        i++;
    }
    return false;
}

fn is_git_path(path: const u8[:]) -> bool {
    var i = 0;
    while i < path.len {
        if (i == 0 || path[i - 1] == '/' || path[i - 1] == '\\') && i + 4 <= path.len {
            if path[i] == '.' && path[i + 1] == 'g' && path[i + 2] == 'i' && path[i + 3] == 't' {
                if i + 4 == path.len || path[i + 4] == '/' || path[i + 4] == '\\' {
                    return true;
                }
            }
        }
        i++;
    }
    return false;
}

struct PathBuf {
    bytes: u8[..512]
}

fn collect_dir(dir_path: const u8[:], out: PathBuf[>..]&) {
    if is_git_path(dir_path) {
        return;
    }

    var dir_queue: PathBuf[>..] = [];
    var initial_dir = PathBuf { bytes: [] };
    initial_dir.bytes.append(dir_path);
    dir_queue.push(initial_dir);

    var q_idx = 0;
    while q_idx < dir_queue.len {
        let cur_dir = dir_queue[q_idx].bytes;
        q_idx++;

        if is_git_path(cur_dir) {
            continue;
        }

        var dir_entries: u8[>..] = [];
        if list_dir(cur_dir, dir_entries) {
            var p = 0;
            while p < dir_entries.len {
                let start = p;
                while p < dir_entries.len && dir_entries[p] != '\n' && dir_entries[p] != '\r' {
                    p++;
                }

                if p > start {
                    let entry_name = dir_entries[start..p];
                    if entry_name != ".git" {
                        var full_path = PathBuf { bytes: [] };
                        full_path.bytes.append(cur_dir);
                        if full_path.bytes.len > 0 && full_path.bytes[full_path.bytes.len - 1] != '/' && full_path.bytes[full_path.bytes.len - 1] != '\\' {
                            full_path.bytes.push('/');
                        }
                        full_path.bytes.append(entry_name);

                        if is_dir(full_path.bytes) {
                            dir_queue.push(full_path);
                        } else {
                            out.push(full_path);
                        }
                    }
                }

                while p < dir_entries.len && (dir_entries[p] == '\n' || dir_entries[p] == '\r') {
                    p++;
                }
            }
        }
    }
}

fn print_help() {
    var out: u8[>..] = [];
    format(out,
        "\n", c_bold(), c_green(), "spacelint", c_reset(), ": A fast, language-aware whitespace linter and fixer.\n\n",
        c_bold(), c_yellow(), "Usage:", c_reset(), " ", c_bold(), "spacelint", c_reset(), " [COMMAND] [OPTIONS] [PATH]...\n\n",
        c_bold(), c_cyan(), "Commands:", c_reset(), "\n",
        "  ", c_bold(), "files", c_reset(), "                    Print the list of files that will be linted, then exit\n",
        "  ", c_bold(), "timings", c_reset(), "                  Enable per-rule timing information\n\n",
        c_bold(), c_cyan(), "Arguments:", c_reset(), "\n",
        "  ", c_bold(), "[PATH]...", c_reset(), "                Files or directories to lint (use ", c_bold(), "-", c_reset(), " for stdin)\n\n",
        c_bold(), c_cyan(), "Options:", c_reset(), "\n",
        "  ", c_bold(), "-h, --help", c_reset(), "               Print help information\n",
        "  ", c_bold(), "-v, -V, --version", c_reset(), "        Print version information\n",
        "      ", c_bold(), "--init", c_reset(), "               Create a configuration file (.config/spacelint.json)\n",
        "      ", c_bold(), "--rules", c_reset(), "              List all the rules that are currently registered\n",
        "      ", c_bold(), "--fix", c_reset(), "                Automatically fix whitespace issues\n",
        "  ", c_bold(), "-i, --interactive", c_reset(), "        Prompt to apply fix for each issue\n",
        "      ", c_bold(), "--no-color", c_reset(), "           Disable color output (also respects NO_COLOR env)\n"
    );
    format(out,
        "  ", c_bold(), "-f, --format", c_reset(), " <FORMAT>    Use a specific output format (default, agent, stylish)\n",
        "  ", c_bold(), "-c, --config", c_reset(), " <PATH>      Configuration file (JSON format)\n",
        "  ", c_bold(), "-A, --allow", c_reset(), " <NAME>       Allow / turn off a rule or category (suppress lint)\n",
        "  ", c_bold(), "-W, --warn", c_reset(), " <NAME>        Enable a rule or category as warning\n",
        "  ", c_bold(), "-D, --deny", c_reset(), " <NAME>        Enable a rule or category as error\n",
        "  ", c_bold(), "-C", c_reset(), " <RULE=VALUE>          Configure rule severity or options (supports JSON array syntax)\n",
        "      ", c_bold(), "--max-warnings", c_reset(), " <INT>    Specify a warning threshold to force exit with error\n",
        "      ", c_bold(), "--max-problems", c_reset(), " <INT>    Specify a total problem threshold to force exit with error\n\n",
        c_bold(), c_cyan(), "Examples:", c_reset(), "\n",
        "  spacelint .\n",
        "  spacelint files .\n",
        "  spacelint timings .\n",
        "  spacelint -f agent .\n",
        "  spacelint -f stylish .\n",
        "  spacelint -D no-trailing-spaces -W no-carriage-return\n",
        "  spacelint -A correctness -D no-trailing-spaces\n",
        "  spacelint -A all -D indent -W no-mixed-spaces-and-tabs\n",
        "  spacelint -C indent=warn -C no-trailing-spaces=error\n",
        "  spacelint -C 'indent=[\"error\", 2]'\n",
        "  spacelint -c .config/spacelint.json src/\n",
        "  cat file.js | spacelint -\n",
        "  cat file.js | spacelint --fix - > fixed.js\n\n"
    );
    format(out,
        c_bold(), c_cyan(), "Stdin / Piping:", c_reset(), "\n",
        "  Pass \"", c_bold(), "-", c_reset(), "\" as path to read from standard input (e.g. ", c_dim(), "cat file | spacelint -", c_reset(), ").\n",
        "  Use with ", c_bold(), "--fix", c_reset(), " to write fixed output directly to stdout.\n\n",
        c_bold(), c_cyan(), "Supported file types:", c_reset(), "\n",
        "  ", c_dim(), "TypeScript, JavaScript, JSON, YAML, XML, PROPS, INI, TOML, C++, C, Rust, Zig, Markdown, MDX, Goose, Vlang, D, Lua, Assembly, AssemblyScript, Kotlin, Java, Dart, Odin, Python, Go, Ruby, Shell, PHP, Swift, C#, Scala, CSS, SQL, R, Julia, Perl, Elixir, Erlang, Haskell, Elm, PureScript, GraphQL, Dockerfile, Makefile, Nix, Terraform, Vue, Svelte, Astro, Fortran, Ada, Pascal, OCaml, Clojure, F#, Groovy, PowerShell, Solidity, Nim, Crystal, CMake, Protobuf, Shaders (GLSL, HLSL, WGSL, Metal, Cg, OpenCL, Godot), GameDev (GML, Wren, Squirrel, UnrealScript, QuakeC, Papyrus, GDScript), CSV, TSV, etc.", c_reset(), "\n"
    );
    write_stdout(out);
}

fn print_version() {
    let version: const u8[:] = embed_file("VERSION");
    var version_end = version.len;
    while version_end > 0 && (version[version_end - 1] == '\n' || version[version_end - 1] == '\r') {
        version_end--;
    }
    write_stdout("spacelint ");
    write_stdout(version[0..version_end]);
    write_stdout("\n");
}

fn run_init() {
    let config_dir = ".config";
    let config_filename = ".config/spacelint.json";
    let schema_filename = ".config/spacelint.schema.json";
    var existing: u8[>..] = [];
    if read_file(config_filename, existing) {
        write_stdout("Configuration file .config/spacelint.json already exists.\n");
        return;
    }

    if !make_dir(config_dir) {
        write_stderr("Error: Failed to create .config directory\n");
        exit(1);
    }

    let embedded_schema: const u8[:] = embed_file("configuration_schema.json");
    if !write_file(schema_filename, embedded_schema) {
        write_stderr("Error: Failed to create .config/spacelint.schema.json\n");
        exit(1);
    }

    var content: u8[>..] = [];
    format(content,
        "{\n",
        "  \"$schema\": \"./spacelint.schema.json\",\n",
        "  \"categories\": {\n",
        "    \"correctness\": \"warn\",\n",
        "    \"style\": \"warn\"\n",
        "  },\n",
        "  \"rules\": {\n",
        "    \"no-trailing-spaces\": \"warn\",\n",
        "    \"no-carriage-return\": \"warn\",\n",
        "    \"no-mixed-spaces-and-tabs\": \"warn\",\n",
        "    \"indent\": \"warn\"\n",
        "  },\n",
        "  \"overrides\": []\n",
        "}\n"
    );

    if write_file(config_filename, content) {
        write_stdout("Created .config/spacelint.json\n");
    } else {
        write_stderr("Error: Failed to create .config/spacelint.json\n");
        exit(1);
    }
}

fn main() {
    let start_time = clock_ns();
    let cfg = parse_cli_args();
    set_color_enabled(cfg.use_color);

    if cfg.help {
        print_help();
        return;
    }

    if cfg.version {
        print_version();
        return;
    }

    if cfg.init {
        run_init();
        return;
    }

    if cfg.rules {
        print_rules();
        return;
    }

    var total_warnings: i32 = 0;
    var total_errors: i32 = 0;
    var files_processed: i32 = 0;

    // Track rule timing stats
    var timing_no_trailing_spaces_ns: i64 = 0;
    var timing_no_carriage_return_ns: i64 = 0;
    var timing_no_mixed_spaces_tabs_ns: i64 = 0;
    var timing_indent_ns: i64 = 0;
    var timing_scanner_ns: i64 = 0;

    var calls_no_trailing_spaces: i64 = 0;
    var calls_no_carriage_return: i64 = 0;
    var calls_no_mixed_spaces_tabs: i64 = 0;
    var calls_indent: i64 = 0;
    var calls_scanner: i64 = 0;

    if cfg.files.len == 0 {
        write_stdout("No files specified. Please specify a file, directory (or '.'): spacelint <file|dir>\n");
        return;
    }

    // Check if reading from stdin
    let is_stdin = cfg.files.len == 1 && cfg.files[0] == "-";

    if is_stdin {
        if cfg.cmd == SubCommand.Files {
            write_stdout("<stdin>\n");
            return;
        }

        var input_bytes: u8[>..] = [];
        read_stdin(input_bytes);

        var fixed_buf: u8[>..] = [];
        var diags: Diagnostic[>..] = [];

        let stdin_rules = resolve_file_rules(cfg.rules_cfg, "<stdin>");
        var rule_timings = zero_rule_timings();
        if cfg.cmd == SubCommand.Timings {
            process_buffer_timed(input_bytes, "<stdin>", cfg.fix, stdin_rules, fixed_buf, diags, rule_timings);
            timing_no_trailing_spaces_ns += rule_timings.trailing_ns;
            timing_no_carriage_return_ns += rule_timings.carriage_ns;
            timing_no_mixed_spaces_tabs_ns += rule_timings.mixed_ns;
            timing_indent_ns += rule_timings.indent_ns;
            timing_scanner_ns += rule_timings.scanner_ns;
            calls_no_trailing_spaces += rule_timings.trailing_calls;
            calls_no_carriage_return += rule_timings.carriage_calls;
            calls_no_mixed_spaces_tabs += rule_timings.mixed_calls;
            calls_indent += rule_timings.indent_calls;
            calls_scanner += rule_timings.scanner_calls;
        } else {
            process_buffer(input_bytes, "<stdin>", cfg.fix, stdin_rules, fixed_buf, diags);
        }

        if cfg.fix {
            write_stdout(fixed_buf);
        } else {
            match cfg.format {
                Agent => {
                    var agent_out: u8[>..] = [];
                    let agent_warnings, agent_errors = format_agent_diagnostics(agent_out, "<stdin>", diags);
                    total_warnings += agent_warnings;
                    total_errors += agent_errors;
                    write_stdout(agent_out);
                },
                Stylish => {
                    if diags.len > 0 {
                        var max_line_col_len: i32 = 0;
                        var max_msg_len: i32 = 0;
                        for d in diags {
                            match d.severity {
                                Error => { total_errors++; },
                                _ => { total_warnings++; }
                            }
                            let lc_len = get_num_digits(d.line) + 1 + get_num_digits(d.col);
                            if lc_len > max_line_col_len { max_line_col_len = lc_len; }
                            if (d.message.len as! i32) > max_msg_len { max_msg_len = d.message.len as! i32; }
                        }
                        var s_out: u8[>..] = [];
                        format_stylish_file_header(s_out, "<stdin>");
                        for d in diags {
                            format_stylish_diagnostic(s_out, d.line, d.col, max_line_col_len, d.rule, d.message, max_msg_len, d.severity);
                        }
                        write_stdout(s_out);
                    }
                    print_stylish_summary(total_warnings, total_errors);
                },
                Default => {
                    for d in diags {
                        match d.severity {
                            Error => { total_errors++; },
                            _ => { total_warnings++; }
                        }
                        print_diagnostic("<stdin>", d.line, d.col, d.end_col, d.rule, d.message, "", d.severity);
                    }
                    let end_time = clock_ns();
                    let elapsed_ms = (end_time - start_time) / 1000000;
                    let max_warn_exceeded = cfg.max_warnings >= 0 && total_warnings > cfg.max_warnings;
                    print_summary(total_warnings, total_errors, 1, elapsed_ms, max_warn_exceeded);
                }
            }

            if cfg.cmd == SubCommand.Timings {
                var timings_list: RuleTimingInfo[>..] = [];
                timings_list.push(RuleTimingInfo { name: "no-trailing-spaces", duration_ns: timing_no_trailing_spaces_ns, calls: calls_no_trailing_spaces as! i32 });
                timings_list.push(RuleTimingInfo { name: "no-carriage-return", duration_ns: timing_no_carriage_return_ns, calls: calls_no_carriage_return as! i32 });
                timings_list.push(RuleTimingInfo { name: "no-mixed-spaces-and-tabs", duration_ns: timing_no_mixed_spaces_tabs_ns, calls: calls_no_mixed_spaces_tabs as! i32 });
                timings_list.push(RuleTimingInfo { name: "indent", duration_ns: timing_indent_ns, calls: calls_indent as! i32 });
                timings_list.push(RuleTimingInfo { name: "scanner (shared)", duration_ns: timing_scanner_ns, calls: calls_scanner as! i32 });
                print_rule_timings(timings_list);
            }
        }

        let max_warn_fail = cfg.max_warnings >= 0 && total_warnings > cfg.max_warnings;
        let max_prob_fail = cfg.max_problems >= 0 && (total_warnings + total_errors) > cfg.max_problems;
        if total_errors > 0 || max_warn_fail || max_prob_fail {
            exit(1);
        }
        return;
    }

    // Expand directories (like '.') into individual files
    var files_to_lint: PathBuf[>..] = [];
    for target in cfg.files {
        if is_dir(target) {
            collect_dir(target, files_to_lint);
        } else if !is_git_path(target) {
            var owned_target = PathBuf { bytes: [] };
            owned_target.bytes.append(target);
            files_to_lint.push(owned_target);
        }
    }

    // If 'files' subcommand was passed: print the list of files that will be linted, then exit
    if cfg.cmd == SubCommand.Files {
        var file_bytes: u8[>..] = [];
        var listing: u8[>..] = [];
        for entry in files_to_lint {
            let file_name = entry.bytes;
            file_bytes.clear();
            if read_file(file_name, file_bytes) {
                if !is_binary(file_bytes) {
                    listing.append(file_name);
                    listing.push('\n');
                    // Flush in chunks so huge trees do not accumulate the whole
                    // listing in memory.
                    if listing.len >= 65536 {
                        write_stdout(listing);
                        listing.clear();
                    }
                }
            }
        }
        if listing.len > 0 {
            write_stdout(listing);
        }
        return;
    }

    // Process file list
    let all_base_rules_off = cfg.rules_cfg.overrides.len == 0 &&
        cfg.rules_cfg.trailing_spaces_sev == RuleSeverity.Off &&
        cfg.rules_cfg.carriage_return_sev == RuleSeverity.Off &&
        cfg.rules_cfg.mixed_spaces_tabs_sev == RuleSeverity.Off &&
        cfg.rules_cfg.indent_sev == RuleSeverity.Off;
    if all_base_rules_off {
        return;
    }

    // Threads pay off only once there is enough work to amortize spawning.
    // `timings` needs deterministic single-threaded attribution, so it never
    // uses the worker pool.
    let n_files = files_to_lint.len;
    let use_threads = !cfg.interactive && cfg.cmd != SubCommand.Timings &&
        n_files >= 32 && hardware_threads() > 1;
    let summarize_agent = match cfg.format {
        Agent => n_files > 1 && !cfg.interactive && !cfg.fix,
        _ => false
    };
    var agent_issue_groups: AgentIssueGroup[>..] = [];
    var agent_issue_records: u8[>..] = [];

    if use_threads {
        let requested_workers = min(hardware_threads(), n_files);
        let n_workers = if requested_workers < 1 { 1 } else { requested_workers };

        // Every job carries its own path and resolved rules: workers share no
        // memory with main and receive compact flat values only.
        for i in n_files {
            let file_rules = resolve_file_rules(cfg.rules_cfg, files_to_lint[i].bytes);
            qput(LintJob { idx: i as! i32, path: copy(files_to_lint[i].bytes), rules: file_rules });
        }
        for i in n_workers {
            qput(LintJob { idx: -1, path: [], rules: default<FileRules>() });
        }

        var ids: i64[>..] = [];
        for i in n_workers {
            ids.push(thread_spawn(lint_worker, cfg.fix, cfg.format, summarize_agent));
        }

        // Results arrive in completion order; index them by file position so
        // the replay below keeps stdout and stderr deterministic.
        var order: i64[>..] = [];
        order.resize(n_files, -1);
        var lengths: i64[>..] = [];
        lengths.resize(n_files, 0);
        var statuses: i32[>..] = [];
        statuses.resize(n_files, 2);
        var warnings_by_file: i32[>..] = [];
        warnings_by_file.resize(n_files, 0);
        var errors_by_file: i32[>..] = [];
        errors_by_file.resize(n_files, 0);

        var outputs: u8[>..] = [];
        for done in n_files {
            let r = qget<LintResult>();
            let idx = r.idx as! i64;
            order[idx] = outputs.len;
            lengths[idx] = r.output.len;
            statuses[idx] = r.status;
            warnings_by_file[idx] = r.warnings;
            errors_by_file[idx] = r.errors;
            outputs.append(r.output);
        }
        for id in ids {
            thread_wait(id);
        }

        for idx in n_files {
            let status = statuses[idx];
            if status == 1 {
                write_stderr("Error: cannot read file ");
                write_stderr(files_to_lint[idx].bytes);
                write_stderr("\n");
                total_errors++;
                continue;
            }
            if status == 2 {
                continue;
            }

            files_processed++;

            if cfg.fix {
                // Workers already wrote modified files.
            } else {
                total_warnings += warnings_by_file[idx];
                total_errors += errors_by_file[idx];
                let out_len = lengths[idx];
                if out_len > 0 {
                    let off = order[idx];
                    if summarize_agent {
                        let records = outputs[off..off + out_len];
                        merge_serialized_agent_issues(agent_issue_groups, records);
                        agent_issue_records.append(records);
                    } else {
                        write_stdout(outputs[off..off + out_len]);
                    }
                }
            }
        }
    }

    if !use_threads {
        var file_bytes: u8[>..] = [];
        var fixed_buf: u8[>..] = [];
        var diags: Diagnostic[>..] = [];
        for entry in files_to_lint {
            let file_name = entry.bytes;
            file_bytes.clear();
            if !read_file(file_name, file_bytes) {
                write_stderr("Error: cannot read file ");
                write_stderr(file_name);
                write_stderr("\n");
                total_errors++;
                continue;
            }

            if is_binary(file_bytes) {
                continue;
            }

            files_processed++;
            fixed_buf.clear();
            diags.clear();

            let file_rules = resolve_file_rules(cfg.rules_cfg, file_name);
            var rule_timings = zero_rule_timings();
            var modified = false;
            if cfg.cmd == SubCommand.Timings {
                modified = process_buffer_timed(file_bytes, file_name, cfg.fix, file_rules, fixed_buf, diags, rule_timings);
            } else {
                modified = process_buffer(file_bytes, file_name, cfg.fix, file_rules, fixed_buf, diags);
            }

            if cfg.cmd == SubCommand.Timings {
                timing_no_trailing_spaces_ns += rule_timings.trailing_ns;
                timing_no_carriage_return_ns += rule_timings.carriage_ns;
                timing_no_mixed_spaces_tabs_ns += rule_timings.mixed_ns;
                timing_indent_ns += rule_timings.indent_ns;
                timing_scanner_ns += rule_timings.scanner_ns;
                calls_no_trailing_spaces += rule_timings.trailing_calls;
                calls_no_carriage_return += rule_timings.carriage_calls;
                calls_no_mixed_spaces_tabs += rule_timings.mixed_calls;
                calls_indent += rule_timings.indent_calls;
                calls_scanner += rule_timings.scanner_calls;
            }

            if cfg.fix {
                if modified {
                    write_file(file_name, fixed_buf);
                }
            } else if cfg.interactive {
                if diags.len > 0 {
                    var line_starts: i32[>..] = [];
                    line_starts.push(0);
                    var p = 0;
                    while p < file_bytes.len {
                        if file_bytes[p] == '\n' {
                            line_starts.push((p + 1) as! i32);
                        }
                        p++;
                    }

                    var should_fix_file = false;
                    for d in diags {
                        match d.severity {
                            Error => { total_errors++; },
                            _ => { total_warnings++; }
                        }
                        let l_idx = d.line - 1;
                        var ls: i32 = 0;
                        var le: i32 = 0;
                        if l_idx >= 0 && l_idx < line_starts.len {
                            ls = line_starts[l_idx];
                            le = ls;
                            while le < file_bytes.len && file_bytes[le] != '\n' && file_bytes[le] != '\r' {
                                le++;
                            }
                        }
                        let line_cnt = if le > ls { file_bytes[ls..le] } else { "" };

                        var diag_out: u8[>..] = [];
                        format_diagnostic(diag_out, file_name, d.line, d.col, d.end_col, d.rule, d.message, line_cnt, d.severity);
                        write_stdout(diag_out);

                        var prompt_str: u8[>..] = [];
                        format(prompt_str, "  ", c_bold(), c_cyan(), "Apply fix? [yes / no / all / quit] (default: no):", c_reset(), " ");
                        write_stdout(prompt_str);
                        var ans_buf: u8[>..] = [];
                        read_stdin(ans_buf);

                        var choice: u8 = 0;
                        for b in ans_buf {
                            if b != ' ' && b != '\t' && b != '\r' && b != '\n' {
                                choice = b;
                                break;
                            }
                        }

                        if choice == 'y' || choice == 'Y' {
                            should_fix_file = true;
                        } else if choice == 'a' || choice == 'A' {
                            should_fix_file = true;
                            cfg.fix = true;
                            cfg.interactive = false;
                            break;
                        } else if choice == 'q' || choice == 'Q' {
                            return;
                        }
                    }

                    if should_fix_file && modified {
                        write_file(file_name, fixed_buf);
                        var updated_msg: u8[>..] = [];
                        format(updated_msg, "  ", c_green(), "✔ File updated.", c_reset(), "\n");
                        write_stdout(updated_msg);
                    }
                }
            } else {
                if diags.len > 0 {
                    if summarize_agent {
                        var file_issues: AgentIssueGroup[>..] = [];
                        let warnings, errors = collect_agent_file_issues(file_name, diags, file_issues);
                        total_warnings += warnings;
                        total_errors += errors;
                        var serialized_issues: u8[>..] = [];
                        serialize_agent_file_issues(serialized_issues, file_name, diags, file_issues);
                        merge_serialized_agent_issues(agent_issue_groups, serialized_issues);
                        agent_issue_records.append(serialized_issues);
                    } else {
                        var out_batch: u8[>..] = [];
                        let warnings, errors = format_file_diagnostics(out_batch, file_name, file_bytes, diags, cfg.format);
                        total_warnings += warnings;
                        total_errors += errors;
                        write_stdout(out_batch);
                    }
                }
            }
        }
    }

    if summarize_agent {
        var agent_summary: u8[>..] = [];
        format_agent_issue_groups(agent_summary, agent_issue_groups);
        format_single_file_agent_details(agent_summary, agent_issue_groups, agent_issue_records);
        write_stdout(agent_summary);
    }

    if !cfg.fix {
        match cfg.format {
            Agent => {},
            Stylish => {
                print_stylish_summary(total_warnings, total_errors);
            },
            Default => {
                let end_time = clock_ns();
                let elapsed_ms = (end_time - start_time) / 1000000;
                let max_warn_exceeded = cfg.max_warnings >= 0 && total_warnings > cfg.max_warnings;
                print_summary(total_warnings, total_errors, files_processed, elapsed_ms, max_warn_exceeded);
            }
        }

        if cfg.cmd == SubCommand.Timings {
            var timings_list: RuleTimingInfo[>..] = [];
            timings_list.push(RuleTimingInfo { name: "no-trailing-spaces", duration_ns: timing_no_trailing_spaces_ns, calls: calls_no_trailing_spaces as! i32 });
            timings_list.push(RuleTimingInfo { name: "no-carriage-return", duration_ns: timing_no_carriage_return_ns, calls: calls_no_carriage_return as! i32 });
            timings_list.push(RuleTimingInfo { name: "no-mixed-spaces-and-tabs", duration_ns: timing_no_mixed_spaces_tabs_ns, calls: calls_no_mixed_spaces_tabs as! i32 });
            timings_list.push(RuleTimingInfo { name: "indent", duration_ns: timing_indent_ns, calls: calls_indent as! i32 });
            timings_list.push(RuleTimingInfo { name: "scanner (shared)", duration_ns: timing_scanner_ns, calls: calls_scanner as! i32 });
            print_rule_timings(timings_list);
        }
    }

    let max_warn_fail = cfg.max_warnings >= 0 && total_warnings > cfg.max_warnings;
    let max_prob_fail = cfg.max_problems >= 0 && (total_warnings + total_errors) > cfg.max_problems;

    if total_errors > 0 || max_warn_fail || max_prob_fail {
        exit(1);
    }
}
