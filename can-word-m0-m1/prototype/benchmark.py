"""Small headless reference benchmark. Not representative of desktop latency."""
import json, platform, statistics, tempfile, time
from pathlib import Path
from docx import Document
import canword as c
with tempfile.TemporaryDirectory() as td:
    root=Path(td); src=root/'fixture.docx'; d=Document()
    for i in range(1000): d.add_paragraph(f'Paragraph {i}: 这是一段用于转换基准测试的中文文本。')
    d.save(src); samples={k:[] for k in ('import','unchanged_export','one_paragraph_export')}
    for n in range(5):
        p=root/f'p{n}'; t=time.perf_counter(); c.import_docx(src,p); samples['import'].append((time.perf_counter()-t)*1000)
        t=time.perf_counter(); c.export_project(p,root/f'copy{n}.docx'); samples['unchanged_export'].append((time.perf_counter()-t)*1000)
        md=p/'document.md'; md.write_text(md.read_text().replace('Paragraph 500:','Edited 500:',1)); t=time.perf_counter(); c.export_project(p,root/f'edit{n}.docx'); samples['one_paragraph_export'].append((time.perf_counter()-t)*1000)
    print(json.dumps({'environment':platform.platform(),'python':platform.python_version(),'fixture_sha256':c.sha(src.read_bytes()),'fixture_bytes':src.stat().st_size,'paragraphs':1000,'runs':5,'samples_ms':samples,'median_ms':{k:statistics.median(v) for k,v in samples.items()},'limitations':'Python reference only; not 100-page rich fixture; no UI, rendering, Rust or Word timing.'},indent=2))
