#!/usr/bin/env python3
"""plq.py PLIST EXPR: evaluate EXPR over the plist as `d` with attribute access (d.Label, d.ProgramArguments[4], d.has("RunAtLoad")); prints the result. For tests."""
import plistlib, sys

class D(dict):
    def __getattr__(self, k): return wrap(self.get(k))
    def has(self, k): return k in self
def wrap(v):
    if isinstance(v, dict): return D({k: wrap(x) for k, x in v.items()})
    if isinstance(v, list): return [wrap(x) for x in v]
    return v
d = wrap(plistlib.load(open(sys.argv[1], "rb")))
print(eval(sys.argv[2]))
