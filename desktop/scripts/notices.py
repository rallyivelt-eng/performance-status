"""Bundle license texts from the local Cargo cache for the target resolved by Cargo.lock."""
import os
import re
import subprocess
import sys
from pathlib import Path

target, dest = sys.argv[1:]
cache = Path(os.environ.get('CARGO_HOME', Path.home()/'.cargo'))/'registry/src'
tree = subprocess.check_output(['cargo','tree','--locked','-p','performance-status',
        '--target',target,'--prefix','none','--edges','normal','--format','{p} | {l}'],text=True)
packages = set()
for line in tree.splitlines():
    line = line.removesuffix(' (*)')
    if ' | ' not in line or (' (' in line.split(' | ')[0] and '(proc-macro)' not in line):continue
    nv, license = line.split(' | ',1)
    name, version, *_ = nv.split()
    packages.add((name,version[1:],license))
texts = {}
with Path(dest).open('w',encoding='utf-8') as f:
    print("Performance Status / Windows - third-party notices\nSlint desktop UI: #MadeWithSlint - https://slint.dev/\n",file=f)
    for name, version, license in sorted(packages):
        dirs=list(cache.glob(f"*/{name}-{version}"))
        if not dirs:raise SystemExit(f"Missing crate: {name} {version}")
        folder=dirs[0]
        print(f"{name} {version} | {license} | https://crates.io/crates/{name}/{version}",file=f)
        for file in sorted(folder.iterdir()):
            if not re.match('license|licence|notice|copyright|copying',file.name,re.I):continue
            for src in ([file] if file.is_file() else sorted(file.glob('*'))):
                if not src.is_file() or src.suffix in ('.png','.svg'):continue
                data=src.read_text(encoding='utf-8',errors='replace').strip()
                texts.setdefault(data,[]).append(f'{name} {version} / {src.name}')
    for text, owners in texts.items():
        print('\n'+'-'*64+'\n'+'\n'.join(owners)+'\n\n'+text,file=f)
print(len(packages),'dependencies,',len(texts),'distinct notices')
