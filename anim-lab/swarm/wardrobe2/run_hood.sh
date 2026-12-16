rm -f hood_shape.json hood_cuts.json
python -c "import json,hoodfit as F; open('hood_shape.json','w').write(json.dumps(F.SHAPE0))"
python -u -B hoodfit.py colour > hood_colour.log 2>&1 &&
python - <<'PY'
import re
# the shape search uses the fitted limits
s=open('hoodfit.py').read()
if 'FITTED' not in s:
    s=s.replace("def shape_job(shape):\n    setup(); return shape, [measure(c, shape, CUTS[c]) for c in WEARERS]",
    "def fitted(c):   # FITTED limits once there are any\n    f = HERE / 'hood_cuts.json'\n    return json.loads(f.read_text())[c] if f.exists() else CUTS[c]\n\ndef shape_job(shape):\n    setup(); return shape, [measure(c, shape, fitted(c)) for c in WEARERS]")
    open('hoodfit.py','w').write(s)
PY
python -u -B hoodfit.py shape 12 > hood_shape.log 2>&1 &&
python -u -B hoodfit.py colour > hood_colour.log 2>&1
tail -n 1 hood_shape.log; cat hood_colour.log
