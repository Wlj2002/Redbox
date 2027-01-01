#!/usr/bin/env python3
"""Build a dependency-free, local-only browser edition from the shared editor."""
from pathlib import Path
import argparse

ROOT = Path(__file__).resolve().parents[1]
PLUGIN = ROOT / 'plugin'
PORTABLE = ROOT / 'Portable'


def replace(src, old, new):
    if src.count(old) != 1:
        raise RuntimeError('Expected a unique editor marker: ' + old[:64])
    return src.replace(old, new)


def omit(src, start, end):
    i = src.index(start)
    j = src.index(end, i + len(start))
    return src[:i] + src[j:]


def load(path):
    return path.read_text(encoding='utf-8')


def portable_editor():
    js = load(PLUGIN / 'redbox_editor.js')
    js = omit(js, 'const post=', 'const stage=')
    js = omit(js, 'function layout()', 'function sync()')
    js = omit(js, 'function exportImage(', 'function key(')
    js = omit(js, 'function startEditor(', "document.addEventListener('keyup'")
    js = omit(js, "document.addEventListener('keydown',active);", 'stage.onpointerdown=')
    js = omit(js, ",pin:'钉在桌面", '\n};')
    js = omit(js, '  pin:', '\n};')
    js = replace(js, 'const photo=new Image(), writing=', 'let photo=null;const writing=')
    js = replace(js, ' | ocr pin copy save | cancel choose', '')
    js = replace(js, "id==='ocr'?'OCR':", '')
    js = replace(js, ';B.ocr.disabled=ocrBusy;', ';')
    js = replace(js, ',ocrBusy=false', '')
    js = replace(js, "post('detect');", '')
    js = replace(js, "else if(id==='cancel'){post('cancel');return}", '')
    js = replace(js, "['choose','save','copy','pin','ocr']", "['save','copy']")
    js = replace(js, "else post('cancel');", "else backHome();")
    js = replace(js, "if(e.metaKey){", "if(e.metaKey || e.ctrlKey){")
    js = replace(js, "command('choose')", "command('copy')")
    js = replace(js, " hitTimer=setTimeout(()=>post('hit',{seq:token,x:p.x/W,y:p.y/H}),85);", '')
    js = replace(js, ' const token=seq;', '')
    js = replace(js, 'b.tabIndex=-1;b.setAttribute', 'b.tabIndex=0;b.setAttribute')
    js = replace(js, "if(!entry&&!locked)undo()", "if(F&&!entry&&!locked)undo()")
    js = replace(js, "e=>{e.preventDefault();if(F&&!entry&&!locked)", "e=>{if(!F||inDialog())return;e.preventDefault();if(!entry&&!locked)")
    js = replace(js, "if(e.target===document.body){", "if(F&&!inDialog()&&e.target===document.body){")
    js = replace(js, "post('ready');", load(PORTABLE / 'portable.js'))
    if 'post(' in js or 'window.webkit' in js:
        raise RuntimeError('Native bridge still present')
    return js


def build():
    page = load(PLUGIN / 'redbox_editor.html')
    page = replace(page, 'img-src data:;', 'img-src data: blob:; media-src blob:;')
    page = replace(page, '<style>', '<meta name="viewport" content="width=device-width,initial-scale=1">'
                   '<title>Redbox · 离线图片标注</title>\n<style>')
    page = replace(page, '</style>', load(PORTABLE / 'styles.css') + '\n</style>')
    page = replace(page, '<body>', '<body>\n' + load(PORTABLE / 'shell.html'))
    page = replace(page, '↩ 选择对话　Esc 退出', '回车复制　Esc 返回')
    modules = {'render': load(PLUGIN / 'redbox_render.js'),
               'edges': load(PLUGIN / 'redbox_edges.js'), 'editor': portable_editor()}
    for name, js in modules.items():
        if '</script' in js.lower():
            raise RuntimeError('Unexpected HTML boundary in ' + name)
        page = replace(page, '<!-- ' + name + ' -->', '<script>\n' + js + '\n</script>')
    return page


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('output', type=Path)
    path = parser.parse_args().output
    if path.suffix.lower() != '.html':
        parser.error('output must end in .html')
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(build(), encoding='utf-8')
    print('Built', path, path.stat().st_size, 'bytes')
