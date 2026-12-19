#!/usr/bin/env python3
"""Run the deterministic Gearsystem Core and World suites with the standalone Luau CLI.

The production modules use Roblox ModuleScript paths. This harness copies the
sources to a temporary directory and rewrites only those import expressions to
Luau CLI relative requires. It does not emulate Roblox engine services.
"""

from __future__ import annotations

import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
CORE_RELATIVE = Path("src/ReplicatedStorage/Gearsystem/Core")
WORLD_RELATIVE = Path("src/ServerScriptService/Gearsystem/World")
TEST_MODULES = (
    "CartridgeHeaderTests",
    "MemoryTests",
    "SegaMapperTests",
    "BusTests",
    "IOPortBusTests",
    "MemoryControlTests",
    "ControllerPortsTests",
    "PSGTests",
    "VDPTests",
    "MachineTests",
    "Z80ALUTests",
    "Z80RegistersTests",
    "WorldSessionTests",
    "HouseRegistryTests",
    "HouseDiscoveryTests",
    "WorldSessionServiceTests",
    "FrameSurfaceTests",
    "EmulationRunnerTests",
    "SessionInputRouterTests",
    "SessionInputSenderTests",
    "SessionInputBindingsTests",
    "SessionInputClientBridgeTests",
    "SessionInputTimelineReplayerTests",
    "HouseSessionRuntimeTests",
    "StudioAudioStreamWriterAdapterTests",
    "Z80CPUTests",
)


def rewrite_core_imports(path: Path) -> None:
    source = path.read_text(encoding="utf-8")
    source = re.sub(
        r"^local Core = script\.Parent\s*\n",
        "",
        source,
        flags=re.MULTILINE,
    )
    source = re.sub(
        r'require\(\s*(?:Core|script\.Parent):WaitForChild\("([A-Za-z0-9_]+)"\)\s*\)',
        lambda match: f'require("./{match.group(1)}")',
        source,
    )
    if "script.Parent" in source or "Core:WaitForChild(" in source:
        raise RuntimeError(f"Untranslated Roblox module import in {path}")
    path.write_text(source, encoding="utf-8")


def rewrite_world_imports(path: Path) -> None:
    source = path.read_text(encoding="utf-8")
    source = re.sub(
        r"^local World = script\.Parent\s*\n",
        "",
        source,
        flags=re.MULTILINE,
    )
    source = re.sub(
        r'require\(\s*(?:World|script\.Parent):WaitForChild\("([A-Za-z0-9_]+)"\)\s*\)',
        lambda match: f'require("./{match.group(1)}")',
        source,
    )
    if "script.Parent" in source or "World:WaitForChild(" in source:
        raise RuntimeError(f"Untranslated World module import in {path}")
    path.write_text(source, encoding="utf-8")


def rewrite_test_imports(path: Path) -> None:
    source = path.read_text(encoding="utf-8")
    source = re.sub(
        r'^local ReplicatedStorage = game:GetService\("ReplicatedStorage"\)\s*\n',
        "",
        source,
        flags=re.MULTILINE,
    )
    source = re.sub(
        r'^local Core = ReplicatedStorage:WaitForChild\("Gearsystem"\)'
        r':WaitForChild\("Core"\)\s*\n',
        "",
        source,
        flags=re.MULTILINE,
    )
    source = re.sub(
        r'^local Core = game:GetService\("ReplicatedStorage"\)\s*\n'
        r'\s*:WaitForChild\("Gearsystem"\)\s*\n'
        r'\s*:WaitForChild\("Core"\)\s*\n',
        "",
        source,
        flags=re.MULTILINE,
    )
    source = re.sub(
        r'require\(\s*game:GetService\("ReplicatedStorage"\)\s*'
        r':WaitForChild\("Gearsystem"\)\s*'
        r':WaitForChild\("Core"\)\s*'
        r':WaitForChild\("([A-Za-z0-9_]+)"\)\s*\)',
        lambda match: (
            f'require("../{CORE_RELATIVE.as_posix()}/{match.group(1)}")'
        ),
        source,
    )
    source = re.sub(
        r'require\(\s*Core:WaitForChild\("([A-Za-z0-9_]+)"\)\s*\)',
        lambda match: (
            f'require("../{CORE_RELATIVE.as_posix()}/{match.group(1)}")'
        ),
        source,
    )
    source = re.sub(
        r'require\(\s*game:GetService\("ServerScriptService"\)\s*'
        r':WaitForChild\("Gearsystem"\)\s*'
        r':WaitForChild\("World"\)\s*'
        r':WaitForChild\("([A-Za-z0-9_]+)"\)\s*\)',
        lambda match: (
            f'require("../src/ServerScriptService/Gearsystem/World/{match.group(1)}")'
        ),
        source,
    )
    source = re.sub(
        r'require\(\s*game:GetService\("StarterPlayer"\)\s*'
        r':WaitForChild\("StarterPlayerScripts"\)\s*'
        r':WaitForChild\("Gearsystem"\)\s*'
        r':WaitForChild\("Interface"\)\s*'
        r':WaitForChild\("([A-Za-z0-9_]+)"\)\s*\)',
        lambda match: (
            f'require("../src/StarterPlayer/StarterPlayerScripts/Gearsystem/Interface/{match.group(1)}")'
        ),
        source,
    )
    if ('game:GetService("ReplicatedStorage")' in source
        or 'game:GetService("ServerScriptService")' in source
        or 'game:GetService("StarterPlayer")' in source
        or "Core:WaitForChild(" in source):
        raise RuntimeError(f"Untranslated Roblox test import in {path}")
    path.write_text(source, encoding="utf-8")


def make_cli_runner(path: Path) -> None:
    entries = ",\n".join(
        f'    {{"{name}", require("./{name}")}}' for name in TEST_MODULES
    )
    source = f"""-- Generated by tests/run_luau_cli_tests.py.
local suites = {{
{entries}
}}

for _, entry in ipairs(suites) do
    local suiteName = entry[1]
    local suite = entry[2]
    assert(type(suite.run) == "function", suiteName .. " must expose run()")
    assert(suite.run() == true, suiteName .. " did not complete successfully")
    print("[PASS] " .. suiteName)
end

print(string.format("All %d deterministic Gearsystem suites passed.", #suites))
"""
    path.write_text(source, encoding="utf-8")


def main() -> int:
    if len(sys.argv) != 2:
        print(
            "Usage: python3 tests/run_luau_cli_tests.py <path-to-luau>",
            file=sys.stderr,
        )
        return 2

    luau = Path(sys.argv[1]).expanduser()
    if not luau.is_absolute():
        luau = (ROOT / luau).resolve()
    if not luau.is_file():
        print(f"Luau interpreter not found: {luau}", file=sys.stderr)
        return 2

    with tempfile.TemporaryDirectory(prefix="gearssystem-luau-tests-") as temporary:
        staging = Path(temporary)
        shutil.copytree(ROOT / "src", staging / "src")
        shutil.copytree(ROOT / "tests", staging / "tests")

        core_dir = staging / CORE_RELATIVE
        for module_path in sorted(core_dir.glob("*.lua")):
            rewrite_core_imports(module_path)

        world_dir = staging / WORLD_RELATIVE
        for module_path in sorted(world_dir.glob("*.lua")):
            rewrite_world_imports(module_path)

        tests_dir = staging / "tests"
        for module_path in sorted(tests_dir.glob("*.lua")):
            if module_path.name != "RunCoreTests.lua":
                rewrite_test_imports(module_path)

        missing = [
            name for name in TEST_MODULES
            if not (tests_dir / f"{name}.lua").is_file()
        ]
        if missing:
            raise RuntimeError("Missing test modules: " + ", ".join(missing))

        runner_path = tests_dir / "RunCoreTestsCLI.lua"
        make_cli_runner(runner_path)
        subprocess.run([str(luau), str(runner_path)], cwd=staging, check=True)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
