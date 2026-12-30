"""Build examples as consumers without moving the library's standalone toolchain pin."""
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

root = Path(__file__).resolve().parents[1]
out = root / "build"
out.mkdir(exist_ok=True)
with tempfile.TemporaryDirectory() as tmp:
    work = Path(tmp)
    for folder in ("src", "native", "examples"):
        shutil.copytree(root / folder, work / folder)
    manifest = (root / "package.blood").read_text()
    pin = next(line for line in manifest.splitlines() if "toolchain:" in line)
    (work / "package.blood").write_text(manifest.replace(pin, ""))
    (work / "workspace.blood").write_text('Workspace { members: [".", "examples"], ' + pin.strip() + ' }\n')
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
        blood("build", *(sys.argv[1:] or ["--dev"]), entry, "-o", str(out / binary))
