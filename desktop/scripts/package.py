"""Build an unsigned Windows internal preview. Arguments and paths work with native MSVC or LLVM-MinGW."""
from pathlib import Path
import argparse
import hashlib
import os
import shutil
import subprocess
import sys
import zipfile

ROOT = Path(__file__).resolve().parents[1]
os.chdir(ROOT)
parser = argparse.ArgumentParser()
parser.add_argument('--target', default='x86_64-pc-windows-msvc',
                    choices=['x86_64-pc-windows-msvc', 'x86_64-pc-windows-gnullvm'])
args = parser.parse_args()
target = args.target
if not shutil.which('makensis'):
    sys.exit('NSIS 3 makensis required on PATH')
subprocess.run(['cargo','build','--locked','--release','-p','performance-status','--target',target],check=True)
out = ROOT/'dist'
folder = out/'PerformanceStatus'
folder.mkdir(parents=True,exist_ok=True)
exe = Path(os.environ.get("CARGO_TARGET_DIR", ROOT/'target'))/target/'release/performance-status.exe'
shutil.copy2(exe,folder/'PerformanceStatus.exe')
shutil.copy2('scripts/README.txt',folder/'README.txt')
subprocess.run([sys.executable,'scripts/notices.py',target,folder/'THIRD-PARTY.txt'],check=True)
subprocess.run(['makensis','/V3' if os.name=='nt' else '-V3','scripts/setup.nsi'],check=True)
prefix='PerformanceStatus-0.1.0-Windows-x64'
archive=out/(prefix+'-Portable.zip')
with zipfile.ZipFile(archive,'w',zipfile.ZIP_DEFLATED,compresslevel=9) as z:
    for name in ('PerformanceStatus.exe','README.txt','THIRD-PARTY.txt'):
        z.write(folder/name,'PerformanceStatus/'+name)
with zipfile.ZipFile(archive) as z:
    assert z.testzip() is None
    assert z.read('PerformanceStatus/PerformanceStatus.exe')==exe.read_bytes()
with (out/'SHA256SUMS.txt').open('w',encoding='ascii',newline='\n') as sums:
    for file in [out/(prefix+'-Setup.exe'),archive]:
        print(hashlib.sha256(file.read_bytes()).hexdigest(),file.name,sep='  ',file=sums)
print((out/'SHA256SUMS.txt').read_text())
