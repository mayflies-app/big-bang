#!/usr/bin/env python3
"""Run the smallest relevant set of Big Bang native checks on a visible Mac."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import shlex
import signal
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
CLI = ROOT / "scripts/app.py"
TOOLS = ROOT / "Tests/Tools"
GROUPS = {
    "quick": ("reading",),
    "notes": ("transport", "switch"),
    "rendering": ("markdown", "layout", "streaming"),
    "settings": ("localization", "settings-input"),
    "selection": ("search", "shortcut", "menu", "notes-selection", "input"),
}
# The switch fixture already runs reading. Settings input includes the search,
# recorder and focus suites. Manual input includes the capture-focus checks.
GROUPS["all"] = tuple(case for name, group in GROUPS.items() if name != "quick" for case in group)
CASES = tuple(dict.fromkeys(case for group in GROUPS.values() for case in group))
EXTERNAL = set(GROUPS["selection"])
LOCAL = {
    "reading": ("--preset-switch-test", "--reading-only"),
    "markdown": ("--sticky-markdown-test",),
    "layout": ("--preset-layout-test",),
    "streaming": ("--sticky-streaming-test",),
    "notes-selection": ("--sticky-selection-test",),
}
LOOPBACK = {"transport": (), "switch": ("--preset-switch-test",),
            "input": ("--sticky-input-test",),
            "search": ("--via-search",), "menu": ("--via-menu",), "shortcut": ()}
NESTED_CHECKS = {"reading", "markdown", "streaming", "settings-input", "input"}


def validate_app(app):
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    binary = (app / "Contents/MacOS/BigBang").resolve(strict=True)
    if (not isinstance(info, dict) or app.suffix != ".app"
            or info.get("CFBundleIdentifier") != "app.mayfiles.BigBang" or info.get("CFBundleExecutable") != "BigBang"
            or info.get("CFBundlePackageType") != "APPL" or not binary.is_relative_to(app)
            or not binary.is_file() or not os.access(binary, os.X_OK)):
        raise ValueError(f"Expected a BigBang.app bundle at {app}")
    return binary, info.get("CFBundleShortVersionString")


def verify(name, report):
    data = json.loads(report.read_text())
    if not isinstance(data, dict):
        raise ValueError(f"Invalid report: {report}")
    # Flat reports carry counters and observations alongside boolean assertions.
    # Never count the overall result as an assertion or accept 1 as JSON true.
    if name in NESTED_CHECKS:
        checks = data.get("checks")
    else:
        checks = {k: v for k, v in data.items() if k != "passed" and isinstance(v, bool)}
    if not isinstance(checks, dict) or not checks:
        raise ValueError(f"Missing checks: {report}")
    failed = [key for key, value in checks.items() if value is not True]
    if data.get("passed") is True and not failed:
        return
    raise ValueError("Failed checks: " + (", ".join(failed[:10]) or str(report)))


def loopback_command():
    # Reuse the CLI's native SwiftPM configuration and cache. Building this test
    # product must never trigger a separate run of the entire offline suite.
    plan = json.loads(subprocess.check_output([CLI, "build", "--dry-run"], cwd=ROOT, timeout=30))
    for command in plan["commands"]:
        if command[:2] == ["swift", "build"] and command[-2:] == ["--product", "BigBang"]:
            return [*command[:-1], "BigBangFixture"]
    raise ValueError("Missing SwiftPM build in the app.py build plan")


def run(args, out):
    summary = {"group": args.group, "passed": False, "seconds": {}}
    step = "setup"
    started = time.monotonic()

    fixture_tmp = None

    def execute(name, command, timeout=120, report=None, env=None):
        nonlocal step
        step = name
        log = out / (name + ".log")
        print(f"  {name} …", end="", flush=True)
        start = time.monotonic()
        interrupted = False

        def stop_after_case(signum, frame):
            nonlocal interrupted
            interrupted = True
            print(" stopping after the current fixture cleans up …", flush=True)

        # The native fixture owns focus, preference and clipboard restoration.
        # Let it finish even if the operator presses Ctrl-C in the terminal.
        handlers = {s: signal.signal(s, stop_after_case) for s in (signal.SIGINT, signal.SIGTERM)} if report else {}
        try:
            with log.open("xb") as stream:
                proc = subprocess.run(command, cwd=ROOT, stdout=stream, stderr=subprocess.STDOUT,
                                      timeout=timeout, start_new_session=bool(report), env=env)
        finally:
            for sig, handler in handlers.items():
                signal.signal(sig, handler)
            summary["seconds"][name] = round(time.monotonic() - start, 2)
        if proc.returncode:
            summary["exitCode"] = proc.returncode
        if report and report.exists():
            verify(name, report)
        if proc.returncode:
            reason = (f"Exited with status {proc.returncode}" if proc.returncode > 0
                      else f"Terminated by signal {-proc.returncode}")
            raise ValueError(f"{reason}. See {log.name}")
        if report and not report.is_file():
            raise ValueError(f"Missing {report.name}. See {log.name}")
        if interrupted:
            raise ValueError("Interrupted after fixture cleanup")
        print(f" passed ({summary['seconds'][name]:.2f}s)", flush=True)
        return log

    try:
        cases = GROUPS.get(args.group, (args.group,))
        if args.app:
            app = args.app.resolve(strict=True)
        else:
            build = ROOT / "dist/acceptance-dev"
            execute("build", [CLI, "build", "--output", build], 900)
            app = build / "BigBang.app"
        step = "bundle"
        binary, version = validate_app(app)
        summary.update(app=str(app), version=version)
        if any(case in LOOPBACK for case in cases):
            step = "loopback"
            command = loopback_command()
            execute(step, command, 900)
            products = subprocess.check_output([*command, "--show-bin-path"], cwd=ROOT, text=True, timeout=30)
            runner = Path(products.strip()) / "BigBangFixture"
            if not runner.is_absolute() or not os.access(runner, os.X_OK):
                raise ValueError("Missing BigBangFixture in SwiftPM products")
        fixture = None
        if EXTERNAL.intersection(cases):
            fixture_tmp = tempfile.TemporaryDirectory(prefix="bigbang-native-")
            log = execute("fixture", [TOOLS / "build-external-selection-fixture.sh"],
                          env=dict(os.environ, TMPDIR=fixture_tmp.name))
            fixture = Path(log.read_text().strip().split("\n")[-1])
            if not fixture.is_absolute() or not (fixture / "Contents/MacOS/ExternalSelectionFixture").is_file():
                raise ValueError("External selection fixture was not built")
        for case in cases:
            folder = out / case
            if case == "localization":
                execute(case, [CLI, "test", "--native", "--case", case, "--app", app, "--output", folder],
                        260, folder / "localization-flow.json")
            elif case == "settings-input":
                execute(case, ["bash", TOOLS / "verify_native.sh", "--app", app, "--output", folder,
                               "--appearance", "standard", "--timeout-seconds", "140"], 300, folder / "native-input.json")
            else:
                folder.mkdir()
                report = folder / "report.json"
                if case in LOCAL:
                    command = [binary, *LOCAL[case]]
                    if case == "notes-selection":
                        command += ["--fixture-app", fixture]
                else:
                    command = [runner, "--app", binary, *LOOPBACK[case]]
                    if case in EXTERNAL:
                        command += ["--selection-fixture", fixture]
                execute(case, [*command, "--report", report], report=report)
        summary["passed"] = True
    except (OSError, ValueError, plistlib.InvalidFileException, subprocess.SubprocessError, KeyboardInterrupt) as exc:
        summary.update(failed=step, error=str(exc))
        print(f"\n{step} failed: {exc}\nInspect {out}", file=sys.stderr)
        if step in CASES:
            retry = ["./Tests/Tools/acceptance.py", step]
            if args.app:
                retry.extend(["--app", str(app)])
            print(f"Rerun just this case after fixing it: {shlex.join(retry)}", file=sys.stderr)
    finally:
        if fixture_tmp is not None:
            fixture_tmp.cleanup()
        summary["elapsed"] = round(time.monotonic() - started, 2)
        (out / "summary.json").write_text(json.dumps(summary, indent=2) + "\n")
    return 0 if summary["passed"] else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__,
        epilog="Quick uses no model service or clipboard writes. Keep the desktop idle for settings and selection. "
               "Settings uses the system clipboard for native editing. Selection uses a disposable pasteboard "
               "and needs Accessibility and input posting permission.")
    parser.add_argument("group", choices=tuple(GROUPS) + CASES, nargs="?", default="quick",
                        help="quick checks search, reading and follow-ups (default). Choose notes for loopback "
                             "requests, rendering for WebKit, settings for bilingual controls or selection for "
                             "external input. All runs the detailed groups once. You can also name a single case.")
    parser.add_argument("--app", type=Path, help="prebuilt BigBang.app (default: build once with scripts/app.py)")
    args = parser.parse_args()
    dist = ROOT / "dist"
    dist.mkdir(exist_ok=True)
    out = Path(tempfile.mkdtemp(prefix="acceptance-" + args.group + "-", dir=dist))
    print(f"Big Bang · {args.group} · {out}", flush=True)
    return run(args, out)


if __name__ == "__main__":
    sys.exit(main())
