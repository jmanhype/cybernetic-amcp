#!/usr/bin/env python3
"""Apply the dossier's audit verdicts as labels to the 39 kept issues.
Jay approved 2026-11-23 19:57 CT. Existing labels are preserved (add-only)."""
import json, subprocess, sys, pathlib

REPO = "jmanhype/cybernetic-amcp"
OUT = pathlib.Path("/home/hatch/workspace/cybernetic-amcp-audit/close-dupes/label-results.json")

LABELS = {
    "audit: built":        ("0e8a16", "Craft Anything audit 2026-11-23: implemented and working in the code"),
    "audit: partial":      ("fbca04", "Craft Anything audit 2026-11-23: core exists, materially incomplete or unwired"),
    "audit: stub":         ("d93f0b", "Craft Anything audit 2026-11-23: stub, simulated, or log-and-acknowledge only"),
    "audit: no-evidence":  ("b60205", "Craft Anything audit 2026-11-23: no implementation evidence found"),
    "audit: not-assessed": ("c5def5", "Craft Anything audit 2026-11-23: slice did not reach a final verdict"),
}

VERDICTS = {
    2:"partial",3:"partial",4:"partial",5:"partial",6:"partial",7:"partial",8:"partial",
    9:"partial",10:"no-evidence",11:"stub",12:"partial",13:"partial",14:"stub",15:"partial",
    16:"partial",17:"stub",18:"stub",19:"partial",20:"stub",21:"no-evidence",22:"no-evidence",
    23:"no-evidence",24:"partial",63:"partial",64:"partial",65:"partial",66:"partial",
    67:"partial",68:"partial",69:"not-assessed",70:"partial",71:"not-assessed",72:"partial",
    73:"partial",74:"not-assessed",76:"partial",77:"not-assessed",78:"partial",79:"partial",
}
assert len(VERDICTS) == 39

def gh_api(method, path, payload=None, ok_codes=(200, 201)):
    cmd = ["gh", "api", path, "-X", method]
    inp = None
    if payload is not None:
        cmd += ["--input", "-"]
        inp = json.dumps(payload)
    r = subprocess.run(cmd, input=inp, capture_output=True, text=True)
    return r

# 1) Create labels (422 = already exists -> patch instead to sync color/desc)
for name, (color, desc) in LABELS.items():
    r = gh_api("POST", f"repos/{REPO}/labels", {"name": name, "color": color, "description": desc})
    if r.returncode != 0:
        r2 = gh_api("PATCH", f"repos/{REPO}/labels/{name}", {"color": color, "description": desc})
        print(f"label {name}: existed, synced ({r2.returncode == 0})")
    else:
        print(f"label {name}: created")

# 2) Apply
results = {"applied": [], "failed": []}
for n, verdict in sorted(VERDICTS.items()):
    label = f"audit: {verdict}"
    r = gh_api("POST", f"repos/{REPO}/issues/{n}/labels", {"labels": [label]})
    if r.returncode == 0:
        names = [l["name"] for l in json.loads(r.stdout)]
        results["applied"].append({"issue": n, "label": label, "verified": label in names})
        print(f"#{n}: {label} (verified in response: {label in names})")
    else:
        results["failed"].append({"issue": n, "error": r.stderr.strip()[:200]})
        print(f"#{n}: FAILED {r.stderr.strip()[:200]}")

OUT.write_text(json.dumps(results, indent=2))
print(json.dumps({"applied": len(results["applied"]), "failed": len(results["failed"])}))
sys.exit(1 if results["failed"] else 0)
