// Diagnostic and summary formatting for spacelint with ANSI colors.
import std;
import src.rules;

// ANSI escape helpers and color toggling
var color_enabled: bool = true;

fn set_color_enabled(enabled: bool) {
    color_enabled = enabled;
}

fn c_reset() -> const u8[:] { if color_enabled { return "\x1b[0m"; } return ""; }
fn c_bold() -> const u8[:] { if color_enabled { return "\x1b[1m"; } return ""; }
fn c_dim() -> const u8[:] { if color_enabled { return "\x1b[2m"; } return ""; }
fn c_underline() -> const u8[:] { if color_enabled { return "\x1b[4m"; } return ""; }
fn c_yellow() -> const u8[:] { if color_enabled { return "\x1b[33m"; } return ""; }
fn c_gold() -> const u8[:] { if color_enabled { return "\x1b[38;2;255;180;84m"; } return ""; }
fn c_red() -> const u8[:] { if color_enabled { return "\x1b[31m"; } return ""; }
fn c_green() -> const u8[:] { if color_enabled { return "\x1b[32m"; } return ""; }
fn c_cyan() -> const u8[:] { if color_enabled { return "\x1b[36m"; } return ""; }
fn c_blue() -> const u8[:] { if color_enabled { return "\x1b[34m"; } return ""; }
fn c_magenta() -> const u8[:] { if color_enabled { return "\x1b[35m"; } return ""; }

inline fn append_spaces(out: u8[>..]&, count: i32) {
    if count <= 0 { return; }
    let spaces: const u8[:] = "                ";
    var left = count;
    while left >= 16 {
        out.append(spaces);
        left -= 16;
    }
    if left > 0 {
        out.append(spaces[0..left as! i64]);
    }
}

const DIGIT_PAIRS: const u8[:] = "00010203040506070809101112131415161718192021222324252627282930313233343536373839404142434445464748495051525354555657585960616263646566676869707172737475767778798081828384858687888990919293949596979899";

inline fn append_i32(out: u8[>..]&, value: i32) {
    if value == 0 {
        out.push('0');
        return;
    }
    if value > 0 && value < 10 {
        out.push('0' + (value as! u8));
        return;
    }
    var v = value;
    if v < 0 {
        v = -v;
    }
    var digits: u8[..12] = [];
    while v >= 100 {
        let rem = (v % 100) as! i64;
        v = v / 100;
        digits.push(DIGIT_PAIRS[rem * 2 + 1]);
        digits.push(DIGIT_PAIRS[rem * 2]);
    }
    if v >= 10 {
        let rem = (v * 2) as! i64;
        digits.push(DIGIT_PAIRS[rem + 1]);
        digits.push(DIGIT_PAIRS[rem]);
    } else if v > 0 {
        digits.push('0' + (v as! u8));
    }
    if value < 0 {
        digits.push('-');
    }
    var ordered: u8[..12] = [];
    var i = digits.len - 1;
    while i >= 0 {
        ordered.push(digits[i]);
        i--;
    }
    out.append(ordered);
}

fn print_rules() {
    var out: u8[>..] = [];
    format(out,
        "## Correctness (3)\n",
        "Code that is outright wrong or useless.\n",
        "| Rule name                    | Source     | Default | Enabled? | Fixable? |\n",
        "| ---------------------------- | ---------- | ------- | -------- | -------- |\n",
        "| no-carriage-return           | eslint     | ✅      | ✅       | 🛠️        |\n",
        "| no-mixed-spaces-and-tabs     | eslint     | ✅      | ✅       | 🛠️        |\n",
        "| no-trailing-spaces           | eslint     | ✅      | ✅       | 🛠️        |\n\n",
        "## Style (1)\n",
        "Code that should be written in a more idiomatic way.\n",
        "| Rule name                    | Source     | Default | Enabled? | Fixable? |\n",
        "| ---------------------------- | ---------- | ------- | -------- | -------- |\n",
        "| indent                       | eslint     | ✅      | ✅       | 🛠️        |\n\n",
        "Default: 4\n",
        "Total: 4\n"
    );
    write_stdout(out);
}

inline fn append_diagnostic_content(out: u8[>..]&, line_content: const u8[:], col: i32, end_col: i32) -> i32, i32 {
    var has_tab = false;
    var ti = 0;
    while ti < line_content.len {
        if line_content[ti] == '\t' {
            has_tab = true;
            break;
        }
        ti++;
    }

    var vis_col = col;
    var vis_end = end_col;
    if !has_tab {
        out.append(line_content);
        out.push('\n');
        return vis_col, vis_end;
    }

    var visual_col_at_char: i32[>..] = [];
    var cur_vis_col: i32 = 1;
    var ci = 0;
    while ci < line_content.len {
        visual_col_at_char.push(cur_vis_col);
        let ch = line_content[ci];
        if ch == '\t' {
            let tab_stop: i32 = 4;
            let spaces_to_add: i32 = tab_stop - ((cur_vis_col - 1) % tab_stop);
            var s = 0;
            while s < spaces_to_add {
                out.push(' ');
                s++;
            }
            cur_vis_col += spaces_to_add;
        } else {
            out.push(ch);
            cur_vis_col++;
        }
        ci++;
    }
    visual_col_at_char.push(cur_vis_col);
    out.push('\n');

    let col_idx = col - 1;
    if col_idx >= 0 && col_idx < visual_col_at_char.len {
        vis_col = visual_col_at_char[col_idx];
    } else {
        vis_col = col;
    }

    let end_idx = end_col - 1;
    if end_idx >= 0 && end_idx < visual_col_at_char.len {
        vis_end = visual_col_at_char[end_idx];
    } else {
        vis_end = if end_col > col { vis_col + (end_col - col) } else { vis_col + 1 };
    }
    return vis_col, vis_end;
}

inline fn append_underline(out: u8[>..]&, gutter_w: i32, vis_col: i32, vis_end: i32) {
    append_spaces(out, gutter_w + 1);
    out.append("· ");
    append_spaces(out, vis_col - 1);
    let underline_len = if vis_end > vis_col { vis_end - vis_col } else { 1 };
    let dashes: const u8[:] = "────────────────────────────────";
    var left = underline_len;
    while left > 0 {
        let take = if left > 16 { 16 } else { left };
        out.append(dashes[0..(take as! i64) * 3]);
        left -= take;
    }
}

inline fn format_diagnostic(out: u8[>..]&, file: const u8[:], line_num: i32, col: i32, end_col: i32, rule: const u8[:], msg: const u8[:], line_content: const u8[:], sev: RuleSeverity) {
    let num_len = get_num_digits(line_num);
    let gutter_w = if num_len > 3 { num_len } else { 3 };

    if !color_enabled {
        out.append("\n  ");
        match sev {
            Error => { out.append("✖ spacelint("); },
            _ => { out.append("⚠ spacelint("); }
        }
        out.append(rule);
        out.append("): ");
        out.append(msg);
        out.push('\n');

        append_spaces(out, gutter_w + 1);
        out.append("╭─[");
        out.append(file);
        out.push(':');
        append_i32(out, line_num);
        out.push(':');
        append_i32(out, col);
        out.append("]\n");

        append_spaces(out, gutter_w - num_len);
        append_i32(out, line_num);
        out.append(" │ ");
        let vis_col, vis_end = append_diagnostic_content(out, line_content, col, end_col);

        append_underline(out, gutter_w, vis_col, vis_end);
        out.push('\n');

        append_spaces(out, gutter_w + 1);
        out.append("╰────\n");
        return;
    }

    let reset = c_reset();
    let bold = c_bold();
    let dim = c_dim();
    let red = c_red();
    let gold = c_gold();
    let blue = c_blue();
    let magenta = c_magenta();

    // Header: "  ⚠ spacelint(rule): msg" or "  ✖ spacelint(rule): msg"
    out.append("\n  ");
    match sev {
        Error => {
            out.append(red);
            out.append(bold);
            out.append("✖ ");
        },
        _ => {
            out.append(gold);
            out.append(bold);
            out.append("⚠ ");
        }
    }
    out.append(reset);
    out.append(bold);
    out.append("spacelint(");
    out.append(reset);
    out.append(dim);
    out.append(rule);
    out.append(reset);
    out.append(bold);
    out.append("): ");
    out.append(reset);
    out.append(msg);
    out.push('\n');

    // Top border: e.g. "   ╭─[" aligning ╭ with │
    append_spaces(out, gutter_w + 1);
    out.append("╭─[");
    out.append(reset);
    out.append(bold);
    out.append(blue);
    out.append(file);
    out.append(reset);
    out.push(':');
    append_i32(out, line_num);
    out.push(':');
    append_i32(out, col);
    out.push(']');
    out.push('\n');

    // Content line: " 1 │ ..." with tabs expanded for visual alignment
    append_spaces(out, gutter_w - num_len);
    out.append(dim);
    append_i32(out, line_num);
    out.append(reset);
    out.append(" │ ");
    let vis_col, vis_end = append_diagnostic_content(out, line_content, col, end_col);

    // Underline marker: e.g. "   · " aligning · with │
    append_spaces(out, gutter_w + 1);
    out.append("· ");
    out.append(magenta);
    append_spaces(out, vis_col - 1);
    let underline_len = if vis_end > vis_col { vis_end - vis_col } else { 1 };
    let dashes: const u8[:] = "────────────────────────────────";
    var left = underline_len;
    while left > 0 {
        let take = if left > 16 { 16 } else { left };
        out.append(dashes[0..(take as! i64) * 3]);
        left -= take;
    }
    out.append(reset);
    out.push('\n');

    // Bottom border: e.g. "   ╰────\n" aligning ╰ with │
    append_spaces(out, gutter_w + 1);
    out.append("╰────");
    out.append(reset);
    out.push('\n');
}

fn format_diagnostic_agent(out: u8[>..]&, file: const u8[:], line_num: i32, col: i32, rule: const u8[:], msg: const u8[:], sev: RuleSeverity) {
    let sev_str = match sev {
        Error => "error",
        _ => "warning"
    };
    out.append(file);
    out.push(':');
    append_i32(out, line_num);
    out.push(':');
    append_i32(out, col);
    out.append(": ");
    out.append(sev_str);
    out.append(" spacelint(");
    out.append(rule);
    out.append("): ");
    out.append(msg);
    out.push('\n');
}

fn format_diagnostic_agent_ranges(out: u8[>..]&, file: const u8[:], lines: i32[>..]&, rule: const u8[:], msg: const u8[:], sev: RuleSeverity) {
    let sev_str = match sev {
        Error => "error",
        _ => "warning"
    };
    out.append(file);
    out.push(':');

    var range_start = lines[0];
    var range_end = range_start;
    var idx = 1;
    while idx < lines.len {
        let line = lines[idx];
        if line == range_end + 1 {
            range_end = line;
        } else {
            append_i32(out, range_start);
            if range_start != range_end {
                out.push('-');
                append_i32(out, range_end);
            }
            out.push(',');
            range_start = line;
            range_end = line;
        }
        idx++;
    }

    append_i32(out, range_start);
    if range_start != range_end {
        out.push('-');
        append_i32(out, range_end);
    }
    out.append(": ");
    out.append(sev_str);
    out.append(" spacelint(");
    out.append(rule);
    out.append("): ");
    out.append(msg);
    out.push('\n');
}

struct AgentIssueGroup {
    extension: u8[..64],
    directory: u8[..512],
    same_directory: bool,
    rule: u8[..64],
    message: u8[..256],
    severity: RuleSeverity,
    files: i32,
    diagnostics: i32
}

fn append_agent_file_extension(out: u8[>..]&, path: const u8[:]) {
    var basename_start = 0;
    var i = 0;
    while i < path.len {
        if path[i] == '/' || path[i] == '\\' {
            basename_start = i + 1;
        }
        i++;
    }

    var extension_start = path.len;
    i = basename_start;
    while i < path.len {
        if path[i] == '.' {
            extension_start = i;
        }
        i++;
    }

    if extension_start <= basename_start || extension_start == path.len {
        out.append("<no-extension>");
    } else {
        out.append(path[extension_start..]);
    }
}

fn append_agent_file_directory(out: u8[>..]&, path: const u8[:]) {
    var separator_idx = -1;
    var i = 0;
    while i < path.len {
        if path[i] == '/' || path[i] == '\\' {
            separator_idx = i;
        }
        i++;
    }
    if separator_idx < 0 {
        out.append("./");
    } else {
        out.append(path[0..separator_idx + 1]);
    }
}

fn same_diag_kind(a: const Diagnostic&, b: const Diagnostic&) -> bool {
    return a.rule == b.rule && a.message == b.message && a.severity == b.severity;
}

fn same_diag_issue(d: const Diagnostic&, issue: const AgentIssueGroup&) -> bool {
    return d.rule == issue.rule && d.message == issue.message && d.severity == issue.severity;
}

fn same_agent_issue(a: const AgentIssueGroup&, b: const AgentIssueGroup&) -> bool {
    return a.extension == b.extension && a.rule == b.rule && a.message == b.message && a.severity == b.severity;
}

fn collect_agent_file_issues(path: const u8[:], diags: Diagnostic[>..]&, out: AgentIssueGroup[>..]&) -> i32, i32 {
    out.clear();
    var warnings: i32 = 0;
    var errors: i32 = 0;
    var extension: u8[>..] = [];
    var directory: u8[>..] = [];
    append_agent_file_extension(extension, path);
    append_agent_file_directory(directory, path);

    for d in diags {
        match d.severity {
            Error => { errors++; },
            _ => { warnings++; }
        }
        var idx = 0;
        var found = false;
        while idx < out.len {
            if same_diag_issue(d, out[idx]) {
                out[idx].diagnostics++;
                found = true;
                break;
            }
            idx++;
        }
        if !found {
            var group = AgentIssueGroup {
                extension: [],
                directory: [],
                same_directory: true,
                rule: [],
                message: [],
                severity: d.severity,
                files: 1,
                diagnostics: 1
            };
            group.extension.append(extension);
            group.directory.append(directory);
            group.rule.append(d.rule);
            group.message.append(d.message);
            out.push(group);
        }
    }
    return warnings, errors;
}

fn merge_agent_file_issue(groups: AgentIssueGroup[>..]&, issue: const AgentIssueGroup&) {
    var idx = 0;
    var found = false;
    while idx < groups.len {
        if same_agent_issue(groups[idx], issue) {
            if groups[idx].directory != issue.directory {
                groups[idx].same_directory = false;
            }
            groups[idx].files++;
            groups[idx].diagnostics += issue.diagnostics;
            found = true;
            break;
        }
        idx++;
    }
    if !found {
        groups.push(issue);
    }
}

fn serialize_agent_file_issues(out: u8[>..]&, path: const u8[:], diags: Diagnostic[>..]&, file_issues: AgentIssueGroup[>..]&) {
    for issue in file_issues {
        var matching_diags: Diagnostic[>..] = [];
        for d in diags {
            if same_diag_issue(d, issue) {
                matching_diags.push(d);
            }
        }
        var details: u8[>..] = [];
        format_agent_diagnostics(details, path, matching_diags);

        out.append(issue.extension);
        out.push('\0');
        out.append(issue.directory);
        out.push('\0');
        out.append(issue.rule);
        out.push('\0');
        out.append(issue.message);
        out.push('\0');
        out.push(if issue.severity == RuleSeverity.Error { 'e' } else { 'w' });
        out.push('\0');
        format(out, issue.diagnostics);
        out.push('\0');
        format(out, details.len);
        out.push('\0');
        out.append(details);
    }
}

fn read_agent_summary_field(data: const u8[:], pos: i64) -> u8[:], i64 {
    var end = pos;
    while end < data.len && data[end] != '\0' { end++; }
    return data[pos..end], end + 1;
}

fn parse_agent_summary_count(value: const u8[:]) -> i32 {
    var result: i32 = 0;
    for c in value {
        result = result * 10 + (c - '0');
    }
    return result;
}

fn parse_agent_summary_record(data: const u8[:], start_pos: i64) -> AgentIssueGroup, i64, i64, i64 {
    var pos = start_pos;
    let extension, next_pos = read_agent_summary_field(data, pos);
    pos = next_pos;
    let directory, next_pos = read_agent_summary_field(data, pos);
    pos = next_pos;
    let rule, next_pos = read_agent_summary_field(data, pos);
    pos = next_pos;
    let message, next_pos = read_agent_summary_field(data, pos);
    pos = next_pos;
    let severity_value, next_pos = read_agent_summary_field(data, pos);
    pos = next_pos;
    let diagnostic_count, next_pos = read_agent_summary_field(data, pos);
    pos = next_pos;
    let detail_length, next_pos = read_agent_summary_field(data, pos);
    pos = next_pos;
    let details_start = pos;
    let details_len = parse_agent_summary_count(detail_length) as! i64;
    let record_end = details_start + details_len;

    var issue = AgentIssueGroup {
        extension: [],
        directory: [],
        same_directory: true,
        rule: [],
        message: [],
        severity: if severity_value[0] == 'e' { RuleSeverity.Error } else { RuleSeverity.Warn },
        files: 1,
        diagnostics: parse_agent_summary_count(diagnostic_count)
    };
    issue.extension.append(extension);
    issue.directory.append(directory);
    issue.rule.append(rule);
    issue.message.append(message);
    return issue, details_start, details_len, record_end;
}

fn merge_serialized_agent_issues(groups: AgentIssueGroup[>..]&, data: const u8[:]) {
    var pos = 0;
    while pos < data.len {
        let issue, details_start, details_len, record_end = parse_agent_summary_record(data, pos);
        merge_agent_file_issue(groups, issue);
        pos = record_end;
    }
}

fn format_single_file_agent_details(out: u8[>..]&, groups: AgentIssueGroup[>..]&, data: const u8[:]) {
    var pos = 0;
    while pos < data.len {
        let issue, details_start, details_len, record_end = parse_agent_summary_record(data, pos);
        var files = 0;
        for group in groups {
            if same_agent_issue(group, issue) {
                files = group.files;
                break;
            }
        }
        if files == 1 {
            out.append(data[details_start..details_start + details_len]);
        }
        pos = record_end;
    }
}

fn format_agent_issue_groups(out: u8[>..]&, groups: AgentIssueGroup[>..]&) {
    for group in groups {
        if group.files < 2 { continue; }
        let sev_str = match group.severity {
            Error => "error",
            _ => "warning"
        };
        let file_word = "files";
        let diagnostic_word = if group.diagnostics == 1 { "diagnostic" } else { "diagnostics" };
        if group.same_directory {
            out.append(group.directory);
            out.push('*');
            if group.extension != "<no-extension>" {
                out.append(group.extension);
            } else {
                format(out, " (no extension)");
            }
        } else {
            out.push('*');
            if group.extension == "<no-extension>" {
                format(out, " (no extension)");
            } else {
                out.append(group.extension);
            }
        }
        format(out, ": ", group.files, " affected ", file_word, ", ", group.diagnostics, " ", diagnostic_word, ": ", sev_str, " spacelint(", group.rule, "): ", group.message, "\n");
    }
}

fn format_agent_diagnostics(out: u8[>..]&, file: const u8[:], diags: Diagnostic[>..]&) -> i32, i32 {
    var warnings: i32 = 0;
    var errors: i32 = 0;
    var grouped: bool[>..] = [];
    for d in diags {
        grouped.push(false);
        match d.severity {
            Error => { errors++; },
            _ => { warnings++; }
        }
    }

    var idx = 0;
    while idx < diags.len {
        if grouped[idx] {
            idx++;
            continue;
        }

        let first = diags[idx];
        var last_line = first.line;
        var group_lines: i32[>..] = [];
        group_lines.push(first.line);
        grouped[idx] = true;
        var scan_idx = idx + 1;
        while scan_idx < diags.len {
            let candidate = diags[scan_idx];
            if same_diag_kind(candidate, first) {
                if candidate.line > last_line {
                    group_lines.push(candidate.line);
                    grouped[scan_idx] = true;
                    last_line = candidate.line;
                } else if candidate.line == last_line {
                    grouped[scan_idx] = true;
                }
            }
            scan_idx++;
        }

        if group_lines.len > 1 {
            format_diagnostic_agent_ranges(out, file, group_lines, first.rule, first.message, first.severity);
        } else {
            format_diagnostic_agent(out, file, first.line, first.col, first.rule, first.message, first.severity);
        }
        idx++;
    }
    return warnings, errors;
}

inline fn get_num_digits(n: i32) -> i32 {
    if n <= 0 { return 1; }
    if n < 10 { return 1; }
    if n < 100 { return 2; }
    if n < 1000 { return 3; }
    if n < 10000 { return 4; }
    if n < 100000 { return 5; }
    if n < 1000000 { return 6; }
    if n < 10000000 { return 7; }
    if n < 100000000 { return 8; }
    if n < 1000000000 { return 9; }
    return 10;
}

// Format stylish header for a file: \n\x1b[4m<file>\x1b[0m\n
fn format_stylish_file_header(out: u8[>..]&, file: const u8[:]) {
    out.push('\n');
    out.append(c_underline());
    out.append(file);
    out.append(c_reset());
    out.push('\n');
}

// Format a single stylish item with line_col_w and msg_w for column alignment
fn format_stylish_diagnostic(out: u8[>..]&, line_num: i32, col: i32, max_line_col_len: i32, rule: const u8[:], msg: const u8[:], max_msg_len: i32, sev: RuleSeverity) {
    let cur_line_col_len = get_num_digits(line_num) + 1 + get_num_digits(col);
    let pad_before = max_line_col_len - cur_line_col_len;

    append_spaces(out, 2 + pad_before);

    if !color_enabled {
        append_i32(out, line_num);
        out.push(':');
        append_i32(out, col);
        out.append("  ");
        match sev {
            Error => { out.append("error    "); },
            _ => { out.append("warning  "); }
        }
        out.append(msg);
        append_spaces(out, max_msg_len - (msg.len as! i32));
        out.append("  spacelint(");
        out.append(rule);
        out.append(")\n");
        return;
    }

    let reset = c_reset();
    let dim = c_dim();
    out.append(dim);
    append_i32(out, line_num);
    out.push(':');
    append_i32(out, col);
    out.append(reset);
    out.append("  ");
    match sev {
        Error => {
            out.append(c_red());
            out.append("error  ");
        },
        _ => {
            out.append(c_gold());
            out.append("warning");
        }
    }
    out.append(reset);
    out.append("  ");
    out.append(msg);

    append_spaces(out, max_msg_len - (msg.len as! i32));

    out.append("  ");
    out.append(dim);
    out.append("spacelint(");
    out.append(rule);
    out.push(')');
    out.append(reset);
    out.push('\n');
}

fn format_stylish_diagnostics(out: u8[>..]&, file: const u8[:], diags: Diagnostic[>..]&) -> i32, i32 {
    var warnings: i32 = 0;
    var errors: i32 = 0;
    if diags.len == 0 {
        return warnings, errors;
    }
    var max_line: i32 = 0;
    var max_col: i32 = 0;
    var max_msg_len: i32 = 0;
    for d in diags {
        match d.severity {
            Error => { errors++; },
            _ => { warnings++; }
        }
        if d.line > max_line { max_line = d.line; }
        if d.col > max_col { max_col = d.col; }
        let msg_len = d.message.len as! i32;
        if msg_len > max_msg_len { max_msg_len = msg_len; }
    }
    let max_line_col_len = get_num_digits(max_line) + 1 + get_num_digits(max_col);
    format_stylish_file_header(out, file);
    for d in diags {
        format_stylish_diagnostic(out, d.line, d.col, max_line_col_len, d.rule, d.message, max_msg_len, d.severity);
    }
    return warnings, errors;
}

fn print_stylish_summary(warnings: i32, errors: i32) {
    let total = warnings + errors;
    if total == 0 {
        return;
    }
    var out: u8[>..] = [];
    let summary_color = if errors > 0 { c_red() } else { c_gold() };
    format(out, "\n", summary_color, "✖ ", total, if total == 1 { " problem" } else { " problems" },
        " (", errors, if errors == 1 { " error" } else { " errors" }, ", ",
        warnings, if warnings == 1 { " warning" } else { " warnings" }, ")\n", c_reset());
    write_stdout(out);
}

fn print_summary(warnings: i32, errors: i32, files_count: i32, elapsed_ms: i64, max_warnings_exceeded: bool) {
    var out: u8[>..] = [];

    if errors > 0 {
        format(out, "\n", c_bold(), c_red(), "Found ", errors, if errors == 1 { " error" } else { " errors" }, c_reset());
        if warnings > 0 {
            format(out, c_bold(), c_gold(), " and ", warnings, if warnings == 1 { " warning" } else { " warnings" }, c_reset());
        }
    } else if warnings > 0 {
        format(out, "\n", c_bold(), c_gold(), "Found ", warnings, if warnings == 1 { " warning" } else { " warnings" }, c_reset());
    } else {
        format(out, "\n", c_bold(), c_green(), "Finished", c_reset());
    }

    format(out, " on ", c_bold(), files_count, if files_count == 1 { " file" } else { " files" }, c_reset());

    if elapsed_ms >= 1000 {
        let sec = (elapsed_ms as! f64) / 1000.0;
        format(out, c_dim(), " (", sec, "s)", c_reset(), "\n");
    } else {
        format(out, c_dim(), " (", elapsed_ms, "ms)", c_reset(), "\n");
    }

    if max_warnings_exceeded {
        format(out, "Exceeded maximum number of warnings. Found ", warnings, ".\n");
    }

    write_stdout(out);
}

struct RuleTimingInfo {
    name: const u8[:],
    duration_ns: i64,
    calls: i32
}

fn format_timing_row(out: u8[>..]&, t: const RuleTimingInfo&, total_millis: f64) {
    let millis = (t.duration_ns as! f64) / 1000000.0;
    let relative = if total_millis > 0.0 { (millis / total_millis) * 100.0 } else { 0.0 };

    // Name column: width 33, left aligned
    format(out, t.name);
    append_spaces(out, 33 - (t.name.len as! i32));
    format(out, "  ");

    // Time (ms) column: width 10, right aligned with 3 decimals
    let millis_int = millis as! i64;
    let millis_frac = ((millis - millis_int) * 1000.0) as! i64;
    var frac_str: u8[>..] = [];
    if millis_frac < 10 {
        format(frac_str, "00", millis_frac);
    } else if millis_frac < 100 {
        format(frac_str, "0", millis_frac);
    } else {
        format(frac_str, millis_frac);
    }

    var time_str: u8[>..] = [];
    format(time_str, millis_int, ".", frac_str);
    append_spaces(out, 10 - (time_str.len as! i32));
    format(out, time_str, "  ");

    // Relative column: width 7, right aligned with 1 decimal + '%'
    let rel_int = relative as! i64;
    let rel_frac = ((relative - rel_int) * 10.0) as! i64;
    var rel_str: u8[>..] = [];
    format(rel_str, rel_int, ".", rel_frac, "%");
    append_spaces(out, 8 - (rel_str.len as! i32));
    format(out, rel_str, "  ");

    // Calls column: width 5, right aligned
    append_spaces(out, 5 - get_num_digits(t.calls));
    format(out, t.calls, "  native\n");
}

// Rules and the shared scanner share one time base, so Relative still shows
// each share of the whole measured time. The scanner gets its own section
// because it is not a rule.
fn print_rule_timings(timings: RuleTimingInfo[>..]&, shared: const RuleTimingInfo&) {
    var total_ns: i64 = shared.duration_ns;
    for t in timings {
        total_ns += t.duration_ns;
    }
    let total_millis = (total_ns as! f64) / 1000000.0;

    var out: u8[>..] = [];
    format(out,
        "\nRule timings:\n",
        "Rule                                Time (ms)  Relative  Calls  Source\n",
        "---------------------------------  ----------  --------  -----  ------\n"
    );
    for t in timings {
        format_timing_row(out, t, total_millis);
    }

    format(out,
        "\nShared scan:\n",
        "Task                                Time (ms)  Relative  Calls  Source\n",
        "---------------------------------  ----------  --------  -----  ------\n"
    );
    format_timing_row(out, shared, total_millis);

    write_stdout(out);
}
