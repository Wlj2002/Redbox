"""Read the active Claude Code desktop index, or preview one selected local session."""
import json
import re
import sys
from pathlib import Path

HOME = Path.home()
ROOT = HOME / 'Library/Application Support/Claude'
UUID = r'[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}'
LOCAL = 'local_' + UUID


def owner():
    config = json.loads((ROOT / 'config.json').read_bytes())
    account, org = config.get('lastKnownAccountUuid'), config.get('lastActiveOrgUuid')
    if not all(isinstance(x, str) and re.fullmatch(UUID, x) for x in (account, org)):
        raise ValueError('signed out')
    return account + '/' + org


def session(file):
    if not re.fullmatch(LOCAL, file.stem) or file.is_symlink() or not file.is_file():
        return
    data = json.loads(file.read_bytes())
    if data.get('sessionId') != file.stem or any(data.get(k) for k in ('isArchived', 'sshConfig', 'transcriptUnavailable')):
        return
    return data


def listing(folder):
    result = []
    for f in folder.glob('local_*.json'):
        try:
            s = session(f)
            if not s:
                continue
            cwd = s.get('originCwd') or s.get('cwd') or ''
            title = (s.get('title') or '').strip() or '未命名会话'
            stamp = int(s.get('lastActivityAt') or s.get('createdAt') or 0)
            result.append(dict(id=f.stem, title=title[:600], project=Path(cwd).name, time=stamp//1000))
        except (ValueError, AttributeError, TypeError, OSError):
            continue
    return result


def latest_question(path, sid):
    # Only run after the user asks for a preview. Never return assistant or tool output.
    with path.open('rb') as f:
        end = f.seek(0, 2)
        start = max(0, end - 4096 * 1024)
        f.seek(start)
        if start:
            f.readline(4096 * 1024)
        for raw in reversed(f.read(4096 * 1024).splitlines()):
            if b'"user"' not in raw and b'"last-prompt"' not in raw:
                continue
            try:
                e = json.loads(raw)
            except (ValueError, UnicodeError):
                continue
            if not isinstance(e, dict) or e.get('sessionId') != sid or any(e.get(k) for k in ('isSidechain', 'isMeta', 'isCompactSummary')):
                continue
            if e.get('type') == 'last-prompt':
                text = e.get('lastPrompt')
            elif e.get('type') == 'user' and (e.get('message') or {}).get('role') == 'user':
                text = e['message'].get('content')
                if isinstance(text, list):
                    if any(x.get('type') == 'tool_result' for x in text):
                        continue
                    text = ' '.join(x.get('text','') for x in text if x.get('type')=='text')
            else:
                continue
            if isinstance(text, str):
                text = text.strip()
                if text and not re.match(r'^<[\w-]+>', text):
                    return text[:560] + ('…' if len(text)>560 else '')
    return ''


def preview(folder, desktop_id):
    if not re.fullmatch(LOCAL, desktop_id):
        return ''
    s = session(folder / (desktop_id+'.json'))
    sid = s and s.get('cliSessionId')
    if not sid or not re.fullmatch(UUID, sid):
        return ''
    projects = HOME / '.claude/projects'
    candidates = [p for p in projects.glob('*/'+sid+'.jsonl')
                  if not p.is_symlink() and not p.parent.is_symlink() and p.is_file()]
    if len(candidates)>1:
        names = {re.sub('[^a-zA-Z0-9]', '-', s.get(k) or '') for k in ('originCwd','cwd')}
        candidates = [p for p in candidates if p.parent.name in names]
    return latest_question(candidates[0],sid) if len(candidates)==1 else ''


if __name__ == '__main__':
    try:
        current = owner()
        directory = ROOT/'claude-code-sessions'/current
        if sys.argv[1:] == ['list']:
            out = {'items': listing(directory)}
        elif len(sys.argv) == 3 and sys.argv[1] == 'preview':
            out = {'text': preview(directory, sys.argv[2])}
        else:
            raise ValueError('unsupported')
        if current != owner():
            raise ValueError('changed')
        print(json.dumps(out, ensure_ascii=False))
    except (OSError, UnicodeError, ValueError, TypeError, AttributeError):
        sys.exit(1)
