"""Read-only local session discovery. No network, credentials, or transcript text output."""
import datetime, glob, json, os, sqlite3, sys, subprocess
from pathlib import Path
HOME = Path.home()

def stamp(value):
    try:
        return datetime.datetime.fromisoformat(value.replace('Z', '+00:00')).timestamp()
    except (ValueError, AttributeError):
        return None

def reverse_events(path):
    # Walk backwards in bounded blocks: long tool calls may have no recent writes.
    with open(path, 'rb') as f:
        end = f.seek(0, 2)
        remainder = b''
        while end:
            begin = max(0, end - 131072)
            f.seek(begin)
            lines = (f.read(end - begin) + remainder).split(b'\n')
            remainder = lines.pop(0) if begin else b''
            for line in reversed(lines):
                try:
                    yield json.loads(line)
                except (ValueError, UnicodeDecodeError):
                    pass
            end = begin

def codex_sessions():
    db = HOME / '.codex/state_5.sqlite'
    if not db.exists():
        return []
    conn = sqlite3.connect(f'file:{db}?mode=ro', uri=True, timeout=1)
    conn.row_factory = sqlite3.Row
    result = []
    try:
        for row in conn.execute('SELECT id,title,rollout_path,created_at,tokens_used,model,cwd FROM threads WHERE archived=0 ORDER BY updated_at DESC'):
            tokens, started, active, lifecycle = None, None, False, False
            try:
                for event in reverse_events(row['rollout_path']):
                    if event.get('type') != 'event_msg':
                        continue
                    p = event.get('payload', {})
                    kind = p.get('type')
                    if kind == 'token_count' and tokens is None:
                        tokens = (p.get('info') or {}).get('total_token_usage', {}).get('total_tokens')
                    if not lifecycle and kind in ('task_started', 'task_complete', 'turn_aborted', 'task_cancelled'):
                        lifecycle = True
                        active = kind == 'task_started'
                        started = stamp(event.get('timestamp'))
                        if not active:
                            break
                    if lifecycle and tokens is not None:
                        break
            except OSError:
                continue
            if active:
                result.append(dict(id=row['id'], provider='Codex', title=row['title'] or Path(row['cwd']).name,
                    started=started or row['created_at'], tokens=tokens, status='Running', model=row['model'] or 'Codex'))
    finally:
        conn.close()
    return result

def claude_sessions():
    result = []
    for file in (HOME / '.claude/sessions').glob('*.json'):
        try:
            d = json.loads(file.read_text())
            pid = int(d['pid'])
            os.kill(pid, 0)
            # Check executable as well as PID to avoid stale records after PID reuse.
            command = subprocess.check_output(['/bin/ps', '-p', str(pid), '-o', 'comm='], text=True).strip()
            if 'claude' not in command.lower():
                continue
            sid = d['sessionId']
            paths = glob.glob(str(HOME / '.claude/projects' / '*' / (sid + '.jsonl')))
            usage, model = {}, 'Claude'
            for path in paths:
                for line in open(path):
                    try:
                        e = json.loads(line)
                        if e.get('type') == 'assistant':
                            m = e.get('message', {})
                            u = m.get('usage')
                            if u is not None:
                                # Streaming snapshots repeat message IDs; count each request once.
                                usage[m.get('id', e.get('uuid'))] = sum(int(u.get(k, 0) or 0) for k in
                                    ('input_tokens', 'cache_read_input_tokens', 'cache_creation_input_tokens', 'output_tokens'))
                            model = m.get('model', model)
                    except (ValueError, TypeError):
                        pass
            busy = d.get('status') == 'busy'
            started = (d.get('statusUpdatedAt') if busy else d.get('startedAt')) or d.get('startedAt')
            result.append(dict(id=sid, provider='Claude', title=d.get('name') or Path(d.get('cwd', '')).name or 'Claude session',
                started=started / 1000 if started else None, tokens=sum(usage.values()) if usage else None,
                status='Running' if busy else 'Idle', model=model, hostSessionId=d.get('hostSessionId')))
        except (OSError, ValueError, KeyError, subprocess.SubprocessError):
            continue
    return result

def snapshot():
    sessions, errors = [], {}
    for name, fetch in [('Claude', claude_sessions), ('Codex', codex_sessions)]:
        try:
            sessions.extend(fetch())
        except Exception as e:
            errors[name] = f'Local sessions unavailable: {type(e).__name__}. Try Refresh.'
    return dict(sessions=sorted(sessions, key=lambda s: (s['status'] != 'Running', s['started'] or 0)), errors=errors)

if __name__ == '__main__':
    print(json.dumps(snapshot()))
