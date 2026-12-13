# managed: warp-alpine-v3
"""Transactional helpers for the optional sing-box module."""
import copy
import fcntl
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

ROOT = Path('/etc/sing-box')
BIN = '/usr/local/bin/sing-box'
NAMES = ('config.json', 'params.env', '.warp-route.json')
WARP = dict(type='socks', tag='warp', server='127.0.0.1', server_port=1080, version='5')


def atomic(p, data):
    if data is None:
        p.unlink(missing_ok=True)
        return
    with tempfile.NamedTemporaryFile(dir=p.parent, delete=False) as f:
        tmp = Path(f.name)
        try:
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
            os.replace(tmp, p)
        finally:
            tmp.unlink(missing_ok=True)


def read(directory):
    result = {}
    for name in NAMES:
        p = directory / name
        if p.is_symlink() or (p.exists() and not p.is_file()):
            raise ValueError('拒绝非常规文件: ' + name)
        result[name] = p.read_bytes() if p.exists() else None
    return result


def hashes(data):
    return {k: hashlib.sha256(v).hexdigest() if v is not None else None for k, v in data.items()}


def save(directory, data, kind):
    dest = directory / f'{kind}-{time.time_ns()}'
    dest.mkdir(mode=0o700)
    for name, value in data.items():
        atomic(dest / name, value)
    if read(dest) != data:
        raise OSError('备份回读不一致')
    atomic(dest / 'index.json', json.dumps(hashes(data)).encode())
    print('已备份:', dest)


def latest(directory):
    choices = [p for p in directory.glob('manual-*') if not p.is_symlink() and p.is_dir()]
    if not choices:
        raise ValueError('没有新版手动备份；旧备份保留，需人工核对')
    path = max(choices, key=lambda p: p.name)
    data = read(path)
    if hashes(data) != json.loads((path / 'index.json').read_bytes()):
        raise ValueError('备份校验失败')
    return data


def encode(obj):
    return (json.dumps(obj, ensure_ascii=False, indent=2) + '\n').encode()


def switch(old, cmd):
    new = dict(old)
    c = json.loads(old['config.json'])
    out = c.get('outbounds', [])
    tagged = [x for x in out if x.get('tag') == 'warp']
    route = c.get('route', {})
    state = old['.warp-route.json']
    if state is not None and (tagged != [WARP] or route.get('final') != 'warp'):
        raise ValueError('切换后配置已被外部修改，请手动核对')
    if cmd == 'on':
        if state is not None:
            return old
        if tagged or route.get('final') == 'warp':
            raise ValueError('保留已有 warp 出站；不接管旧版或外部配置')
        new['.warp-route.json'] = encode({'route': 'route' in c, 'out': 'outbounds' in c,
                                          'previous': {k: v for k, v in route.items() if k == 'final'}})
        c.setdefault('outbounds', []).append(copy.copy(WARP))
        c.setdefault('route', {})['final'] = 'warp'
    else:
        if state is None:
            if tagged or route.get('final') == 'warp':
                raise ValueError('无本项目切换记录，保留现有路由')
            return old
        meta = json.loads(state)
        out.remove(WARP)
        route.pop('final')
        route.update(meta['previous'])
        if not meta['route'] and not route:
            del c['route']
        if not meta['out'] and not out:
            del c['outbounds']
        new['.warp-route.json'] = None
    new['config.json'] = encode(c)
    return new


def rc(action):
    return subprocess.run(['rc-service', 'sing-box', action], capture_output=True, timeout=45).returncode == 0


def activate():
    if rc('restart') or rc('start'):
        time.sleep(1)
        if rc('status') and not subprocess.run(['pgrep', '-x', 'sing-box'], stdout=subprocess.DEVNULL).returncode:
            return
    raise RuntimeError('sing-box 未就绪')


def apply(cmd):
    directory = ROOT / 'backups'
    if directory.is_symlink():
        raise ValueError('拒绝链接备份目录')
    directory.mkdir(mode=0o700, exist_ok=True)
    old = read(ROOT)
    if cmd == 'restore':
        new = latest(directory)
    elif old['config.json'] is None:
        raise ValueError('缺少配置')
    elif cmd == 'backup':
        return save(directory, old, 'manual')
    else:
        new = switch(old, cmd)
        if new == old:
            print('无需切换')
            return
    with tempfile.TemporaryDirectory(dir=ROOT) as td:
        candidate = Path(td) / 'config.json'
        atomic(candidate, new['config.json'])
        subprocess.run([BIN, 'check', '-c', candidate], check=True, timeout=30)
    save(directory, old, 'before-' + cmd)
    running = rc('status')
    try:
        for k in NAMES:
            if old[k] != new[k]:
                atomic(ROOT / k, new[k])
        activate()
    except BaseException:
        try:
            for k in NAMES:
                if old[k] != new[k]:
                    atomic(ROOT / k, old[k])
            if running:
                activate()
            elif rc('status') and not rc('stop'):
                raise RuntimeError('无法停止新服务')
        except Exception as e:
            raise SystemExit('恢复失败，请检查最近的 before 备份: ' + str(e)) from e
        print('已恢复原配置与运行状态', file=sys.stderr)
        raise
    print('sing-box 操作完成，服务已就绪:', cmd)


if __name__ == '__main__':
    os.umask(0o077)
    if os.geteuid() or ROOT.is_symlink() or not ROOT.is_dir() or (ROOT / '.warp.lock').is_symlink():
        sys.exit('请检查权限和 sing-box 目录')
    if sys.argv[1:] not in (['backup'], ['restore'], ['on'], ['off']):
        sys.exit(2)
    with (ROOT / '.warp.lock').open('a') as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            apply(sys.argv[1])
        except BlockingIOError:
            sys.exit(7)
        except (ValueError, KeyError, TypeError, OSError, RuntimeError, subprocess.SubprocessError) as e:
            sys.exit('操作失败: ' + str(e))
