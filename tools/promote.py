"""Make IV3 blocks shared code: python tools/promote.py FILE LINE...  (LINE = a start line from tools/blocks.py).
An --@iv3 line: its markers go, and the --@iv2 block right before it (the old IV2 version) is dropped.
An --@iv2 line: that whole block is dropped (IV2-only code the shared version replaces)."""
import re, sys
path, lines = sys.argv[1], {int(x) for x in sys.argv[2:]}
raw = open(path, "rb").read().decode("utf-8")
eol = "\r\n" if "\r\n" in raw else "\n"
L = raw.split(eol)
drop = set()
for n in lines:
    i = n - 1
    if re.match(r"\s*--@iv2 start\s*$", L[i]):
        j = i + 1
        while not re.match(r"\s*--@iv2 end\s*$", L[j]):
            j += 1
        drop |= set(range(i, j + 1))
        continue
    assert re.match(r"\s*--@iv3 start\s*$", L[i]), (n, L[i])
    j = i + 1
    while not re.match(r"\s*--@iv3 end\s*$", L[j]):
        j += 1
    drop |= {i, j}
    if i > 0 and re.match(r"\s*--@iv2 end\s*$", L[i - 1]):
        k = i - 1
        while not re.match(r"\s*--@iv2 start\s*$", L[k]):
            k -= 1
        drop |= set(range(k, i))
open(path, "wb").write(eol.join(l for x, l in enumerate(L) if x not in drop).encode("utf-8"))
print(f"{path}: {len(lines)} block(s) promoted")
