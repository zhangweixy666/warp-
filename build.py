"""Assemble the standalone installer and synchronize its README digest."""
import hashlib
import re
import subprocess
import sys
from pathlib import Path

root = Path(__file__).resolve().parent
src = root / 'src'
script = (src / 'bootstrap.sh.in').read_text()
for name in ('manager', 'singbox'):
    text = (src / (name + '.py')).read_text()
    compile(text, name, 'exec')
    slot = '@@' + name + '@@\n'
    if script.count(slot) != 1:
        raise SystemExit('Invalid template: ' + name)
    script = script.replace(slot, text)
subprocess.run(['sh', '-n'], input=script, text=True, check=True)
digest = hashlib.sha256(script.encode()).hexdigest()
doc = root / 'README.md'
readme, n = re.subn(r'(?<=echo ")[a-f0-9]{64}(?=  \$f" \| sha256sum)', digest, doc.read_text())
if n != 1:
    raise SystemExit('README must have exactly one installer checksum')
for path, data in ((root / 'install-warp-alpine.sh', script), (doc, readme)):
    if '--check' in sys.argv:
        if path.read_bytes() != data.encode():
            raise SystemExit(f'{path.name} is stale: run python3 build.py')
    else:
        path.write_bytes(data.encode())
print(digest)
