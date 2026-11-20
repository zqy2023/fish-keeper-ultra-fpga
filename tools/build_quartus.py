"""Build the restored FPGA project in an isolated Quartus directory."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

DEPLOYMENT = Path(__file__).resolve().parents[1]
PROJECT = DEPLOYMENT / "project"
REVISION = "fishkeeper"
TOP = "fpga_oled_clock_top"

def rtl_files(project=PROJECT):
    qsf = project / f"{REVISION}.qsf"
    files = re.findall(r"^set_global_assignment\s+-name\s+VERILOG_FILE\s+(\S+)\s*$",
                       qsf.read_text(encoding="utf-8"), re.MULTILINE)
    if not files or len(set(files)) != len(files):
        raise RuntimeError("Quartus source list is empty or includes duplicates.")
    for name in files:
        path = Path(name)
        if path.is_absolute() or ".." in path.parts or not (project / path).is_file():
            raise RuntimeError(f"Invalid project source path: {name}")
    return files

def locate_quartus(supplied):
    name = "quartus_sh.exe" if os.name == "nt" else "quartus_sh"
    candidates = [supplied] if supplied else []
    if os.environ.get("QUARTUS_ROOTDIR"):
        installation = Path(os.environ["QUARTUS_ROOTDIR"])
        candidates.extend(str(installation / directory / name) for directory in ("bin64", "bin"))
    candidates.append(name)
    if os.name == "nt" and not supplied:
        candidates.append(str(Path("C:/intelFPGA_lite/23.1std/quartus/bin64") / name))
    for candidate in candidates:
        if candidate and Path(candidate).is_file():
            return str(Path(candidate).resolve())
        match = shutil.which(candidate) if candidate else None
        if match:
            return str(Path(match).resolve())
    raise FileNotFoundError("quartus_sh is unavailable. Install Quartus Prime Lite with Cyclone IV device support, then use --quartus-sh or set QUARTUS_ROOTDIR.")

def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--quartus-sh", help="Path to Quartus's compiler executable")
    parser.add_argument("--work-root", type=Path, help="ASCII-only scratch parent if the system temp path is not supported")
    parser.add_argument("--output", type=Path, default=DEPLOYMENT / "build" / "quartus", help="New directory for build outputs")
    parser.add_argument("--check-tool", action="store_true", help="Check project file list and Quartus version without compiling")
    args = parser.parse_args()
    files = rtl_files()
    compiler = locate_quartus(args.quartus_sh)
    version = subprocess.run([compiler, "--version"], check=True, capture_output=True, text=True, errors="replace").stdout.strip()
    print(version)
    if args.check_tool:
        print(f"{len(files)} Verilog source paths found. Device pack is checked by a full compile.")
        return
    output = args.output.resolve()
    scratch = (args.work_root or Path(tempfile.gettempdir())).resolve()
    if not str(scratch).isascii() or not scratch.is_dir():
        parser.error("Scratch parent must be an existing ASCII-only directory.")
    output.mkdir(parents=True, exist_ok=False)
    project_files = [f"{REVISION}.{extension}" for extension in ("qpf", "qsf", "sdc")] + files
    with tempfile.TemporaryDirectory(prefix="fishkeeper-", dir=scratch) as folder:
        project = Path(folder)
        for name in project_files:
            target = project / name
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(PROJECT / name, target)
        with (output / "quartus.log").open("xb") as log:
            result = subprocess.run([compiler, "--flow", "compile", REVISION, "-c", REVISION],
                                    cwd=project, stdout=log, stderr=subprocess.STDOUT, check=False)
        artifact_dir = project / "output_files"
        artifact_names = []
        for path in sorted(artifact_dir.glob(f"{REVISION}.*")):
            if path.name.endswith((".sof", ".fit.summary", ".map.summary", ".sta.summary",
                                   ".flow.rpt", ".fit.rpt", ".sta.rpt", ".asm.rpt", ".pin")):
                shutil.copyfile(path, output / path.name)
                artifact_names.append(path.name)
        if result.returncode or f"{REVISION}.sof" not in artifact_names:
            raise RuntimeError(f"Quartus did not produce a new .sof. See {output / 'quartus.log'}.")
    receipt = {
        "status": "compiled",
        "device": "EP4CE6E22C8",
        "top": TOP,
        "quartus_version": version,
        "source_sha256": {name: digest(PROJECT / name) for name in project_files},
        "artifact_sha256": {name: digest(output / name) for name in artifact_names},
        "hardware_tested": False,
    }
    (output / "build_receipt.json").write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")
    print(output / f"{REVISION}.sof")

if __name__ == "__main__":
    main()
