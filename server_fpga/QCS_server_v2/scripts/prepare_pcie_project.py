#!/usr/bin/env python3
"""Create an isolated copy of the commissioned XDMA project for QCS_server_v2."""
from pathlib import Path
import shutil


def copy_tree(source: Path, destination: Path) -> None:
    if destination.exists():
        shutil.rmtree(destination)
    shutil.copytree(source, destination)


def main() -> None:
    package = Path(__file__).resolve().parents[1]
    baseline_project = (package.parent / "QCS_server_v1" / "build" /
                        "integrated_project" / "build")
    project_name = "simplex_stage1_rxdiag_longwait"
    baseline_xpr = baseline_project / f"{project_name}.xpr"
    if not baseline_xpr.is_file():
        raise FileNotFoundError(f"Commissioned XDMA project not found: {baseline_xpr}")
    destination = package / "build" / "integrated_project" / "build"
    destination.mkdir(parents=True, exist_ok=True)
    shutil.copy2(baseline_xpr, destination / baseline_xpr.name)
    for suffix in ("srcs", "gen", "ip_user_files"):
        source = baseline_project / f"{project_name}.{suffix}"
        if source.is_dir():
            copy_tree(source, destination / source.name)
    print(destination / baseline_xpr.name)


if __name__ == "__main__":
    main()
