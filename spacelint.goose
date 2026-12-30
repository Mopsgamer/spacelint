// spacelint: fast, language-aware whitespace linter and fixer CLI in Goose
import std;
import os;
import src.options;
import src.lang;
import src.rules;
import src.formatter;

// Per-line fix flags. `FIX_ALL` applies every fix for normal fix runs.
let FIX_TRIM_TRAILING: u8 = 1;
let FIX_REINDENT: u8 = 2;
let FIX_ALL: u8 = 3;

// Brace scanner feature bits.
let SCAN_RAW_STRING: i64 = 1;
let SCAN_PHP_HASH: i64 = 2;
let SCAN_CPP: i64 = 4;
let SCAN_BACKTICK: i64 = 8;
let SCAN_CSV_QUOTE: i64 = 16;
let SCAN_TRIPLE_DOUBLE: i64 = 32;
let SCAN_SINGLE_TRIPLE_QUOTE: i64 = 64;
let SCAN_TRIPLE_BOTH: i64 = 96;
let SCAN_LUA_LONG: i64 = 128;

// Plain-run length before the scanner calls the vector byte-set search.
let SCAN_RUN_STEP: i64 = 32;
// Sparse files switch to the vector search sooner, where plain runs are long.
let SCAN_SPARSE_RUN_STEP: i64 = 4;
let SCAN_DENSITY_SAMPLE: i64 = 4096;
let SCAN_CHUNK_ENTRIES: i32 = 8;

// Timing samples every N lines on files larger than this byte count.
let TIMING_SAMPLE_BYTES: i64 = 65536;
let TIMING_SAMPLE_PERIOD: i32 = 4;
let BINARY_CHECK_BYTES: i64 = 1024;
let LISTING_FLUSH_BYTES: i64 = 65536;
let CONFIG_DIR: const u8[:] = ".config";
let CONFIG_PATH: const u8[:] = ".config/spacelint.json";
let SCHEMA_PATH: const u8[:] = ".config/spacelint.schema.json";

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
    var no_masks: u8[>..] = [];
    var no_starts: i32[>..] = [];
    return process_buffer_with_rules(text, file_path, fix, !fix, rules, out_fixed, out_diags, timings, false, no_masks, false, no_starts);
}

// Same scan with real per-rule timing. Only the `timings` subcommand uses it,
// so normal lint runs never pay for the clock calls. Both the fast brace path
// and the generic path share the same timing helpers.
fn process_buffer_timed(
    text: const u8[:],
    file_path: const u8[:],
    fix: bool,
    rules: const FileRules&,
    out_fixed: u8[>..]&,
    out_diags: Diagnostic[>..]&,
    timings: RuleTimings&
) -> bool {
    var no_masks: u8[>..] = [];
    var no_starts: i32[>..] = [];
    return process_buffer_with_rules(text, file_path, fix, !fix, rules, out_fixed, out_diags, timings, true, no_masks, false, no_starts);
}

// Interactive mode lints with the normal scanner and keeps the source line
// start table the scanner already found, so the prompt loop does not scan
// the file again.
fn process_buffer_interactive(
    text: const u8[:],
    file_path: const u8[:],
    rules: const FileRules&,
    out_fixed: u8[>..]&,
    out_diags: Diagnostic[>..]&,
    out_line_starts: i32[>..]&
) -> bool {
    var timings = zero_rule_timings();
    var no_masks: u8[>..] = [];
    return process_buffer_with_rules(text, file_path, false, true, rules, out_fixed, out_diags, timings, false, no_masks, true, out_line_starts);
}

// Bit mask for one fix kind on a source line: bit 0 trims trailing
// whitespace, bit 1 rewrites indentation. A diagnostic maps to the fix that
// resolves it, so interactive mode can apply only the accepted fixes.
fn diag_fix_bit(rule: const u8[:]) -> u8 {
    if rule == "no-trailing-spaces" || rule == "no-carriage-return" {
        return FIX_TRIM_TRAILING;
    }
    if rule == "no-mixed-spaces-and-tabs" || rule == "indent" {
        return FIX_REINDENT;
    }
    return 0;
}

// An empty mask list means a normal fix run (apply every fix). Otherwise the
// mask for that 1-based source line decides which fixes to apply.
inline fn line_fix_mask(fix_masks: const u8[:], line_num: i32) -> u8 {
    if fix_masks.len == 0 {
        return FIX_ALL;
    }
    let idx = (line_num - 1) as! i64;
    if idx >= 0 && idx < fix_masks.len {
        return fix_masks[idx];
    }
    return 0;
}

fn add_rule_timings(total: RuleTimings&, t: const RuleTimings&) {
    total.trailing_ns += t.trailing_ns;
    total.carriage_ns += t.carriage_ns;
    total.mixed_ns += t.mixed_ns;
    total.indent_ns += t.indent_ns;
    total.scanner_ns += t.scanner_ns;
    total.trailing_calls += t.trailing_calls;
    total.carriage_calls += t.carriage_calls;
    total.mixed_calls += t.mixed_calls;
    total.indent_calls += t.indent_calls;
    total.scanner_calls += t.scanner_calls;
}

fn print_timing_totals(t: const RuleTimings&) {
    var timings_list: RuleTimingInfo[>..] = [];
    timings_list.push(RuleTimingInfo { name: "no-trailing-spaces", duration_ns: t.trailing_ns, calls: t.trailing_calls as! i32 });
    timings_list.push(RuleTimingInfo { name: "no-carriage-return", duration_ns: t.carriage_ns, calls: t.carriage_calls as! i32 });
    timings_list.push(RuleTimingInfo { name: "no-mixed-spaces-and-tabs", duration_ns: t.mixed_ns, calls: t.mixed_calls as! i32 });
    timings_list.push(RuleTimingInfo { name: "indent", duration_ns: t.indent_ns, calls: t.indent_calls as! i32 });
    let shared_scan = RuleTimingInfo { name: "line scanner", duration_ns: t.scanner_ns, calls: t.scanner_calls as! i32 };
    print_rule_timings(timings_list, shared_scan);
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

// Normal-state bytes for the fast brace scanner. Unlike the generic table it
// omits '*' and '\\', because the comment and quote loops handle those bytes
// themselves and they do not change state in plain code.
fn build_fast_brace_scan_table() -> bool[256] {
    var table: bool[256] = [false; 256];
    mark_byte(table, '/');
    mark_byte(table, '"');
    mark_byte(table, '\'');
    mark_byte(table, '`');
    mark_byte(table, '{');
    mark_byte(table, '}');
    mark_byte(table, '(');
    mark_byte(table, ')');
    mark_byte(table, '[');
    mark_byte(table, ']');
    mark_byte(table, '\n');
    return table;
}

// Bytes that can change brace depth, quote state, or block comment state.
fn build_indent_scan_table(include_php: bool, include_rust: bool) -> bool[256] {
    var table: bool[256] = [false; 256];
    mark_byte(table, '/');
    mark_byte(table, '"');
    mark_byte(table, '\'');
    mark_byte(table, '`');
    mark_byte(table, '{');
    mark_byte(table, '}');
    mark_byte(table, '(');
    mark_byte(table, ')');
    mark_byte(table, '[');
    mark_byte(table, ']');
    mark_byte(table, '\\');
    mark_byte(table, '*');
    if include_rust { mark_byte(table, 'r'); }
    if include_php { mark_byte(table, '#'); }
    mark_byte(table, '\n');
    return table;
}

// Bytes that can open a comment or a multiline string for one language
// profile, plus newline. The generic scanner stops its plain-run skip only at
// these bytes, so tokens that are not comments for this language (for example
// '(' in Python) stay on the fast path.
fn build_generic_start_table(p: const LangProfile&) -> bool[256] {
    var table: bool[256] = [false; 256];
    match p.comment {
        HtmlLike => { mark_byte(table, '<'); mark_byte(table, '{'); mark_byte(table, '/'); },
        HaskellLike => { mark_byte(table, '{'); mark_byte(table, '-'); },
        MlLike => {
            mark_byte(table, '(');
            if p.fsharp_pascal { mark_byte(table, '/'); }
        },
        NimStyle => { mark_byte(table, '#'); },
        PowerShellStyle => { mark_byte(table, '<'); mark_byte(table, '#'); },
        LuaStyle => { mark_byte(table, '-'); },
        SqlLike => {
            mark_byte(table, '-');
            if p.sql_dhall { mark_byte(table, '/'); }
        },
        CStyle => {
            mark_byte(table, '/');
            if p.php_hack { mark_byte(table, '#'); }
        },
        PapyrusStyle => { mark_byte(table, ';'); },
        HashLike => {
            mark_byte(table, '#');
            if p.ini_style { mark_byte(table, ';'); }
            if p.terraform_jsonnet { mark_byte(table, '/'); }
        },
        CobolStyle => { mark_byte(table, '*'); },
        SmalltalkStyle => { mark_byte(table, '"'); },
        ErlangStyle => { mark_byte(table, '%'); },
        FortranStyle => { mark_byte(table, '!'); },
        AsmCljStyle => {
            mark_byte(table, ';');
            if p.assembly { mark_byte(table, '#'); }
        },
        _ => {}
    }
    match p.multiline {
        Backtick => { mark_byte(table, '`'); },
        CsvQuote => { mark_byte(table, '"'); },
        TripleDouble => { mark_byte(table, '"'); },
        TripleBoth => { mark_byte(table, '"'); mark_byte(table, '\''); },
        RustRaw => { mark_byte(table, 'r'); },
        LuaLong => { mark_byte(table, '['); },
        _ => {}
    }
    mark_byte(table, '\n');
    return table;
}

// Large files sample timing every N lines to keep clock_ns calls out of the
// hot path. Small files time every line so their numbers stay exact.
inline fn timing_period(text: const u8[:]) -> i32 {
    if text.len > TIMING_SAMPLE_BYTES { return TIMING_SAMPLE_PERIOD; }
    return 1;
}

// Line scanner state shared across lines of one file.
struct ScanState {
    in_block_comment: bool,
    in_multiline_str: bool,
    str_delimiter: u8,
    str_delimiter_len: i32,
    brace_depth: i32,
    brace_in_block_comment: bool,
    brace_quote: u8,
    brace_escaped: bool,
    brace_in_extern_c_block: bool,
    json_depth: i32,
    json_in_block_comment: bool,
    line_is_in_multiline_str: bool,
    line_is_in_block_comment: bool,
    before_brace_depth: i32,
    before_brace_in_block_comment: bool,
    before_brace_quote: u8,
    before_brace_in_extern_c_block: bool,
    before_json_depth: i32,
    before_json_in_block_comment: bool,
    leading_spaces: i32,
    leading_tabs: i32,
    lead_idx: i64,
    content_end: i64,
    prefix_closers: i32,
}

fn zero_scan_state() -> ScanState {
    var state = default<ScanState>();
    state.str_delimiter_len = 1;
    return state;
}

inline fn scan_leading_ws(text: const u8[:], line_start: i64) -> i64, i32, i32 {
    var end = line_start;
    var spaces: i32 = 0;
    var tabs: i32 = 0;
    while end < text.len {
        let c = text[end];
        if c == ' ' {
            spaces++;
        } else if c == '\t' {
            tabs++;
        } else {
            break;
        }
        end++;
    }
    return end, spaces, tabs;
}

inline fn count_prefix_closers(text: const u8[:], start: i64, include_paren: bool) -> i32 {
    var count: i32 = 0;
    var pos = start;
    while pos < text.len {
        let c = text[pos];
        if c == '}' || c == ']' || (include_paren && c == ')') {
            count++;
            pos++;
        } else {
            break;
        }
    }
    return count;
}

fn mark_byte(table: bool[256]&, c: u8) {
    table[c] = true;
}

// Scan one line of a brace language. `simd` lets Clang build AVX2/AVX-512
// versions of this hot loop on x86-64.
inline fn scan_brace_line(
    text: const u8[:],
    line_start: i64,
    state: ScanState&,
    scan_bytes: const bool[256]&,
    flags: i64
) -> i64 {
    let lead_end, leading_spaces, leading_tabs = scan_leading_ws(text, line_start);

    var in_block_comment = state.in_block_comment;
    var in_multiline_str = state.in_multiline_str;
    var str_delimiter = state.str_delimiter;
    var str_delimiter_len = state.str_delimiter_len;
    var brace_depth = state.brace_depth;
    var brace_in_block_comment = state.brace_in_block_comment;
    var brace_quote = state.brace_quote;
    var brace_escaped = state.brace_escaped;
    var brace_in_extern_c_block = state.brace_in_extern_c_block;

    state.line_is_in_multiline_str = in_multiline_str;
    state.line_is_in_block_comment = in_block_comment;
    state.before_brace_depth = brace_depth;
    state.before_brace_in_block_comment = brace_in_block_comment;
    state.before_brace_quote = brace_quote;
    state.before_brace_in_extern_c_block = brace_in_extern_c_block;
    state.leading_spaces = leading_spaces;
    state.leading_tabs = leading_tabs;
    state.lead_idx = lead_end - line_start;

    var fused_brace_scan = true;
    if lead_end < text.len && text[lead_end] == '#' {
        fused_brace_scan = false;
    } else if brace_in_extern_c_block {
        if lead_end < text.len && text[lead_end] == '}' {
            brace_in_extern_c_block = false;
        }
        fused_brace_scan = false;
    } else if (flags & SCAN_CPP) != 0 && lead_end + 12 <= text.len &&
        text[lead_end..lead_end + 12] == "extern \"C\" {" {
        brace_in_extern_c_block = true;
        fused_brace_scan = false;
    }
    let fused_brace_scan_started = fused_brace_scan;
    let prefix_closers = count_prefix_closers(text, lead_end, true);

    var idx = lead_end;
    var content_end = line_start;
    var main_active = true;
    var main_skip: i32 = 0;
    var brace_skip: i32 = 0;
    while idx < text.len {
        while idx < text.len {
            let b = text[idx];
            if scan_bytes[b] { break; }
            if b > ' ' || (b != ' ' && b != '\t' && b != '\r') {
                content_end = idx + 1;
            }
            idx++;
        }
        if idx >= text.len { break; }
        let c = text[idx];
        if c == '\n' { break; }
        content_end = idx + 1;

        if main_active {
            if main_skip > 0 {
                main_skip--;
            } else if in_multiline_str {
                if str_delimiter_len == 3 {
                    if idx + 2 < text.len && text[idx] == str_delimiter &&
                        text[idx + 1] == str_delimiter && text[idx + 2] == str_delimiter {
                        if idx == line_start || text[idx - 1] != '\\' {
                            in_multiline_str = false;
                            main_skip = 2;
                        }
                    }
                } else if str_delimiter_len == 2 {
                    if idx + 1 < text.len && text[idx] == ']' && text[idx + 1] == ']' {
                        in_multiline_str = false;
                        main_skip = 1;
                    }
                } else {
                    if c == str_delimiter {
                        if idx == line_start || text[idx - 1] != '\\' {
                            in_multiline_str = false;
                        }
                    }
                }
            } else if in_block_comment {
                if idx + 1 < text.len && c == '*' && text[idx + 1] == '/' {
                    in_block_comment = false;
                    main_skip = 1;
                }
            } else if c == '/' {
                if idx + 1 < text.len && text[idx + 1] == '*' {
                    in_block_comment = true;
                    main_skip = 1;
                } else if idx + 1 < text.len && text[idx + 1] == '/' {
                    main_active = false;
                }
            } else if c == '#' && (flags & SCAN_PHP_HASH) != 0 {
                main_active = false;
            } else if c == '`' && (flags & SCAN_BACKTICK) != 0 {
                in_multiline_str = true;
                str_delimiter = '`';
                str_delimiter_len = 1;
            } else if c == '"' && (flags & SCAN_CSV_QUOTE) != 0 {
                in_multiline_str = true;
                str_delimiter = '"';
                str_delimiter_len = 1;
            } else if c == '"' && (flags & SCAN_TRIPLE_DOUBLE) != 0 &&
                idx + 2 < text.len && text[idx + 1] == '"' && text[idx + 2] == '"' {
                in_multiline_str = true;
                str_delimiter = '"';
                str_delimiter_len = 3;
                main_skip = 2;
            } else if c == '\'' && (flags & SCAN_SINGLE_TRIPLE_QUOTE) != 0 &&
                idx + 2 < text.len && text[idx + 1] == '\'' && text[idx + 2] == '\'' {
                in_multiline_str = true;
                str_delimiter = '\'';
                str_delimiter_len = 3;
                main_skip = 2;
            } else if c == 'r' && (flags & SCAN_RAW_STRING) != 0 &&
                idx + 2 < text.len && text[idx + 1] == '#' && text[idx + 2] == '"' {
                in_multiline_str = true;
                str_delimiter = '"';
                str_delimiter_len = 1;
                main_skip = 2;
            } else if c == '[' && (flags & SCAN_LUA_LONG) != 0 &&
                idx + 1 < text.len && text[idx + 1] == '[' {
                in_multiline_str = true;
                str_delimiter = ']';
                str_delimiter_len = 2;
                main_skip = 1;
            }
        }

        if fused_brace_scan {
            if brace_skip > 0 {
                brace_skip--;
            } else if brace_in_block_comment {
                if idx + 1 < text.len && c == '*' && text[idx + 1] == '/' {
                    brace_in_block_comment = false;
                    brace_skip = 1;
                }
            } else if brace_quote != 0 {
                if brace_escaped {
                    brace_escaped = false;
                } else if c == '\\' {
                    brace_escaped = true;
                } else if c == brace_quote {
                    brace_quote = 0;
                }
            } else if c == '/' {
                if idx + 1 < text.len && text[idx + 1] == '/' {
                    fused_brace_scan = false;
                } else if idx + 1 < text.len && text[idx + 1] == '*' {
                    brace_in_block_comment = true;
                    brace_skip = 1;
                }
            } else if c == '"' || c == '\'' || c == '`' {
                brace_quote = c;
            } else if c == '{' || c == '(' || c == '[' {
                brace_depth++;
            } else if c == '}' || c == ')' || c == ']' {
                brace_depth--;
                if brace_depth < 0 { brace_depth = 0; }
            }
        }

        if !main_active && !fused_brace_scan {
            idx++;
            while idx < text.len && text[idx] != '\n' {
                let b = text[idx];
                if b > ' ' || (b != ' ' && b != '\t' && b != '\r') {
                    content_end = idx + 1;
                }
                idx++;
            }
            break;
        }
        idx++;
    }
    if fused_brace_scan_started {
        brace_escaped = false;
    }

    state.in_block_comment = in_block_comment;
    state.in_multiline_str = in_multiline_str;
    state.str_delimiter = str_delimiter;
    state.str_delimiter_len = str_delimiter_len;
    state.brace_depth = brace_depth;
    state.brace_in_block_comment = brace_in_block_comment;
    state.brace_quote = brace_quote;
    state.brace_escaped = brace_escaped;
    state.brace_in_extern_c_block = brace_in_extern_c_block;
    state.content_end = content_end;
    state.prefix_closers = prefix_closers;
    return idx;
}

// Scan one line of JSON, with the same state transitions as the generic
// scanner uses for JSON comments and strings.
inline fn scan_json_line(
    text: const u8[:],
    line_start: i64,
    state: ScanState&,
    scan_bytes: const bool[256]&,
    scan_set: const ByteSet&,
    sets: const ScanSets&
) -> i64 {
    let lead_end, leading_spaces, leading_tabs = scan_leading_ws(text, line_start);

    let line_was_block_comment = state.json_in_block_comment || state.in_block_comment;
    var in_block_comment = line_was_block_comment;
    var json_depth = state.json_depth;
    var in_string = false;

    state.line_is_in_multiline_str = state.in_multiline_str;
    state.line_is_in_block_comment = line_was_block_comment;
    state.before_json_depth = json_depth;
    state.before_json_in_block_comment = line_was_block_comment;
    state.leading_spaces = leading_spaces;
    state.leading_tabs = leading_tabs;
    state.lead_idx = lead_end - line_start;

    let prefix_closers = count_prefix_closers(text, lead_end, false);

    var idx = lead_end;
    while idx < text.len {
        if in_block_comment {
            loop {
                let stop = min(idx + SCAN_RUN_STEP, text.len);
                var closed = false;
                while idx < stop {
                    let b = text[idx];
                    if b == '\n' { break; }
                    if b == '*' && idx + 1 < text.len && text[idx + 1] == '/' {
                        in_block_comment = false;
                        idx += 2;
                        closed = true;
                        break;
                    }
                    idx++;
                }
                if closed { break; }
                if idx >= text.len || text[idx] == '\n' { break; }
                if idx >= stop {
                    let k = find_any(text[idx..], sets.star_nl);
                    if k < 0 {
                        idx = text.len;
                        break;
                    }
                    idx += k;
                }
            }
            if idx >= text.len || text[idx] == '\n' { break; }
            continue;
        }
        if in_string {
            loop {
                let stop = min(idx + SCAN_RUN_STEP, text.len);
                var closed = false;
                while idx < stop {
                    let b = text[idx];
                    if b == '\n' { break; }
                    if b == '"' {
                        var bs: i32 = 0;
                        var bp = idx - 1;
                        while bp >= 0 && text[bp] == '\\' {
                            bs++;
                            bp--;
                        }
                        if (bs & 1) == 0 {
                            in_string = false;
                            idx++;
                            closed = true;
                            break;
                        }
                    }
                    idx++;
                }
                if closed { break; }
                if idx >= text.len || text[idx] == '\n' { break; }
                if idx >= stop {
                    let k = find_any(text[idx..], sets.dq_nl);
                    if k < 0 {
                        idx = text.len;
                        break;
                    }
                    idx += k;
                }
            }
            if idx >= text.len || text[idx] == '\n' { break; }
            continue;
        }

        let stop = min(idx + SCAN_RUN_STEP, text.len);
        var special = false;
        var c: u8 = 0;
        while idx < stop {
            c = text[idx];
            if scan_bytes[c] {
                special = true;
                break;
            }
            idx++;
        }
        if !special && idx < text.len {
            let k = find_any(text[idx..], scan_set);
            if k < 0 {
                idx = text.len;
                break;
            }
            idx += k;
            c = text[idx];
        }
        if idx >= text.len { break; }
        if c == '\n' { break; }
        if c == '"' {
            in_string = true;
            idx++;
        } else if c == '/' {
            if idx + 1 < text.len && text[idx + 1] == '*' {
                in_block_comment = true;
                idx += 2;
            } else if idx + 1 < text.len && text[idx + 1] == '/' {
                let nk = find_any(text[idx + 2..], sets.newline);
                idx = if nk < 0 { text.len } else { idx + 2 + nk };
                break;
            } else {
                idx++;
            }
        } else if c == '{' || c == '[' {
            json_depth++;
            idx++;
        } else if c == '}' || c == ']' {
            json_depth--;
            if json_depth < 0 { json_depth = 0; }
            idx++;
        } else {
            idx++;
        }
    }

    state.in_block_comment = in_block_comment;
    state.json_in_block_comment = in_block_comment;
    state.json_depth = json_depth;
    state.prefix_closers = prefix_closers;
    return idx;
}

inline fn scan_to_newline(text: const u8[:], start: i64, content_end: i64) -> i64, i64 {
    var i = start;
    var ce = content_end;
    while i < text.len && text[i] != '\n' {
        let b = text[i];
        if b > ' ' || (b != ' ' && b != '\t' && b != '\r') {
            ce = i + 1;
        }
        i++;
    }
    return i, ce;
}

struct ScanSets {
    newline: ByteSet,
    dq_nl: ByteSet,
    sq_nl: ByteSet,
    bt_nl: ByteSet,
    star_nl: ByteSet
}

fn single_byte_set(c: u8) -> ByteSet {
    var m: bool[256] = [false; 256];
    m[c] = true;
    return byte_set(m);
}

fn two_byte_set(a: u8, b: u8) -> ByteSet {
    var m: bool[256] = [false; 256];
    m[a] = true;
    m[b] = true;
    return byte_set(m);
}

fn build_scan_sets() -> ScanSets {
    return ScanSets {
        newline: single_byte_set('\n'),
        dq_nl: two_byte_set('"', '\n'),
        sq_nl: two_byte_set('\'', '\n'),
        bt_nl: two_byte_set('`', '\n'),
        star_nl: two_byte_set('*', '\n')
    };
}

// Fast line scanner for C-style brace languages (no PHP/Rust/triple-quote
// flags). It walks short runs byte by byte, and switches to the runtime's
// vectorized byte-set search when a run reaches SCAN_RUN_STEP bytes.
inline fn scan_c_brace_line(
    text: const u8[:],
    line_start: i64,
    state: ScanState&,
    scan_bytes: const bool[256]&,
    scan_set: const ByteSet&,
    flags: i64,
    sets: const ScanSets&
) -> i64 {
    let lead_end, leading_spaces, leading_tabs = scan_leading_ws(text, line_start);

    let line_was_block_comment = state.in_block_comment || state.brace_in_block_comment;
    let line_was_multiline = state.in_multiline_str;
    let line_was_quote = state.brace_quote;
    var in_block_comment = line_was_block_comment;
    var brace_depth = state.brace_depth;
    var quote: u8 = line_was_quote;

    state.line_is_in_multiline_str = line_was_multiline;
    state.line_is_in_block_comment = line_was_block_comment;
    state.before_brace_depth = brace_depth;
    state.before_brace_in_block_comment = in_block_comment;
    state.before_brace_quote = quote;
    state.before_brace_in_extern_c_block = state.brace_in_extern_c_block;
    state.leading_spaces = leading_spaces;
    state.leading_tabs = leading_tabs;
    state.lead_idx = lead_end - line_start;

    var prefix_closers = count_prefix_closers(text, lead_end, true);

    // A preprocessor line disables brace nesting for that line.
    if lead_end < text.len && text[lead_end] == '#' {
        let k = find_any(text[lead_end..], sets.newline);
        state.prefix_closers = 0;
        if k < 0 { return text.len; }
        return lead_end + k;
    }

    var idx = lead_end;
    while idx < text.len {
        if in_block_comment {
            loop {
                let stop = min(idx + SCAN_RUN_STEP, text.len);
                var closed = false;
                while idx < stop {
                    let b = text[idx];
                    if b == '\n' { break; }
                    if b == '*' && idx + 1 < text.len && text[idx + 1] == '/' {
                        in_block_comment = false;
                        idx += 2;
                        closed = true;
                        break;
                    }
                    idx++;
                }
                if closed { break; }
                if idx >= text.len || text[idx] == '\n' { break; }
                if idx >= stop {
                    let k = find_any(text[idx..], sets.star_nl);
                    if k < 0 {
                        idx = text.len;
                        break;
                    }
                    idx += k;
                }
            }
            if idx >= text.len || text[idx] == '\n' { break; }
            continue;
        }
        if quote != 0 {
            let q = quote;
            loop {
                let stop = min(idx + SCAN_RUN_STEP, text.len);
                var closed = false;
                while idx < stop {
                    let b = text[idx];
                    if b == '\n' { break; }
                    if b == q {
                        var bs: i32 = 0;
                        var bp = idx - 1;
                        while bp >= 0 && text[bp] == '\\' {
                            bs++;
                            bp--;
                        }
                        if (bs & 1) == 0 {
                            quote = 0;
                            idx++;
                            closed = true;
                            break;
                        }
                    }
                    idx++;
                }
                if closed { break; }
                if idx >= text.len || text[idx] == '\n' { break; }
                if idx >= stop {
                    let k = if q == '"' {
                        find_any(text[idx..], sets.dq_nl)
                    } else if q == '\'' {
                        find_any(text[idx..], sets.sq_nl)
                    } else {
                        find_any(text[idx..], sets.bt_nl)
                    };
                    if k < 0 {
                        idx = text.len;
                        break;
                    }
                    idx += k;
                }
            }
            if idx >= text.len || text[idx] == '\n' { break; }
            continue;
        }

        let stop = min(idx + SCAN_RUN_STEP, text.len);
        var special = false;
        var c: u8 = 0;
        while idx < stop {
            c = text[idx];
            if scan_bytes[c] {
                special = true;
                break;
            }
            idx++;
        }
        if !special && idx < text.len {
            let k = find_any(text[idx..], scan_set);
            if k < 0 {
                idx = text.len;
                break;
            }
            idx += k;
            c = text[idx];
        }
        if idx >= text.len { break; }
        if c == '\n' { break; }
        if c == '/' {
            if idx + 1 < text.len && text[idx + 1] == '*' {
                in_block_comment = true;
                idx += 2;
                continue;
            }
            if idx + 1 < text.len && text[idx + 1] == '/' {
                let nk = find_any(text[idx + 2..], sets.newline);
                idx = if nk < 0 { text.len } else { idx + 2 + nk };
                break;
            }
            idx++;
        } else if c == '"' || c == '\'' || c == '`' {
            quote = c;
            idx++;
        } else if c == '{' || c == '(' || c == '[' {
            brace_depth++;
            idx++;
        } else if c == '}' || c == ')' || c == ']' {
            brace_depth--;
            if brace_depth < 0 { brace_depth = 0; }
            idx++;
        } else {
            idx++;
        }
    }

    state.in_block_comment = in_block_comment;
    state.brace_in_block_comment = in_block_comment;
    state.in_multiline_str = (flags & SCAN_BACKTICK) != 0 && quote == '`';
    state.brace_quote = quote;
    state.brace_escaped = false;
    state.brace_depth = brace_depth;
    state.prefix_closers = prefix_closers;
    return idx;
}

struct IndentLineInfo {
    brace_line_is_code: bool,
    brace_expected_indent: i32,
    brace_line_is_closer: bool,
    is_jsdoc_star_line: bool
}

// Report trailing whitespace or carriage return for one line. Both scanners
// call this so the diagnostic text, columns, and timing are identical.
inline fn handle_trailing_rule(
    text: const u8[:],
    out_diags: Diagnostic[>..]&,
    line_num: i32,
    line_start: i64,
    content_end: i64,
    line_limit: i64,
    line_is_in_multiline_str: bool,
    rules: const FileRules&,
    emit_diags: bool,
    timings: RuleTimings&,
    collect_timings: bool
) {
    let trailing_len = line_limit - content_end;
    if trailing_len == 0 {
        if collect_timings && !line_is_in_multiline_str {
            if rules.trailing_spaces_sev != RuleSeverity.Off { timings.trailing_calls++; }
            if rules.carriage_return_sev != RuleSeverity.Off { timings.carriage_calls++; }
        }
        return;
    }

    let content_len = content_end - line_start;
    let raw_line_len = line_limit - line_start;
    let line_has_cr_suffix = text[line_limit - 1] == '\r';
    let is_cr_only = trailing_len == 1 && line_has_cr_suffix;

    if !line_is_in_multiline_str {
        if collect_timings {
            if rules.trailing_spaces_sev != RuleSeverity.Off { timings.trailing_calls++; }
            if rules.carriage_return_sev != RuleSeverity.Off { timings.carriage_calls++; }
        }
        let rule_sev = if is_cr_only { rules.carriage_return_sev } else { rules.trailing_spaces_sev };
        if rule_sev != RuleSeverity.Off {
            var t_diag_start: i64 = 0;
            if collect_timings { t_diag_start = clock_ns(); }
            if emit_diags {
                let d = Diagnostic {
                    line: line_num,
                    col: (content_len + 1) as! i32,
                    end_col: (raw_line_len + 1) as! i32,
                    rule: if is_cr_only { "no-carriage-return" } else { "no-trailing-spaces" },
                    message: if is_cr_only { "Unexpected carriage return found at end of line" } else { "Trailing whitespace found" },
                    severity: rule_sev
                };
                out_diags.push(d);
            }
            if collect_timings {
                let dt = clock_ns() - t_diag_start;
                if is_cr_only { timings.carriage_ns += dt; } else { timings.trailing_ns += dt; }
            }
        }
    }
}

// Shared brace-indent analysis and mixed/indent diagnostics for both scan
// paths. JSON nesting is controlled by json_indent_enabled, so callers that
// do not use it pass false.
inline fn analyze_line_indent(
    text: const u8[:],
    out_diags: Diagnostic[>..]&,
    line_num: i32,
    line_start: i64,
    lead_idx: i64,
    content_len: i64,
    content_end: i64,
    line_is_in_block_comment: bool,
    line_is_in_multiline_str: bool,
    is_empty_line: bool,
    leading_spaces: i32,
    leading_tabs: i32,
    prefix_closers: i32,
    brace_depth_before_line: i32,
    brace_in_block_comment_before_line: bool,
    brace_quote_before_line: u8,
    brace_in_extern_c_block_before_line: bool,
    brace_indent_enabled: bool,
    brace_is_preprocessor_line: bool,
    target_indent_spaces: bool,
    indent_step: i32,
    json_indent_enabled: bool,
    json_tab_indent: i32,
    rules: const FileRules&,
    indent_disabled: bool,
    emit_diags: bool,
    timings: RuleTimings&,
    collect_timings: bool,
    need_fix_info: bool
) -> IndentLineInfo {
    let t_period = if collect_timings { timing_period(text) } else { 1 };
    let t_sample = collect_timings && (line_num % t_period) == 0;
    let indent_rule_on = !indent_disabled && rules.indent_sev != RuleSeverity.Off;
    let mixed_rule_on = rules.mixed_spaces_tabs_sev != RuleSeverity.Off;
    var t_analysis_start: i64 = 0;
    if t_sample { t_analysis_start = clock_ns(); }

    let skipped_line = is_empty_line || line_is_in_multiline_str;
    if skipped_line && !need_fix_info {
        if t_sample {
            timings.indent_ns += (clock_ns() - t_analysis_start) * t_period;
        }
        return IndentLineInfo {
            brace_line_is_code: false,
            brace_expected_indent: brace_depth_before_line,
            brace_line_is_closer: false,
            is_jsdoc_star_line: false
        };
    }

    // Clean-line fast path for languages without block or JSON nesting checks:
    // no mixed indent and the leading whitespace already matches the target.
    let is_mixed_leading = leading_spaces > 0 && leading_tabs > 0;
    if !need_fix_info && !skipped_line && !brace_indent_enabled &&
        !json_indent_enabled && !is_mixed_leading {
        var indent_ok = !indent_rule_on;
        if indent_rule_on {
            if target_indent_spaces {
                indent_ok = leading_tabs == 0;
            } else if leading_spaces == 0 {
                indent_ok = true;
            } else if line_is_in_block_comment {
                indent_ok = lead_idx < content_len && text[line_start + lead_idx] == '*';
            }
        }
        if indent_ok {
            if collect_timings {
                if t_sample {
                    timings.indent_ns += (clock_ns() - t_analysis_start) * t_period;
                }
                if mixed_rule_on { timings.mixed_calls++; }
                if indent_rule_on { timings.indent_calls++; }
            }
            return IndentLineInfo {
                brace_line_is_code: false,
                brace_expected_indent: brace_depth_before_line,
                brace_line_is_closer: false,
                is_jsdoc_star_line: false
            };
        }
    }

    var brace_line_is_code = false;
    var brace_expected_indent = brace_depth_before_line;
    var brace_line_is_closer = false;
    if brace_indent_enabled {
        brace_line_is_code = !brace_in_block_comment_before_line &&
            brace_quote_before_line == 0 && !brace_in_extern_c_block_before_line && !brace_is_preprocessor_line;
        if brace_line_is_code && brace_depth_before_line == 0 &&
            (lead_idx >= content_len || text[line_start + lead_idx] != '}') {
            brace_line_is_code = false;
        }
        if brace_line_is_code {
            brace_expected_indent -= prefix_closers;
            brace_line_is_closer = prefix_closers > 0;
            let code_start = line_start + lead_idx;
            if !brace_line_is_closer && content_end - code_start >= 4 {
                let first_code = text[code_start];
                if (first_code == 'c' && text[code_start..code_start + 4] == "case") ||
                    (first_code == 'd' && content_end - code_start >= 8 &&
                     text[code_start..code_start + 8] == "default:") {
                    brace_expected_indent--;
                }
            }
            if brace_expected_indent < 0 {
                brace_expected_indent = 0;
            }
        }
    }

    let is_mixed = is_mixed_leading;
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

    var is_jsdoc_star_line = false;
    if line_is_in_block_comment && lead_idx < content_len && text[line_start + lead_idx] == '*' {
        is_jsdoc_star_line = true;
    }

    if !need_fix_info && !is_mixed {
        var clean = true;
        if indent_rule_on {
            if target_indent_spaces {
                clean = leading_tabs == 0 && !brace_indent_mismatch &&
                    !(json_indent_enabled && leading_spaces != json_tab_indent * indent_step);
            } else {
                clean = leading_spaces == 0 && !brace_indent_mismatch &&
                    !(json_indent_enabled && leading_tabs != json_tab_indent);
            }
        }
        if clean {
            if collect_timings {
                if t_sample {
                    timings.indent_ns += (clock_ns() - t_analysis_start) * t_period;
                }
                if mixed_rule_on { timings.mixed_calls++; }
                if indent_rule_on { timings.indent_calls++; }
            }
            return IndentLineInfo {
                brace_line_is_code: brace_line_is_code,
                brace_expected_indent: brace_expected_indent,
                brace_line_is_closer: brace_line_is_closer,
                is_jsdoc_star_line: is_jsdoc_star_line
            };
        }
    }

    var mixed_dt: i64 = 0;
    if !line_is_in_multiline_str && !is_empty_line {
        if is_mixed && !is_jsdoc_star_line && mixed_rule_on {
            if emit_diags {
                var t_mix_start: i64 = 0;
                if collect_timings { t_mix_start = clock_ns(); }
                let d = Diagnostic {
                    line: line_num,
                    col: 1,
                    end_col: (lead_idx + 1) as! i32,
                    rule: "no-mixed-spaces-and-tabs",
                    message: "Mixed spaces and tabs found in indentation",
                    severity: rules.mixed_spaces_tabs_sev
                };
                out_diags.push(d);
                if collect_timings { mixed_dt = clock_ns() - t_mix_start; }
            }
        } else if indent_rule_on {
            var diag_rule: const u8[:] = "indent";
            var diag_message: const u8[:] = "";
            var has_indent_diag = false;
            if target_indent_spaces && leading_tabs > 0 {
                diag_message = "Expected space indentation but found tabs";
                has_indent_diag = true;
            } else if target_indent_spaces && json_indent_enabled &&
                leading_spaces != json_tab_indent * indent_step {
                diag_message = "Indentation does not match JSON nesting depth";
                has_indent_diag = true;
            } else if target_indent_spaces && brace_indent_mismatch {
                diag_message = "Indentation does not match block nesting depth";
                has_indent_diag = true;
            } else if !target_indent_spaces && leading_spaces > 0 && !is_jsdoc_star_line {
                diag_message = "Expected tab indentation but found spaces";
                has_indent_diag = true;
            } else if !target_indent_spaces && json_indent_enabled &&
                leading_tabs != json_tab_indent {
                diag_message = "Indentation does not match JSON nesting depth";
                has_indent_diag = true;
            } else if !target_indent_spaces && brace_indent_mismatch {
                diag_message = "Indentation does not match block nesting depth";
                has_indent_diag = true;
            }
            if has_indent_diag && emit_diags {
                let d = Diagnostic {
                    line: line_num,
                    col: 1,
                    end_col: (lead_idx + 1) as! i32,
                    rule: diag_rule,
                    message: diag_message,
                    severity: rules.indent_sev
                };
                out_diags.push(d);
            }
        }
    }

    if collect_timings {
        if t_sample {
            timings.indent_ns += (clock_ns() - t_analysis_start) * t_period;
        }
        timings.mixed_ns += mixed_dt;
        if !is_empty_line && !line_is_in_multiline_str {
            if rules.mixed_spaces_tabs_sev != RuleSeverity.Off { timings.mixed_calls++; }
            if !indent_disabled && rules.indent_sev != RuleSeverity.Off { timings.indent_calls++; }
        }
    }

    return IndentLineInfo {
        brace_line_is_code: brace_line_is_code,
        brace_expected_indent: brace_expected_indent,
        brace_line_is_closer: brace_line_is_closer,
        is_jsdoc_star_line: is_jsdoc_star_line
    };
}

// Append `count` copies of one indentation byte in chunks. A slice append is
// much faster than a push per byte on deeply indented lines.
inline fn append_indent(out: u8[>..]&, count: i64, ch: u8) {
    if count <= 0 { return; }
    let spaces = "                ";
    let tabs = "\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t\t";
    let chunk = if ch == ' ' { spaces } else { tabs };
    var left = count;
    while left >= 16 {
        out.append(chunk);
        left -= 16;
    }
    if left > 0 {
        out.append(chunk[0..left]);
    }
}

struct FixLineState {
    raw_start: i64
}

// Copy the run of unchanged lines that was held back, up to this line.
inline fn flush_fixed_raw(
    text: const u8[:],
    out_fixed: u8[>..]&,
    state: FixLineState&,
    line_start: i64
) {
    if state.raw_start >= 0 {
        out_fixed.append(text[state.raw_start..line_start]);
        state.raw_start = -1;
    }
}

// Construct and append one fixed line, including its LF newline. Returns true
// when the line changed. Unchanged lines are held in state and copied in one
// slice, so a clean file is copied once instead of once per line. Both scan
// paths call this so fix output stays the same.
inline fn append_fixed_line(
    text: const u8[:],
    out_fixed: u8[>..]&,
    state: FixLineState&,
    line_start: i64,
    line_limit: i64,
    content_len: i64,
    lead_idx: i64,
    is_empty_line: bool,
    line_is_in_multiline_str: bool,
    leading_spaces: i32,
    leading_tabs: i32,
    target_indent_spaces: bool,
    indent_step: i32,
    indent_disabled: bool,
    rules: const FileRules&,
    json_indent_enabled: bool,
    json_tab_indent: i32,
    brace_line_is_code: bool,
    brace_line_is_closer: bool,
    brace_expected_indent: i32,
    is_jsdoc_star_line: bool,
    fix_mask: u8
) -> bool {
    let raw_line_len = line_limit - line_start;
    if fix_mask == 0 {
        if state.raw_start < 0 { state.raw_start = line_start; }
        return false;
    }
    let trim_trailing = (fix_mask & FIX_TRIM_TRAILING) != 0;
    let do_reindent = (fix_mask & FIX_REINDENT) != 0;
    if is_empty_line {
        if !trim_trailing {
            if state.raw_start < 0 { state.raw_start = line_start; }
            return false;
        }
        if raw_line_len == 0 && line_limit < text.len {
            if state.raw_start < 0 { state.raw_start = line_start; }
            return false;
        }
        flush_fixed_raw(text, out_fixed, state, line_start);
        out_fixed.push('\n');
        return raw_line_len > 0;
    }
    if line_is_in_multiline_str {
        if raw_line_len > 0 && text[line_limit - 1] == '\r' && rules.carriage_return_sev != RuleSeverity.Off {
            flush_fixed_raw(text, out_fixed, state, line_start);
            out_fixed.append(text[line_start..line_limit - 1]);
            out_fixed.push('\n');
            return true;
        }
        if line_limit < text.len {
            if state.raw_start < 0 { state.raw_start = line_start; }
            return false;
        }
        flush_fixed_raw(text, out_fixed, state, line_start);
        out_fixed.append(text[line_start..line_limit]);
        out_fixed.push('\n');
        return false;
    }

    if indent_disabled || rules.indent_sev == RuleSeverity.Off {
        if !trim_trailing {
            if state.raw_start < 0 { state.raw_start = line_start; }
            return false;
        }
        let changed = content_len != raw_line_len;
        if !changed && line_limit < text.len {
            if state.raw_start < 0 { state.raw_start = line_start; }
            return false;
        }
        flush_fixed_raw(text, out_fixed, state, line_start);
        out_fixed.append(text[line_start..line_start + content_len]);
        out_fixed.push('\n');
        return changed;
    }

    var indent_len: i32 = 0;
    var indent_ch: u8 = ' ';
    var jsdoc_tab_style = false;
    if json_indent_enabled && !target_indent_spaces {
        indent_len = json_tab_indent;
        indent_ch = '\t';
    } else if brace_line_is_code {
        if target_indent_spaces {
            indent_len = if brace_line_is_closer || leading_spaces < brace_expected_indent * indent_step {
                brace_expected_indent * indent_step
            } else {
                leading_tabs * indent_step + leading_spaces
            };
            indent_ch = ' ';
        } else {
            indent_len = if brace_line_is_closer || leading_tabs < brace_expected_indent {
                brace_expected_indent
            } else {
                leading_tabs
            };
            indent_ch = '\t';
        }
    } else if is_jsdoc_star_line {
        if !target_indent_spaces {
            indent_len = leading_tabs;
            indent_ch = '\t';
            jsdoc_tab_style = true;
        } else {
            indent_len = leading_tabs * indent_step + leading_spaces;
            indent_ch = ' ';
        }
    } else if target_indent_spaces {
        indent_len = leading_tabs * indent_step + leading_spaces;
        indent_ch = ' ';
    } else {
        let tabs_from_spaces = (leading_spaces + indent_step - 1) / indent_step;
        indent_len = leading_tabs + tabs_from_spaces;
        indent_ch = '\t';
    }

    var indent_same = false;
    if lead_idx == indent_len && !jsdoc_tab_style &&
        ((indent_ch == ' ' && leading_tabs == 0) || (indent_ch == '\t' && leading_spaces == 0)) {
        indent_same = true;
    }
    if jsdoc_tab_style {
        if lead_idx == leading_tabs + 1 && leading_spaces == 1 {
            indent_same = true;
            var k: i64 = 0;
            while k < leading_tabs {
                if text[line_start + k] != '\t' {
                    indent_same = false;
                    break;
                }
                k++;
            }
            if indent_same && text[line_start + k] != ' ' {
                indent_same = false;
            }
        }
    }

    let keep_indent = !do_reindent || indent_same;
    let body_end = if trim_trailing { line_start + content_len } else { line_limit };
    let unchanged = keep_indent && body_end == line_limit;
    if unchanged && line_limit < text.len {
        if state.raw_start < 0 { state.raw_start = line_start; }
        return false;
    }

    flush_fixed_raw(text, out_fixed, state, line_start);
    if unchanged {
        out_fixed.append(text[line_start..line_limit]);
        out_fixed.push('\n');
        return false;
    }
    if keep_indent {
        out_fixed.append(text[line_start..body_end]);
        out_fixed.push('\n');
        return true;
    }

    if jsdoc_tab_style {
        append_indent(out_fixed, leading_tabs, '\t');
        out_fixed.push(' ');
    } else {
        append_indent(out_fixed, indent_len, indent_ch);
    }
    out_fixed.append(text[line_start + lead_idx..body_end]);
    out_fixed.push('\n');
    return true;
}

// Dedicated fast path for C-style brace languages when indentation is on.
// The line state lives in locals for the whole file, so a line no longer
// writes and reads a stack state struct. This is the path most files take.
simd fn process_fast_brace(
    text: const u8[:],
    fix: bool,
    emit_diags: bool,
    rules: const FileRules&,
    out_fixed: u8[>..]&,
    out_diags: Diagnostic[>..]&,
    brace_indent_enabled: bool,
    indent_disabled: bool,
    target_indent_spaces: bool,
    indent_step: i32,
    backtick_multiline: bool,
    scan_bytes: const bool[256]&,
    scan_set: const ByteSet&,
    scan_sets: const ScanSets&,
    timings: RuleTimings&,
    collect_timings: bool,
    fix_masks: const u8[:],
    record_line_starts: bool,
    out_line_starts: i32[>..]&
) -> bool {
    let newline_set = scan_sets.newline;
    let star_nl = scan_sets.star_nl;
    let dq_nl = scan_sets.dq_nl;
    let sq_nl = scan_sets.sq_nl;
    let bt_nl = scan_sets.bt_nl;

    // Pick a run probe from the file's special-byte density: dense code keeps
    // the scalar loop, sparse text reaches the vector search earlier.
    let sample_len = min(text.len, SCAN_DENSITY_SAMPLE);
    var sample_specials: i64 = 0;
    for si in sample_len {
        if scan_bytes[text[si]] { sample_specials += 1; }
    }
    let sparse_scan = sample_specials * 10 <= sample_len;
    let scan_step: i64 = if sparse_scan { SCAN_SPARSE_RUN_STEP } else { SCAN_RUN_STEP };

    var in_block_comment = false;
    var quote: u8 = 0;
    var brace_depth: i32 = 0;
    var multiline_str = false;
    var was_modified = false;
    var fix_state = FixLineState { raw_start: -1 };
    var pos: i64 = 0;
    var line_num: i32 = 1;
    if record_line_starts {
        out_line_starts.clear();
    }
    let timing_period_lines = timing_period(text);
    let check_trailing = rules.trailing_spaces_sev != RuleSeverity.Off || rules.carriage_return_sev != RuleSeverity.Off;
    let check_indent = !indent_disabled || rules.mixed_spaces_tabs_sev != RuleSeverity.Off;

    while pos < text.len {
        let line_start = pos;
        if record_line_starts {
            out_line_starts.push((line_start as! i32));
        }
        var t_scan_start: i64 = 0;
        let scan_sample = collect_timings && (line_num % timing_period_lines) == 0;
        if scan_sample { t_scan_start = clock_ns(); }
        let lead_end, ws_spaces, ws_tabs = scan_leading_ws(text, line_start);
        var leading_spaces = ws_spaces;
        var leading_tabs = ws_tabs;

        let line_is_in_multiline_str = multiline_str;
        let line_is_in_block_comment = in_block_comment;
        let brace_depth_before_line = brace_depth;
        let brace_quote_before_line = quote;

        var prefix_closers = count_prefix_closers(text, lead_end, true);

        let is_preprocessor_line = brace_indent_enabled && lead_end < text.len && text[lead_end] == '#';
        var line_limit: i64 = lead_end;
        if is_preprocessor_line {
            prefix_closers = 0;
            let k = find_any(text[lead_end..], newline_set);
            line_limit = if k < 0 { text.len } else { lead_end + k };
        } else {
            var idx = lead_end;
            var in_comment = in_block_comment;
            var q = quote;
            var depth = brace_depth;

            while idx < text.len {
                if in_comment {
                    loop {
                        let stop = min(idx + scan_step, text.len);
                        var closed = false;
                        while idx < stop {
                            let b = text[idx];
                            if b == '\n' { break; }
                            if b == '*' && idx + 1 < text.len && text[idx + 1] == '/' {
                                in_comment = false;
                                idx += 2;
                                closed = true;
                                break;
                            }
                            idx++;
                        }
                        if closed { break; }
                        if idx >= text.len || text[idx] == '\n' { break; }
                        if idx >= stop {
                            let k = find_any(text[idx..], star_nl);
                            if k < 0 {
                                idx = text.len;
                                break;
                            }
                            idx += k;
                        }
                    }
                    if idx >= text.len || text[idx] == '\n' { break; }
                    continue;
                }
                if q != 0 {
                    loop {
                        let stop = min(idx + SCAN_RUN_STEP, text.len);
                        var closed = false;
                        while idx < stop {
                            let b = text[idx];
                            if b == '\n' { break; }
                            if b == q {
                                var bs: i32 = 0;
                                var bp = idx - 1;
                                while bp >= 0 && text[bp] == '\\' {
                                    bs++;
                                    bp--;
                                }
                                if (bs & 1) == 0 {
                                    q = 0;
                                    idx++;
                                    closed = true;
                                    break;
                                }
                            }
                            idx++;
                        }
                        if closed { break; }
                        if idx >= text.len || text[idx] == '\n' { break; }
                        if idx >= stop {
                            let k = if q == '"' {
                                find_any(text[idx..], dq_nl)
                            } else if q == '\'' {
                                find_any(text[idx..], sq_nl)
                            } else {
                                find_any(text[idx..], bt_nl)
                            };
                            if k < 0 {
                                idx = text.len;
                                break;
                            }
                            idx += k;
                        }
                    }
                    if idx >= text.len || text[idx] == '\n' { break; }
                    continue;
                }

                var special = false;
                var c: u8 = 0;
                if sparse_scan {
                    let stop = min(idx + SCAN_SPARSE_RUN_STEP, text.len);
                    while idx < stop {
                        c = text[idx];
                        if scan_bytes[c] {
                            special = true;
                            break;
                        }
                        idx++;
                    }
                } else {
                    let stop = min(idx + SCAN_RUN_STEP, text.len);
                    while idx < stop {
                        c = text[idx];
                        if scan_bytes[c] {
                            special = true;
                            break;
                        }
                        idx++;
                    }
                }
                if !special && idx < text.len {
                    let k = find_any(text[idx..], scan_set);
                    if k < 0 {
                        idx = text.len;
                        break;
                    }
                    idx += k;
                    c = text[idx];
                }
                if idx >= text.len { break; }
                if c == '\n' { break; }
                if c == '/' {
                    if idx + 1 < text.len && text[idx + 1] == '*' {
                        in_comment = true;
                        idx += 2;
                        continue;
                    }
                    if idx + 1 < text.len && text[idx + 1] == '/' {
                        let nk = find_any(text[idx + 2..], newline_set);
                        idx = if nk < 0 { text.len } else { idx + 2 + nk };
                        break;
                    }
                    idx++;
                } else if c == '"' || c == '\'' || c == '`' {
                    q = c;
                    idx++;
                } else if c == '{' || c == '(' || c == '[' {
                    depth++;
                    idx++;
                } else if c == '}' || c == ')' || c == ']' {
                    depth--;
                    if depth < 0 { depth = 0; }
                    idx++;
                } else {
                    idx++;
                }
            }

            line_limit = idx;
            in_block_comment = in_comment;
            quote = q;
            brace_depth = depth;
            multiline_str = backtick_multiline && q == '`';
        }

        var content_end = line_limit;
        if line_limit > line_start {
            let last = text[line_limit - 1];
            if last == ' ' || last == '\t' || last == '\r' {
                while content_end > line_start {
                    let t = text[content_end - 1];
                    if t == ' ' || t == '\t' || t == '\r' {
                        content_end--;
                    } else {
                        break;
                    }
                }
            }
        }

        if collect_timings {
            if scan_sample {
                timings.scanner_ns += (clock_ns() - t_scan_start) * timing_period_lines;
            }
            timings.scanner_calls++;
        }
        let content_len = content_end - line_start;
        let lead_idx = lead_end - line_start;
        pos = if line_limit < text.len { line_limit + 1 } else { text.len };

        let is_empty_line = content_len == 0;
        if is_empty_line {
            leading_spaces = 0;
            leading_tabs = 0;
        }

        if check_trailing {
            handle_trailing_rule(
                text, out_diags, line_num, line_start, content_end, line_limit,
                line_is_in_multiline_str, rules, emit_diags, timings, collect_timings
            );
        }

        var indent_info = default<IndentLineInfo>();
        if check_indent {
            indent_info = analyze_line_indent(
                text, out_diags, line_num, line_start, lead_idx, content_len, content_end,
                line_is_in_block_comment, line_is_in_multiline_str, is_empty_line,
                leading_spaces, leading_tabs, prefix_closers, brace_depth_before_line,
                false, brace_quote_before_line, false, brace_indent_enabled, is_preprocessor_line,
                target_indent_spaces, indent_step, false, 0, rules, indent_disabled, emit_diags,
                timings, collect_timings, fix
            );
        }
        let brace_line_is_code = indent_info.brace_line_is_code;
        let brace_expected_indent = indent_info.brace_expected_indent;
        let brace_line_is_closer = indent_info.brace_line_is_closer;
        let is_jsdoc_star_line = indent_info.is_jsdoc_star_line;

        if fix {
            if append_fixed_line(
                text, out_fixed, fix_state, line_start, line_limit, content_len, lead_idx,
                is_empty_line, line_is_in_multiline_str, leading_spaces, leading_tabs,
                target_indent_spaces, indent_step, indent_disabled, rules, false, 0,
                brace_line_is_code, brace_line_is_closer, brace_expected_indent,
                is_jsdoc_star_line, line_fix_mask(fix_masks, line_num)
            ) {
                was_modified = true;
            }
        }

        line_num++;
    }

    if fix_state.raw_start >= 0 {
        out_fixed.append(text[fix_state.raw_start..text.len]);
    }
    return was_modified;
}

simd fn process_buffer_with_rules(
    text: const u8[:],
    file_path: const u8[:],
    fix: bool,
    emit_diags: bool,
    rules: const FileRules&,
    out_fixed: u8[>..]&,
    out_diags: Diagnostic[>..]&,
    timings: RuleTimings&,
    collect_timings: bool,
    fix_masks: const u8[:],
    record_line_starts: bool,
    out_line_starts: i32[>..]&
) -> bool {
    if rules.trailing_spaces_sev == RuleSeverity.Off &&
        rules.carriage_return_sev == RuleSeverity.Off &&
        rules.mixed_spaces_tabs_sev == RuleSeverity.Off &&
        rules.indent_sev == RuleSeverity.Off {
        if fix { out_fixed.append(text); }
        return false;
    }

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
    let indent_scan_bytes = build_indent_scan_table(profile.php_hack, profile.multiline == MultiStrStyle.RustRaw);
    let fast_scan_set = byte_set(indent_scan_bytes);
    let scan_sets = build_scan_sets();
    let json_indent_enabled = rules.indent_blocks && !indent_disabled && profile.json_file;
    let brace_indent_enabled = rules.indent_blocks && !indent_disabled &&
        !profile.json_file && profile.brace_nesting;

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
    var fix_state = FixLineState { raw_start: -1 };

    // Brace-language scanner flags for one file.
    let brace_line_flags: i64 =
        (if profile.multiline == MultiStrStyle.RustRaw { SCAN_RAW_STRING } else { 0 }) |
        (if profile.php_hack { SCAN_PHP_HASH } else { 0 }) |
        (if language == Lang.CPP { SCAN_CPP } else { 0 }) |
        (if profile.multiline == MultiStrStyle.Backtick { SCAN_BACKTICK } else { 0 }) |
        (if profile.multiline == MultiStrStyle.CsvQuote { SCAN_CSV_QUOTE } else { 0 }) |
        (if profile.multiline == MultiStrStyle.TripleDouble { SCAN_TRIPLE_DOUBLE } else { 0 }) |
        (if profile.multiline == MultiStrStyle.TripleBoth { SCAN_TRIPLE_BOTH } else { 0 }) |
        (if profile.multiline == MultiStrStyle.LuaLong { SCAN_LUA_LONG } else { 0 });
    var scan_state = zero_scan_state();
    let fast_c_brace = profile.comment == CommentStyle.CStyle &&
        (brace_line_flags == 0 || brace_line_flags == SCAN_BACKTICK);

    // Route common C-style brace files to the dedicated fast path, even when
    // block-indent checks are off. JSON has its own depth-based rule and must
    // stay on the generic path when that rule is active.
    if fast_c_brace && !json_indent_enabled {
        let fast_brace_scan_bytes = build_fast_brace_scan_table();
        let fast_brace_scan_set = byte_set(fast_brace_scan_bytes);
        return process_fast_brace(
            text, fix, emit_diags, rules, out_fixed, out_diags,
            brace_indent_enabled, indent_disabled, target_indent_spaces, indent_step,
            (brace_line_flags & SCAN_BACKTICK) != 0,
            fast_brace_scan_bytes, fast_brace_scan_set, scan_sets,
            timings, collect_timings, fix_masks, record_line_starts, out_line_starts
        );
    }

    // Only the generic path needs the plain-run skip tables.
    let generic_scan_bytes = build_generic_start_table(profile);
    let generic_scan_set = byte_set(generic_scan_bytes);

    // Scan lines
    var pos = 0;
    var line_num: i32 = 1;
    if record_line_starts {
        out_line_starts.clear();
    }
    let timing_period_lines = timing_period(text);
    let check_trailing = rules.trailing_spaces_sev != RuleSeverity.Off || rules.carriage_return_sev != RuleSeverity.Off;
    let check_indent = !indent_disabled || rules.mixed_spaces_tabs_sev != RuleSeverity.Off;

    while pos < text.len {
        let line_start = pos;
        if record_line_starts {
            out_line_starts.push((line_start as! i32));
        }
        var t_scan_start: i64 = 0;
        let scan_sample = collect_timings && (line_num % timing_period_lines) == 0;
        if scan_sample { t_scan_start = clock_ns(); }

        var line_is_in_multiline_str = false;
        var line_is_in_block_comment = false;
        var brace_depth_before_line: i32 = 0;
        var brace_in_block_comment_before_line = false;
        var brace_quote_before_line: u8 = 0;
        var brace_in_extern_c_block_before_line = false;
        var json_depth_before_line: i32 = 0;
        var json_in_block_comment_before_line = false;
        var leading_spaces: i32 = 0;
        var leading_tabs: i32 = 0;
        var lead_idx: i64 = 0;
        var line_limit: i64 = line_start;
        var content_end: i64 = line_start;
        var prefix_closers: i32 = 0;

        if brace_indent_enabled {
            if fast_c_brace {
                line_limit = scan_c_brace_line(text, line_start, scan_state, indent_scan_bytes, fast_scan_set, brace_line_flags, scan_sets);
            } else {
                line_limit = scan_brace_line(text, line_start, scan_state, indent_scan_bytes, brace_line_flags);
            }
            line_is_in_multiline_str = scan_state.line_is_in_multiline_str;
            line_is_in_block_comment = scan_state.line_is_in_block_comment;
            brace_depth_before_line = scan_state.before_brace_depth;
            brace_in_block_comment_before_line = scan_state.before_brace_in_block_comment;
            brace_quote_before_line = scan_state.before_brace_quote;
            brace_in_extern_c_block_before_line = scan_state.before_brace_in_extern_c_block;
            leading_spaces = scan_state.leading_spaces;
            leading_tabs = scan_state.leading_tabs;
            lead_idx = scan_state.lead_idx;
            prefix_closers = scan_state.prefix_closers;
        } else if json_indent_enabled {
            line_limit = scan_json_line(text, line_start, scan_state, indent_scan_bytes, fast_scan_set, scan_sets);
            line_is_in_multiline_str = scan_state.line_is_in_multiline_str;
            line_is_in_block_comment = scan_state.line_is_in_block_comment;
            json_depth_before_line = scan_state.before_json_depth;
            json_in_block_comment_before_line = scan_state.before_json_in_block_comment;
            leading_spaces = scan_state.leading_spaces;
            leading_tabs = scan_state.leading_tabs;
            lead_idx = scan_state.lead_idx;
            prefix_closers = scan_state.prefix_closers;
        } else {
            // Generic path: tokens vary by language profile. Still one line
            // walk, stopping at newline or EOF.
            let lead_end, ws_spaces, ws_tabs = scan_leading_ws(text, line_start);
            leading_spaces = ws_spaces;
            leading_tabs = ws_tabs;
            lead_idx = lead_end - line_start;
            line_is_in_multiline_str = in_multiline_str;
            line_is_in_block_comment = in_block_comment;

            var idx = lead_end;
            content_end = line_start;
            while idx < text.len {
                if !in_multiline_str && !in_block_comment {
                    // Plain text run: step up to SCAN_RUN_STEP bytes, then let
                    // the vector byte-set search skip the rest of a long run.
                    let run_start = idx;
                    while idx < text.len && !generic_scan_bytes[text[idx]] {
                        if idx - run_start >= SCAN_RUN_STEP {
                            let k = find_any(text[idx..], generic_scan_set);
                            if k < 0 {
                                idx = text.len;
                            } else {
                                idx += k;
                            }
                            break;
                        }
                        idx++;
                    }
                    var ce = idx;
                    while ce > run_start {
                        let b = text[ce - 1];
                        if b == ' ' || b == '\t' || b == '\r' {
                            ce--;
                        } else {
                            break;
                        }
                    }
                    if ce > run_start {
                        content_end = ce;
                    }
                    if idx >= text.len || text[idx] == '\n' { break; }
                }
                let c = text[idx];
                if c == '\n' { break; }
                if in_multiline_str {
                    // Look for ending delimiter
                    if str_delimiter_len == 3 {
                        if idx + 2 < text.len && text[idx] == str_delimiter && text[idx + 1] == str_delimiter && text[idx + 2] == str_delimiter {
                            if idx == line_start || text[idx - 1] != '\\' {
                                in_multiline_str = false;
                                idx += 2;
                            }
                        }
                    } else if str_delimiter_len == 2 {
                        if idx + 1 < text.len && text[idx] == ']' && text[idx + 1] == ']' {
                            in_multiline_str = false;
                            idx += 1;
                        }
                    } else {
                        if c == str_delimiter {
                            // Check for escape
                            if idx == line_start || text[idx - 1] != '\\' {
                                in_multiline_str = false;
                            }
                        }
                    }
                } else if in_block_comment {
                    match profile.comment {
                        HtmlLike => {
                            if idx + 2 < text.len && text[idx] == '-' && text[idx + 1] == '-' && text[idx + 2] == '>' {
                                in_block_comment = false;
                                idx += 2;
                            } else if idx + 1 < text.len && text[idx] == '*' && text[idx + 1] == '/' {
                                in_block_comment = false;
                                idx += 1;
                            } else if idx + 2 < text.len && text[idx] == '*' && text[idx + 1] == '/' && text[idx + 2] == '}' {
                                in_block_comment = false;
                                idx += 2;
                            }
                        },
                        HaskellLike => {
                            if idx + 1 < text.len && text[idx] == '-' && text[idx + 1] == '}' {
                                in_block_comment = false;
                                idx += 1;
                            }
                        },
                        MlLike => {
                            if idx + 1 < text.len && text[idx] == '*' && text[idx + 1] == ')' {
                                in_block_comment = false;
                                idx += 1;
                            }
                        },
                        NimStyle => {
                            if idx + 1 < text.len && text[idx] == ']' && text[idx + 1] == '#' {
                                in_block_comment = false;
                                idx += 1;
                            }
                        },
                        PowerShellStyle => {
                            if idx + 1 < text.len && text[idx] == '#' && text[idx + 1] == '>' {
                                in_block_comment = false;
                                idx += 1;
                            }
                        },
                        LuaStyle => {
                            if idx + 1 < text.len && text[idx] == ']' && text[idx + 1] == ']' {
                                in_block_comment = false;
                                idx += 1;
                            }
                        },
                        _ => {
                            if idx + 1 < text.len && text[idx] == '*' && text[idx + 1] == '/' {
                                in_block_comment = false;
                                idx += 1;
                            }
                        }
                    }
                } else {
                    // Not in multiline string or comment; check for a comment
                    // or multiline string start token.
                    match profile.comment {
                        HtmlLike => {
                            if idx + 3 < text.len && text[idx] == '<' && text[idx + 1] == '!' && text[idx + 2] == '-' && text[idx + 3] == '-' {
                                in_block_comment = true;
                                idx += 3;
                            } else if idx + 3 < text.len && text[idx] == '{' && text[idx + 1] == '{' && text[idx + 2] == '/' && text[idx + 3] == '*' {
                                in_block_comment = true;
                                idx += 3;
                            } else if idx + 1 < text.len && text[idx] == '/' && text[idx + 1] == '*' {
                                in_block_comment = true;
                                idx += 1;
                            } else if idx + 1 < text.len && text[idx] == '/' && text[idx + 1] == '/' {
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            }
                        },
                        HaskellLike => {
                            if idx + 1 < text.len && text[idx] == '{' && text[idx + 1] == '-' {
                                in_block_comment = true;
                                idx += 1;
                            } else if idx + 1 < text.len && text[idx] == '-' && text[idx + 1] == '-' {
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            }
                        },
                        MlLike => {
                            if idx + 1 < text.len && text[idx] == '(' && text[idx + 1] == '*' {
                                in_block_comment = true;
                                idx += 1;
                            } else if profile.fsharp_pascal && idx + 1 < text.len && text[idx] == '/' && text[idx + 1] == '/' {
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            }
                        },
                        NimStyle => {
                            if idx + 1 < text.len && text[idx] == '#' && text[idx + 1] == '[' {
                                in_block_comment = true;
                                idx += 1;
                            } else if c == '#' {
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            }
                        },
                        PowerShellStyle => {
                            if idx + 1 < text.len && text[idx] == '<' && text[idx + 1] == '#' {
                                in_block_comment = true;
                                idx += 1;
                            } else if c == '#' {
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            }
                        },
                        LuaStyle => {
                            if idx + 3 < text.len && text[idx] == '-' && text[idx + 1] == '-' && text[idx + 2] == '[' && text[idx + 3] == '[' {
                                in_block_comment = true;
                                idx += 3;
                            } else if idx + 1 < text.len && text[idx] == '-' && text[idx + 1] == '-' {
                                // Lua line comment to end of line
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            }
                        },
                        SqlLike => {
                            if profile.sql_dhall && idx + 1 < text.len && text[idx] == '/' && text[idx + 1] == '*' {
                                in_block_comment = true;
                                idx += 1;
                            } else if idx + 1 < text.len && text[idx] == '-' && text[idx + 1] == '-' {
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            }
                        },
                        CStyle => {
                            if idx + 1 < text.len && text[idx] == '/' && text[idx + 1] == '*' {
                                in_block_comment = true;
                                idx += 1;
                            } else if idx + 1 < text.len && text[idx] == '/' && text[idx + 1] == '/' {
                                // Line comment to end of line
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            } else if profile.php_hack && c == '#' {
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            }
                        },
                        PapyrusStyle => {
                            if c == ';' {
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            }
                        },
                        HashLike => {
                            if profile.terraform_jsonnet && idx + 1 < text.len && text[idx] == '/' && text[idx + 1] == '*' {
                                in_block_comment = true;
                                idx += 1;
                            } else if profile.terraform_jsonnet && idx + 1 < text.len && text[idx] == '/' && text[idx + 1] == '/' {
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            } else if c == '#' || (profile.ini_style && c == ';') {
                                // Line comment to end of line
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            }
                        },
                        CobolStyle => {
                            if idx + 1 < text.len && text[idx] == '*' && text[idx + 1] == '>' {
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            }
                        },
                        SmalltalkStyle => {
                            if c == '"' {
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            }
                        },
                        ErlangStyle => {
                            if c == '%' {
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            }
                        },
                        FortranStyle => {
                            if c == '!' {
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
                                break;
                            }
                        },
                        AsmCljStyle => {
                            if c == ';' || (profile.assembly && c == '#') {
                                // Line comment to end of line
                                let tail_idx, tail_ce = scan_to_newline(text, idx, content_end);
                                idx = tail_idx; content_end = tail_ce;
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
                                if idx + 2 < text.len && c == '"' && text[idx + 1] == '"' && text[idx + 2] == '"' {
                                    in_multiline_str = true;
                                    str_delimiter = '"';
                                    str_delimiter_len = 3;
                                    idx += 2;
                                }
                            },
                            TripleBoth => {
                                if idx + 2 < text.len && c == '"' && text[idx + 1] == '"' && text[idx + 2] == '"' {
                                    in_multiline_str = true;
                                    str_delimiter = '"';
                                    str_delimiter_len = 3;
                                    idx += 2;
                                } else if idx + 2 < text.len && c == '\'' && text[idx + 1] == '\'' && text[idx + 2] == '\'' {
                                    in_multiline_str = true;
                                    str_delimiter = '\'';
                                    str_delimiter_len = 3;
                                    idx += 2;
                                }
                            },
                            RustRaw => {
                                if idx + 2 < text.len && c == 'r' && text[idx + 1] == '#' && text[idx + 2] == '"' {
                                    in_multiline_str = true;
                                    str_delimiter = '"';
                                    str_delimiter_len = 1;
                                    idx += 2;
                                }
                            },
                            LuaLong => {
                                if idx + 1 < text.len && c == '[' && text[idx + 1] == '[' {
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
                if c != ' ' && c != '\t' && c != '\r' {
                    content_end = idx + 1;
                }
                idx++;
            }
            line_limit = idx;
        }
        content_end = line_limit;
        while content_end > line_start {
            let t = text[content_end - 1];
            if t == ' ' || t == '\t' || t == '\r' {
                content_end--;
            } else {
                break;
            }
        }
        if collect_timings {
            if scan_sample {
                timings.scanner_ns += (clock_ns() - t_scan_start) * timing_period_lines;
            }
            timings.scanner_calls++;
        }

        // 1. Check for carriage return or trailing whitespace
        let content_len = content_end - line_start;
        pos = if line_limit < text.len { line_limit + 1 } else { text.len };

        let is_empty_line = content_len == 0;
        if is_empty_line {
            leading_spaces = 0;
            leading_tabs = 0;
            lead_idx = 0;
        }

        if check_trailing {
            handle_trailing_rule(
                text, out_diags, line_num, line_start, content_end, line_limit,
                line_is_in_multiline_str, rules, emit_diags, timings, collect_timings
            );
        }

        // 3. Indentation analysis & fixing
        var json_tab_indent: i32 = 0;
        if json_indent_enabled {
            var expected_depth = json_depth_before_line;
            if !json_in_block_comment_before_line {
                expected_depth -= prefix_closers;
            }
            if expected_depth < 0 {
                expected_depth = 0;
            }
            json_tab_indent = expected_depth;
        }

        let brace_is_preprocessor_line = brace_indent_enabled &&
            lead_idx < content_len && text[line_start + lead_idx] == '#';
        var indent_info = default<IndentLineInfo>();
        if check_indent {
            indent_info = analyze_line_indent(
                text, out_diags, line_num, line_start, lead_idx, content_len, content_end,
                line_is_in_block_comment, line_is_in_multiline_str, is_empty_line,
                leading_spaces, leading_tabs, prefix_closers, brace_depth_before_line,
                brace_in_block_comment_before_line, brace_quote_before_line,
                brace_in_extern_c_block_before_line, brace_indent_enabled,
                brace_is_preprocessor_line, target_indent_spaces, indent_step,
                json_indent_enabled, json_tab_indent, rules, indent_disabled, emit_diags,
                timings, collect_timings, fix
            );
        }
        let brace_line_is_code = indent_info.brace_line_is_code;
        let brace_expected_indent = indent_info.brace_expected_indent;
        let brace_line_is_closer = indent_info.brace_line_is_closer;
        let is_jsdoc_star_line = indent_info.is_jsdoc_star_line;

        // 4. Construct fixed line
        if fix {
            if append_fixed_line(
                text, out_fixed, fix_state, line_start, line_limit, content_len, lead_idx,
                is_empty_line, line_is_in_multiline_str, leading_spaces, leading_tabs,
                target_indent_spaces, indent_step, indent_disabled, rules,
                json_indent_enabled, json_tab_indent, brace_line_is_code,
                brace_line_is_closer, brace_expected_indent, is_jsdoc_star_line,
                line_fix_mask(fix_masks, line_num)
            ) {
                was_modified = true;
            }
        }

        line_num++;
    }

    if fix_state.raw_start >= 0 {
        out_fixed.append(text[fix_state.raw_start..text.len]);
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
            let stylish_warnings, stylish_errors = format_stylish_diagnostics(out, file_name, diags);
            warnings += stylish_warnings;
            errors += stylish_errors;
        },
        Default => {
            // Diagnostics arrive in line order, so walk the file once and
            // avoid a full per-line offset table for large mostly-clean files.
            var scan_line: i32 = 1;
            var scan_pos: i64 = 0;
            var cached_line: i32 = 0;
            var cached_start: i64 = 0;
            var cached_end: i64 = 0;
            for d in diags {
                match d.severity {
                    Error => { errors++; },
                    _ => { warnings++; }
                }
                if d.line != cached_line {
                    while scan_line < d.line {
                        while scan_pos < file_bytes.len && file_bytes[scan_pos] != '\n' {
                            scan_pos++;
                        }
                        if scan_pos < file_bytes.len {
                            scan_pos++;
                        }
                        scan_line++;
                    }
                    cached_start = scan_pos;
                    cached_end = scan_pos;
                    while cached_end < file_bytes.len && file_bytes[cached_end] != '\n' && file_bytes[cached_end] != '\r' {
                        cached_end++;
                    }
                    cached_line = d.line;
                }
                let line_cnt = if cached_end > cached_start { file_bytes[cached_start..cached_end] } else { "" };

                format_diagnostic(out, file_name, d.line, d.col, d.end_col, d.rule, d.message, line_cnt, d.severity);
            }
        }
    }

    return warnings, errors;
}

// Single-file default formatting writes small chunks so a file with many
// diagnostics does not grow a multi-megabyte output vector.
fn format_default_diagnostics_streamed(file_name: const u8[:], file_bytes: const u8[:], diags: Diagnostic[>..]&) -> i32, i32 {
    var warnings: i32 = 0;
    var errors: i32 = 0;
    if diags.len == 0 {
        return warnings, errors;
    }

    var out: u8[>..] = [];
    var scan_line: i32 = 1;
    var scan_pos: i64 = 0;
    var cached_line: i32 = 0;
    var cached_start: i64 = 0;
    var cached_end: i64 = 0;
    for d in diags {
        match d.severity {
            Error => { errors++; },
            _ => { warnings++; }
        }
        if out.len >= 262144 {
            write_stdout(out);
            out.clear();
        }
        if d.line != cached_line {
            while scan_line < d.line {
                while scan_pos < file_bytes.len && file_bytes[scan_pos] != '\n' {
                    scan_pos++;
                }
                if scan_pos < file_bytes.len {
                    scan_pos++;
                }
                scan_line++;
            }
            cached_start = scan_pos;
            cached_end = scan_pos;
            while cached_end < file_bytes.len && file_bytes[cached_end] != '\n' && file_bytes[cached_end] != '\r' {
                cached_end++;
            }
            cached_line = d.line;
        }
        let line_cnt = if cached_end > cached_start { file_bytes[cached_start..cached_end] } else { "" };
        format_diagnostic(out, file_name, d.line, d.col, d.end_col, d.rule, d.message, line_cnt, d.severity);
    }
    if out.len > 0 {
        write_stdout(out);
    }
    return warnings, errors;
}

// A batch of files for one lint worker. Paths are packed as NUL-separated
// strings, and the compact resolved rules ride along in the same message.
struct LintJob {
    idx: i32, // -1 asks the worker to exit
    count: i32,
    paths: u8[],
    rules: FileRules[..16]
}

// One worker's completed batch. Output and read errors stay in file order so
// the main thread can replay the batches deterministically.
struct LintResult {
    idx: i32,
    processed: i32,
    warnings: i32,
    errors: i32,
    read_errors: i32,
    output: u8[],
    error_output: u8[],
    timings: RuleTimings
}

thread_fn lint_worker(fix: bool, fmt: FormatOption, summarize_agent: bool, collect_timings: bool) {
    var file_bytes: u8[>..] = [];
    var fixed_buf: u8[>..] = [];
    var diags: Diagnostic[>..] = [];

    loop {
        let job = qget<LintJob>();
        guard job.idx >= 0 else { break; }

        var out: u8[>..] = [];
        var error_output: u8[>..] = [];
        var batch_timings = zero_rule_timings();
        var processed: i32 = 0;
        var warnings: i32 = 0;
        var errors: i32 = 0;
        var read_errors: i32 = 0;
        var pos: i64 = 0;
        var k = 0;
        while k < job.count {
            let path_start = pos;
            while pos < job.paths.len && job.paths[pos] != 0 { pos++; }
            let path = job.paths[path_start..pos];
            if pos < job.paths.len { pos++; }
            let file_rules = job.rules[k];

            file_bytes.clear();
            if !read_file(path, file_bytes) {
                read_errors++;
                error_output.append("Error: cannot read file ");
                error_output.append(path);
                error_output.push('\n');
                k++;
                continue;
            }
            if is_binary(file_bytes) {
                k++;
                continue;
            }

            processed++;
            fixed_buf.clear();
            diags.clear();
            var modified = false;
            if collect_timings {
                var file_timings = zero_rule_timings();
                modified = process_buffer_timed(file_bytes, path, fix, file_rules, fixed_buf, diags, file_timings);
                add_rule_timings(batch_timings, file_timings);
            } else {
                modified = process_buffer(file_bytes, path, fix, file_rules, fixed_buf, diags);
            }

            if fix {
                if modified {
                    write_file(path, fixed_buf);
                }
            } else if summarize_agent {
                var agent_issues: AgentIssueGroup[>..] = [];
                let w, e = collect_agent_file_issues(path, diags, agent_issues);
                warnings += w;
                errors += e;
                serialize_agent_file_issues(out, path, diags, agent_issues);
            } else {
                let w, e = format_file_diagnostics(out, path, file_bytes, diags, fmt);
                warnings += w;
                errors += e;
            }
            k++;
        }

        qput(LintResult {
                idx: job.idx,
                processed: processed,
                warnings: warnings,
                errors: errors,
                read_errors: read_errors,
                output: copy(out),
                error_output: copy(error_output),
                timings: batch_timings
        });
    }
}

fn is_binary(buf: const u8[:]) -> bool {
    let check_len = min(buf.len, BINARY_CHECK_BYTES);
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
    while i + 4 <= path.len {
        let at_start = i == 0 || path[i - 1] == '/' || path[i - 1] == '\\';
        let at_end = i + 4 == path.len || path[i + 4] == '/' || path[i + 4] == '\\';
        if at_start && at_end && path[i..i + 4] == ".git" {
            return true;
        }
        i++;
    }
    return false;
}

struct PathBuf {
    bytes: u8[..512]
}

fn join_path(dir: const u8[:], name: const u8[:]) -> PathBuf {
    var path = PathBuf { bytes: [] };
    path.bytes.append(dir);
    if path.bytes.len > 0 && path.bytes[path.bytes.len - 1] != '/' && path.bytes[path.bytes.len - 1] != '\\' {
        path.bytes.push('/');
    }
    path.bytes.append(name);
    return path;
}

struct DirJob {
    idx: i32,
    path: u8[]
}

struct DirResult {
    idx: i32,
    data: u8[]
}

// One directory entry: kind byte (0 file, 1 directory), path, NUL.
thread_fn dir_worker() {
    loop {
        let job = qget<DirJob>();
        guard job.idx >= 0 else { break; }

        var dir_entries: u8[>..] = [];
        var data: u8[>..] = [];
        if list_dir(job.path, dir_entries) {
            var p = 0;
            while p < dir_entries.len {
                let start = p;
                while p < dir_entries.len && dir_entries[p] != '\n' && dir_entries[p] != '\r' {
                    p++;
                }
                if p > start {
                    let entry_name = dir_entries[start..p];
                    if entry_name != ".git" {
                        var full_path = join_path(job.path, entry_name);
                        if is_dir(full_path.bytes) {
                            data.push(1);
                        } else {
                            data.push(0);
                        }
                        data.append(full_path.bytes);
                        data.push(0);
                    }
                }
                while p < dir_entries.len && (dir_entries[p] == '\n' || dir_entries[p] == '\r') {
                    p++;
                }
            }
        }
        qput(DirResult { idx: job.idx, data: copy(data) });
    }
}

fn collect_dir_parallel(dir_path: const u8[:], out: PathBuf[>..]&) {
    let raw_workers = hardware_threads();
    let n_workers = if raw_workers < 1 { 1 } else { raw_workers as! i32 };
    var ids: i64[>..] = [];
    for i in n_workers {
        ids.push(thread_spawn(dir_worker));
    }

    var level: PathBuf[>..] = [];
    var initial_dir = PathBuf { bytes: [] };
    initial_dir.bytes.append(dir_path);
    level.push(initial_dir);

    while level.len > 0 {
        for i in level.len {
            qput(DirJob { idx: i as! i32, path: copy(level[i].bytes) });
        }

        var offsets: i64[>..] = [];
        offsets.resize(level.len, 0);
        var lengths: i64[>..] = [];
        lengths.resize(level.len, 0);
        var results: u8[>..] = [];
        for done in level.len {
            let r = qget<DirResult>();
            let idx = r.idx as! i64;
            offsets[idx] = results.len;
            lengths[idx] = r.data.len;
            results.append(r.data);
        }

        var next_level: PathBuf[>..] = [];
        for i in level.len {
            let data = results[offsets[i]..offsets[i] + lengths[i]];
            var p: i64 = 0;
            while p < data.len {
                let kind = data[p];
                p++;
                let start = p;
                while p < data.len && data[p] != 0 { p++; }
                let full_path = data[start..p];
                if p < data.len { p++; }
                var entry = PathBuf { bytes: [] };
                entry.bytes.append(full_path);
                if kind == 1 {
                    next_level.push(entry);
                } else {
                    out.push(entry);
                }
            }
        }

        level.clear();
        for entry in next_level {
            level.push(entry);
        }
    }

    for i in n_workers {
        qput(DirJob { idx: -1, path: [] });
    }
    for id in ids {
        thread_wait(id);
    }
}

fn collect_dir_sequential(dir_path: const u8[:], out: PathBuf[>..]&) {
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
                        var full_path = join_path(cur_dir, entry_name);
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

fn collect_dir(dir_path: const u8[:], out: PathBuf[>..]&) {
    if is_git_path(dir_path) {
        return;
    }
    if hardware_threads() > 1 {
        collect_dir_parallel(dir_path, out);
    } else {
        collect_dir_sequential(dir_path, out);
    }
}

// One fused scan pass: list directories, classify entries, read files and
// lint/fix them. Reading a directory fails, so only entries that fail to read
// need an is_dir check; every regular file is read exactly once.
struct ScanJob {
    kind: i32, // 0 list directory, 1 process entry chunk, -1 exit
    idx: i32,
    count: i32,
    paths: u8[],
    rules: FileRules[..32]
}

struct ScanResult {
    kind: i32,
    idx: i32,
    processed: i32,
    warnings: i32,
    errors: i32,
    read_errors: i32,
    output: u8[],
    error_output: u8[],
    dirs: u8[],
    timings: RuleTimings
}

struct ScanTotals {
    warnings: i32,
    errors: i32,
    processed: i32,
    timings: RuleTimings
}

thread_fn scan_worker(fix: bool, fmt: FormatOption, summarize_agent: bool, collect_timings: bool) {
    var file_bytes: u8[>..] = [];
    var fixed_buf: u8[>..] = [];
    var diags: Diagnostic[>..] = [];

    loop {
        let job = qget<ScanJob>();
        guard job.kind >= 0 else { break; }

        if job.kind == 0 {
            var entries: u8[>..] = [];
            list_dir(job.paths, entries);
            qput(ScanResult {
                    kind: 0,
                    idx: job.idx,
                    processed: 0,
                    warnings: 0,
                    errors: 0,
                    read_errors: 0,
                    output: copy(entries),
                    error_output: [],
                    dirs: [],
                    timings: zero_rule_timings()
            });
            continue;
        }

        var out: u8[>..] = [];
        var error_output: u8[>..] = [];
        var dirs_out: u8[>..] = [];
        var batch_timings = zero_rule_timings();
        var processed: i32 = 0;
        var warnings: i32 = 0;
        var errors: i32 = 0;
        var read_errors: i32 = 0;
        var pos: i64 = 0;
        var k = 0;
        while k < job.count {
            let path_start = pos;
            while pos < job.paths.len && job.paths[pos] != 0 { pos++; }
            let path = job.paths[path_start..pos];
            if pos < job.paths.len { pos++; }
            let file_rules = job.rules[k];

            file_bytes.clear();
            if !read_file(path, file_bytes) {
                if is_dir(path) {
                    dirs_out.append(path);
                    dirs_out.push(0);
                } else {
                    read_errors++;
                    error_output.append("Error: cannot read file ");
                    error_output.append(path);
                    error_output.push('\n');
                }
                k++;
                continue;
            }
            if is_binary(file_bytes) {
                k++;
                continue;
            }

            processed++;
            fixed_buf.clear();
            diags.clear();
            var modified = false;
            if collect_timings {
                var file_timings = zero_rule_timings();
                modified = process_buffer_timed(file_bytes, path, fix, file_rules, fixed_buf, diags, file_timings);
                add_rule_timings(batch_timings, file_timings);
            } else {
                modified = process_buffer(file_bytes, path, fix, file_rules, fixed_buf, diags);
            }

            if fix {
                if modified {
                    write_file(path, fixed_buf);
                }
            } else if summarize_agent {
                var agent_issues: AgentIssueGroup[>..] = [];
                let w, e = collect_agent_file_issues(path, diags, agent_issues);
                warnings += w;
                errors += e;
                serialize_agent_file_issues(out, path, diags, agent_issues);
            } else {
                let w, e = format_file_diagnostics(out, path, file_bytes, diags, fmt);
                warnings += w;
                errors += e;
            }
            k++;
        }

        qput(ScanResult {
                kind: 1,
                idx: job.idx,
                processed: processed,
                warnings: warnings,
                errors: errors,
                read_errors: read_errors,
                output: copy(out),
                error_output: copy(error_output),
                dirs: copy(dirs_out),
                timings: batch_timings
        });
    }
}

fn run_directory_scan(cfg: const Config&, dir_path: const u8[:], agent_groups: AgentIssueGroup[>..]&, agent_records: u8[>..]&) -> ScanTotals {
    var totals = ScanTotals { warnings: 0, errors: 0, processed: 0, timings: zero_rule_timings() };
    if is_git_path(dir_path) {
        return totals;
    }

    let summarize_agent = match cfg.format {
        Agent => !cfg.fix,
        _ => false
    };
    let raw_workers = hardware_threads();
    let n_workers = if raw_workers < 1 { 1 } else { raw_workers as! i32 };
    var ids: i64[>..] = [];
    for i in n_workers {
        ids.push(thread_spawn(scan_worker, cfg.fix, cfg.format, summarize_agent, cfg.cmd == SubCommand.Timings));
    }

    var level: PathBuf[>..] = [];
    var initial_dir = PathBuf { bytes: [] };
    initial_dir.bytes.append(dir_path);
    level.push(initial_dir);

    while level.len > 0 {
        for i in level.len {
            qput(ScanJob { kind: 0, idx: i as! i32, count: 0, paths: copy(level[i].bytes), rules: [] });
        }
        var list_offsets: i64[>..] = [];
        list_offsets.resize(level.len, 0);
        var list_lengths: i64[>..] = [];
        list_lengths.resize(level.len, 0);
        var list_data: u8[>..] = [];
        for done in level.len {
            let r = qget<ScanResult>();
            let idx = r.idx as! i64;
            list_offsets[idx] = list_data.len;
            list_lengths[idx] = r.output.len;
            list_data.append(r.output);
        }

        var chunk_count: i32 = 0;
        var paths_blob: u8[>..] = [];
        var rules_list: FileRules[..32] = [];
        var chunk_entries: i32 = 0;
        var i: i64 = 0;
        while i < level.len {
            let cur_dir = level[i].bytes;
            let entries = list_data[list_offsets[i]..list_offsets[i] + list_lengths[i]];
            var p: i64 = 0;
            while p < entries.len {
                let start = p;
                while p < entries.len && entries[p] != '\n' && entries[p] != '\r' { p++; }
                if p > start {
                    let entry_name = entries[start..p];
                    let full_path = join_path(cur_dir, entry_name);
                    paths_blob.append(full_path.bytes);
                    paths_blob.push(0);
                    rules_list.push(resolve_file_rules(cfg.rules_cfg, full_path.bytes));
                    chunk_entries++;
                    if chunk_entries >= SCAN_CHUNK_ENTRIES {
                        qput(ScanJob {
                                kind: 1,
                                idx: chunk_count,
                                count: chunk_entries,
                                paths: copy(paths_blob),
                                rules: rules_list
                        });
                        chunk_count++;
                        paths_blob.clear();
                        rules_list.clear();
                        chunk_entries = 0;
                    }
                }
                while p < entries.len && (entries[p] == '\n' || entries[p] == '\r') { p++; }
            }
            i++;
        }
        if chunk_entries > 0 {
            qput(ScanJob {
                    kind: 1,
                    idx: chunk_count,
                    count: chunk_entries,
                    paths: copy(paths_blob),
                    rules: rules_list
            });
            chunk_count++;
        }

        let n_chunks = chunk_count as! i64;
        var order: i64[>..] = [];
        order.resize(n_chunks, 0);
        var lengths: i64[>..] = [];
        lengths.resize(n_chunks, 0);
        var error_order: i64[>..] = [];
        error_order.resize(n_chunks, 0);
        var error_lengths: i64[>..] = [];
        error_lengths.resize(n_chunks, 0);
        var dir_order: i64[>..] = [];
        dir_order.resize(n_chunks, 0);
        var dir_lengths: i64[>..] = [];
        dir_lengths.resize(n_chunks, 0);
        var processed_by_chunk: i32[>..] = [];
        processed_by_chunk.resize(n_chunks, 0);
        var warnings_by_chunk: i32[>..] = [];
        warnings_by_chunk.resize(n_chunks, 0);
        var errors_by_chunk: i32[>..] = [];
        errors_by_chunk.resize(n_chunks, 0);
        var read_errors_by_chunk: i32[>..] = [];
        read_errors_by_chunk.resize(n_chunks, 0);
        var outputs: u8[>..] = [];
        var error_outputs: u8[>..] = [];
        var dirs_data: u8[>..] = [];
        for done in n_chunks {
            let r = qget<ScanResult>();
            let idx = r.idx as! i64;
            order[idx] = outputs.len;
            lengths[idx] = r.output.len;
            outputs.append(r.output);
            error_order[idx] = error_outputs.len;
            error_lengths[idx] = r.error_output.len;
            error_outputs.append(r.error_output);
            dir_order[idx] = dirs_data.len;
            dir_lengths[idx] = r.dirs.len;
            dirs_data.append(r.dirs);
            processed_by_chunk[idx] = r.processed;
            warnings_by_chunk[idx] = r.warnings;
            errors_by_chunk[idx] = r.errors;
            read_errors_by_chunk[idx] = r.read_errors;
            if cfg.cmd == SubCommand.Timings {
                add_rule_timings(totals.timings, r.timings);
            }
        }

        var next_level: PathBuf[>..] = [];
        for idx in n_chunks {
            let err_len = error_lengths[idx];
            if err_len > 0 {
                let err_off = error_order[idx];
                write_stderr(error_outputs[err_off..err_off + err_len]);
            }
            totals.processed += processed_by_chunk[idx];
            totals.warnings += warnings_by_chunk[idx];
            totals.errors += errors_by_chunk[idx] + read_errors_by_chunk[idx];
            if !cfg.fix {
                let out_len = lengths[idx];
                if out_len > 0 {
                    let off = order[idx];
                    if summarize_agent {
                        let records = outputs[off..off + out_len];
                        merge_serialized_agent_issues(agent_groups, records);
                        agent_records.append(records);
                    } else {
                        write_stdout(outputs[off..off + out_len]);
                    }
                }
            }
            let dlen = dir_lengths[idx];
            if dlen > 0 {
                let doff = dir_order[idx];
                let data = dirs_data[doff..doff + dlen];
                var dp: i64 = 0;
                while dp < data.len {
                    let start = dp;
                    while dp < data.len && data[dp] != 0 { dp++; }
                    let child = data[start..dp];
                    if dp < data.len { dp++; }
                    if !is_git_path(child) {
                        var entry = PathBuf { bytes: [] };
                        entry.bytes.append(child);
                        next_level.push(entry);
                    }
                }
            }
        }

        level.clear();
        for entry in next_level {
            level.push(entry);
        }
    }

    for i in n_workers {
        qput(ScanJob { kind: -1, idx: 0, count: 0, paths: [], rules: [] });
    }
    for id in ids {
        thread_wait(id);
    }
    return totals;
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
    var existing: u8[>..] = [];
    if read_file(CONFIG_PATH, existing) {
        write_stdout("Configuration file .config/spacelint.json already exists.\n");
        return;
    }

    if !make_dir(CONFIG_DIR) {
        write_stderr("Error: Failed to create .config directory\n");
        exit(1);
    }

    let embedded_schema: const u8[:] = embed_file("configuration_schema.json");
    if !write_file(SCHEMA_PATH, embedded_schema) {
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

    if write_file(CONFIG_PATH, content) {
        write_stdout("Created .config/spacelint.json\n");
    } else {
        write_stderr("Error: Failed to create .config/spacelint.json\n");
        exit(1);
    }
}

fn print_format_summary(cfg: const Config&, warnings: i32, errors: i32, files_count: i32, start_time: i64) {
    match cfg.format {
        Agent => {},
        Stylish => {
            print_stylish_summary(warnings, errors);
        },
        Default => {
            let end_time = clock_ns();
            let elapsed_ms = (end_time - start_time) / 1000000;
            let max_warn_exceeded = cfg.max_warnings >= 0 && warnings > cfg.max_warnings;
            print_summary(warnings, errors, files_count, elapsed_ms, max_warn_exceeded);
        }
    }
}

fn run_interactive_file(
    file_name: const u8[:],
    file_bytes: const u8[:],
    file_rules: const FileRules&,
    diags: Diagnostic[>..]&,
    line_starts: const i32[>..]&
) -> bool, i32, i32 {
    var warnings: i32 = 0;
    var errors: i32 = 0;
    var quit_interactive = false;
    if diags.len == 0 {
        return quit_interactive, warnings, errors;
    }

    var fix_masks: u8[>..] = [];
    var m = 0;
    while m < line_starts.len {
        fix_masks.push(0);
        m++;
    }

    var accepted_any = false;
    var accept_remaining = false;
    for d in diags {
        match d.severity {
            Error => { errors++; },
            _ => { warnings++; }
        }
        if !accept_remaining {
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
            if !read_line(ans_buf) {
                break;
            }

            var choice: u8 = 0;
            for b in ans_buf {
                if b != ' ' && b != '\t' && b != '\r' && b != '\n' {
                    choice = b;
                    break;
                }
            }

            if choice == 'a' || choice == 'A' {
                // Apply all remaining issues in this file, not the issues
                // already declined.
                accept_remaining = true;
            } else if choice == 'q' || choice == 'Q' {
                // Save the fixes accepted so far for this file, then stop
                // asking about more issues or files.
                quit_interactive = true;
                break;
            } else if !(choice == 'y' || choice == 'Y') {
                continue;
            }
        }
        let bit = diag_fix_bit(d.rule);
        let diag_idx = (d.line - 1) as! i64;
        if bit != 0 && diag_idx >= 0 && diag_idx < fix_masks.len {
            fix_masks[diag_idx] = fix_masks[diag_idx] | bit;
            accepted_any = true;
        }
    }

    if accepted_any {
        var fixed_buf: u8[>..] = [];
        var fix_diags: Diagnostic[>..] = [];
        var fix_timings = zero_rule_timings();
        var no_starts: i32[>..] = [];
        let changed = process_buffer_with_rules(
            file_bytes, file_name, true, false, file_rules,
            fixed_buf, fix_diags, fix_timings, false, fix_masks,
            false, no_starts
        );
        if changed {
            write_file(file_name, fixed_buf);
            var updated_msg: u8[>..] = [];
            format(updated_msg, "  ", c_green(), "✔ File updated.", c_reset(), "\n");
            write_stdout(updated_msg);
        }
    }
    return quit_interactive, warnings, errors;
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

    var timing_totals = zero_rule_timings();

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
            add_rule_timings(timing_totals, rule_timings);
        } else {
            process_buffer(input_bytes, "<stdin>", cfg.fix, stdin_rules, fixed_buf, diags);
        }

        if cfg.fix {
            write_stdout(fixed_buf);
        } else {
            var formatted: u8[>..] = [];
            let warnings, errors = format_file_diagnostics(formatted, "<stdin>", "", diags, cfg.format);
            total_warnings += warnings;
            total_errors += errors;
            write_stdout(formatted);
            print_format_summary(cfg, total_warnings, total_errors, 1, start_time);
            if cfg.cmd == SubCommand.Timings {
                print_timing_totals(timing_totals);
            }
        }

        let max_warn_fail = cfg.max_warnings >= 0 && total_warnings > cfg.max_warnings;
        let max_prob_fail = cfg.max_problems >= 0 && (total_warnings + total_errors) > cfg.max_problems;
        if total_errors > 0 || max_warn_fail || max_prob_fail {
            exit(1);
        }
        return;
    }

    var summarize_agent = false;
    var agent_issue_groups: AgentIssueGroup[>..] = [];
    var agent_issue_records: u8[>..] = [];

    let fused_dir = cfg.cmd != SubCommand.Files && !cfg.interactive &&
        cfg.files.len == 1 && is_dir(cfg.files[0]) && !is_git_path(cfg.files[0]) &&
        hardware_threads() > 1;
    if fused_dir {
        let all_base_rules_off = cfg.rules_cfg.overrides.len == 0 &&
            cfg.rules_cfg.trailing_spaces_sev == RuleSeverity.Off &&
            cfg.rules_cfg.carriage_return_sev == RuleSeverity.Off &&
            cfg.rules_cfg.mixed_spaces_tabs_sev == RuleSeverity.Off &&
            cfg.rules_cfg.indent_sev == RuleSeverity.Off;
        if all_base_rules_off {
            return;
        }
        summarize_agent = match cfg.format {
            Agent => !cfg.fix,
            _ => false
        };
        let totals = run_directory_scan(cfg, cfg.files[0], agent_issue_groups, agent_issue_records);
        total_warnings = totals.warnings;
        total_errors = totals.errors;
        files_processed = totals.processed;
        timing_totals = totals.timings;
    } else {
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
                    if listing.len >= LISTING_FLUSH_BYTES {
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

    // Use the worker pool for multi-file runs, including `timings`. A single
    // file runs inline to avoid thread spawn and queue overhead. Interactive
    // mode stays sequential because it prompts for each issue.
    let n_files = files_to_lint.len;
    let use_threads = !cfg.interactive && n_files > 1 && hardware_threads() > 1;
    summarize_agent = match cfg.format {
        Agent => n_files > 1 && !cfg.interactive && !cfg.fix,
        _ => false
    };

    if use_threads {
        let requested_workers = min(hardware_threads(), n_files);
        let n_workers = if requested_workers < 1 { 1 } else { requested_workers };
        let batch_size: i64 = 16;
        let n_batches = (n_files + batch_size - 1) / batch_size;

        // Pack files into batches so the queue handles a few hundred messages
        // instead of one per file. Each file still gets its own resolved rules.
        var file_index: i64 = 0;
        var batch_index: i64 = 0;
        while file_index < n_files {
            var paths_blob: u8[>..] = [];
            var rules_list: FileRules[..16] = [];
            var count: i32 = 0;
            var k: i64 = 0;
            while k < batch_size && file_index + k < n_files {
                let file_path = files_to_lint[file_index + k].bytes;
                paths_blob.append(file_path);
                paths_blob.push(0);
                rules_list.push(resolve_file_rules(cfg.rules_cfg, file_path));
                count++;
                k++;
            }
            qput(LintJob {
                    idx: batch_index as! i32,
                    count: count,
                    paths: copy(paths_blob),
                    rules: rules_list
            });
            file_index += k;
            batch_index++;
        }
        for i in n_workers {
            qput(LintJob { idx: -1, count: 0, paths: [], rules: [] });
        }

        var ids: i64[>..] = [];
        for i in n_workers {
            ids.push(thread_spawn(lint_worker, cfg.fix, cfg.format, summarize_agent, cfg.cmd == SubCommand.Timings));
        }

        // Results arrive in completion order; index them by batch position so
        // the replay below keeps stdout and stderr deterministic.
        var order: i64[>..] = [];
        order.resize(n_batches, -1);
        var lengths: i64[>..] = [];
        lengths.resize(n_batches, 0);
        var error_order: i64[>..] = [];
        error_order.resize(n_batches, 0);
        var error_lengths: i64[>..] = [];
        error_lengths.resize(n_batches, 0);
        var processed_by_batch: i32[>..] = [];
        processed_by_batch.resize(n_batches, 0);
        var warnings_by_batch: i32[>..] = [];
        warnings_by_batch.resize(n_batches, 0);
        var errors_by_batch: i32[>..] = [];
        errors_by_batch.resize(n_batches, 0);
        var read_errors_by_batch: i32[>..] = [];
        read_errors_by_batch.resize(n_batches, 0);

        var outputs: u8[>..] = [];
        var error_outputs: u8[>..] = [];
        for done in n_batches {
            let r = qget<LintResult>();
            let idx = r.idx as! i64;
            order[idx] = outputs.len;
            lengths[idx] = r.output.len;
            outputs.append(r.output);
            error_order[idx] = error_outputs.len;
            error_lengths[idx] = r.error_output.len;
            error_outputs.append(r.error_output);
            processed_by_batch[idx] = r.processed;
            warnings_by_batch[idx] = r.warnings;
            errors_by_batch[idx] = r.errors;
            read_errors_by_batch[idx] = r.read_errors;
            if cfg.cmd == SubCommand.Timings {
                add_rule_timings(timing_totals, r.timings);
            }
        }
        for id in ids {
            thread_wait(id);
        }

        for idx in n_batches {
            let err_len = error_lengths[idx];
            if err_len > 0 {
                let err_off = error_order[idx];
                write_stderr(error_outputs[err_off..err_off + err_len]);
            }
            total_errors += read_errors_by_batch[idx];
            files_processed += processed_by_batch[idx];

            if cfg.fix {
                // Workers already wrote modified files.
            } else {
                total_warnings += warnings_by_batch[idx];
                total_errors += errors_by_batch[idx];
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
        var line_starts: i32[>..] = [];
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
            } else if cfg.interactive {
                modified = process_buffer_interactive(file_bytes, file_name, file_rules, fixed_buf, diags, line_starts);
            } else {
                modified = process_buffer(file_bytes, file_name, cfg.fix, file_rules, fixed_buf, diags);
            }

            if cfg.cmd == SubCommand.Timings {
                add_rule_timings(timing_totals, rule_timings);
            }

            if cfg.fix {
                if modified {
                    write_file(file_name, fixed_buf);
                }
            } else if cfg.interactive {
                let quit_interactive, interactive_warnings, interactive_errors = run_interactive_file(
                    file_name, file_bytes, file_rules, diags, line_starts
                );
                total_warnings += interactive_warnings;
                total_errors += interactive_errors;
                if quit_interactive {
                    break;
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
                    } else if cfg.format == FormatOption.Default {
                        let warnings, errors = format_default_diagnostics_streamed(file_name, file_bytes, diags);
                        total_warnings += warnings;
                        total_errors += errors;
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

    }

    if summarize_agent {
        var agent_summary: u8[>..] = [];
        format_agent_issue_groups(agent_summary, agent_issue_groups);
        format_single_file_agent_details(agent_summary, agent_issue_groups, agent_issue_records);
        write_stdout(agent_summary);
    }

    if !cfg.fix {
        print_format_summary(cfg, total_warnings, total_errors, files_processed, start_time);
        if cfg.cmd == SubCommand.Timings {
            print_timing_totals(timing_totals);
        }
    }

    let max_warn_fail = cfg.max_warnings >= 0 && total_warnings > cfg.max_warnings;
    let max_prob_fail = cfg.max_problems >= 0 && (total_warnings + total_errors) > cfg.max_problems;

    if total_errors > 0 || max_warn_fail || max_prob_fail {
        exit(1);
    }
}
