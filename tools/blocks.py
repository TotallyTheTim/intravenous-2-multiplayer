"""List --@iv2/--@iv3 blocks of a src file: game, first line, length, first code line."""
import io, sys; sys.stdout = io.TextIOWrapper(sys.stdout.buffer, encoding="utf-8")
import re, sys
L = open(sys.argv[1], encoding="utf-8").read().splitlines()
i = 0
while i < len(L):
    m = re.match(r"\s*--@(iv2|iv3) start", L[i])
    if m:
        j = i + 1
        while not re.match(r"\s*--@%s end" % m.group(1), L[j]):
            j += 1
        print(m.group(1), i + 1, j - i - 1, (L[i + 1].strip() if j > i + 1 else "")[:110])
        i = j
    i += 1
