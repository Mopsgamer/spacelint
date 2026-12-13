// Core whitespace checking and fixing rules for spacelint.
import std;
import os;
import src.lang;
import src.glob;

enum RuleSeverity {
    Off,
    Warn,
    Error
}

enum IndentRuleKind {
    Tabs,
    Spaces { n: i32 },
    Auto,
    Off
}

struct IndentExtOverride {
    ext: const u8[:],
    kind: IndentRuleKind
}

struct RuleOverride {
    has_trailing_spaces: bool,
    trailing_spaces_sev: RuleSeverity,
    has_carriage_return: bool,
    carriage_return_sev: RuleSeverity,
    has_mixed_spaces_tabs: bool,
    mixed_spaces_tabs_sev: RuleSeverity,
    has_indent: bool,
    indent_sev: RuleSeverity,
    has_indent_kind: bool,
    indent_kind: IndentRuleKind,
    has_indent_blocks: bool,
    indent_blocks: bool,
    globs: ParsedGlob[..16]
}

struct RulesConfig {
    trailing_spaces_sev: RuleSeverity,
    carriage_return_sev: RuleSeverity,
    mixed_spaces_tabs_sev: RuleSeverity,
    indent_sev: RuleSeverity,
    indent_global: IndentRuleKind,
    indent_blocks: bool,
    indent_exts: IndentExtOverride[..64],
    overrides: RuleOverride[..32]
}

// Resolved rules for one file. Unlike RulesConfig this is flat, so it can be
// sent to a worker without copying (or flattening) the whole configuration.
struct FileRules {
    trailing_spaces_sev: RuleSeverity,
    carriage_return_sev: RuleSeverity,
    mixed_spaces_tabs_sev: RuleSeverity,
    indent_sev: RuleSeverity,
    indent_kind: IndentRuleKind,
    indent_blocks: bool
}

struct Diagnostic {
    line: i32,
    col: i32,
    end_col: i32,
    rule: const u8[:],
    message: const u8[:],
    severity: RuleSeverity
}

// Real per-rule timings for one file, filled only when the `timings`
// subcommand asks for them. The line scanner itself is shared by every rule,
// so its cost is reported separately instead of being divided evenly (which
// is what the old implementation pretended to measure).
struct RuleTimings {
    trailing_ns: i64,
    carriage_ns: i64,
    mixed_ns: i64,
    indent_ns: i64,
    scanner_ns: i64,
    trailing_calls: i64,
    carriage_calls: i64,
    mixed_calls: i64,
    indent_calls: i64,
    scanner_calls: i64
}

fn zero_rule_timings() -> RuleTimings {
    return RuleTimings {
        trailing_ns: 0,
        carriage_ns: 0,
        mixed_ns: 0,
        indent_ns: 0,
        scanner_ns: 0,
        trailing_calls: 0,
        carriage_calls: 0,
        mixed_calls: 0,
        indent_calls: 0,
        scanner_calls: 0
    };
}

fn default_rules_config() -> RulesConfig {
    return RulesConfig {
        trailing_spaces_sev: RuleSeverity.Warn,
        carriage_return_sev: RuleSeverity.Warn,
        mixed_spaces_tabs_sev: RuleSeverity.Warn,
        indent_sev: RuleSeverity.Warn,
        indent_global: IndentRuleKind.Tabs,
        indent_blocks: true,
        indent_exts: [],
        overrides: []
    };
}

fn default_rule_override() -> RuleOverride {
    return RuleOverride {
        has_trailing_spaces: false,
        trailing_spaces_sev: RuleSeverity.Warn,
        has_carriage_return: false,
        carriage_return_sev: RuleSeverity.Warn,
        has_mixed_spaces_tabs: false,
        mixed_spaces_tabs_sev: RuleSeverity.Warn,
        has_indent: false,
        indent_sev: RuleSeverity.Warn,
        has_indent_kind: false,
        indent_kind: IndentRuleKind.Tabs,
        has_indent_blocks: false,
        indent_blocks: true,
        globs: []
    };
}

// Normalizes rule name by stripping prefix like "eslint/", "oxc/", "typescript/", etc.
fn normalize_rule_name(name: const u8[:]) -> const u8[:] {
    var slash_idx = -1;
    var i = 0;
    while i < name.len {
        if name[i] == '/' {
            slash_idx = i;
            break;
        }
        i++;
    }
    if slash_idx >= 0 && slash_idx + 1 < name.len {
        return name[slash_idx + 1..];
    }
    return name;
}

fn set_category_severity(rc: RulesConfig&, cat: const u8[:], sev: RuleSeverity) -> bool {
    if cat == "all" {
        rc.trailing_spaces_sev = sev;
        rc.carriage_return_sev = sev;
        rc.mixed_spaces_tabs_sev = sev;
        rc.indent_sev = sev;
        return true;
    } else if cat == "correctness" {
        rc.trailing_spaces_sev = sev;
        rc.carriage_return_sev = sev;
        rc.mixed_spaces_tabs_sev = sev;
        return true;
    } else if cat == "style" {
        rc.indent_sev = sev;
        return true;
    }
    return false;
}

fn set_rule_severity(rc: RulesConfig&, raw_name: const u8[:], sev: RuleSeverity) -> bool {
    let name = normalize_rule_name(raw_name);
    if name == "no-trailing-spaces" {
        rc.trailing_spaces_sev = sev;
        return true;
    } else if name == "no-carriage-return" {
        rc.carriage_return_sev = sev;
        return true;
    } else if name == "no-mixed-spaces-and-tabs" {
        rc.mixed_spaces_tabs_sev = sev;
        return true;
    } else if name == "indent" {
        rc.indent_sev = sev;
        return true;
    }
    // Check if category
    if set_category_severity(rc, name, sev) {
        return true;
    }
    // Other rules (e.g. plugin rules like no-console, eqeqeq, no-unused-vars, etc.)
    // are accepted gracefully to support compatibility with linter rule flags.
    return true;
}

// Returns the trailing whitespace length (including carriage return).
fn get_trailing_ws_len(line: const u8[:]) -> i32 {
    if line.len == 0 { return 0; }
    var trailing_count = 0;
    var i = line.len - 1;
    while i >= 0 && (line[i] == ' ' || line[i] == '\t' || line[i] == '\r') {
        trailing_count++;
        i--;
    }
    return trailing_count as! i32;
}


// Resolves the effective severities and indentation kind for one file without
// copying the whole RulesConfig, which holds config-only slices.
fn resolve_file_rules(base_cfg: const RulesConfig&, file_path: const u8[:]) -> FileRules {
    var trailing_spaces_sev = base_cfg.trailing_spaces_sev;
    var carriage_return_sev = base_cfg.carriage_return_sev;
    var mixed_spaces_tabs_sev = base_cfg.mixed_spaces_tabs_sev;
    var indent_sev = base_cfg.indent_sev;
    var indent_global = base_cfg.indent_global;
    var indent_blocks = base_cfg.indent_blocks;

    if base_cfg.overrides.len > 0 {
        var norm_f: u8[>..] = [];
        normalize_path_for_match(file_path, norm_f);

        for ov in base_cfg.overrides {
            var is_match = false;
            for g in ov.globs {
                if match_parsed_glob(g, norm_f) {
                    is_match = true;
                    break;
                }
            }

            if is_match {
                if ov.has_trailing_spaces {
                    trailing_spaces_sev = ov.trailing_spaces_sev;
                }
                if ov.has_carriage_return {
                    carriage_return_sev = ov.carriage_return_sev;
                }
                if ov.has_mixed_spaces_tabs {
                    mixed_spaces_tabs_sev = ov.mixed_spaces_tabs_sev;
                }
                if ov.has_indent {
                    indent_sev = ov.indent_sev;
                }
                if ov.has_indent_kind {
                    indent_global = ov.indent_kind;
                }
                if ov.has_indent_blocks {
                    indent_blocks = ov.indent_blocks;
                }
            }
        }
    }

    // An extension-specific indent setting wins over the global default.
    let file_ext = get_extension(file_path);
    var indent_kind = indent_global;
    for rule in base_cfg.indent_exts {
        if file_ext == rule.ext {
            indent_kind = rule.kind;
            break;
        }
    }

    return FileRules {
        trailing_spaces_sev: trailing_spaces_sev,
        carriage_return_sev: carriage_return_sev,
        mixed_spaces_tabs_sev: mixed_spaces_tabs_sev,
        indent_sev: indent_sev,
        indent_kind: indent_kind,
        indent_blocks: indent_blocks
    };
}

// Autodetects if spaces or tabs predominate for indentation across the text.
// Returns true for spaces, false for tabs. Also computes estimated space step (default 4 or 2).
fn autodetect_spaces(text: const u8[:]) -> bool, i32 {
    var space_indent_count = 0;
    var tab_indent_count = 0;
    var spaces_2 = 0;
    var spaces_4 = 0;
    var i = 0;
    var at_bol = true;

    while i < text.len {
        let c = text[i];
        if c == '\n' {
            at_bol = true;
            i++;
            continue;
        }
        if !at_bol { i++; continue; }
        if c == ' ' {
            space_indent_count++;
            var sp_count = 0;
            while i < text.len && text[i] == ' ' {
                sp_count++;
                i++;
            }
            if sp_count == 2 || sp_count == 6 {
                spaces_2++;
            } else if sp_count == 4 || sp_count == 8 {
                spaces_4++;
            }
            at_bol = false;
            continue;
        } else if c == '\t' {
            tab_indent_count++;
            at_bol = false;
        } else if c != '\r' {
            at_bol = false;
        }
        i++;
    }

    let is_spaces = space_indent_count > tab_indent_count;
    let step: i32 = if spaces_2 > spaces_4 { 2 } else { 4 };
    return is_spaces, step;
}
