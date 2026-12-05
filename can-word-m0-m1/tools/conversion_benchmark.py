"""Measure release CLI subprocesses on a deterministic synthetic fixture."""

import hashlib
import json
import statistics
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BINARY = ROOT / "target" / "release" / "canword"


def invoke(*args):
    started = time.perf_counter_ns()
    result = subprocess.run([BINARY, *args], check=True, capture_output=True, text=True)
    duration = (time.perf_counter_ns() - started) / 1_000_000
    return json.loads(result.stdout), duration


def summarize(timings):
    ordered = sorted(timings)
    return {"median": statistics.median(ordered), "p95NearestRank": ordered[(len(ordered) * 95 + 99) // 100 - 1]}


def measure(directory):
    fixture = directory / "fixture.md"
    fixture.write_text("\n\n".join(f"第 {i} 段用于测量中文 DOCX 转换。" for i in range(1000)), encoding="utf-8")
    docx = directory / "fixture.docx"
    report, _ = invoke("new", fixture, "--out", docx)
    timing = {key: [] for key in ("import", "unchanged_export", "one_paragraph_export")}
    for index in range(20):
        project = directory / f"project-{index}"
        _, value = invoke("import", docx, "--out", project)
        timing["import"].append(value)
        first, value = invoke("export", project, "--out", directory / f"copy-{index}.docx")
        timing["unchanged_export"].append(value)
        assert first["sourceHash"] == first["targetHash"]
        markdown = project / "document.md"
        content = markdown.read_text(encoding="utf-8")
        markdown.write_text(content.replace("第 500 段", "已修改第 500 段", 1), encoding="utf-8")
        patched, value = invoke("export", project, "--out", directory / f"edit-{index}.docx")
        timing["one_paragraph_export"].append(value)
        assert patched["changed"] == ["p-000501"]
    return {
        "binarySha256": hashlib.sha256(BINARY.read_bytes()).hexdigest(),
        "markdownSha256": report["sourceHash"],
        "docxSha256": report["targetHash"],
        "docxBytes": docx.stat().st_size,
        "paragraphs": 1000,
        "runs": 20,
        "samplesMs": timing,
        "summaryMs": {key: summarize(values) for key, values in timing.items()},
        "scope": "Synthetic text-only fixture, release CLI process startup and disk I/O included.",
    }


with tempfile.TemporaryDirectory() as temp:
    print(json.dumps(measure(Path(temp)), ensure_ascii=False, indent=2))
