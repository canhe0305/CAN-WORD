#!/usr/bin/env python3
"""Executable conversion oracle, NOT production Rust implementation.
Strict supported subset: one-line headings/paragraphs, bold/italic, pagebreak;
import opaque objects, no-op copies, single plain-run paragraph replacement.
"""
import argparse, hashlib, io, json, os, re, shutil, stat, tempfile, zipfile
from pathlib import Path, PurePosixPath
from lxml import etree as E
from markdown_it import MarkdownIt
from docx import Document
from docx.shared import Mm
W='http://schemas.openxmlformats.org/wordprocessingml/2006/main'; NS={'w':W}; XML='http://www.w3.org/XML/1998/namespace'
Q=lambda n:f'{{{W}}}{n}'
ID=re.compile(r'<!-- can:id=([A-Za-z0-9_-]+) -->\Z')
OPAQUE=re.compile(r'::opaque\[([A-Za-z0-9_-]+)\]\Z')
MAX=64*1024*1024; MAX_FILES=4096
MD=MarkdownIt('commonmark', {'html':False})
class Reject(Exception): pass
def require(x,msg):
    if not x: raise Reject(msg)
def sha(b): return hashlib.sha256(b).hexdigest()
def esc(t): return re.sub(r'([\\`*_{}\[\]()#+.!|>~<-])',r'\\\1',t)
def xml(b):
    require(not re.search(br'<!\s*(DOCTYPE|ENTITY)',b,re.I),'DTD/entity forbidden')
    p=E.XMLParser(resolve_entities=False,no_network=True,load_dtd=False,huge_tree=False,remove_blank_text=False)
    root=E.fromstring(b,p); require(not root.getroottree().docinfo.doctype,'DTD forbidden'); return root

def package(raw):
    require(len(raw)<=MAX,'compressed package limit')
    out={}
    with zipfile.ZipFile(io.BytesIO(raw)) as z:
        infos=z.infolist(); require(len(infos)<=MAX_FILES,'ZIP entry limit'); require(sum(i.file_size for i in infos)<=MAX,'ZIP expansion limit')
        for i in infos:
            n=i.filename; p=PurePosixPath(n)
            require(n and not p.is_absolute() and '..' not in p.parts and '\\' not in n and ':' not in n and '\x00' not in n and not (i.flag_bits&1) and not stat.S_ISLNK(i.external_attr>>16),'unsafe ZIP entry: '+n)
            require(n not in out,'duplicate ZIP entry: '+n)
            require(not n.lower().endswith('vbaproject.bin') and not n.startswith('_xmlsignatures/'),'macro/signature not supported')
            out[n]=z.read(i)
    require('[Content_Types].xml' in out and '_rels/.rels' in out and 'word/document.xml' in out,'not supported DOCX package')
    for n,b in out.items():
        if n.endswith(('.xml','.rels')): xml(b)
    require(b'macroEnabled' not in out['[Content_Types].xml'],'macro-enabled document unsupported')
    root=xml(out['word/document.xml']); require(root.tag==Q('document'),'only Transitional WordprocessingML supported')
    require(root.find(Q('body')) is not None,'missing body')
    return out,root

def atomic_new(p,b):
    p=Path(p); require(p.parent.is_dir(),'output parent must exist'); require(not p.exists() and not p.is_symlink(),'output exists; refusing overwrite')
    fd,tmp=tempfile.mkstemp(dir=p.parent,prefix='.can-')
    try:
        with os.fdopen(fd,'wb') as f: f.write(b); f.flush(); os.fsync(f.fileno())
        os.link(tmp,p) # atomic creation, refuses concurrent existing output
    finally: os.unlink(tmp)

def plain_inline(text):
    tokens=MD.parseInline(text)[0].children or []; result=[]; bold=italic=0
    for t in tokens:
        if t.type=='strong_open': bold+=1
        elif t.type=='strong_close': bold-=1
        elif t.type=='em_open': italic+=1
        elif t.type=='em_close': italic-=1
        elif t.type=='text': result.append((t.content,bool(bold),bool(italic)))
        else: raise Reject('unsupported inline: '+t.type)
    return result

def parse_block(s):
    require('\n' not in s,'multiline block outside current subset')
    if s=='::pagebreak': return ('break',0,[])
    if OPAQUE.fullmatch(s): return ('opaque',0,[])
    h=re.fullmatch(r'(#{1,6}) (.+)',s)
    t=h.group(2) if h else s
    require(not re.match(r'\s*(?:::|:|---|```|~~~|>|[-+*] |\d+[.)] |\||<|!)',t),'unsupported block syntax')
    tokens=MD.parse(s)
    expected='heading_open' if h else 'paragraph_open'
    require(len(tokens)==3 and tokens[0].type==expected and tokens[1].type=='inline','unsupported block structure')
    # Avoid silently interpreting directive and other extended constructs as plain text.
    require(not re.search(r'(?<!\\)(?:\$|:\w+\[|\[\^|\{)',t),'unsupported extension')
    return ('heading' if h else 'paragraph',len(h.group(1)) if h else 0,plain_inline(tokens[1].content))

def parse_md(s, require_ids=False):
    require(len(s.encode('utf-8'))<=MAX,'Markdown limit'); s=s.replace('\r\n','\n')
    out=[]; pending=None; used=set()
    for chunk in re.split(r'\n[ \t]*\n',s.strip('\n')):
        if not chunk.strip(): continue
        lines=chunk.split('\n'); m=ID.fullmatch(lines[0])
        if m:
            require(pending is None,'consecutive IDs'); pending=m.group(1); lines=lines[1:]
            if not lines: continue
        require(not require_ids or pending is not None,'imported blocks require explicit IDs')
        body='\n'.join(lines); kind,level,runs=parse_block(body)
        bid=pending or f'p-{len(out)+1:06d}'; pending=None
        require(bid not in used,'duplicate ID: '+bid); used.add(bid)
        out.append(dict(id=bid,source=body,kind=kind,level=level,runs=runs))
    require(pending is None,'dangling ID'); return out

def get_run(r):
    if r.tag!=Q('r') or any(c.tag not in (Q('rPr'),Q('t')) for c in r): return None
    rp=r.find(Q('rPr')); text=r.findall(Q('t'))
    if len(text)!=1: return None
    if rp is not None:
        if any(c.tag not in (Q('b'),Q('i')) or c.get(Q('val'),'true') not in ('1','true','on') for c in rp): return None
    return (text[0].text or '',rp is not None and rp.find(Q('b')) is not None,rp is not None and rp.find(Q('i')) is not None)

def inspect_block(el,bid):
    opaque=lambda: (f'::opaque[{bid}]',False)
    if el.tag!=Q('p') or any(c.tag not in (Q('pPr'),Q('r')) for c in el): return opaque()
    ppr=el.find(Q('pPr')); lev=0
    if ppr is not None:
        if any(c.tag!=Q('pStyle') for c in ppr): return opaque()
        style=ppr.find(Q('pStyle'))
        if style is not None:
            m=re.fullmatch(r'Heading([1-6])',style.get(Q('val'),''))
            if not m and style.get(Q('val'))!='Normal': return opaque()
            if m: lev=int(m.group(1))
    rr=el.findall(Q('r'))
    if len(rr)==1 and len(rr[0])==1 and rr[0][0].tag==Q('br') and rr[0][0].get(Q('type'))=='page': return ('::pagebreak',False)
    runs=[get_run(r) for r in rr]
    if not runs or any(r is None for r in runs) or any(not r[0] or '\n' in r[0] or r[0]!=r[0].strip() and (r[1] or r[2]) for r in runs): return opaque()
    parts=[]
    for t,b,i in runs:
        v=esc(t); marker='***' if b and i else '**' if b else '*' if i else ''
        parts.append(marker+v+marker)
    source=('#'*lev+' ' if lev else '')+''.join(parts)
    try:
        _,_,rt=parse_block(source)
        # Validate text and per-character formatting through the actual parser.
        flat=lambda rs:[(c,b,i) for t,b,i in rs for c in t]
        if flat(rt)!=flat(runs): return opaque()
    except Reject: return opaque()
    editable=len(rr)==1 and not runs[0][1] and not runs[0][2] and rr[0].find(Q('rPr')) is None
    return source,editable

def import_docx(src,project):
    raw=Path(src).read_bytes(); parts,root=package(raw); body=root.find(Q('body')); project=Path(project)
    require(not project.exists(),'project exists'); require(project.parent.is_dir(),'project parent must exist')
    mapping=[]; chunks=[]
    for ix,el in enumerate(body):
        if el.tag==Q('sectPr'): continue
        bid=f'p-{ix+1:06d}'; source,editable=inspect_block(el,bid)
        chunks.append(f'<!-- can:id={bid} -->\n{source}')
        mapping.append(dict(id=bid,index=ix,source=source,editable=editable,preview=''.join(el.xpath('.//w:t/text()',namespaces=NS)),xmlSha=sha(E.tostring(el,method='c14n'))))
    md='\n\n'.join(chunks)+'\n' if chunks else ''
    tmp=Path(tempfile.mkdtemp(dir=project.parent,prefix='.can-import-'))
    try:
        (tmp/'.can').mkdir(); (tmp/'document.md').write_text(md,encoding='utf-8'); (tmp/'.can/original.docx').write_bytes(raw)
        (tmp/'.can/source-map.json').write_text(json.dumps({'originalSha':sha(raw),'nodes':mapping,'format':'experimental-0.0.1'},ensure_ascii=False,indent=2),encoding='utf-8')
        require(not project.exists(),'project appeared during import'); tmp.rename(project)
    finally:
        if tmp.exists(): shutil.rmtree(tmp)
    return {'mode':'import','blocks':len(mapping),'opaque':sum(n['source'].startswith('::opaque') for n in mapping),'originalSha':sha(raw)}

def export_project(project,out):
    project=Path(project); raw=(project/'.can/original.docx').read_bytes(); manifest=json.loads((project/'.can/source-map.json').read_text()); require(sha(raw)==manifest['originalSha'],'original hash mismatch')
    parts,root=package(raw); body=root.find(Q('body')); nodes=manifest['nodes']; mdpath=project/'document.md'; md=mdpath.read_bytes(); blocks=parse_md(md.decode(),True)
    expected=[(ix,el) for ix,el in enumerate(body) if el.tag!=Q('sectPr')]
    require(len(expected)==len(nodes),'source map length mismatch')
    for (ix,el),n in zip(expected,nodes):
        bid=f'p-{ix+1:06d}'; source,editable=inspect_block(el,bid)
        require((n['id'],n['index'],n['source'],n['editable'],n['xmlSha'])==(bid,ix,source,editable,sha(E.tostring(el,method='c14n'))),'source map mismatch')
    require([b['id'] for b in blocks]==[n['id'] for n in nodes],'strict: insertion/deletion/reordering unsupported')
    changed=[]
    for b,n in zip(blocks,nodes):
        if b['source']==n['source']: continue
        require(n['editable'],'strict: unsupported edit '+n['id'])
        oldkind,oldlev,_=parse_block(n['source']); require((b['kind'],b['level'])==(oldkind,oldlev),'strict: paragraph kind change unsupported')
        require(all(not bold and not ital for _,bold,ital in b['runs']),'strict: new formatting unsupported in imported paragraph')
        el=body[n['index']]; t=el.find(f'{Q("r")}/{Q("t")}'); text=''.join(v for v,_,_ in b['runs']); t.text=text
        if text!=text.strip(): t.set(f'{{{XML}}}space','preserve')
        changed.append(n['id'])
    require(mdpath.read_bytes()==md,'source changed during export')
    if not changed: result=raw
    else:
        parts['word/document.xml']=E.tostring(root,encoding='UTF-8',xml_declaration=True,standalone=True)
        f=io.BytesIO()
        with zipfile.ZipFile(f,'w',zipfile.ZIP_DEFLATED) as z:
            for n,b in parts.items(): z.writestr(n,b)
        result=f.getvalue(); package(result)
    atomic_new(out,result); return {'mode':'export','changed':changed,'sha256':sha(result),'originalSha':sha(raw)}

def new_docx(mdpath,out):
    blocks=parse_md(Path(mdpath).read_text(encoding='utf-8')); d=Document(); s=d.sections[0]; s.page_width=Mm(210); s.page_height=Mm(297); s.top_margin=s.bottom_margin=s.left_margin=s.right_margin=Mm(25)
    for b in blocks:
        require(b['kind']!='opaque','opaque object requires original package')
        if b['kind']=='break': d.add_page_break(); continue
        p=d.add_paragraph(style=f'Heading {b["level"]}' if b['kind']=='heading' else 'Normal')
        for text,bold,italic in b['runs']:
            r=p.add_run(text); r.bold=True if bold else None; r.italic=True if italic else None
    f=io.BytesIO(); d.save(f); raw=f.getvalue(); package(raw); atomic_new(out,raw); return {'mode':'new','blocks':len(blocks),'sha256':sha(raw)}

def main():
    p=argparse.ArgumentParser(description=__doc__); sp=p.add_subparsers(dest='cmd',required=True)
    for cmd,args in [('import',['src','project']),('export',['project','out']),('new',['md','out']),('validate',['md']),('inspect',['src'])]:
        q=sp.add_parser(cmd)
        for a in args:q.add_argument(a)
    a=p.parse_args()
    try:
        if a.cmd=='import': r=import_docx(a.src,a.project)
        elif a.cmd=='export':r=export_project(a.project,a.out)
        elif a.cmd=='new':r=new_docx(a.md,a.out)
        elif a.cmd=='validate':r={'blocks':parse_md(Path(a.md).read_text())}
        else:
            parts,root=package(Path(a.src).read_bytes()); r={'parts':list(parts),'blocks':len(root.find(Q('body')))}
        print(json.dumps(r,ensure_ascii=False,indent=2)); return 0
    except (Reject,OSError,ValueError,zipfile.BadZipFile,E.XMLSyntaxError,KeyError) as e:
        print(json.dumps({'severity':'error','message':str(e)},ensure_ascii=False),file=__import__('sys').stderr); return 2
if __name__=='__main__': raise SystemExit(main())
