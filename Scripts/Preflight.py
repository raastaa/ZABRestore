"""Check that the packaged client reaches the login prompt on a clean Mac.

No account, no credentials and no device. Only public dependency downloads.
"""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

with tempfile.TemporaryDirectory(prefix="ZABSession-") as tmp:
    root = Path(tmp)
    home = root / "private"
    home.mkdir(mode=0o700)
    job = subprocess.run(
        [str(Path(sys.argv[1]).resolve())],
        env={"HOME": str(home), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
             "TMPDIR": str(root), "GOTRACEBACK": "none", "LANG": "en_US.UTF-8"},
        stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
        cwd=root, timeout=720, check=True,
    )
    result = json.loads(job.stdout)
    if result.get("kind") != "login":
        reason = result.get("error")
        sys.exit("Public dependency check failed: " + (reason if reason in {"prepare", "runtime"} else "startup"))
    print("OK • ready for login, no account used")
