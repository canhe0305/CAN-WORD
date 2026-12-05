"""Collect a reproducible local release inventory and platform-filtered CycloneDX SBOM."""

import argparse
import hashlib
import json
import platform
import subprocess
import tempfile
import tomllib
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def run(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True).strip()


def write_json(output, name, data):
    (output / name).write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")


def size(path):
    stat = path.stat()
    return {
        "logicalBytes": stat.st_size,
        "allocatedBytes": stat.st_blocks * 512 if hasattr(stat, "st_blocks") else None,
        "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
    }


def ref(package):
    return f"pkg:cargo/{package['name']}@{package['version']}"


def cargo_inventory(target):
    metadata = json.loads(run("cargo", "metadata", "--locked", "--format-version", "1", "--filter-platform", target))
    lock = tomllib.loads((ROOT / "Cargo.lock").read_text(encoding="utf-8"))
    checksums = {(entry["name"], entry["version"]): entry["checksum"]
                 for entry in lock["package"] if "checksum" in entry}
    packages = {package["id"]: package for package in metadata["packages"]}
    nodes = {node["id"]: node for node in metadata["resolve"]["nodes"]}
    workspace = {packages[member]["name"]: member for member in metadata["workspace_members"]}
    core = nodes[workspace["can-document-core"]]
    assert {packages[dep]["name"] for dep in core["dependencies"]} == {"unicode-segmentation"}
    allowed = {
        "can-document-core": {"unicode-segmentation"},
        "can-format": {"can-document-core", "pulldown-cmark", "yaml-rust2"},
        "can-ooxml": {"can-format", "roxmltree", "zip"},
        "can-cli": {"can-document-core", "can-format", "can-ooxml", "serde", "serde_json", "sha2", "tempfile"},
    }
    for name, expected in allowed.items():
        actual = {packages[dep]["name"] for dep in nodes[workspace[name]]["dependencies"]}
        assert actual == expected, (name, actual, expected)

    sbom = {
        "bomFormat": "CycloneDX",
        "specVersion": "1.5",
        "version": 1,
        "metadata": {"component": {
            "type": "application", "name": "Can.word CLI", "version": packages[workspace["can-cli"]]["version"],
            "bom-ref": ref(packages[workspace["can-cli"]]),
            "properties": [{"name": "canword:cargo:target", "value": target}],
        }},
        "components": [],
        "dependencies": [],
    }
    for identifier, node in sorted(nodes.items(), key=lambda item: ref(packages[item[0]])):
        package = packages[identifier]
        name, version = package["name"], package["version"]
        reference = ref(package)
        component = {
            "type": "library", "name": name, "version": version, "bom-ref": reference, "purl": reference,
            "properties": [{"name": "canword:cargo:features", "value": ",".join(node["features"])}],
        }
        repository = package["repository"]
        if repository:
            component["externalReferences"] = [{"type": "vcs", "url": repository}]
        if package["license"]:
            component["licenses"] = [{"expression": package["license"]}]
        if package["source"]:
            checksum = checksums[(name, version)]
            component["hashes"] = [{"alg": "SHA-256", "content": checksum}]
        if identifier != workspace["can-cli"]:
            sbom["components"].append(component)
        sbom["dependencies"].append({
            "ref": reference,
            "dependsOn": sorted(ref(packages[dep]) for dep in node["dependencies"]),
        })
    return sbom


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", required=True, type=Path)
    args = parser.parse_args()
    args.out.mkdir(parents=True, exist_ok=True)
    compiler = run("rustc", "-vV")
    target = next(line.split(": ", 1)[1] for line in compiler.splitlines() if line.startswith("host: "))
    exe = ".exe" if platform.system() == "Windows" else ""
    release = ROOT / "target" / "release"
    core = release / f"can-document-core{exe}"
    cli = release / f"canword{exe}"
    native_metadata = platform.platform()
    if platform.system() == "Darwin":
        native_metadata = {
            "os": run("sw_vers"),
            "model": run("sysctl", "-n", "hw.model"),
            "memoryBytes": int(run("sysctl", "-n", "hw.memsize")),
        }

    with tempfile.TemporaryDirectory() as tmp:
        empty = Path(tmp) / f"can-document-core{exe}"
        stub = Path(tmp) / "core_probe.rs"
        stub.write_text("fn main() {}\n", encoding="utf-8")
        run("rustc", "--edition=2021", "--crate-name", "can_document_core", "-Copt-level=3",
            "-Clto=fat", "-Ccodegen-units=1", "-Cstrip=symbols", str(stub), "-o", str(empty))
        sizes = {"emptyProbe": size(empty), "coreProbe": size(core), "canwordCli": size(cli)}
    resources = {
        "platform": target,
        "platformDetails": native_metadata,
        "rustc": compiler,
        "cargo": run("cargo", "-V"),
        "profile": "release: opt-level=3, lto=true, codegen-units=1, strip=true",
        "lockSha256": size(ROOT / "Cargo.lock")["sha256"],
        "binaries": sizes,
        "coreMinusEmptyBytes": sizes["coreProbe"]["logicalBytes"] - sizes["emptyProbe"]["logicalBytes"],
        "coreBudgetBytes": 10 * 1024 * 1024,
        "installationMeasured": False,
    }
    assert resources["binaries"]["coreProbe"]["logicalBytes"] <= resources["coreBudgetBytes"]
    for arch in ["aarch64-apple-darwin", "x86_64-pc-windows-msvc"]:
        write_json(args.out, f"sbom-{arch}.cdx.json", cargo_inventory(arch))
    if platform.system() == "Darwin":
        resources["dynamicLibraries"] = {path.name: run("otool", "-L", str(path)).splitlines()[1:]
                                         for path in [core, cli]}
    write_json(args.out, "resources.json", resources)
    write_json(args.out, "core-benchmark.json", json.loads(run(str(core), "--bench")))


if __name__ == "__main__":
    main()
