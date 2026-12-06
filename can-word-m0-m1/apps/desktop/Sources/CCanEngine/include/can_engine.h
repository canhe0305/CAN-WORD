#ifndef CAN_ENGINE_H
#define CAN_ENGINE_H

#ifdef __cplusplus
extern "C" {
#endif

char *can_engine_analyze_markdown(const char *md_utf8);
char *can_engine_export_docx(const char *md_utf8, const char *assets_root, const char *out_docx);
char *can_engine_import_docx(const char *docx_path, const char *out_project_dir);
void can_engine_free_string(char *ptr);

#ifdef __cplusplus
}
#endif

#endif
