# Implementation status and ADR — first slice

Date 2026-12-05. Environment Linux, Python reference only; no Rust toolchain, no Word, no macOS or Windows build. Network install attempt failed DNS. Original v0.3 constraints copied intact. No existing repository was available in the mounted workspace; new standalone source tree, no user local file changes. This is not a Git commit or release.

## ADR 0001: core and verification

Rust is still the production core language. Keep zero dependencies in the initial crate. Use a separate Python reference oracle because the current environment can run Python but not Rust. It must not be bundled in the production desktop app. Rust source provides block IDs, snapshots, whole-block replace transactions, stale revision rejection, atomic prevalidation, undo/redo; not built. It is not yet integrated with the reference converter. Arc snapshots avoid copying text but BTreeMap clones metadata on edit, and history is unbounded. This is a known limitation, not a claim of persistent O(log n) edits. Next choose and benchmark a persistent tree/Rope plus stable node index, versioned operations and bounded history. No C++ comparator yet.

## ADR 0002: dependencies

Rust crate: standard library only, Cargo workspace. No lockfile generated since Cargo not available. Python reference pins observed direct package versions in requirements-reference.txt (markdown-it-py MIT, python-docx MIT, lxml BSD-style, Pillow MIT-CMU/HPND-style; exact dependency/license inventory still must be audited from installed metadata). Python only validates algorithmic behavior, not install size. Full transitive SBOM, approved license check and release-size diff not yet completed.

## Executed tests

See test-log.txt: 11 tests passed. These are unit/structure tests, NOT entire v0.3 gates. Generated fixtures include heading, Chinese text, table, image, header. No real user documents or Microsoft Word used. `examples/` includes a simple generated DOCX, imported project and byte-identical export. `benchmark.json` contains raw timings of five iterations for a synthetic 1000-paragraph headless case; not representative of 100-page rich documents or UI performance.

| Gate | Status | Evidence / missing |
|---|---|---|
| A01/A02 | blocked | Rust source provided; compile/tests not run; no unified converter/transaction integration. |
| A03 | not-run | Metadata map clone and unbounded history known limitations. |
| S01/S02 | blocked | Rust release and complete SBOM absent; no install measurement. |
| T01–T04 | partial | Small parser subset, Chinese and IDs; no full CommonMark/GFM, front matter, nested directives, stable edit ranges. |
| T05 | pass (generated fixture) | test_unchanged; byte equality. |
| T06 | partial | test_patch_preserves_parts: all non-main parts byte-equal and unchanged body nodes canonical-XML equal; no real Word open, edits limited to one plain run. |
| T07 | partial | test_new_roundtrip: headings, basic inline bold/italic, pagebreak; no page styles, images or tables generation from MD. |
| T08–T19 | not-run | No layout, rich image editing, tables or concurrency implementation. |
| T20 | partial | Untouched opaque blocks preserved, edits rejected; no complete OPC dependency graph validation. |
| T21 | not-run | No revision/range editing. |
| T22 | partial | DTD, traversal, duplicate ID, unknown directive tests; size limits present; no fuzzing, full relationship graph, signature/encryption corpus, symlink race hardening. |
| T23 | partial | Output collision rejected and source integrity verified; no crash/disk-full injection, full atomic durability, external edit locking or concurrent import recovery. |
| T24 | blocked | No Word and no renderer. |
| Remaining A/S/P gates | not-run | No desktop build, IPC, layout, resource audit or interaction measurements. |

## Important restrictions

- Only Transitional DOCX with `word/document.xml` path. Original XML outside the main part retained byte-identically; modified main part is reserialized by lxml, not byte-preserved. No-op copies entire original byte-for-byte. Real relationship graph validation and Word repair detection are still required.
- Imported images, tables and unsupported objects appear as opaque markers, not fully editable Markdown. Assets not extracted yet; original ZIP holds them. Text previews in source-map.json are not authoritative editing fields. Plain MD creation rejects advanced features rather than silently dropping them. Inline links, tables, YAML, sections, images, complex runs and multiline blocks remain unsupported. The reference does not implement all CommonMark semantics or IDs that survive external reorder.
- Source-map verification against original detects tampering in mapped fields; it is not a cryptographic trust boundary. Export checks Markdown snapshot before writing a new output, not a full concurrency lock. No automatic merge. Import/CLI are not sandboxed. Do not use untrusted or sensitive files as production inputs yet.
- Full Office feature matrix P/I/E/X/V/A remains to be built. All old gates are retained verbatim under docs/spec-v0.3/. No feature or platform scope removed.
