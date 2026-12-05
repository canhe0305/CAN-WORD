"""Run the official CommonMark corpus against the locked parser."""

import argparse
import hashlib
import json
import runpy
import subprocess
import tempfile
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PROGRAM = """
use pulldown_cmark::{html, Parser};
use serde_json::Value;
use std::{env, fs};

fn main() {
    let source = fs::read(env::args_os().nth(1).unwrap()).unwrap();
    let cases: Vec<Value> = serde_json::from_slice(&source).unwrap();
    let results: Vec<String> = cases.iter().map(|case| {
        let mut html = String::new();
        html::push_html(&mut html, Parser::new(case["markdown"].as_str().unwrap()));
        html
    }).collect();
    println!("{}", serde_json::to_string(&results).unwrap());
}
"""


def check_formatter(executable, cases):
    formatted_count = 0
    rewritten_count = 0
    fallback_count = 0
    failures = []
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        source = root / "source.md"
        for case in cases:
            number = case["example"]
            output = root / f"{number}.md"
            again = root / f"{number}.again.md"
            original = case["markdown"].encode()
            source.write_bytes(original)
            first = subprocess.run([executable, "format", source, "--out", output],
                                   capture_output=True, text=True)
            if first.returncode:
                failures.append((number, first.stdout.strip() or first.stderr.strip()))
                continue
            second = subprocess.run([executable, "format", output, "--out", again],
                                    capture_output=True, text=True)
            if second.returncode or output.read_bytes() != again.read_bytes() or source.read_bytes() != original:
                failures.append((number, "formatting is not byte-idempotent or changed the input"))
                continue
            report = json.loads(first.stdout)
            formatted_count += 1
            rewritten_count += report["changed"]
            fallback_count += bool(report["diagnostics"])
    print(f"Can.word formatter byte-idempotent: {formatted_count}/{len(cases)}")
    print(f"Can.word formatter changed output: {rewritten_count}; conservative fallback: {fallback_count}")
    for number, reason in failures:
        print(f"Can.word formatter example {number}: {reason}")
    return not failures


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("spec_json", type=Path)
    parser.add_argument("upstream_normalize_py", type=Path)
    parser.add_argument("--format-cli", type=Path, help="Also run the Can.word formatter twice per example")
    args = parser.parse_args()
    fixture = args.spec_json.resolve()
    normalizer = args.upstream_normalize_py.resolve()
    cases = json.loads(fixture.read_bytes())
    normalize = runpy.run_path(str(normalizer))["normalize_html"]
    version = next(pkg["version"] for pkg in tomllib.loads((ROOT / "Cargo.lock").read_text())["package"]
                   if pkg["name"] == "pulldown-cmark")
    print(f"Pulldown-cmark {version}, fixture SHA-256 {hashlib.sha256(fixture.read_bytes()).hexdigest()}", flush=True)
    print(f"Upstream normalizer SHA-256 {hashlib.sha256(normalizer.read_bytes()).hexdigest()}", flush=True)
    with tempfile.TemporaryDirectory() as tmp:
        crate = Path(tmp)
        (crate / "src").mkdir()
        (crate / "src/main.rs").write_text(PROGRAM, encoding="utf-8")
        (crate / "Cargo.toml").write_text(f"""
[package]
name = "canword-commonmark-check"
version = "0.0.0"
edition = "2021"

[dependencies]
pulldown-cmark = {{ version = "={version}", default-features = false, features = ["html"] }}
serde_json = "1"
""", encoding="utf-8")
        results = json.loads(subprocess.check_output(["cargo", "run", "--quiet", "--", fixture], cwd=crate))
    exact, normalized, quote_equivalent = 0, 0, 0
    for case, actual in zip(cases, results, strict=True):
        expected = case["html"]
        if actual == expected:
            exact += 1
        actual_html, expected_html = normalize(actual), normalize(expected)
        if actual_html == expected_html:
            normalized += 1
        # The upstream normalizer escapes quoted entities in text but leaves literal quotes.
        if actual_html.replace("&quot;", '"') == expected_html.replace("&quot;", '"'):
            quote_equivalent += 1
        else:
            print(f"Example {case['example']} ({case['section']}) differs beyond double quote escaping")
    print(f"Exact HTML matches: {exact}/{len(cases)}")
    print(f"Normalized HTML matches: {normalized}/{len(cases)}")
    print(f"Normalized HTML treating &quot; and literal double quotes as equivalent: {quote_equivalent}/{len(cases)}")
    parser_ok = quote_equivalent == len(cases)
    formatter_ok = args.format_cli is None or check_formatter(args.format_cli.resolve(), cases)
    return not (parser_ok and formatter_ok)


if __name__ == "__main__":
    raise SystemExit(main())
