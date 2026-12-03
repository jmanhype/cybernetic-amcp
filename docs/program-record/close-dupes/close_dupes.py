#!/usr/bin/env python3
"""Close the 23 duplicate issues (#25-#47) in jmanhype/cybernetic-amcp.
Each gets a pointer comment to its kept twin (#2-#24), then closes with
state_reason=duplicate. Two spec comments are migrated to their kept twins first.
Jay approved 2026-11-23 19:46 CT."""
import json, subprocess, sys, pathlib

REPO = "jmanhype/cybernetic-amcp"
BASE = pathlib.Path("/home/hatch/workspace/cybernetic-amcp-audit/close-dupes")
results = {"migrated": [], "closed": [], "failed": []}

def gh_api(method, path, payload=None):
    cmd = ["gh", "api", path, "-X", method]
    inp = None
    if payload is not None:
        cmd += ["--input", "-"]
        inp = json.dumps(payload)
    r = subprocess.run(cmd, input=inp, capture_output=True, text=True)
    if r.returncode != 0:
        raise RuntimeError(f"{method} {path}: {r.stderr.strip()[:300]}")
    return json.loads(r.stdout) if r.stdout.strip() else {}

# 1) Migrate spec comments: #26 -> #3, #27 -> #4
for src, dst in [(26, 3), (27, 4)]:
    body = (BASE / f"comment-{src}.md").read_text()
    text = (f"Migrated from duplicate #{src} (closed 2026-11-23 as a duplicate of this issue) "
            f"so its added specs stay with the kept issue:\n\n{body}")
    try:
        c = gh_api("POST", f"repos/{REPO}/issues/{dst}/comments", {"body": text})
        results["migrated"].append({"from": src, "to": dst, "comment_id": c.get("id")})
        print(f"MIGRATED #{src} -> #{dst} comment {c.get('id')}")
    except Exception as e:
        results["failed"].append({"step": "migrate", "from": src, "to": dst, "error": str(e)})
        print(f"MIGRATE FAILED #{src} -> #{dst}: {e}")

# 2) Comment + close each duplicate
for n in range(25, 48):
    twin = n - 23
    comment = (f"Duplicate of #{twin}. The 2025-09-13 issue batch was filed twice; "
               f"this copy is closed in favor of #{twin}, where all tracking continues. "
               f"(Board cleanup, 2026-11-23.)")
    try:
        gh_api("POST", f"repos/{REPO}/issues/{n}/comments", {"body": comment})
        out = gh_api("PATCH", f"repos/{REPO}/issues/{n}",
                     {"state": "closed", "state_reason": "duplicate"})
        ok = out.get("state") == "closed" and out.get("state_reason") == "duplicate"
        results["closed"].append({"issue": n, "twin": twin, "verified_state_reason": ok})
        print(f"CLOSED #{n} -> twin #{twin} (state_reason=duplicate verified: {ok})")
    except Exception as e:
        results["failed"].append({"step": "close", "issue": n, "error": str(e)})
        print(f"CLOSE FAILED #{n}: {e}")

(BASE / "results.json").write_text(json.dumps(results, indent=2))
print(json.dumps({k: len(v) for k, v in results.items()}))
sys.exit(1 if results["failed"] else 0)
