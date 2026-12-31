import sys, time
sys.path.insert(0, "/home/hatch/workspace/custom-connectors/custom.github/bin")
from github_api import call
sha = "d19c9659f2a54b348bbf494cc4d6ca72451bf56d"
for i in range(40):
    st, d, _ = call("GET", "/repos/badawy-cloud/ohda/actions/runs?per_page=15")
    runs = [r for r in d.get("workflow_runs", []) if r["head_sha"] == sha]
    print(time.strftime("%H:%M:%S"), [(r["name"], r["status"], r["conclusion"]) for r in runs], flush=True)
    if runs and all(r["status"] == "completed" for r in runs) and len(runs) >= 3:
        for r in runs:
            print("FINAL", r["id"], r["name"], r["conclusion"], r["html_url"])
        break
    time.sleep(30)
