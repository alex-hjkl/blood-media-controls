"""Build examples as consumers without moving the library's standalone toolchain pin."""
from pathlib import Path
import shutil
import subprocess
import sys
import argparse
import re
import tempfile

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--bus", type=Path, help="test the unreleased property API from a local blood-bus checkout")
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
        shutil.copy(root / "tests/properties-next.blood.in", work / "src/linux/properties.blood")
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
    programs = [("app.demo.main", "demo"), ("app.main", "minimal")]
    if sys.platform == "linux":
        programs.append(("app.reactor.main", "reactor"))
    for entry, name in programs:
        binary = name + (".exe" if sys.platform == "win32" else "")
        blood("build", "--release" if args.release else "--dev", entry, "-o", str(out / binary))
