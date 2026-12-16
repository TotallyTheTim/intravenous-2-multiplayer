import ljbc, io, contextlib
from ljdis import dis
z=ljbc.zipped()
out=io.StringIO()
def walk(p, path):
    with contextlib.redirect_stdout(out): dis(p, path)
    n=0
    for k in p['kgc']:
        if isinstance(k,dict) and 'bc' in k:
            walk(k, path+'.%d'%n); n+=1
import sys
walk(ljbc.parse(z.read(sys.argv[1])),'main')
print(out.getvalue())
