import hashlib, io, sys, tempfile, unittest, zipfile
from pathlib import Path
from docx import Document
from PIL import Image
from lxml import etree as E
sys.path.insert(0,str(Path(__file__).resolve().parents[1]/'prototype'))
import canword as c
class Tests(unittest.TestCase):
    def setUp(self): self.t=tempfile.TemporaryDirectory(); self.p=Path(self.t.name)
    def tearDown(self): self.t.cleanup()
    def fixture(self):
        p=self.p/'source.docx'; d=Document(); d.add_heading('研究计划',1); d.add_paragraph('原始正文'); d.add_paragraph('保持不变'); d.add_table(rows=2,cols=2).cell(0,0).text='表格原文'; image=self.p/'photo.png'; Image.new('RGB',(32,32),'blue').save(image); d.add_picture(str(image)); d.sections[0].header.paragraphs[0].text='页眉'; d.save(p); return p
    def test_unchanged(self):
        src=self.fixture(); proj=self.p/'p'; info=c.import_docx(src,proj); self.assertEqual(info['opaque'],2); dest=self.p/'out.docx'; c.export_project(proj,dest); self.assertEqual(src.read_bytes(),dest.read_bytes())
    def test_patch_preserves_parts(self):
        src=self.fixture(); proj=self.p/'p'; c.import_docx(src,proj); md=proj/'document.md'; md.write_text(md.read_text().replace('原始正文','新的中文正文')); dest=self.p/'out.docx'; r=c.export_project(proj,dest); self.assertEqual(r['changed'],['p-000002']); a,ar=c.package(src.read_bytes()); b,br=c.package(dest.read_bytes()); self.assertEqual(a.keys(),b.keys()); self.assertTrue(all(a[k]==b[k] for k in a if k!='word/document.xml')); aa=ar.find(c.Q('body')); bb=br.find(c.Q('body')); self.assertEqual(len(aa),len(bb)); self.assertTrue(all(E.tostring(x,method='c14n')==E.tostring(y,method='c14n') for i,(x,y) in enumerate(zip(aa,bb)) if i!=1)); self.assertEqual(Document(dest).paragraphs[1].text,'新的中文正文')
    def test_new_roundtrip(self):
        md=self.p/'a.md'; md.write_text('# Research\n\n中文与 **bold** and *italic*\n\n::pagebreak\n\n尾段\n'); out=self.p/'a.docx'; c.new_docx(md,out); proj=self.p/'p'; c.import_docx(out,proj); a=c.parse_md(md.read_text()); b=c.parse_md((proj/'document.md').read_text(),True); self.assertEqual([(x['kind'],x['level'],x['runs']) for x in a],[(x['kind'],x['level'],x['runs']) for x in b])
    def test_refuse_opaque_edit(self):
        src=self.fixture(); proj=self.p/'p'; c.import_docx(src,proj); md=proj/'document.md'; md.write_text(md.read_text().replace('::opaque[p-000004]','replacement')); dest=self.p/'out.docx'; self.assertRaises(c.Reject,c.export_project,proj,dest); self.assertFalse(dest.exists())
    def test_refuse_overwrite(self):
        src=self.fixture(); proj=self.p/'p'; c.import_docx(src,proj); dest=self.p/'out.docx'; dest.write_bytes(b'keep'); self.assertRaises(c.Reject,c.export_project,proj,dest); self.assertEqual(dest.read_bytes(),b'keep')
    def test_refuse_duplicate_id(self):
        self.assertRaises(c.Reject,c.parse_md,'<!-- can:id=p1 -->\nA\n\n<!-- can:id=p1 -->\nB')
    def test_refuse_unknown_directive(self):
        self.assertRaises(c.Reject,c.parse_md,'::image[x]{width="45%"}')
    def test_refuse_zip_traversal(self):
        b=io.BytesIO(); z=zipfile.ZipFile(b,'w'); z.writestr('../bad','x'); z.close(); self.assertRaises(c.Reject,c.package,b.getvalue())
    def test_refuse_dtd(self): self.assertRaises(c.Reject,c.xml,b'<!DOCTYPE a [<!ENTITY x SYSTEM "file:///etc/passwd">]><a>&x;</a>')
    def test_source_map_tampering(self):
        src=self.fixture(); proj=self.p/'p'; c.import_docx(src,proj); path=proj/'.can/source-map.json'; s=path.read_text().replace('原始正文','其他'); path.write_text(s); self.assertRaises(c.Reject,c.export_project,proj,self.p/'out.docx')
    def test_refuse_deleted_anchor_block(self):
        src=self.fixture(); proj=self.p/'p'; c.import_docx(src,proj); md=proj/'document.md'; md.write_text(md.read_text().replace('<!-- can:id=p-000002 -->\n原始正文\n\n','')); self.assertRaises(c.Reject,c.export_project,proj,self.p/'out.docx')
if __name__=='__main__': unittest.main()
