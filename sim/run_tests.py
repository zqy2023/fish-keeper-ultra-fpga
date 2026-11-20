#!/usr/bin/env python3
"""Run self-checking Fish Keeper Verilog benches without touching the source project."""

import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

SIM_DIR = Path(__file__).resolve().parent
PROJECT = SIM_DIR.parent / "project"


def start_tools(explicit_bin):
    suffix = ".exe" if os.name == "nt" else ""
    if explicit_bin:
        bin_dir = Path(explicit_bin).expanduser().resolve()
        iv = bin_dir / ("iverilog" + suffix)
        vv = bin_dir / ("vvp" + suffix)
    else:
        iv_path = shutil.which("iverilog")
        vv_path = shutil.which("vvp")
        if not (iv_path and vv_path):
            raise SystemExit("Icarus Verilog not found. Install it or pass --iverilog-bin.")
        iv, vv = Path(iv_path).resolve(), Path(vv_path).resolve()
    if not (iv.is_file() and vv.is_file()):
        raise SystemExit("iverilog and vvp must both exist in the selected tool directory.")
    env = os.environ.copy()
    env["PATH"] = os.pathsep.join([str(iv.parent), str(vv.parent), env.get("PATH", "")])
    return iv, vv, env


def copy_sources(source, destination):
    source = source / "rtl"
    if not (source / "fpga_oled_clock_top.v").is_file():
        raise SystemExit("Project directory must contain rtl/fpga_oled_clock_top.v: " + str(source.parent))
    verilog = sorted(source.rglob("*.v"))
    for item in verilog:
        target = destination / item.relative_to(source)
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(item, target)
    return sorted(p.relative_to(destination.parent).as_posix() for p in destination.rglob("*.v"))


def run_case(name, inputs, work, tools, report):
    iv, vv, env = tools
    executable = name + ".vvp"
    commands = [
        [str(iv), "-g2012", "-Wall", "-Wno-timescale", "-s", name, "-o", executable, *inputs],
        [str(vv), executable],
    ]
    logs = []
    passed = True
    for command in commands:
        print("$ " + " ".join([Path(command[0]).name, *command[1:]]), flush=True)
        try:
            process = subprocess.run(
                command, cwd=work, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                encoding="utf-8", errors="replace", timeout=120, check=False
            )
        except subprocess.TimeoutExpired as failure:
            text = failure.stdout or b""
            logs.append(text.decode("utf-8", errors="replace") if isinstance(text, bytes) else text)
            logs.append("FAIL timed out\n")
            passed = False
            break
        logs.append(process.stdout)
        if process.stdout:
            print(process.stdout, end="")
        if process.returncode != 0:
            logs.append("FAIL command exit code {}\n".format(process.returncode))
            passed = False
            break
    if passed and not any(line.startswith("PASS " + name + " ") for line in logs[-1].splitlines()):
        logs.append("FAIL no self-checking PASS marker\n")
        passed = False
    (report / (name + ".log")).write_text("".join(logs), encoding="utf-8")
    return {"case": name, "status": "PASS" if passed else "FAIL"}


def create_work(work_dir):
    if work_dir:
        work = Path(work_dir).expanduser().resolve()
        # Explicit work directories retain wave/compiler scratch. Never clear an existing folder.
        work.mkdir(parents=True, exist_ok=False)
        return work, None
    scratch = tempfile.TemporaryDirectory(prefix="fishkeeper_sim_")
    return Path(scratch.name), scratch


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--iverilog-bin", help="directory containing iverilog and vvp")
    parser.add_argument("--output", type=Path, help="fresh output directory; default is a dated directory in cwd")
    parser.add_argument("--work-dir", help="optional fresh working directory for intermediate binaries")
    args = parser.parse_args()

    tools = start_tools(args.iverilog_bin)
    moment = datetime.now(timezone.utc)
    report = (args.output or (Path.cwd() / ("fishkeeper_sim_" + moment.strftime("%Y%m%dT%H%M%S_%fZ")))).resolve()
    report.mkdir(parents=True, exist_ok=False)
    work, scratch = create_work(args.work_dir)
    try:
        for model in ("tb_controller.v", "tb_sensors.v", "tb_integration.v", "tb_oled_controls.v",
                      "models/sensor_models.v"):
            target = work / model
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(SIM_DIR / model, target)
        restored = copy_sources(PROJECT, work / "restored")
        tests = [
            ("tb_controller", ["restored/ctrl.v"]),
            ("tb_sensors", ["models/sensor_models.v", "restored/BH1750_CTRL.v",
                            "restored/ds18b20_dri.v", "restored/uart_byte_tx.v"]),
            ("tb_integration", ["models/sensor_models.v", *restored]),
            ("tb_oled_controls", ["restored/bcd_8421.v", "restored/key_filter.v", "restored/oled/cs13.v"]),
        ]
        version = subprocess.run(
            [str(tools[0]), "-V"], cwd=work, env=tools[2], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            encoding="utf-8", errors="replace", timeout=30, check=True
        ).stdout.splitlines()[0]
        print(version)
        results = [run_case(case, [case + ".v", *inputs], work, tools, report) for case, inputs in tests]
        hashes = sorted(set(file for case, inputs in tests for file in [case + ".v", *inputs]))
        summary = {
            "built_at_utc": moment.isoformat(),
            "scope": "digital Verilog simulation of the restored Fish Keeper Ultra design",
            "simulator": version,
            "status": "PASS" if all(test["status"] == "PASS" for test in results) else "FAIL",
            "tests": results,
            "sha256": {file: hashlib.sha256((work / file).read_bytes()).hexdigest() for file in hashes}
        }
        (report / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
        print("{}: {} benches. Logs in {}".format(summary["status"], len(results), report))
        return 0 if summary["status"] == "PASS" else 1
    finally:
        if scratch:
            scratch.cleanup()


if __name__ == "__main__":
    sys.exit(main())
