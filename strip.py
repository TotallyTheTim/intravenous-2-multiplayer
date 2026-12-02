"""One source for IV2 and IV3. Edit <mod>/src; never edit the generated files/ folders.

    python strip.py               regenerate every target below (only changed files are written)
    python strip.py --selftest

Targets: coop/src -> coop/files (IV2) and ../iv3-mods/coop-iv3/files (IV3); pvp/src -> pvp/files and
../iv3-mods/pvp-iv3/files. Deploy, package, hot reload and the harness keep reading files/.

Markers (Lua comments, own line, any indent):
    --@iv2 start          --@iv3 start
    ...IV2-only...        ...IV3-only...
    --@iv2 end            --@iv3 end
    --@only iv3           first line of a file: the file ships only for that game
The other game's blocks and all marker lines become empty lines, so line numbers in crash logs match src.
"""
import pathlib, re, shutil, sys

ROOT = pathlib.Path(__file__).resolve().parent
TARGETS = {
    "coop": {"iv2": ROOT / "coop" / "files", "iv3": ROOT.parent / "iv3-mods" / "coop-iv3" / "files"},
    "pvp": {"iv2": ROOT / "pvp" / "files", "iv3": ROOT.parent / "iv3-mods" / "pvp-iv3" / "files"},
}
KEEP = {"agent"}  # harness command folder inside a files/ dir: never deleted by a sync
MARK = re.compile(rb"^[ \t]*--@(iv2|iv3) (start|end)[ \t]*\r?$")
ONLY = re.compile(rb"^[ \t]*--@only (iv2|iv3)[ \t]*\r?$")


def only_for(data):
    m = ONLY.match(data.split(b"\n", 1)[0])
    return m and m.group(1).decode()


def strip(data, game, name="?", drop_lines=False):
    """drop_lines=True removes the lines instead of blanking them (to compare against older copies)."""
    out, block = [], None
    for n, line in enumerate(data.splitlines(keepends=True), 1):
        body = line.rstrip(b"\r\n")
        eol = line[len(body):]
        m = MARK.match(body)
        if m:
            g, what = m.group(1).decode(), m.group(2)
            if what == b"start":
                if block:
                    raise SystemExit(f"{name}:{n}: --@{g} start inside --@{block} block")
                block = g
            else:
                if block != g:
                    raise SystemExit(f"{name}:{n}: --@{g} end without --@{g} start")
                block = None
            if not drop_lines:
                out.append(eol)
        elif n == 1 and ONLY.match(body):
            if not drop_lines:
                out.append(eol)
        elif block and block != game:
            if not drop_lines:
                out.append(eol)
        else:
            out.append(line)
    if block:
        raise SystemExit(f"{name}: --@{block} start never closed")
    return b"".join(out)


def render(mod, game, drop_lines=False):
    """{relative posix path: bytes} of the build."""
    src = ROOT / mod / "src"
    res = {}
    for p in sorted(src.rglob("*")):
        if not p.is_file():
            continue
        data = p.read_bytes()
        if p.suffix == ".lua":
            only = only_for(data)
            if only and only != game:
                continue
            data = strip(data, game, str(p.relative_to(src)), drop_lines)
        res[p.relative_to(src).as_posix()] = data
    return res


def write(files, out):
    """Write only what differs, delete files the build no longer has (except KEEP folders). Returns changed paths."""
    out = pathlib.Path(out)
    changed = []
    for rel, data in files.items():
        d = out / rel
        if d.exists() and d.read_bytes() == data:
            continue
        d.parent.mkdir(parents=True, exist_ok=True)
        tmp = d.with_name(d.name + ".strip_tmp")
        tmp.write_bytes(data)
        tmp.replace(d)
        changed.append(rel)
    if out.exists():
        for p in sorted(out.rglob("*"), reverse=True):
            rel = p.relative_to(out)
            if rel.parts[0] in KEEP:
                continue
            if p.is_file() and rel.as_posix() not in files:
                p.unlink()
                changed.append("-" + rel.as_posix())
            elif p.is_dir() and not any(p.iterdir()):
                p.rmdir()
    return changed


def sync(quiet=False):
    total = []
    for mod, games in TARGETS.items():
        for game, out in games.items():
            ch = write(render(mod, game), out)
            total += ch
            if ch and not quiet:
                print(f"{mod} -> {game}: {len(ch)} file(s): {', '.join(ch[:8])}{' ...' if len(ch) > 8 else ''}")
    return total


def selftest():
    src = b"a\n--@iv2 start\nb2\n--@iv2 end\n\t--@iv3 start\r\nb3\r\n\t--@iv3 end\nc\n"
    assert strip(src, "iv2") == b"a\n\nb2\n\n\r\n\r\n\nc\n"
    assert strip(src, "iv3") == b"a\n\n\n\n\r\nb3\r\n\nc\n"
    assert strip(src, "iv3", drop_lines=True) == b"a\nb3\r\nc\n"
    assert only_for(b"--@only iv3\nx") == "iv3" and only_for(b"x\n--@only iv3") is None
    assert strip(b"--@only iv3\nx\n", "iv3") == b"\nx\n"
    for bad in (b"--@iv2 start\n", b"--@iv2 end\n", b"--@iv2 start\n--@iv3 start\n"):
        try:
            strip(bad, "iv2")
            raise AssertionError(bad)
        except SystemExit:
            pass
    print("strip selftest ok")


if __name__ == "__main__":
    if sys.argv[1:] == ["--selftest"]:
        selftest()
    elif not sys.argv[1:]:
        n = len(sync())
        print(f"strip: {n} file(s) changed" if n else "strip: all up to date")
    else:
        sys.exit(__doc__)
