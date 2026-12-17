"""Meldryn against each model's own command-line tool: same words, model, thinking level, access and folder contents.
It spends your plans, so it needs --spend, and stops by itself once any plan has used --cap more points than at the start."""
import argparse, json, os, random, shutil, statistics, subprocess, sys, tempfile, time
sys.path.insert(0, os.path.dirname(__file__))
from tasks import TASKS

A = argparse.ArgumentParser()
A.add_argument("--spend", action="store_true"); A.add_argument("--selftest", action="store_true"); A.add_argument("--report")
A.add_argument("--models", default="claude:sonnet:medium,codex:gpt-6.2-sol:medium,grok:grok-4.7:medium")
A.add_argument("--tasks", default=",".join(TASKS)); A.add_argument("--trials", type=int, default=3)
A.add_argument("--cap", type=float, default=5); A.add_argument("--out", default="bench.jsonl"); A.add_argument("--sides", default="native,meldryn")
A.add_argument("--meldryn", help="the benchmark program, built by scripts/bench.sh"); A.add_argument("--home")
a = A.parse_args()

def which(n):
    for d in ("~/.local/bin", "~/.grok/bin", "/opt/homebrew/bin", "/usr/local/bin"):
        p = os.path.join(os.path.expanduser(d), n)
        if os.access(p, os.X_OK): return p

# --- plans: how much is used, as each tool says, without a message
def ask(cmd, lines, pick, secs=25):
    if not cmd[0]: return None
    p = subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, cwd=tempfile.gettempdir())
    import threading; t = threading.Timer(secs, p.kill); t.start()
    try:
        p.stdin.write("\n".join(lines) + "\n"); p.stdin.flush()
        for l in p.stdout:
            try: v = pick(json.loads(l))
            except (ValueError, KeyError, TypeError, AttributeError): continue
            if v is not None: return v
    finally: t.cancel(); p.kill(); p.wait()
def used():
    c = ask([which("claude"), "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--strict-mcp-config"],
            ['{"type":"control_request","request_id":"i","request":{"subtype":"initialize"}}', '{"type":"control_request","request_id":"u","request":{"subtype":"get_usage"}}'],
            lambda d: {k: w["utilization"] for k, w in d["response"]["response"]["rate_limits"].items() if k in ("five_hour", "seven_day") and w} if d["response"]["request_id"] == "u" else None)
    g = ask([which("codex"), "app-server"], ['{"id":1,"method":"initialize","params":{"clientInfo":{"name":"bench","version":"0.1"}}}', '{"method":"initialized"}', '{"id":2,"method":"account/rateLimits/read","params":{}}'],
            lambda d: {k: w["usedPercent"] for k, w in d["result"]["rateLimits"].items() if k in ("primary", "secondary") and w} if d.get("id") == 2 else None)
    k = ask([which("grok"), "agent", "stdio"], ['{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{}}}', '{"jsonrpc":"2.0","id":2,"method":"_x.ai/billing","params":{}}'],
            lambda d: {"week": d["result"]["config"].get("creditUsagePercent", 0)} if d.get("id") == 2 else None)
    return {"claude": c, "codex": g, "grok": k}

# --- the tools on their own
def native(who, model, effort, folder, prompts):
    sid, turns = None, []
    for text in prompts:
        if who == "claude":
            cmd = [which("claude"), "-p", text, "--model", model, "--effort", effort, "--permission-mode", "acceptEdits", "--allowedTools", "Bash", "--output-format", "stream-json", "--verbose", "--include-partial-messages"] + (["--resume", sid] if sid else [])
        elif who == "codex":
            opts = ["--json", "-m", model, "-c", f'model_reasoning_effort="{effort}"', "-c", 'sandbox_mode="workspace-write"', "-c", "sandbox_workspace_write.network_access=true", "--skip-git-repo-check"]
            cmd = [which("codex"), "exec"] + (["resume", sid] if sid else []) + opts + [text]
        else:
            cmd = [which("grok"), "-p", text, "-m", model, "--reasoning-effort", effort, "--always-approve", "--output-format", "streaming-json"] + (["--resume", sid] if sid else [])
        t0 = time.time(); first = words = None; reply = ""; tools = []; use = {"read": 0, "cached": 0, "made": 0, "written": 0, "thought": 0}; err = None
        p = subprocess.Popen(cmd, cwd=folder, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
        import threading; timer = threading.Timer(600, p.kill); timer.start()
        for l in p.stdout:
            try: d = json.loads(l)
            except ValueError: continue
            now = time.time() - t0; t = d.get("type")
            if who == "claude":
                sid = d.get("session_id", sid)
                if t == "stream_event":
                    e = d["event"]; kind = (e.get("delta") or {}).get("type")
                    if e.get("type") == "content_block_start" or kind: first = first or now
                    if kind == "text_delta": words = words or now
                elif t == "assistant" and not d.get("parent_tool_use_id"): tools += [c["name"] for c in d["message"]["content"] if c.get("type") == "tool_use"]
                elif t == "result":
                    u = d.get("usage") or {}; c, m = u.get("cache_read_input_tokens", 0), u.get("cache_creation_input_tokens", 0)
                    use.update(read=u.get("input_tokens", 0) + c + m, cached=c, made=m, written=u.get("output_tokens", 0)); reply = d.get("result") or ""; err = reply if d.get("is_error") else None
            elif who == "codex":
                if t == "thread.started": sid = d["thread_id"]
                i = d.get("item") or {}
                if i: first = first or now
                if t == "item.completed" and i.get("type") == "agent_message": words = words or now; reply = i["text"]
                elif t == "item.completed" and i.get("type") in ("command_execution", "file_change", "mcp_tool_call", "web_search"): tools.append(i["type"])
                elif t == "turn.completed":
                    u = d["usage"]; use.update(read=u.get("input_tokens", 0), cached=u.get("cached_input_tokens", 0), written=u.get("output_tokens", 0), thought=u.get("reasoning_output_tokens", 0))
                elif t in ("turn.failed", "error"): err = json.dumps(d)[:200]
            else:
                if t in ("thought", "text", "tool_call", "tool_use", "tool"): first = first or now
                if t == "text": words = words or now; reply += d.get("data") or d.get("text") or ""
                elif t in ("tool_call", "tool_use"): tools.append(str(d.get("name") or d.get("toolName") or (d.get("data") or {}).get("name") if isinstance(d.get("data"), dict) else d.get("name") or "tool"))
                elif t == "end":
                    sid = d.get("sessionId", sid); u = d.get("usage") or {}; c = u.get("cache_read_input_tokens", 0)
                    use.update(read=u.get("input_tokens", 0) + c + u.get("cache_creation_input_tokens", 0), cached=c, written=u.get("output_tokens", 0), thought=u.get("reasoning_tokens", 0))
                elif t == "error": err = str(d.get("message"))[:200]
        p.wait(); timer.cancel(); total = time.time() - t0
        if who == "codex" and turns:   # a continued thread reports its running total, so take off what came before
            for k in use: use[k] = max(0, use[k] - sum(x[k] for x in turns))
        turns.append({"reply": reply, "error": err, "tools": tools, "first": first or total, "text": words or total, "total": total, **use})
        if err or p.returncode: break
    return {"session": sid, "turns": turns}

def meldryn(who, model, effort, folder, prompts):
    env = dict(os.environ, CFFIXED_USER_HOME=a.home, HARNESS_NO_LIMITS="1")
    r = subprocess.run([a.meldryn], input=json.dumps({"model": model, "effort": effort, "folder": folder, "prompts": prompts}), capture_output=True, text=True, env=env, timeout=2400)
    return json.loads(r.stdout.strip().split("\n")[-1])

# --- the checks themselves: untouched work must fail, right work must pass
def selftest():
    bad = 0
    fix = {"debug": lambda d, k: open(d + "/shop/money.py", "w").write("from decimal import Decimal\ndef to_cents(a):\n    return int((Decimal(str(a)) * 100).to_integral_value())\n"),
           "refactor": lambda d, k: (subprocess.run("sed -i '' 's/get_user/find_user/g' app/*.py README.md && sed -i '' \"s/u\\['name'\\]/u.name/g; s/u\\['email'\\]/u.email/g\" app/greet.py app/mail.py && sed -i '' 's/{\"name\": \"?\", \"email\": \"\"}/store.User(\"?\", \"\")/' app/mail.py && sed -i '' 's/s.find_user(i)\\[f\\]/getattr(s.find_user(i), f)/' app/report.py", shell=True, cwd=d),
               open(d + "/app/store.py", "w").write('from dataclasses import dataclass\n@dataclass(frozen=True)\nclass User:\n    name: str\n    email: str\n    active: bool = True\n_users = {}\ndef find_user(id, default=None):\n    return _users.get(id, default)\ndef put_user(id, name, email):\n    if "@" not in email: raise ValueError(email)\n    _users[id] = User(name, email)\n'))}
    say = {"reason": lambda k: f"ok\nANSWER: {k['want']}", "only": lambda k: str(k["want"]), "look": lambda k: f"run.py has a typo, 'prot'.\nPORT: {k['port']}",
           "recall": lambda k: json.dumps({"code": k["code"], "batch": k["batch"], "banned": "utilize"})}
    for n, (make, check) in TASKS.items():
        for right in (False, True):
            d = tempfile.mkdtemp(); _, k = make(d, random.Random(7))
            if right and n in fix: fix[n](d, k)
            ok, why = check(d, k, [say.get(n, lambda k: "done")(k) if right else "I don't know 0"], [])
            print(("PASS" if ok == right else "FAIL"), n, "right work passes" if right else "untouched work fails", "—", why); bad += ok != right; shutil.rmtree(d)
    sys.exit(bad > 0)

def report(path):
    rows = [json.loads(l) for l in open(path)]; by = {}
    for r in rows: by.setdefault((r["who"], r["task"], r["side"]), []).append(r)
    med = lambda rs, k: statistics.median(sum(t[k] for t in r["turns"]) if k not in ("first",) else r["turns"][0][k] for r in rs)
    print(f"{'model':8}{'task':10}{'side':9}{'passed':>8}{'first s':>9}{'total s':>9}{'read':>10}{'cached':>8}{'uncached':>10}{'written':>9}{'tools':>7}")
    for (w, t, s), rs in sorted(by.items()):
        rd, c = med(rs, "read"), med(rs, "cached")
        print(f"{w:8}{t:10}{s:9}{sum(r['ok'] for r in rs):>5}/{len(rs):<2}{med(rs,'first'):>9.1f}{med(rs,'total'):>9.1f}{rd:>10.0f}{(c/rd*100 if rd else 0):>7.0f}%{rd-c:>10.0f}{med(rs,'written'):>9.0f}{statistics.median(sum(len(x['tools']) for x in r['turns']) for r in rs):>7.0f}")
    for r in rows:
        if not r["ok"]: print("  missed:", r["who"], r["task"], r["side"], "trial", r["trial"], "—", r["why"])

if a.selftest: selftest()
if a.report: report(a.report); sys.exit()
models = [m.split(":") for m in a.models.split(",")]; tasks = a.tasks.split(",")
runs = len(models) * len(tasks) * a.trials * len(a.sides.split(","))
if not a.spend: print(f"This would be {runs} runs on your plans, stopping once any plan has used {a.cap:g} more points. Add --spend to start."); sys.exit()
start = used(); print("Used at the start:", start)
def over(now):
    for p, w in start.items():
        for k, v in (w or {}).items():
            n = ((now.get(p) or {}).get(k))
            if n is not None and n - v >= a.cap: return f"{p} {k}: {v:g}% to {n:g}%"
out = open(a.out, "a")
for trial in range(a.trials):
    for who, model, effort in models:
        if not start.get(who): print("skipped", who, "- its limit can't be read, so the cap can't be kept"); continue
        for t in tasks:
            sides = a.sides.split(","); random.Random(trial * 31 + len(t)).shuffle(sides)   # neither side always goes first
            for side in sides:
                d = tempfile.mkdtemp(prefix="bench-", dir=a.home and os.path.dirname(a.home)); prompts, key = TASKS[t][0](d, random.Random(trial * 1000 + 17))
                try:
                    r = (native if side == "native" else meldryn)(who, model, effort, d, prompts); ok, why = (False, "stopped early: " + str(r["turns"][-1].get("error"))) if len(r["turns"]) < len(prompts) or r["turns"][-1].get("error") else TASKS[t][1](d, key, [x["reply"] for x in r["turns"]], [n for x in r["turns"] for n in x["tools"]])
                except Exception as e: r, ok, why = {"turns": []}, False, "bench: " + repr(e)[:160]
                rec = {"who": who, "model": model, "effort": effort, "task": t, "side": side, "trial": trial, "ok": ok, "why": why, **r}
                if r["turns"]: out.write(json.dumps(rec) + "\n"); out.flush()
                print("PASS" if ok else "MISS", who, t, side, why, flush=True); shutil.rmtree(d, ignore_errors=True)
            stop = over(used())
            if stop: print("Stopped at the cap:", stop); report(a.out); sys.exit()
print("Used at the end:", used()); report(a.out)
