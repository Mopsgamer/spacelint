#!/usr/bin/env python3
import subprocess
import os
import sys
import tempfile
import shutil
import re
import json
import atexit

ROOT_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SPACELINT_BIN = os.path.join(ROOT_DIR, "spacelint")
FIXTURES_DIR = os.path.join(ROOT_DIR, "tests", "fixtures")
PTY_AVAILABLE = os.name != "nt"
NEUTRAL_CWD = tempfile.mkdtemp(prefix="spacelint-test-cwd-")
atexit.register(shutil.rmtree, NEUTRAL_CWD, ignore_errors=True)

def run_cmd(cmd, input_data=None, env=None, cwd=None):
    proc = subprocess.run(
        cmd,
        cwd=cwd or NEUTRAL_CWD,
        input=input_data.encode("utf-8") if input_data else None,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        env=env,
        text=False
    )
    return proc.returncode, proc.stdout.decode("utf-8", errors="replace"), proc.stderr.decode("utf-8", errors="replace")

def run_cmd_pty(cmd, env=None):
    import pty
    master, slave = pty.openpty()
    proc = subprocess.Popen(
        cmd,
        cwd=ROOT_DIR,
        stdout=slave,
        stderr=slave,
        env=env
    )
    os.close(slave)
    raw = b""
    while True:
        try:
            chunk = os.read(master, 1024)
            if not chunk:
                break
            raw += chunk
        except OSError:
            break
    os.close(master)
    proc.wait()
    return proc.returncode, raw.decode("utf-8", errors="replace")

def strip_ansi(text):
    return re.sub(r'\x1b\[[0-9;]*[a-zA-Z]', '', text)

def test_cli_flags():
    print("Testing CLI flags...")
    # --help
    code, out, _ = run_cmd([SPACELINT_BIN, "--help"])
    assert code == 0, f"--help failed: code={code}"
    clean_out = strip_ansi(out)
    assert "Usage: spacelint" in clean_out, "--help output missing usage"

    # -h
    code, out, _ = run_cmd([SPACELINT_BIN, "-h"])
    assert code == 0, f"-h failed: code={code}"
    clean_out = strip_ansi(out)
    assert "Usage: spacelint" in clean_out, "-h output missing usage"
    assert "--init" in clean_out, "-h output missing --init"

    # --version
    code, out, _ = run_cmd([SPACELINT_BIN, "--version"])
    assert code == 0, f"--version failed: code={code}"
    assert "spacelint" in out, "--version output missing spacelint"
    expected_version = os.environ.get("SPACELINT_VERSION")
    if not expected_version:
        expected_version = subprocess.check_output(
            ["git", "describe", "--tags", "--always"],
            cwd=ROOT_DIR,
            text=True,
        ).strip()
    if not expected_version.startswith("v"):
        expected_version = f"v0.0.0-{expected_version}"
    assert out.strip() == f"spacelint {expected_version}", "--version output does not match the build version"

    # -v
    code, out, _ = run_cmd([SPACELINT_BIN, "-v"])
    assert code == 0, f"-v failed: code={code}"
    assert "spacelint" in out, "-v output missing spacelint"

    # -V
    code, out, _ = run_cmd([SPACELINT_BIN, "-V"])
    assert code == 0, f"-V failed: code={code}"
    assert "spacelint" in out, "-V output missing spacelint"

    print("  CLI flags tests passed!")

def test_language_fixtures():
    print("Testing all language fixtures for trailing whitespace detection...")
    fixtures = [
        "test.ts", "test.js", "test.json", "test.yaml", "test.xml",
        "test.properties", "test.ini", "test.toml", "test.cpp", "test.c",
        "test.rs", "test.zig", "test.md", "test.mdx", "test.goose",
        "test.v", "test.d", "test.lua", "test.asm", "test.as",
        "test.kt", "test.java", "test.dart", "test.odin", "test.py",
        "test.go", "test.rb", "test.sh", "test.php", "test.swift",
        "test.cs", "test.scala", "test.css", "test.sql", "test.r",
        "test.jl", "test.pl", "test.ex", "test.erl", "test.hs",
        "test.elm", "test.purs", "test.graphql", "Dockerfile",
        "Makefile", "test.nix", "test.tf", "test.vue", "test.svelte",
        "test.astro", "test.f90", "test.adb", "test.pas", "test.ml",
        "test.clj", "test.fs", "test.groovy", "test.ps1", "test.sol",
        "test.nim", "test.cr", "CMakeLists.txt", "test.proto", "test.glsl",
        "test.tcl", "test.awk", "test.cob", "test.st", "test.vhdl",
        "test.coffee", "test.hx", "test.mojo", "test.jsonnet", "test.dhall",
        "test.typ", "test.kdl", "test.cue", "test.rego",
        "test.gotmpl", "test.pcss", "test.styl",
        "test.cls", "test.bal", "test.chpl", "test.gd",
        "test.qml", "test.raku", "test.res", "test.bzl",
        "test.vala", "test.wl", "test.hlsl", "test.metal",
        "test.gdshader", "test.gml", "test.wren", "test.nut",
        "test.psc", "test.qc", "test.csv", "test.tsv"
    ]
    for fix in fixtures:
        path = os.path.join(FIXTURES_DIR, fix)
        assert os.path.exists(path), f"Fixture missing: {path}"
        code, out, err = run_cmd([SPACELINT_BIN, path])
        assert code == 0, f"Lint failed on {fix}: code={code}, err={err}"
        assert "no-trailing-spaces" in out, f"Expected no-trailing-spaces warning for {fix}, got:\n{out}"
        assert "Found 1 warning and 0 errors" in out or "Found" in out, f"Summary missing for {fix}"
        print(f"  Passed fixture: {fix}")

def test_obscure_edge_cases():
    print("Testing obscure comment edge cases...")
    # 1. Comment syntax inside multiline template string literal
    path_str = os.path.join(FIXTURES_DIR, "obscure_comment_in_multiline_str.ts")
    code, out, _ = run_cmd([SPACELINT_BIN, path_str])
    assert code == 0
    assert "Finished" in out and "Found" not in out, f"Should have 0 warnings, got:\n{out}"

    # 2. JSDoc / TSDoc space-aligned asterisk comments
    path_jsdoc = os.path.join(FIXTURES_DIR, "obscure_jsdoc_star_align.ts")
    code, out, _ = run_cmd([SPACELINT_BIN, path_jsdoc])
    assert code == 0
    assert "Finished" in out and "Found" not in out, f"Should have 0 warnings for JSDoc, got:\n{out}"

    # 3. Triple-quote multiline string containing single quotes and double quotes
    with tempfile.NamedTemporaryFile("w+", suffix=".py", delete=False, newline="") as tf:
        tf.write('"""\nInside multiline string with \'single\' and "double" quote.\n# not a comment\n"""\n')
        tf_name = tf.name
    try:
        code, out, _ = run_cmd([SPACELINT_BIN, tf_name])
        assert code == 0
        assert "Finished" in out and "Found" not in out, f"Should have 0 warnings for multiline quotes, got:\n{out}"
    finally:
        os.remove(tf_name)

    # 4. Long filename (> 64 chars)
    long_name = "test_very_long_file_name_exceeding_sixty_four_characters_for_safety_check.py"
    with tempfile.TemporaryDirectory() as td:
        fpath = os.path.join(td, long_name)
        with open(fpath, "w", newline="") as f:
            f.write('print("OK")\n')
        code, out, _ = run_cmd([SPACELINT_BIN, fpath])
        assert code == 0
        assert "Finished" in out and "Found" not in out, f"Long filename failed: {out}"

    print("  Obscure edge case tests passed!")

def test_piping_and_fix():
    print("Testing piping and --fix...")
    # Piping with newline and carriage return
    test_input = "const a = 1;   \r\n\tconst b = 2;  \r\n"
    code, out, _ = run_cmd([SPACELINT_BIN, "--fix", "-"], input_data=test_input)
    assert code == 0
    assert "\r" not in out, "Carriage returns should be removed in fixed output"
    lines = out.split("\n")
    assert lines[0] == "const a = 1;"
    assert lines[1] == "\tconst b = 2;"

    # JSON tabs should reflect bracket nesting, not fixed-size space conversion.
    json_input = (
        '{\n'
        '  "outer": {\n'
        '    "items": [\n'
        '      {\n'
        '        "value": "{ [ ] }"\n'
        '      }\n'
        '    ]\n'
        '  }\n'
        '}\n'
    )
    json_bad_indent = '{\n\t"outer": {\n\t"items": []\n\t}\n}\n'
    with tempfile.NamedTemporaryFile("w+", suffix=".json", delete=False, newline="") as tf:
        tf.write(json_bad_indent)
        json_path = tf.name

    try:
        code, out, err = run_cmd([SPACELINT_BIN, "-C", "indent=tabs", json_path])
        assert code == 0, f"JSON indentation lint failed: {err}"
        assert "Indentation does not match JSON nesting depth" in out, (
            f"Expected JSON nesting indentation warning, got:\n{out}"
        )

        code, out, err = run_cmd([
            SPACELINT_BIN, "-C", 'indent=["warn","tabs",{"blocks":"off"}]',
            "-f", "agent", json_path
        ])
        assert code == 0, f"Disabling JSON nesting checks failed: {err}"
        assert out == "", f"JSON nesting should be disabled: {out!r}"

        with open(json_path, "w", newline="") as f:
            f.write(json_input)
        code, out, err = run_cmd([SPACELINT_BIN, "--fix", "-C", "indent=tabs", json_path])
        assert code == 0, f"JSON tab indentation fix failed: {err}"
        with open(json_path, "r", newline="") as f:
            fixed_json = f.read()
        assert fixed_json == (
            '{\n'
            '\t"outer": {\n'
            '\t\t"items": [\n'
            '\t\t\t{\n'
            '\t\t\t\t"value": "{ [ ] }"\n'
            '\t\t\t}\n'
            '\t\t]\n'
            '\t}\n'
            '}\n'
        ), f"Unexpected JSON tab indentation: {fixed_json!r}"
    finally:
        os.remove(json_path)

    brace_indent_cases = [
        (
            ".c",
            'int main() {\n'
            '  const char* braces = "} {";\n'
            '  /* } { */\n'
            '  if (1) {\n'
            '  return 0;\n'
            '  }\n'
            '}\n',
            'int main() {\n'
            '  const char* braces = "} {";\n'
            '  /* } { */\n'
            '  if (1) {\n'
            '    return 0;\n'
            '  }\n'
            '}\n'
        ),
        (
            ".js",
            'function main() {\n'
            '  const braces = "} {";\n'
            '  // } {\n'
            '  if (true) {\n'
            '  return braces;\n'
            '  }\n'
            '}\n',
            'function main() {\n'
            '  const braces = "} {";\n'
            '  // } {\n'
            '  if (true) {\n'
            '    return braces;\n'
            '  }\n'
            '}\n'
        )
    ]

    for suffix, bad_indent, fixed_indent in brace_indent_cases:
        with tempfile.NamedTemporaryFile("w+", suffix=suffix, delete=False, newline="") as tf:
            tf.write(bad_indent)
            code_path = tf.name

        try:
            code, out, err = run_cmd([
                SPACELINT_BIN, "-C", "indent=2", "-f", "agent", code_path
            ])
            assert code == 0, f"Brace nesting lint failed for {suffix}: {err}"
            assert out == (
                f"{code_path}:5:1: warning spacelint(indent): "
                "Indentation does not match block nesting depth\n"
            ), f"Unexpected brace nesting diagnostics for {suffix}: {out!r}"

            code, _, err = run_cmd([
                SPACELINT_BIN, "--fix", "-C", "indent=2", code_path
            ])
            assert code == 0, f"Brace nesting fix failed for {suffix}: {err}"
            with open(code_path, "r", newline="") as f:
                fixed_code = f.read()
            assert fixed_code == fixed_indent, (
                f"Unexpected brace nesting fix for {suffix}: {fixed_code!r}"
            )
        finally:
            os.remove(code_path)

    bracket_indent = (
        "const values = call(\n"
        "  make[\n"
        "  item\n"
        "  ]\n"
        ");\n"
    )
    with tempfile.NamedTemporaryFile("w+", suffix=".js", delete=False, newline="") as tf:
        tf.write(bracket_indent)
        bracket_path = tf.name

    try:
        blocks_on = 'indent=["warn",2,{"blocks":"on"}]'
        code, out, err = run_cmd([
            SPACELINT_BIN, "-C", blocks_on, "-f", "agent", bracket_path
        ])
        assert code == 0, f"Bracket nesting lint failed: {err}"
        assert out == (
            f"{bracket_path}:3:1: warning spacelint(indent): "
            "Indentation does not match block nesting depth\n"
        ), f"Unexpected bracket nesting diagnostics: {out!r}"

        code, out, err = run_cmd([
            SPACELINT_BIN, "-C", 'indent=["warn",2,{"blocks":"off"}]',
            "-f", "agent", bracket_path
        ])
        assert code == 0, f"Disabling block nesting failed: {err}"
        assert out == "", f"Block nesting should be disabled: {out!r}"

        code, _, err = run_cmd([
            SPACELINT_BIN, "--fix", "-C", 'indent=["warn",2,{"blocks":"off"}]',
            bracket_path
        ])
        assert code == 0, f"Disabled block nesting fix failed: {err}"
        with open(bracket_path, "r", newline="") as f:
            unchanged_brackets = f.read()
        assert unchanged_brackets == bracket_indent, (
            f"Disabled block nesting should not rewrite code: {unchanged_brackets!r}"
        )

        code, _, err = run_cmd([
            SPACELINT_BIN, "--fix", "-C", blocks_on, bracket_path
        ])
        assert code == 0, f"Bracket nesting fix failed: {err}"
        with open(bracket_path, "r", newline="") as f:
            fixed_brackets = f.read()
        assert fixed_brackets == bracket_indent.replace("  item\n", "    item\n"), (
            f"Unexpected bracket nesting fix: {fixed_brackets!r}"
        )
    finally:
        os.remove(bracket_path)

    extern_c = (
        "#ifdef __cplusplus\n"
        'extern "C" {\n'
        "#endif\n"
        "\n"
        "void ExecuteX86GameCall();\n"
        "\n"
        "#ifdef __cplusplus\n"
        "}\n"
        "#endif\n"
    )
    with tempfile.NamedTemporaryFile("w+", suffix=".hpp", delete=False, newline="") as tf:
        tf.write(extern_c)
        header_path = tf.name

    try:
        code, out, err = run_cmd([
            SPACELINT_BIN, "-C", "indent=tabs", "-f", "agent", header_path
        ])
        assert code == 0, f"Conditional extern-C block should not trigger nesting warnings: {err}"
        assert out == "", f"Unexpected extern-C nesting diagnostics: {out!r}"
    finally:
        os.remove(header_path)

    print("  Piping and --fix tests passed!")

def test_indent_options_via_c():
    print("Testing indent rule options via -C (tabs, spaces, auto, auto.<ext>)...")
    # indent tabs
    code, out, _ = run_cmd([SPACELINT_BIN, "-C", "indent=tabs", "-"], input_data="    let x = 1;\n")
    assert code == 0
    assert "indent" in out and "Expected tab indentation" in out

    # indent spaces
    code, out, _ = run_cmd([SPACELINT_BIN, "-C", "indent=4", "-"], input_data="\tlet x = 1;\n")
    assert code == 0
    assert "indent" in out and "Expected space indentation" in out

    # auto
    with tempfile.NamedTemporaryFile("w+", suffix=".yaml", delete=False, newline="") as tf:
        tf.write("services:\n  app:\n    image: redis\n")
        tf_name = tf.name
        tf.close()

    try:
        code, out, _ = run_cmd([SPACELINT_BIN, "-C", "indent=auto", tf_name])
        assert code == 0
        assert "Finished" in out and "Found" not in out
    finally:
        os.remove(tf_name)

    # auto.<ext>
    with tempfile.NamedTemporaryFile("w+", suffix=".yml", delete=False, newline="") as tf:
        tf.write("services:\n  app:\n    image: redis\n")
        tf_name = tf.name
        tf.close()

    try:
        code, out, _ = run_cmd([SPACELINT_BIN, "-C", "indent=auto.yml", tf_name])
        assert code == 0
        assert "Finished" in out and "Found" not in out
    finally:
        os.remove(tf_name)

    print("  Indent options via -C tests passed!")

def test_in_place_fix():
    print("Testing in-place --fix file modification...")
    with tempfile.NamedTemporaryFile("w+", suffix=".ts", delete=False) as tf:
        tf.write("export const val = 42;   \r\n")
        tf_name = tf.name
        tf.close()

    try:
        code, out, _ = run_cmd([SPACELINT_BIN, "--fix", tf_name])
        assert code == 0
        with open(tf_name, "rb") as f:
            fixed_content = f.read().decode("utf-8")
        assert fixed_content == "export const val = 42;\n", f"Unexpected fixed content: {repr(fixed_content)}"
    finally:
        os.remove(tf_name)

    print("  In-place --fix tests passed!")

def test_rules():
    print("Testing --rules flag...")
    code, out, _ = run_cmd([SPACELINT_BIN, "--rules"])
    assert code == 0, f"--rules failed: code={code}"
    assert "## Correctness" in out, "--rules output missing Correctness section"
    assert "no-trailing-spaces" in out, "--rules output missing no-trailing-spaces"
    assert "no-carriage-return" in out, "--rules output missing no-carriage-return"
    assert "no-mixed-spaces-and-tabs" in out, "--rules output missing no-mixed-spaces-and-tabs"
    assert "## Style" in out, "--rules output missing Style section"
    assert "indent" in out, "--rules output missing indent"
    assert "Total: 4" in out, "--rules output missing total"
    print("  --rules tests passed!")

def test_rule_options_and_categories():
    print("Testing -A, -W, -D, -C, --config, categories and JSON syntax...")

    # 1. Enable rules as errors (-D)
    code, out, _ = run_cmd([SPACELINT_BIN, "-D", "no-trailing-spaces", "-"], input_data="let x = 1; \n")
    assert code == 1, "Exit code should be 1 on error"
    assert "error" in out or "✖" in out
    assert "no-trailing-spaces" in out

    # Unknown plugin rules supported gracefully
    code, out, _ = run_cmd([SPACELINT_BIN, "-D", "no-console", "-D", "eqeqeq", "-"], input_data="let x = 1;\n")
    assert code == 0, "Unknown rules enabled should not fail execution when no violations"

    # 2. Enable rules as warnings (-W)
    code, out, _ = run_cmd([SPACELINT_BIN, "-W", "no-trailing-spaces", "-"], input_data="let x = 1; \n")
    assert code == 0
    assert "warning" in out
    assert "no-trailing-spaces" in out

    # 3. Turn off specific rules (-A)
    code, out, _ = run_cmd([SPACELINT_BIN, "-A", "no-trailing-spaces", "-"], input_data="let x = 1; \n")
    assert code == 0
    assert "Finished" in out
    assert "no-trailing-spaces" not in out

    # 4. -C rule=warn -C rule=error
    code, out, _ = run_cmd([SPACELINT_BIN, "-C", "no-trailing-spaces=error", "-"], input_data="let x = 1; \n")
    assert code == 1
    assert "error" in out
    assert "no-trailing-spaces" in out

    code, out, _ = run_cmd([SPACELINT_BIN, "-C", "no-trailing-spaces=warn", "-"], input_data="let x = 1; \n")
    assert code == 0
    assert "warning" in out
    assert "no-trailing-spaces" in out

    # 5. Pass options array via JSON syntax
    # -C 'indent=["error", 2]'
    code, out, _ = run_cmd([SPACELINT_BIN, "-C", 'indent=["error", 2]', "-"], input_data="\tlet x = 1;\n")
    assert code == 1
    assert "error" in out
    assert "indent" in out
    assert "Expected space indentation" in out

    # -C 'indent=["warn", "tabs"]'
    code, out, _ = run_cmd([SPACELINT_BIN, "-C", 'indent=["warn", "tabs"]', "-"], input_data="  let x = 1;\n")
    assert code == 0
    assert "warning" in out
    assert "indent" in out
    assert "Expected tab indentation" in out

    # Other rules with JSON syntax
    code, out, _ = run_cmd([SPACELINT_BIN, "-C", 'no-plusplus=["error", {"allowForLoopAfterthoughts": true}]', "-"], input_data="let x = 1;\n")
    assert code == 0

    # 6. Configure plugin rules
    code, out, _ = run_cmd([SPACELINT_BIN, "--typescript-plugin", "-C", "typescript/no-explicit-any=error", "-"], input_data="let x = 1;\n")
    assert code == 0

    # 7. Turn off all correctness rules, but explicitly enable no-trailing-spaces as error
    code, out, _ = run_cmd([SPACELINT_BIN, "-A", "correctness", "-D", "no-trailing-spaces", "-"], input_data="let x = 1; \r\n")
    assert code == 1
    assert "no-trailing-spaces" in out
    assert "no-carriage-return" not in out

    # 8. Turn off everything, then enable only specific rules
    code, out, _ = run_cmd([SPACELINT_BIN, "-A", "all", "-D", "indent", "-C", "indent=2", "-"], input_data="let x = 1;   \r\n\tlet y = 2;\n")
    assert code == 1
    assert "no-trailing-spaces" not in out
    assert "no-carriage-return" not in out
    assert "indent" in out

    # 9. Configuration file via -c / --config
    config_data = {
        "categories": {
            "correctness": "off",
            "style": "warn"
        },
        "rules": {
            "no-trailing-spaces": "error",
            "indent": ["error", 2]
        }
    }
    with tempfile.NamedTemporaryFile("w+", suffix=".json", delete=False) as cf:
        json.dump(config_data, cf)
        cf_path = cf.name

    try:
        code, out, _ = run_cmd([SPACELINT_BIN, "-c", cf_path, "-"], input_data="let x = 1; \r\n\tlet y = 2;\n")
        assert code == 1
        assert "no-trailing-spaces" in out
        assert "indent" in out
        # no-carriage-return was turned off via correctness: off
        assert "no-carriage-return" not in out
    finally:
        os.remove(cf_path)

    # 10. indent off via -C indent=off and -C indent=off.<ext>
    code, out, _ = run_cmd([SPACELINT_BIN, "-C", "indent=off", "-"], input_data="    let x = 1;\n")
    assert code == 0
    assert "indent" not in out

    with tempfile.NamedTemporaryFile("w+", suffix=".py", delete=False, newline="") as tf:
        tf.write("    let x = 1;\n")
        tf_name = tf.name
        tf.close()
    try:
        code, out, _ = run_cmd([SPACELINT_BIN, "-C", "indent=off.py", tf_name])
        assert code == 0
        assert "Finished" in out and "Found" not in out
    finally:
        os.remove(tf_name)

    print("  Rule options, categories, and JSON syntax tests passed!")

def test_config_overrides():
    print("Testing config overrides for different extensions and folders...")
    with tempfile.TemporaryDirectory() as td:
        # Create directory structure:
        #   src/app.ts (spaces indent, trailing spaces)
        #   src/legacy.js (tab indent)
        #   scripts/build.js (trailing spaces allowed in scripts)
        #   tests/app.test.ts (mixed spaces & tabs, denied in test)
        #   docs/guide.md (trailing spaces allowed)
        src_dir = os.path.join(td, "src")
        scripts_dir = os.path.join(td, "scripts")
        tests_dir = os.path.join(td, "tests")
        docs_dir = os.path.join(td, "docs")
        os.makedirs(src_dir, exist_ok=True)
        os.makedirs(scripts_dir, exist_ok=True)
        os.makedirs(tests_dir, exist_ok=True)
        os.makedirs(docs_dir, exist_ok=True)

        app_ts = os.path.join(src_dir, "app.ts")
        legacy_js = os.path.join(src_dir, "legacy.js")
        build_js = os.path.join(scripts_dir, "build.js")
        test_ts = os.path.join(tests_dir, "app.test.ts")
        guide_md = os.path.join(docs_dir, "guide.md")

        # app.ts: the file override disables block nesting but keeps base indentation checks.
        with open(app_ts, "w", newline="") as f:
            f.write(
                "function main() {\n"
                "  if (true) {\n"
                "  work(); \n"
                "  }\n"
                "}\n"
            )

        # legacy.js: tab indented, no trailing spaces
        with open(legacy_js, "w", newline="") as f:
            f.write("\tconst b = 2;\n")

        # build.js: trailing spaces
        with open(build_js, "w", newline="") as f:
            f.write("const c = 3;  \n")

        # test.ts: mixed spaces and tabs
        with open(test_ts, "w", newline="") as f:
            f.write(" \tconst d = 4;\n")

        # guide.md: trailing spaces
        with open(guide_md, "w", newline="") as f:
            f.write("# Heading   \n")

        config = {
            "categories": {
                "correctness": "warn"
            },
            "rules": {
                "indent": ["warn", "tabs", {"blocks": "on"}]
            },
            "overrides": [
                {
                    "files": ["*.ts", "**/*.ts"],
                    "rules": {
                        "indent": ["error", 2, {"blocks": "off"}]
                    }
                },
                {
                    "files": ["scripts/*"],
                    "rules": {
                        "no-trailing-spaces": "off"
                    }
                },
                {
                    "files": ["tests/**"],
                    "rules": {
                        "no-mixed-spaces-and-tabs": "error"
                    }
                },
                {
                    "files": ["docs/*.md"],
                    "categories": {
                        "correctness": "off"
                    }
                }
            ]
        }
        config_path = os.path.join(td, ".spacelintrc.json")
        with open(config_path, "w") as f:
            json.dump(config, f)

        # 1. Test app.ts:
        # *.ts override keeps 2-space indentation and disables nesting checks.
        # trailing spaces should still be reported.
        code, out, _ = run_cmd([SPACELINT_BIN, "-c", config_path, app_ts])
        assert code == 0
        assert "no-trailing-spaces" in out
        assert "indent" not in out, f"app.ts should match 2 space indent override, got:\n{out}"

        # 2. Test legacy.js:
        # Base config expects tabs, so tab indented file should have no warnings
        code, out, _ = run_cmd([SPACELINT_BIN, "-c", config_path, legacy_js])
        assert code == 0
        assert "Finished" in out and "Found" not in out, f"legacy.js should have 0 warnings, got:\n{out}"

        # 3. Test scripts/build.js:
        # scripts/* overrides no-trailing-spaces to "off"
        code, out, _ = run_cmd([SPACELINT_BIN, "-c", config_path, build_js])
        assert code == 0
        assert "Finished" in out and "Found" not in out, f"scripts/build.js should have no-trailing-spaces turned off, got:\n{out}"

        # 4. Test tests/app.test.ts:
        # tests/** overrides no-mixed-spaces-and-tabs to "error" -> exit code 1
        code, out, _ = run_cmd([SPACELINT_BIN, "-c", config_path, test_ts])
        assert code == 1, f"tests/app.test.ts should fail with error exit code 1, got code={code}, out={out}"
        assert "no-mixed-spaces-and-tabs" in out
        assert "error" in out

        # 5. Test docs/guide.md:
        # docs/*.md overrides correctness category to "off"
        code, out, _ = run_cmd([SPACELINT_BIN, "-c", config_path, guide_md])
        assert code == 0
        assert "Finished" in out and "Found" not in out, f"docs/guide.md should have correctness turned off, got:\n{out}"

        # 6. Test CLI flags interaction with config overrides (-D, -A, -W, -C)
        # If CLI specifies -D no-trailing-spaces, CLI takes precedence
        code, out, _ = run_cmd([SPACELINT_BIN, "-c", config_path, "-D", "no-trailing-spaces", app_ts])
        assert code == 1, "CLI -D should elevate warning to error"
        assert "error" in out
        assert "no-trailing-spaces" in out

        # If CLI specifies -A no-trailing-spaces, it turns off the warning
        code, out, _ = run_cmd([SPACELINT_BIN, "-c", config_path, "-A", "no-trailing-spaces", app_ts])
        assert code == 0
        assert "Finished" in out and "Found" not in out

    print("  Config overrides tests passed!")

def test_format_options():
    print("Testing format options (-f agent, -f stylish, -f default, --format)...")
    sample_file = os.path.join(FIXTURES_DIR, "test.js")

    # 1. -f agent
    code, out, _ = run_cmd([SPACELINT_BIN, "-f", "agent", sample_file])
    assert code == 0, f"-f agent failed: code={code}"
    # Must not contain ANSI escape codes
    assert "\x1b[" not in out, f"-f agent should not contain ANSI colors, got: {repr(out)}"
    # Must match: <file>:<line>:<col>: warning spacelint(<rule>): <msg>
    assert f"{sample_file}:2:16: warning spacelint(no-trailing-spaces): Trailing whitespace found\n" == out
    # Must not contain summary
    assert "Found" not in out and "problem" not in out

    # Test agent with stdin
    code, out, _ = run_cmd([SPACELINT_BIN, "-f", "agent", "-"], input_data="var a = 1; \n")
    assert code == 0
    assert "\x1b[" not in out
    assert "<stdin>:1:11: warning spacelint(no-trailing-spaces): Trailing whitespace found\n" == out

    # Test agent with error severity
    code, out, _ = run_cmd([SPACELINT_BIN, "-f", "agent", "-D", "no-trailing-spaces", "-"], input_data="var a = 1; \n")
    assert code == 1
    assert "<stdin>:1:11: error spacelint(no-trailing-spaces): Trailing whitespace found\n" == out

    # Test --format=agent
    code, out, _ = run_cmd([SPACELINT_BIN, "--format=agent", sample_file])
    assert code == 0
    assert f"{sample_file}:2:16: warning spacelint(no-trailing-spaces): Trailing whitespace found\n" == out

    with tempfile.NamedTemporaryFile("w+", suffix=".txt", delete=False, newline="") as tf:
        tf.write("one   \ntwo\nthree  \nfour\nfive\t \n")
        repeated_path = tf.name

    try:
        code, out, err = run_cmd([SPACELINT_BIN, "-f", "agent", repeated_path])
        assert code == 0, f"Agent comma-separated ranges failed: {err}"
        assert out == (
            f"{repeated_path}:1,3,5: warning spacelint(no-trailing-spaces): "
            "Trailing whitespace found\n"
        ), f"Unexpected comma-separated agent ranges: {out!r}"
    finally:
        os.remove(repeated_path)

    # Consecutive identical diagnostics are grouped into a line range.
    json_input = '{\n\t"outer": {\n\t"items": [\n\t"value"\n\t]\n\t}\n}\n'
    with tempfile.NamedTemporaryFile("w+", suffix=".json", delete=False, newline="") as tf:
        tf.write(json_input)
        json_path = tf.name

    try:
        code, out, err = run_cmd([SPACELINT_BIN, "-C", "indent=tabs", "-f", "agent", json_path])
        assert code == 0, f"Agent range formatting failed: {err}"
        assert out == (
            f"{json_path}:3-5: warning spacelint(indent): "
            "Indentation does not match JSON nesting depth\n"
        ), f"Unexpected grouped agent output: {out!r}"

        # Range grouping must not reduce the underlying warning count.
        code, _, err = run_cmd([
            SPACELINT_BIN, "-C", "indent=tabs", "-f", "agent",
            "--max-warnings", "2", json_path
        ])
        assert code == 1, f"Expected three underlying warnings to exceed the limit: {err}"
    finally:
        os.remove(json_path)

    crlf_input = '{\r\n  "outer": {\r\n    "inner": 1\r\n  }\r\n}\r\n'
    with tempfile.NamedTemporaryFile("w+", suffix=".json", delete=False, newline="") as tf:
        tf.write(crlf_input)
        json_path = tf.name

    try:
        code, out, err = run_cmd([SPACELINT_BIN, "-C", "indent=tabs", "-f", "agent", json_path])
        assert code == 0, f"Agent grouping across interleaved diagnostics failed: {err}"
        assert out == (
            f"{json_path}:1-5: warning spacelint(no-carriage-return): "
            "Unexpected carriage return found at end of line\n"
            f"{json_path}:2-4: warning spacelint(indent): Expected tab indentation but found spaces\n"
        ), f"Unexpected grouped CRLF output: {out!r}"
    finally:
        os.remove(json_path)

    with tempfile.TemporaryDirectory() as td:
        json_paths = [
            os.path.join(td, "first.json"),
            os.path.join(td, "second.json")
        ]
        js_path = os.path.join(td, "sample.js")
        with open(json_paths[0], "w", newline="") as f:
            f.write('{\n  "item": 1\n}\n')
        with open(json_paths[1], "w", newline="") as f:
            f.write('{\n  "other": 2\n}\n')
        with open(js_path, "w", newline="") as f:
            f.write("  const value = 1;\n")

        files = json_paths + [js_path]
        code, out, err = run_cmd([SPACELINT_BIN, "-C", "indent=tabs", "-f", "agent"] + files)
        assert code == 0, f"Agent file-type summary failed: {err}"
        assert out == (
            f"{td}{os.sep}*.json: 2 affected files, 2 diagnostics: warning spacelint(indent): Expected tab indentation but found spaces\n"
            f"{js_path}:1:1: warning spacelint(indent): Expected tab indentation but found spaces\n"
        ), f"Unexpected grouped file-type output: {out!r}"

        code, _, err = run_cmd([
            SPACELINT_BIN, "-C", "indent=tabs", "-f", "agent",
            "--max-warnings", "2"
        ] + files)
        assert code == 1, f"Expected the three underlying warnings to exceed the limit: {err}"

    # 2. -f stylish (piped: no ANSI by default due to TTY detection)
    code, out, _ = run_cmd([SPACELINT_BIN, "-f", "stylish", sample_file])
    assert code == 0, f"-f stylish failed: code={code}"
    assert "warning" in out and "spacelint(no-trailing-spaces)" in out
    clean_out = strip_ansi(out)
    assert "✖ 1 problem (0 errors, 1 warning)" in clean_out

    if PTY_AVAILABLE:
        # In TTY / PTY mode, stylish outputs ANSI escape sequences
        code_pty, out_pty = run_cmd_pty([SPACELINT_BIN, "-f", "stylish", sample_file])
        assert code_pty == 0
        assert f"\x1b[4m{sample_file}\x1b[0m" in out_pty

    # Test stylish with error severity
    code, out, _ = run_cmd([SPACELINT_BIN, "-f", "stylish", "-D", "no-trailing-spaces", sample_file])
    assert code == 1
    assert "error" in out
    assert "✖ 1 problem (1 error, 0 warnings)" in strip_ansi(out)

    # Test --format stylish
    code, out, _ = run_cmd([SPACELINT_BIN, "--format", "stylish", sample_file])
    assert code == 0
    assert "✖ 1 problem (0 errors, 1 warning)" in strip_ansi(out)

    # Test stylish with stdin
    code, out, _ = run_cmd([SPACELINT_BIN, "-f", "stylish", "-"], input_data="var a = 1; \n")
    assert code == 0
    assert "✖ 1 problem (0 errors, 1 warning)" in strip_ansi(out)

    # 3. -f default (piped: no ANSI by default due to TTY detection)
    code, out, _ = run_cmd([SPACELINT_BIN, "-f", "default", sample_file])
    assert code == 0, f"-f default failed: code={code}"
    assert "───" in out
    clean_out = strip_ansi(out)
    assert "Found 1 warning on 1 file" in clean_out

    if PTY_AVAILABLE:
        # In TTY / PTY mode, default format outputs ANSI escape sequences
        code_pty, out_pty = run_cmd_pty([SPACELINT_BIN, "-f", "default", sample_file])
        assert code_pty == 0
        assert f"\x1b[1m\x1b[34m{sample_file}\x1b[0m" in out_pty
        assert "\x1b[35m" in out_pty

    # Test --format=default
    code, out, _ = run_cmd([SPACELINT_BIN, "--format=default", sample_file])
    assert code == 0
    assert "Found 1 warning on 1 file" in strip_ansi(out)

    print("  Format options tests passed!")

def test_files_and_timings_commands():
    print("Testing files and timings subcommands...")
    sample_file = os.path.join(FIXTURES_DIR, "test.js")

    # 1. files subcommand
    code, out, _ = run_cmd([SPACELINT_BIN, "files", sample_file])
    assert code == 0, f"files subcommand failed: code={code}"
    lines = [line.strip() for line in out.strip().split("\n") if line.strip()]
    assert len(lines) == 1
    assert lines[0] == sample_file

    # files subcommand with directory
    code, out, _ = run_cmd([SPACELINT_BIN, "files", FIXTURES_DIR])
    assert code == 0
    lines = [line.strip() for line in out.strip().split("\n") if line.strip()]
    assert len(lines) > 10
    assert any("test.ts" in line for line in lines)
    assert any("test.js" in line for line in lines)

    # 2. timings subcommand
    code, out, _ = run_cmd([SPACELINT_BIN, "timings", sample_file])
    assert code == 0, f"timings subcommand failed: code={code}"
    assert "Rule timings:" in out
    assert "no-trailing-spaces" in out
    assert "no-carriage-return" in out
    assert "no-mixed-spaces-and-tabs" in out
    assert "indent" in out
    assert "Time (ms)" in out
    assert "Relative" in out
    assert "Calls" in out
    assert "native" in out

    print("  files and timings subcommand tests passed!")

def test_limiters_max_warnings_and_problems():
    print("Testing --max-warnings and --max-problems limiters...")
    sample_file = os.path.join(FIXTURES_DIR, "test.js")

    # 1. --max-warnings
    # test.js has 1 warning (no-trailing-spaces).
    # If max-warnings=0, threshold is exceeded -> exit code 1
    code, out, _ = run_cmd([SPACELINT_BIN, "--max-warnings=0", sample_file])
    assert code == 1, f"--max-warnings=0 should return exit code 1, got {code}"
    assert "Exceeded maximum number of warnings. Found 1." in out
    assert "no-trailing-spaces" in out  # Diagnostics are unlimited

    # With space syntax: --max-warnings 0
    code, out, _ = run_cmd([SPACELINT_BIN, "--max-warnings", "0", sample_file])
    assert code == 1
    assert "Exceeded maximum number of warnings. Found 1." in out

    # If max-warnings=1, threshold is not exceeded (1 <= 1) -> exit code 0
    code, out, _ = run_cmd([SPACELINT_BIN, "--max-warnings=1", sample_file])
    assert code == 0
    assert "Exceeded maximum number of warnings" not in out
    assert "no-trailing-spaces" in out

    # 2. --max-problems
    # test.js has 1 warning, 0 errors -> total problems = 1.
    # If max-problems=0, threshold is exceeded -> exit code 1
    code, out, _ = run_cmd([SPACELINT_BIN, "--max-problems=0", sample_file])
    assert code == 1
    assert "no-trailing-spaces" in out  # Diagnostics are unlimited

    # With space syntax: --max-problems 0
    code, out, _ = run_cmd([SPACELINT_BIN, "--max-problems", "0", sample_file])
    assert code == 1

    # If max-problems=1, threshold is not exceeded (1 <= 1) -> exit code 0
    code, out, _ = run_cmd([SPACELINT_BIN, "--max-problems=1", sample_file])
    assert code == 0
    assert "no-trailing-spaces" in out

    # With denied rule: -D no-trailing-spaces produces 1 error, 0 warnings -> total problems = 1.
    # --max-problems=0 fails
    code, out, _ = run_cmd([SPACELINT_BIN, "-D", "no-trailing-spaces", "--max-problems=0", sample_file])
    assert code == 1

    print("  Limiters --max-warnings and --max-problems tests passed!")

def test_init_command_and_schema():
    print("Testing --init command and configuration schema...")
    # 1. Verify configuration_schema.json is valid JSON
    schema_path = os.path.join(ROOT_DIR, "configuration_schema.json")
    assert os.path.exists(schema_path), "configuration_schema.json should exist"
    with open(schema_path, "r", encoding="utf-8") as f:
        schema = json.load(f)
    assert schema.get("$schema") == "http://json-schema.org/draft-07/schema#"
    assert "categories" in schema.get("properties", {})
    assert "rules" in schema.get("properties", {})
    assert "overrides" in schema.get("properties", {})

    # 2. Verify root .spacelintrc.json is valid JSON and accepted by spacelint
    root_config = os.path.join(ROOT_DIR, ".spacelintrc.json")
    assert os.path.exists(root_config), ".spacelintrc.json should exist in repo"
    with open(root_config, "r", encoding="utf-8") as f:
        cfg = json.load(f)
    assert cfg.get("$schema") == "./configuration_schema.json"
    assert "categories" in cfg
    assert "rules" in cfg

    # 3. Test running --init in a temporary directory
    with tempfile.TemporaryDirectory() as td:
        proc = subprocess.run(
            [SPACELINT_BIN, "--init"],
            cwd=td,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True
        )
        assert proc.returncode == 0, f"--init failed: {proc.stderr}"
        assert "Created .config/spacelint.json" in proc.stdout

        init_cfg_path = os.path.join(td, ".config", "spacelint.json")
        init_schema_path = os.path.join(td, ".config", "spacelint.schema.json")
        assert os.path.exists(init_cfg_path), ".config/spacelint.json should be created"
        assert os.path.exists(init_schema_path), ".config/spacelint.schema.json should be created"
        with open(init_cfg_path, "r", encoding="utf-8") as f:
            created_cfg = json.load(f)
        assert created_cfg["$schema"] == "./spacelint.schema.json"
        assert created_cfg["categories"]["correctness"] == "warn"
        assert created_cfg["rules"]["no-trailing-spaces"] == "warn"
        with open(init_schema_path, "r", encoding="utf-8") as f:
            created_schema = json.load(f)
        assert created_schema == schema

        # 4. Running --init again when .config/spacelint.json already exists
        proc2 = subprocess.run(
            [SPACELINT_BIN, "--init"],
            cwd=td,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True
        )
        assert proc2.returncode == 0
        assert "already exists" in proc2.stdout

        # 5. Linting using created .config/spacelint.json
        test_file = os.path.join(td, "sample.js")
        with open(test_file, "w", newline="") as f:
            f.write("var x = 10;   \n")
        proc3 = subprocess.run(
            [SPACELINT_BIN, "sample.js"],
            cwd=td,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True
        )
        assert proc3.returncode == 0
        assert "no-trailing-spaces" in proc3.stdout

    print("  --init command and configuration schema tests passed!")

def test_dot_config_discovery_and_priority():
    print("Testing .config discovery and priority...")
    with tempfile.TemporaryDirectory() as td:
        sample = os.path.join(td, "sample.js")
        with open(sample, "w", newline="") as f:
            f.write("const x = 1;   \n")

        root_cfg = os.path.join(td, ".spacelintrc.json")
        with open(root_cfg, "w", encoding="utf-8") as f:
            json.dump({"rules": {"no-trailing-spaces": "error"}}, f)

        dot_cfg_dir = os.path.join(td, ".config")
        os.makedirs(dot_cfg_dir)
        dot_cfg = os.path.join(dot_cfg_dir, "spacelint.json")
        with open(dot_cfg, "w", encoding="utf-8") as f:
            json.dump({"rules": {"no-trailing-spaces": "off"}}, f)

        # .config config wins when both config files exist.
        code, out, err = run_cmd([SPACELINT_BIN, "-f", "agent", sample], cwd=td)
        assert code == 0, f".config config should win: {err}"
        assert out == "", f".config config should turn off the rule: {out!r}"

        # Fall back to .spacelintrc.json when .config config is missing.
        os.remove(dot_cfg)
        code, out, err = run_cmd([SPACELINT_BIN, "-f", "agent", sample], cwd=td)
        assert code == 1, f"root config should be used as fallback: {err}"
        assert "no-trailing-spaces" in out

    print("  .config discovery and priority tests passed!")

def test_tty_and_color_detection():
    print("Testing TTY detection, NO_COLOR, and --no-color...")
    sample_file = os.path.join(FIXTURES_DIR, "test.js")

    # 1. Non-TTY / Piped execution should not contain ANSI escape codes
    code, out, _ = run_cmd([SPACELINT_BIN, "-f", "default", sample_file])
    assert code == 0
    assert "\x1b[" not in out, f"Non-TTY stdout should not contain ANSI escape codes, got {repr(out)}"

    code, out, _ = run_cmd([SPACELINT_BIN, "-f", "stylish", sample_file])
    assert code == 0
    assert "\x1b[" not in out

    code, out, _ = run_cmd([SPACELINT_BIN, "--help"])
    assert code == 0
    assert "\x1b[" not in out

    if not PTY_AVAILABLE:
        print("  PTY-only color detection checks skipped on Windows.")
        return

    # 2. PTY execution (simulated TTY) SHOULD contain ANSI escape codes when no disabling flags/vars
    code, out = run_cmd_pty([SPACELINT_BIN, "-f", "default", sample_file])
    assert code == 0
    assert "\x1b[" in out, "TTY stdout should contain ANSI colors"

    code, out = run_cmd_pty([SPACELINT_BIN, "-f", "stylish", sample_file])
    assert code == 0
    assert "\x1b[" in out, "TTY stdout should contain ANSI colors"

    code, out = run_cmd_pty([SPACELINT_BIN, "--help"])
    assert code == 0
    assert "\x1b[" in out, "TTY stdout should contain ANSI colors in help"

    # 3. --no-color flag in PTY execution MUST disable ANSI escape codes
    code, out = run_cmd_pty([SPACELINT_BIN, "--no-color", "-f", "default", sample_file])
    assert code == 0
    assert "\x1b[" not in out, f"--no-color should disable ANSI colors in PTY, got {repr(out)}"

    code, out = run_cmd_pty([SPACELINT_BIN, "-f", "stylish", "--no-color", sample_file])
    assert code == 0
    assert "\x1b[" not in out

    code, out = run_cmd_pty([SPACELINT_BIN, "--no-color", "--help"])
    assert code == 0
    assert "\x1b[" not in out

    # 4. NO_COLOR env var in PTY execution
    # If NO_COLOR is set to non-empty string ("1", "true", "0"), colors MUST be disabled
    env_no_color_1 = dict(os.environ, NO_COLOR="1")
    code, out = run_cmd_pty([SPACELINT_BIN, "-f", "default", sample_file], env=env_no_color_1)
    assert code == 0
    assert "\x1b[" not in out, f"NO_COLOR=1 should disable ANSI colors in PTY, got {repr(out)}"

    env_no_color_true = dict(os.environ, NO_COLOR="true")
    code, out = run_cmd_pty([SPACELINT_BIN, "-f", "stylish", sample_file], env=env_no_color_true)
    assert code == 0
    assert "\x1b[" not in out

    # If NO_COLOR is set to empty string (""), color MUST NOT be disabled (per no-color.org)
    env_no_color_empty = dict(os.environ, NO_COLOR="")
    if os.name == "nt":
        env_no_color_empty.setdefault("WT_SESSION", "spacelint-test")
    code, out = run_cmd_pty([SPACELINT_BIN, "-f", "default", sample_file], env=env_no_color_empty)
    assert code == 0
    assert "\x1b[" in out, "NO_COLOR='' should NOT disable ANSI colors in PTY"

    # 5. TERM=dumb disables colors even in PTY
    env_dumb = dict(os.environ, TERM="dumb")
    code, out = run_cmd_pty([SPACELINT_BIN, "-f", "default", sample_file], env=env_dumb)
    assert code == 0
    assert "\x1b[" not in out, f"TERM=dumb should disable ANSI colors in PTY, got {repr(out)}"

    # 6. Windows legacy console simulation (OS=Windows_NT and no modern terminal emulator vars)
    env_win_legacy = dict(os.environ, OS="Windows_NT")
    env_win_legacy.pop("TERM", None)
    env_win_legacy.pop("WT_SESSION", None)
    env_win_legacy.pop("ANSICON", None)
    env_win_legacy.pop("ConEmuANSI", None)
    code, out = run_cmd_pty([SPACELINT_BIN, "-f", "default", sample_file], env=env_win_legacy)
    assert code == 0
    assert "\x1b[" not in out, f"Windows legacy console should disable ANSI colors, got {repr(out)}"

    # Windows Terminal (WT_SESSION set) allows ANSI colors
    env_wt = dict(env_win_legacy, WT_SESSION="session-guid")
    code, out = run_cmd_pty([SPACELINT_BIN, "-f", "default", sample_file], env=env_wt)
    assert code == 0
    assert "\x1b[" in out, "Windows Terminal should support ANSI colors"

    print("  TTY detection, NO_COLOR, and --no-color tests passed!")

def main():
    test_cli_flags()
    test_language_fixtures()
    test_obscure_edge_cases()
    test_piping_and_fix()
    test_indent_options_via_c()
    test_in_place_fix()
    test_rules()
    test_rule_options_and_categories()
    test_config_overrides()
    test_format_options()
    test_tty_and_color_detection()
    test_files_and_timings_commands()
    test_limiters_max_warnings_and_problems()
    test_init_command_and_schema()
    test_dot_config_discovery_and_priority()
    print("\nALL SPACELINT TESTS PASSED SUCCESSFULLY!")

if __name__ == "__main__":
    main()
