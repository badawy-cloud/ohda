#!/usr/bin/env python3
"""رفع مشروع عهدة إلى badawy-cloud/ohda عبر GitHub Git Data API."""
import base64, os, sys
sys.path.insert(0, os.path.expanduser("~/workspace/custom-connectors/custom.github/bin"))
from github_api import call

ROOT = os.path.expanduser("~/workspace/ohda-app")
REPO = "/repos/badawy-cloud/ohda"
SKIP_DIRS = {"build", "dist", ".dart_tool", ".git", "node_modules", ".wrangler", ".idea", "__pycache__"}
SKIP_FILES = {"local.properties", "key.properties", ".env", "GeneratedPluginRegistrant.java", ".flutter-plugins", ".flutter-plugins-dependencies"}

files = []
for dirpath, dirnames, filenames in os.walk(ROOT):
    dirnames[:] = [d for d in dirnames if d not in SKIP_DIRS]
    for fn in filenames:
        if fn in SKIP_FILES or fn.endswith((".iml", ".keystore", ".jks")):
            continue
        full = os.path.join(dirpath, fn)
        rel = os.path.relpath(full, ROOT)
        if rel.startswith("android/.gradle") or "/.cxx/" in rel:
            continue
        files.append((rel, full))
files.sort()
print(f"{len(files)} files", flush=True)
tree = []
for rel, full in files:
    with open(full, "rb") as f:
        content = base64.b64encode(f.read()).decode()
    status, data, _ = call("POST", f"{REPO}/git/blobs", {"content": content, "encoding": "base64"})
    if status != 201:
        print("blob failed", rel, status, data); sys.exit(1)
    mode = "100755" if rel.endswith("gradlew") else "100644"
    tree.append({"path": rel, "mode": mode, "type": "blob", "sha": data["sha"]})
status, data, _ = call("POST", f"{REPO}/git/trees", {"tree": tree})
assert status == 201, (status, data)
tree_sha = data["sha"]
parent = None
status, data, _ = call("GET", f"{REPO}/git/ref/heads/main")
if status == 200:
    parent = data["object"]["sha"]
body = {"message": sys.argv[1] if len(sys.argv) > 1 else "عهدة: تحديث", "tree": tree_sha}
if parent:
    body["parents"] = [parent]
status, data, _ = call("POST", f"{REPO}/git/commits", body)
assert status == 201, (status, data)
commit_sha = data["sha"]
if parent:
    status, data, _ = call("PATCH", f"{REPO}/git/refs/heads/main", {"sha": commit_sha})
else:
    status, data, _ = call("POST", f"{REPO}/git/refs", {"ref": "refs/heads/main", "sha": commit_sha})
assert status in (200, 201), (status, data)
print("DONE", commit_sha)
