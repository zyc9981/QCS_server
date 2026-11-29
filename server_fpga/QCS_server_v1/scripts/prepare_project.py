"""Create an isolated build copy, leaving the commissioned server unchanged."""
import argparse
from pathlib import Path
import shutil
import xml.etree.ElementTree as ET

DEFAULT_BASELINE = Path('/home/zyc/QCS/QCS_integrated_controller/FPGA_HH_QSFP/'
    'clock_circuit_audit_20261101/commissioning/u24_clock_control_j17_output')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--baseline', type=Path, default=DEFAULT_BASELINE)
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    destination = root/'build/integrated_project'
    if not destination.exists():
        shutil.copytree(args.baseline/'integrated_project', destination)
    project = destination/'build/simplex_stage1_rxdiag_longwait.xpr'
    tree = ET.parse(project)
    tree.getroot().set('Path', str(project))
    for file in tree.iter('File'):
        path = file.get('Path', '')
        if path.endswith('.v') and '/rtl/' in path:
            replacement = root/'rtl'/Path(path).name
        elif path.endswith('.xdc') and '/constraints/' in path:
            replacement = root/'constraints'/Path(path).name
        else:
            continue
        if not replacement.is_file():
            raise FileNotFoundError(replacement)
        file.set('Path', str(replacement))
    for step in tree.iter('Step'):
        for hook in ('PreStepTclHook', 'PostStepTclHook'):
            step.attrib.pop(hook, None)
    tree.write(project, encoding='utf-8', xml_declaration=True)
    print(project)


if __name__ == '__main__':
    main()
