"""Hash the completed image and the corresponding source snapshot."""
import hashlib
import json
from pathlib import Path

root = Path(__file__).resolve().parents[1]
required = [root/'artifacts'/name for name in ('QCS_server_v1.bit', 'QCS_server_v1.ltx')]
for path in required:
    if not path.is_file():
        raise FileNotFoundError(path)
files = required + sorted((root/'rtl').glob('*.v')) + sorted((root/'constraints').glob('*.xdc'))
manifest = {'sha256': {str(path.relative_to(root)): hashlib.sha256(path.read_bytes()).hexdigest()
                       for path in files}}
(root/'artifacts/manifest.json').write_text(json.dumps(manifest, indent=2)+'\n')
