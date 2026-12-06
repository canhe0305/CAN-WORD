#ifndef CAN_ENGINE_H
#define CAN_ENGINE_H

#ifdef __cplusplus
extern "C" {
#endif

/// Analyze Markdown in-process via Rust can-format + can-layout (A4 pagination).
/// Caller must free the returned JSON string with can_engine_free_string.
char *can_engine_analyze_markdown(const char *md_utf8);

/// Export Markdown to DOCX in-process via Rust can-format + can-ooxml.
/// Caller must free the returned JSON string with can_engine_free_string.
char *can_engine_export_docx(const char *md_utf8, const char *assets_root, const char *out_docx);

/// Import DOCX into a project directory (document.md, assets/*, .can/original.docx) in-process.
/// Caller must free the returned JSON string with can_engine_free_string.
char *can_engine_import_docx(const char *docx_path, const char *out_project_dir);

/// Free a string returned by any can_engine_* function.
void can_engine_free_string(char *ptr);

#ifdef __cplusplus
}
#endif

#endif
