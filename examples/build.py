"""Build examples as consumers without moving the library's standalone toolchain pin."""
from pathlib import Path
import shutil
import subprocess
import sys
import argparse
import re
import tempfile

programs = {"demo": "app.demo.main", "minimal": "app.main"}
if sys.platform == "linux":
    programs["reactor"] = "app.reactor.main"

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--bus", type=Path, help="build against a local blood-bus checkout")
parser.add_argument("--only", choices=programs, help="build a single example")
parser.add_argument("--release", action="store_true")
args = parser.parse_args()
root = Path(__file__).resolve().parents[1]
out = root / "build"
out.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    for folder in ("src", "native", "examples"):
        shutil.copytree(root / folder, work / folder)
    manifest = (root / "package.blood").read_text()
    pin = next(line for line in manifest.splitlines() if "toolchain:" in line)
    members = ['"."', '"examples"']
    if args.bus:
        members.append('"bus"')
        shutil.copytree(args.bus / "src", work / "bus/src")
        shutil.copy(args.bus / "package.blood", work / "bus")
        manifest = re.sub(r'source: \.Git \{[^}]+\}, ', '', manifest)
    (work / "package.blood").write_text(manifest.replace(pin, ""))
    (work / "workspace.blood").write_text('Workspace { members: [' + ', '.join(members) + '], ' + pin.strip() + ' }\n')
    if args.bus:
        subprocess.run(["blood", "pkg", "lock"], cwd=work, check=True)
    else:
        shutil.copy(root / "package.lock", work)
    def blood(*args):
        subprocess.run(["blood", "--frozen", *args], cwd=work, check=True)
    blood("check")
    blood("lint")
    for name, entry in programs.items():
        if args.only and args.only != name:
            continue
        binary = name + (".exe" if sys.platform == "win32" else "")
        blood("build", "--release" if args.release else "--dev", entry, "-o", str(out / binary))
