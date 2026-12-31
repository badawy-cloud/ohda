import sys, urllib.request
sys.path.insert(0, "/home/hatch/workspace/custom-connectors/custom.github/bin")
sys.path.insert(0, "/opt/muse/skills/custom-connector-setup/bin")
from github_api import call
from dynamic_credentials import add_surrogate_to_request, read_json_response
for run in (53029410863, 53029410952):
    st, d, _ = call("GET", f"/repos/badawy-cloud/ohda/actions/runs/{run}/jobs")
    for j in d.get("jobs", []):
        print(run, j["id"], j["name"], j["conclusion"],
              [(s["name"], s["conclusion"]) for s in j.get("steps", []) if s["conclusion"] == "failure"])
        if j["conclusion"] == "failure":
            req = urllib.request.Request(
                f"https://api.github.com/repos/badawy-cloud/ohda/actions/jobs/{j['id']}/logs")
            req.add_header("Accept", "application/vnd.github+json")
            add_surrogate_to_request(req, "custom.github", allowed_hosts=["api.github.com"])
            try:
                with urllib.request.urlopen(req, timeout=60) as r:
                    txt = r.read().decode(errors="replace")
            except Exception as e:
                txt = f"ERR {e}"
            lines = [l for l in txt.splitlines() if any(k in l for k in
                     ("Error", "error:", "FAILED", "failed", "Exception", "Expected", "Actual", "Some tests"))]
            print("\n".join(lines[-40:]))
