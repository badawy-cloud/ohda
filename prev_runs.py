import sys
sys.path.insert(0, "/home/hatch/workspace/custom-connectors/custom.github/bin")
from github_api import call
st, d, _ = call("GET", "/repos/badawy-cloud/ohda/actions/runs?per_page=30")
for r in d.get("workflow_runs", []):
    print(r["created_at"], r["name"], r["head_sha"][:7], r["status"], r["conclusion"])
