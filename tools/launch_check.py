#!/usr/bin/env python3
# Copyright (c) 2026 Murilo Marques Marinho
#
#    This file is part of sas_devel.
#
#    sas_devel is free software: you can redistribute it and/or modify
#    it under the terms of the GNU Lesser General Public License as published by
#    the Free Software Foundation, either version 3 of the License, or
#    (at your option) any later version.
#
#    sas_devel is distributed in the hope that it will be useful,
#    but WITHOUT ANY WARRANTY; without even the implied warranty of
#    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
#    GNU Lesser General Public License for more details.
#
#    You should have received a copy of the GNU Lesser General Public License
#    along with sas_devel.  If not, see <https://www.gnu.org/licenses/>.
"""Launch gate for the SmartArmStack workspace.

Loads every launch file of the packages like `ros2 launch` does, but starts no
program, and looks up every `ros2 launch` and `ros2 run` command of the
workspace's packages that is written in a file, such as a README or a compose
file. Reports what is not installed or cannot be loaded.

Run it from the repository root with the built workspace sourced.

Usage:  tools/launch_check.py
Exit:   0 everything can be launched, 1 something cannot.
"""

import os
import re
import sys
from pathlib import Path

from ament_index_python.packages import (
    PackageNotFoundError,
    get_package_prefix,
    get_package_share_directory,
)
from launch import LaunchContext
from launch.actions import ExecuteLocal
from launch.launch_description_sources import PythonLaunchDescriptionSource

# Packages of the teleoperation example that are not in this workspace.
OTHER_PACKAGES = {"sas_patient_side_manager", "sas_robot_kinematics_constrained_multiarm"}
# Launch files that are known to be broken, and why. An entry that is not needed any more is an error.
KNOWN = {
    "src/sas_kuka_control_template/launch/simulation_v2_kinematic_control_py_launch.py": (
        "its program, kinematic_control.py, is not in the package any more"
    ),
}
SKIP_DIRS = {".git", "build", "install", "log", "__pycache__", "pybind11", "Universal_Robots_Client_Library"}
SUFFIXES = {".md", ".yml", ".yaml", ".sh", ".py", ".cpp", ".hpp"}
# A command may continue on the next line. Names with a variable in them are left out.
COMMAND = re.compile(r"\bros2\s+(launch|run)\s+(?:\\\s+)?(\w+)\s+(?:\\\s+)?([\w.-]+)(?![\w.${-])")


def visit(entity, context):
    """Do what the launch service does with an entity and the ones inside it."""
    for child in entity.visit(context) or []:
        visit(child, context)


def find_launch_file(package, name):
    files = list(Path(get_package_share_directory(package)).rglob(name))
    if len(files) != 1:
        raise FileNotFoundError(f"{name} is {len(files)} times in the installed {package}")
    return str(files[0])


def check_launch_file(package, name):
    context = LaunchContext()
    visit(PythonLaunchDescriptionSource(find_launch_file(package, name)).get_launch_description(context), context)


def check_command(verb, package, name):
    if verb == "launch":
        find_launch_file(package, name)
    elif not os.access(Path(get_package_prefix(package)) / "lib" / package / name, os.X_OK):
        raise FileNotFoundError(f"{package} has no program {name}")


def text_files(folder):
    for path, folders, names in os.walk(folder):
        folders[:] = sorted(set(folders) - SKIP_DIRS)
        yield from (Path(path) / n for n in sorted(names) if Path(n).suffix in SUFFIXES or n.startswith("Dockerfile"))


def main():
    # Prepare the command line, the parameters and so on, but do not start the program.
    ExecuteLocal.execute = ExecuteLocal.prepare

    checks = []
    for file in sorted(Path("src").glob("*/launch/**/*launch.py")):
        checks.append((file, 1, check_launch_file, (file.parts[1], file.name)))
    launch_files = len(checks)
    for file in text_files("."):
        text = file.read_text(errors="replace")
        for command in COMMAND.finditer(text):
            if Path("src", command[2]).is_dir():
                checks.append((file, text.count("\n", 0, command.start()) + 1, check_command, command.groups()))

    problems = 0
    known = dict(KNOWN)
    for file, line, check, arguments in checks:
        try:
            check(*arguments)
        except PackageNotFoundError as e:
            package = e.args[0].split("'")[1]
            if package in OTHER_PACKAGES:
                print(f"{file}:{line}: skipped: needs {package}")
            else:
                problems += 1
                print(f"{file}:{line}: error: needs the package {package}, which is not installed")
        except Exception as e:
            if check is check_launch_file and str(file) in known:
                print(f"{file}:{line}: skipped: {known.pop(str(file))}")
                continue
            problems += 1
            print(f"{file}:{line}: error: {e}")
    for file in known:
        problems += 1
        print(f"{file}:1: error: it is gone or not broken any more, so remove it from KNOWN in {Path(__file__).name}")
    print(f"{launch_files} launch files and {len(checks) - launch_files} commands checked, {problems} problems")
    return 1 if problems or not launch_files else 0


if __name__ == "__main__":
    sys.exit(main())
