import harness as H
from pathlib import Path
def test_world(world, finn_python):
    assert not world.failed
    b = world.tmp / "bin"
    H.make_wrappers(b, world.c)
    fh = world.tmp / "finnhome"; fh.mkdir()
    out = fh / "out"
    for args in (["user","add","tuser","--ttl","1d","--out",str(out)], ["user","list","tuser"], ["user","audit","tuser","--json"]):
        r = H.finn(world, finn_python, fh, *args, path_first=b)
        print(args[:2], r.rc, "\nOUT", r.out[:1500], "\nERR", H.scrub(r.err)[:800])
    print(sorted(p.name for p in out.iterdir()) if out.exists() else None)
