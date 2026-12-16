"""The pack's one-handed vault (UAL2 ClimbUp_1m) as it is against ours on a low wall:  python vaultgif.py"""
import json, subprocess, sys
import iktest
r = subprocess.run([sys.executable, str(iktest.RUNLUA), "rows.lua"], capture_output=True, text=True, cwd=iktest.HERE, timeout=60)
if r.returncode:
    raise SystemExit(r.stderr)
iktest.OUT.mkdir(exist_ok=True)
iktest.gif(iktest.OUT / "vault_onehand.gif", json.loads(r.stdout))
print(iktest.OUT / "vault_onehand.gif")
