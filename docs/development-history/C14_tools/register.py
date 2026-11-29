#!/usr/bin/env python3
"""Mirror of NasiyahWorkspaceManager.writeFile semantics in Python: write inside source/ only, then record the new SHA-256 in workspace.json."""
import hashlib, json, sys
from pathlib import Path
root, rel, src = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3])
assert rel.startswith('android_app/lib/nasiyah/') and '..' not in rel
w = root/'nasiyah_workspaces/c12-zip-reader'; m = json.load(open(w/'workspace.json'))
data = src.read_bytes(); (w/'source'/rel).write_bytes(data); m['current'][rel] = hashlib.sha256(data).hexdigest()
(w/'workspace.json').write_text(json.dumps(m, indent=2))
