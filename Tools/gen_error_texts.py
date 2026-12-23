#!/usr/bin/env python3
"""Erzeugt SlicerKit/Resources/error_texts.bin aus resources/hms von Bambu Studio (AGPL-3.0).

  python3 Tools/gen_error_texts.py <BambuStudio>/resources/hms SlicerCore/Sources/SlicerKit/Resources/error_texts.bin
"""
import collections, glob, json, os, re, sys, zlib

src, dst = sys.argv[1:3]
tables, actions = {}, collections.defaultdict(collections.Counter)
for f in sorted(glob.glob(os.path.join(src, "hms_de_*.json"))):
    data = json.load(open(f))["data"]
    tables[f[-8:-5]] = {kind: {e["ecode"].upper(): " ".join(e["intro"].split()) for e in data[key]["de"] if e["intro"].strip()}
                        for kind, key in (("h", "device_hms"), ("e", "device_error"))}
for f in sorted(glob.glob(os.path.join(src, "hms_action_*.json"))):
    for e in json.load(open(f))["data"]:
        actions[e["ecode"].upper()].update(set(e["actions"]))

# Für Drucker ohne eigene Tabelle (A1, P1, X1): häufigster Text, möglichst ohne Bezug auf eine von zwei Düsen
special = re.compile(r"recht|link|Hilfsextruder|Nebenextruder|Druckwerkzeug", re.I)
texts, index = [], {}
def ref(t):
    if t not in index:
        index[t] = len(texts)
        texts.append(t)
    return index[t]
base = {}
for kind in "he":
    count = collections.defaultdict(collections.Counter)
    for t in tables.values():
        for c, x in t[kind].items():
            count[c][x] += 1
    base[kind] = {c: ref(min(n, key=lambda x: (bool(special.search(x)), -n[x], len(x)))) for c, n in sorted(count.items())}
dev = {}
for p, t in tables.items():
    dev[p] = {kind: {c: ref(x) for c, x in t[kind].items() if texts[base[kind][c]] != x} for kind in "he"}

# Knöpfe in Bambu Studio: 8, 9, 34, 75 = Filament erneut versuchen, 7 = Filament kommt heraus
retry = sorted(c for c, a in actions.items() if a.keys() & {8, 9, 34, 75})
done = sorted(c for c, a in actions.items() if 7 in a)
raw = json.dumps({"texts": texts, "base": base, "dev": dev, "retry": retry, "done": done}, ensure_ascii=False, separators=(",", ":")).encode()
z = zlib.compressobj(9, zlib.DEFLATED, -15)
out = z.compress(raw) + z.flush()
open(dst, "wb").write(out)
print(f"{len(texts)} Texte, {len(base['h'])} Meldungen, {len(base['e'])} Druckfehler, {len(raw)//1024} KB, gepackt {len(out)//1024} KB")
for c in ("12008006", "12008005", "07008006", "07FF8006", "03008003"):
    print(c, texts[base["e"][c]], "| erneut" if c in retry else "")
