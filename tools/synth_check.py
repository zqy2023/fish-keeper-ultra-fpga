"""Elaborate, check and synthesize the restored Verilog with Yosys."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re
import subprocess
import sys

from build_quartus import DEPLOYMENT, PROJECT, TOP, digest, rtl_files

WRAPPER = "import sys; from yowasp_yosys import run_yosys; sys.exit(run_yosys(sys.argv[1:]))"

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path, default=DEPLOYMENT / "build" / "yosys")
    parser.add_argument("--cyclone-iv-map", action="store_true", help="Experimental Cyclone IV E mapping")
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    qsf = (PROJECT / "fishkeeper.qsf").read_text(encoding="utf-8")
    pin_pairs = re.findall(r"^set_location_assignment\s+(PIN_\d+)\s+-to\s+(\w+)\s*$", qsf, re.MULTILINE)
    if not pin_pairs or len({pin for pin, _ in pin_pairs}) != len(pin_pairs):
        raise RuntimeError("QSF pin list is empty or contains duplicate pins.")
    files = rtl_files()
    compile_step = (f"synth_intel -family cycloneive -nodsp -top {TOP}"
                    if args.cyclone_iv_map else f"synth -flatten -top {TOP}")
    script = ("read_verilog " + " ".join(files) + "; "
              f"hierarchy -check -top {TOP}; "
              f"{compile_step}; check -assert; stat; write_json synthesis.json")
    # Yosys WASI is sandboxed to its working directory. Build in a dedicated
    # ASCII-path checkout so all source and output names remain portable.
    source_paths = [Path(name) for name in rtl_files()]
    workspace = output / "work"
    workspace.mkdir()
    for relative in source_paths:
        destination = workspace / relative
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes((PROJECT / relative).read_bytes())
    with (output / "yosys.log").open("xb") as log:
        result = subprocess.run([sys.executable, "-c", WRAPPER, "-Q", "-p", script],
                                cwd=workspace, stdout=log, stderr=subprocess.STDOUT, check=False)
    if result.returncode:
        raise RuntimeError(f"Yosys synthesis failed. See {output / 'yosys.log'}.")
    top = json.loads((workspace / "synthesis.json").read_text(encoding="utf-8"))["modules"][TOP]
    ports = {name: signal["direction"] for name, signal in top["ports"].items()}
    if set(ports) != {name for _, name in pin_pairs}:
        raise RuntimeError("Top-level ports differ from the QSF pin list.")
    scope = ("experimental Yosys Cyclone IV E family mapping" if args.cyclone_iv_map
             else "generic flattened Yosys synthesis")
    result = {
        "status": "PASS",
        "scope": scope,
        "top": TOP,
        "port_count": len(ports),
        "port_pins": {name: pin for pin, name in pin_pairs},
        "logic_cells_by_type": dict(Counter(cell["type"] for cell in top["cells"].values())),
        "source_sha256": {name: digest(PROJECT / name) for name in files + ["fishkeeper.qsf", "fishkeeper.sdc"]},
        "bitstream_generated": False,
    }
    (output / "summary.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(result, indent=2))

if __name__ == "__main__":
    main()
