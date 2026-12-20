#!/usr/bin/env python3
"""Erzeugt SlicerKit/Resources/bambu_profiles.json aus den Bambu-Studio-Profilen.

Aufruf: gen_bambu_profiles.py <BambuStudio>/resources/profiles/BBL <project_settings.config> <ausgabe.json>
                              [<OrcaSlicer>/resources/profiles/OrcaFilamentLibrary]
Die Profile stammen aus Bambu Studio und optional aus der Filament-Bibliothek von OrcaSlicer
(beide AGPL-3.0). Es werden nur die Rohdaten übernommen (mit Vererbung), das Zusammenführen
erledigt die App zur Laufzeit. OrcaSlicer-Profile bekommen das Präfix „Orca/“, damit sich ihre
eigenen Basisprofile nicht mit denen von Bambu Studio überschneiden.
"""
import glob, json, os, sys

root, defaults_path, out_path = sys.argv[1:4]
orca_root = sys.argv[4] if len(sys.argv) > 4 else None

raw = {"machine": {}, "process": {}, "filament": {}}
models = []
for sub in raw:
    for p in glob.glob(os.path.join(root, sub, "**", "*.json"), recursive=True):
        try:
            d = json.load(open(p, encoding="utf-8"))
        except Exception:
            continue
        n = d.get("name")
        if not n:
            continue
        if d.get("type") == "machine_model":
            models.append(d)
            continue
        raw[sub][n] = d

# OrcaSlicer-Filamentbibliothek (eigene Basisprofile, daher mit Präfix)
ORCA = "Orca/"
if orca_root:
    for p in glob.glob(os.path.join(orca_root, "filament", "**", "*.json"), recursive=True):
        try:
            d = json.load(open(p, encoding="utf-8"))
        except Exception:
            continue
        n = d.get("name")
        if not n:
            continue
        d = dict(d)
        if d.get("inherits"):
            d["inherits"] = ORCA + d["inherits"]
        raw["filament"][ORCA + n] = d

def title(n):
    return (n[len(ORCA):] if n.startswith(ORCA) else n).split(" @")[0]

def compat(d):
    c = d.get("compatible_printers", [])
    return c if isinstance(c, list) else []

def chain(sub, name, acc):
    if name in acc[sub] or name not in raw[sub]:
        return
    d = raw[sub][name]
    acc[sub][name] = d
    if d.get("inherits"):
        chain(sub, d["inherits"], acc)
    for inc in d.get("include", []) or []:
        chain(sub, inc, acc)

acc = {"machine": {}, "process": {}, "filament": {}}
out_models = []
for m in sorted(models, key=lambda m: m["name"]):
    name = m["name"]
    variants = []
    for nz in str(m.get("nozzle_diameter", "0.4")).split(";"):
        mname = f"{name} {nz} nozzle"
        if mname not in raw["machine"] or raw["machine"][mname].get("instantiation") != "true":
            continue
        chain("machine", mname, acc)
        procs = sorted(n for n, d in raw["process"].items()
                       if d.get("instantiation") == "true" and mname in compat(d))
        fils = sorted(n for n, d in raw["filament"].items()
                      if d.get("instantiation") == "true" and mname in compat(d) and not n.startswith(ORCA))
        known = {title(f).lower() for f in fils}
        orca = sorted(n for n, d in raw["filament"].items()
                      if n.startswith(ORCA) and d.get("instantiation") == "true" and mname in compat(d)
                      and title(n).lower() not in known)
        fils += orca
        for p in procs: chain("process", p, acc)
        for f in fils: chain("filament", f, acc)
        md = raw["machine"][mname]
        variants.append({
            "nozzle": nz,
            "machine": mname,
            "processes": procs,
            "filaments": fils,
            "defaultProcess": md.get("default_print_profile", procs[0] if procs else ""),
            "defaultFilament": (md.get("default_filament_profile") or [fils[0] if fils else ""])[0],
        })
    if not variants:
        continue
    out_models.append({
        "name": name,
        "modelId": m.get("model_id", ""),
        "defaultBedType": m.get("default_bed_type", "Textured PEI Plate"),
        "unsupportedBedTypes": [s for s in m.get("not_support_bed_type", "").split(";") if s],
        "variants": variants,
    })

# Felder, die nur Bambu Studio braucht, weglassen (spart Platz)
drop = {"url", "description", "renamed_from", "setting_id"}
for sub in acc:
    for n, d in acc[sub].items():
        for k in list(d):
            if k in drop:
                del d[k]

defaults = json.load(open(defaults_path, encoding="utf-8"))
for k in ("machine_start_gcode", "machine_end_gcode", "layer_change_gcode", "time_lapse_gcode",
          "change_filament_gcode", "filament_start_gcode", "filament_end_gcode"):
    defaults.pop(k, None)

result = {"source": "Bambu Studio resources/profiles/BBL (AGPL-3.0)", "models": out_models,
          "orcaSource": "OrcaSlicer resources/profiles/OrcaFilamentLibrary (AGPL-3.0)" if orca_root else None,
          "defaults": defaults, **acc}
json.dump(result, open(out_path, "w", encoding="utf-8"), ensure_ascii=False, separators=(",", ":"))
orca_count = sum(1 for n in acc["filament"] if n.startswith(ORCA))
print(f"{len(out_models)} Modelle, {len(acc['machine'])} Maschinen, {len(acc['process'])} Prozesse, "
      f"{len(acc['filament'])} Filamente (davon {orca_count} aus OrcaSlicer), {os.path.getsize(out_path)//1024} KB")
