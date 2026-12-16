# which functions of a game file contain a given source line, with the instructions of the innermost one on that line
import ljbc, sys, struct, io, contextlib
from ljdis import dis
src = open(ljbc.__file__, encoding='utf-8').read()
src = src.replace("if dbg: r.uleb(); r.uleb()", "if dbg: first, num_ = r.uleb(), r.uleb()\n        else: first, num_ = 0, 0")
src = src.replace("r.i = end\n", "if not strip:\n            w = 1 if num_ < 256 else 2 if num_ < 65536 else 4\n            li = r.b[r.i:r.i + nbc * w] if dbg else b''\n            lines = [first + int.from_bytes(li[i:i+w], 'little') for i in range(0, len(li), w)]\n        else: lines = []\n        r.i = end\n")
src = src.replace("stack.append(dict(bc=bc, kgc=kgc, kn=kn, params=params))", "stack.append(dict(bc=bc, kgc=kgc, kn=kn, params=params, first=first, num=num_, lines=lines))")
m = {}; exec(compile(src, 'ljbc_l', 'exec'), m)
def walk(p, path):
    yield p, path
    n = 0
    for k in p['kgc']:
        if isinstance(k, dict) and 'bc' in k:
            yield from walk(k, path + '.%d' % n); n += 1
top = m['parse'](ljbc.zipped().read(sys.argv[1])); want = int(sys.argv[2])
for p, path in walk(top, 'main'):
    if p['first'] <= want <= p['first'] + p['num']:
        print('==', path, p['first'], p['first'] + p['num'], 'at line', [i for i, l in enumerate(p['lines']) if l == want])
        if path != 'main': dis(p, path)
