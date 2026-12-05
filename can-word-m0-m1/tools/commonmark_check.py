"""Run the official CommonMark corpus against the locked parser."""

import hashlib
import json
import runpy
import subprocess
import sys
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


def main():
    if len(sys.argv) != 3:
        raise SystemExit("Usage: python3 tools/commonmark_check.py SPEC_JSON UPSTREAM_NORMALIZE_PY")
    fixture = Path(sys.argv[1]).resolve()
    normalizer = Path(sys.argv[2]).resolve()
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
    return quote_equivalent != len(cases)


if __name__ == "__main__":
    raise SystemExit(main())
