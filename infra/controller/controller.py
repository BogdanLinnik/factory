#!/usr/bin/env python3
"""Factory controller: one polling pass (run from launchd). No inbound connections.

Picks the oldest open issue in the target repo that is labelled `factory:ready` + `role:<name>`,
authored by the owner, and runs the role agent for it. Public issue comments carry status only;
full agent output stays in the local run store (issues are public, results may hold client data).
"""
import fcntl, json, os, pathlib, re, subprocess, sys, time, urllib.parse

HOME = pathlib.Path.home()
WORK = HOME / "factory-work"
INFRA = pathlib.Path(__file__).resolve().parent.parent
CONTROL = pathlib.Path(os.environ.get("CONTROL_DIR", WORK / "factory-control"))
REPO = os.environ.get("FACTORY_REPO", "BogdanLinnik/storefront")
OWNER = REPO.split("/")[0]
STATE_DIR = WORK / "state"
STATE = STATE_DIR / "controller.json"
MAX_ATTEMPTS = 2
PAUSE_SECS = 1800
RUN_TIMEOUT = 3600


def log(**kw):
    print(json.dumps({"t": time.strftime("%Y-%m-%dT%H:%M:%S%z"), **kw}), flush=True)


def token():
    return subprocess.run([str(INFRA / "github" / "app-token.sh"), "controller"], check=True, capture_output=True, text=True).stdout.strip()


def api(tok, method, path, body=None):
    # curl uses the macOS trust store (python.org/Homebrew Python may lack CA certs); TLS stays verified.
    cmd = ["curl", "-sS", "--max-time", "30", "-X", method, "-w", "\n%{http_code}",
           "-H", f"Authorization: Bearer {tok}", "-H", "Accept: application/vnd.github+json",
           "-H", "Content-Type: application/json", f"https://api.github.com/repos/{REPO}{path}"]
    if body is not None:
        cmd += ["--data-binary", json.dumps(body)]
    p = subprocess.run(cmd, capture_output=True, text=True)
    out, _, code = p.stdout.rpartition("\n")
    if method == "DELETE" and code == "404":
        return None
    if not code.startswith("2"):
        raise RuntimeError(f"GitHub {method} {path} -> {code or p.stderr.strip()}")
    return json.loads(out) if out.strip() else None


def set_labels(tok, n, add=(), remove=()):
    for l in remove:
        api(tok, "DELETE", f"/issues/{n}/labels/{urllib.parse.quote(l, safe='')}")
    if add:
        api(tok, "POST", f"/issues/{n}/labels", {"labels": list(add)})


def load_state():
    try:
        return json.loads(STATE.read_text())
    except Exception:
        return {"issues": {}, "paused_until": 0}


def save_state(s):
    STATE.write_text(json.dumps(s, indent=1))


def infra_up():
    out = subprocess.run(["docker", "ps", "--format", "{{.Names}}"], capture_output=True, text=True).stdout.split()
    return "factory-gateway" in out and "factory-proxy" in out


def main():
    STATE_DIR.mkdir(parents=True, exist_ok=True)
    lock = open(STATE_DIR / "controller.lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return log(ev="skip", why="another pass is running")
    st = load_state()
    if time.time() < st.get("paused_until", 0):
        return log(ev="paused", until=st["paused_until"])
    if not infra_up():
        return log(ev="skip", why="gateway or proxy not running")
    tok = token()

    # stale `running` (a previous pass died): put it back or fail it by attempts
    for it in api(tok, "GET", "/issues?state=open&labels=factory:running&per_page=20"):
        n = str(it["number"])
        if st["issues"].get(n, {}).get("attempts", 0) >= MAX_ATTEMPTS:
            set_labels(tok, it["number"], ["factory:failed"], ["factory:running"])
        else:
            set_labels(tok, it["number"], ["factory:ready"], ["factory:running"])
        log(ev="recovered_stale", issue=it["number"])

    issues = api(tok, "GET", "/issues?state=open&labels=factory:ready&sort=created&direction=asc&per_page=20")
    for it in issues:
        if "pull_request" in it:
            continue
        n = it["number"]
        if it["user"]["login"] != OWNER or it.get("author_association") != "OWNER":
            log(ev="ignore", issue=n, why="not authored by owner")
            continue
        roles = [l["name"][5:] for l in it["labels"] if l["name"].startswith("role:")]
        if len(roles) != 1 or not re.fullmatch(r"[a-z-]+", roles[0]) or not (CONTROL / "profiles" / f"{roles[0]}.env").exists():
            set_labels(tok, n, ["factory:failed"], ["factory:ready"])
            api(tok, "POST", f"/issues/{n}/comments", {"body": "Controller: need exactly one valid `role:<name>` label."})
            continue
        role = roles[0]
        rec = st["issues"].setdefault(str(n), {"attempts": 0})
        rec["attempts"] += 1
        save_state(st)
        set_labels(tok, n, ["factory:running"], ["factory:ready"])
        prompt = (f"You are the {role} agent of a Squarespace-to-Shopify migration factory. "
                  f"Task from issue #{n} (written by the owner):\n\n{it['title']}\n\n{it['body'] or ''}\n\n"
                  "Work only inside /work. State your findings in your final reply.")
        log(ev="run", issue=n, role=role, attempt=rec["attempts"])
        try:
            p = subprocess.run([str(INFRA / "run-agent.sh"), role, prompt], capture_output=True, text=True, timeout=RUN_TIMEOUT)
            run_dir = pathlib.Path(p.stdout.strip().splitlines()[-1]) if p.stdout.strip() else None
        except subprocess.TimeoutExpired:
            run_dir = None
        res = {}
        if run_dir and (run_dir / "result.json").exists():
            try:
                res = json.loads((run_dir / "result.json").read_text())
            except Exception:
                pass
        ok = bool(res) and not res.get("is_error", False)
        text = (res.get("result") or "") + ((run_dir / "stderr.log").read_text()[:2000] if run_dir and (run_dir / "stderr.log").exists() else "")
        if not ok and re.search(r"usage limit|rate limit|limit reached|resets", text, re.I):
            st["paused_until"] = time.time() + PAUSE_SECS
            rec["attempts"] -= 1  # a subscription limit is not the candidate's fault
            set_labels(tok, n, ["factory:ready"], ["factory:running"])
            save_state(st)
            return log(ev="rate_limited", issue=n, paused_s=PAUSE_SECS)
        run_id = run_dir.name if run_dir else "none"
        status = "ok" if ok else "failed"
        api(tok, "POST", f"/issues/{n}/comments", {"body":
            f"Run `{run_id}` ({role}): **{status}** · turns {res.get('num_turns')} · attempt {rec['attempts']}/{MAX_ATTEMPTS}. "
            "Full output is stored in the local run store."})
        if ok:
            set_labels(tok, n, ["factory:done"], ["factory:running"])
        elif rec["attempts"] < MAX_ATTEMPTS:
            set_labels(tok, n, ["factory:ready"], ["factory:running"])
        else:
            set_labels(tok, n, ["factory:failed"], ["factory:running"])
        save_state(st)
        return log(ev="finished", issue=n, status=status)  # one issue per pass
    log(ev="idle")


if __name__ == "__main__":
    main()
