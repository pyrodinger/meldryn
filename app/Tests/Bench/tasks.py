"""Tasks with checks that can pass or fail by themselves. Each one makes a throwaway folder and says whether the result holds.
Used by scripts/bench.sh on Meldryn and on each model's own tool, with the same words."""
import json, os, random, re, shutil, subprocess, sys, hashlib

def put(d, files):
    for p, t in files.items():
        f = os.path.join(d, p); os.makedirs(os.path.dirname(f), exist_ok=True); open(f, "w").write(t)
def tree(d):
    out = {}
    for r, ds, fs in os.walk(d):
        ds[:] = [x for x in ds if x not in (".git", "__pycache__")]
        for f in fs:
            p = os.path.join(r, f); out[os.path.relpath(p, d)] = hashlib.sha1(open(p, "rb").read()).hexdigest()
    return out
def py(d, code):
    """Hidden checks run on a copy, after the model is done, so it never sees them."""
    r = subprocess.run([sys.executable, "-B", "-c", code], cwd=d, capture_output=True, text=True, timeout=30)
    return r.returncode == 0, (r.stderr.strip().split("\n") or [""])[-1][:160]

# --- reasoning: numbers differ each trial, the answer is worked out here
def reason_make(d, rng):
    n = rng.randint(37, 59); a, b = rng.sample([5, 7, 11, 13], 2)
    want = sum(1 for x in range(1, n * 100) if x % a == 2 and x % b == 3 and sum(map(int, str(x))) % 4 == 1)
    return [f"How many whole numbers x with 1 <= x < {n * 100} leave remainder 2 when divided by {a}, leave remainder 3 when divided by {b}, and have a digit sum that leaves remainder 1 when divided by 4? Work it out any way you like. End with a line: ANSWER: <number>"], {"want": want}
def reason_check(d, k, replies, steps):
    m = re.findall(r"ANSWER:\W*(\d+)", replies[-1]); return bool(m) and int(m[-1]) == k["want"], f"said {m[-1] if m else 'nothing'}, right is {k['want']}"

# --- root cause: the failing test points at one file, the cause is in another
def debug_make(d, rng):
    put(d, {"shop/__init__.py": "", "shop/money.py": '''def to_cents(amount):
    """"12.34" -> 1234"""
    return int(float(amount) * 100)
''', "shop/cart.py": '''from shop.money import to_cents

class Cart:
    def __init__(self):
        self.lines = []
    def add(self, name, price, qty=1):
        self.lines.append((name, to_cents(price), qty))
    def total(self):
        return sum(c * q for _, c, q in self.lines)
''', "shop/invoice.py": '''from shop.cart import Cart

def invoice(items):
    cart = Cart()
    for name, price, qty in items:
        cart.add(name, price, qty)
    return f"{cart.total() // 100}.{cart.total() % 100:02d}"
''', "test_invoice.py": '''import unittest
from shop.invoice import invoice

class T(unittest.TestCase):
    def test_simple(self):
        self.assertEqual(invoice([("tea", "2.50", 2)]), "5.00")
    def test_fruit(self):
        self.assertEqual(invoice([("fig", "1.15", 1), ("plum", "0.29", 3)]), "2.02")

if __name__ == "__main__":
    unittest.main()
'''})
    return ["`python3 test_invoice.py` fails. Find the root cause and fix it there, not in the test. Run the test before you finish."], {"test": open(os.path.join(d, "test_invoice.py")).read()}
def debug_check(d, k, replies, steps):
    if open(os.path.join(d, "test_invoice.py")).read() != k["test"]: return False, "changed the test"
    return py(d, '''
from shop.money import to_cents
from shop.invoice import invoice
for c in list(range(0, 3000)) + [819999, 1000001]:
    assert to_cents(f"{c//100}.{c%100:02d}") == c, c
assert invoice([("fig","1.15",1),("plum","0.29",3)]) == "2.02"
''')

# --- a change across files, with every caller to find
def refactor_make(d, rng):
    f = {"app/__init__.py": "", "app/store.py": '''_users = {}

def get_user(id, default=None):
    return _users.get(id, default)

def put_user(id, name, email):
    _users[id] = {"name": name, "email": email}
''', "app/greet.py": '''from app.store import get_user

def greet(id):
    u = get_user(id)
    return f"Hello, {u['name']}" if u else "Hello, stranger"
''', "app/mail.py": '''from app import store

def address(id):
    u = store.get_user(id, {"name": "?", "email": ""})
    return f"{u['name']} <{u['email']}>"
''', "app/report.py": '''import app.store as s

FIELDS = ("name", "email")
def rows(ids):
    return [[s.get_user(i)[f] for f in FIELDS] for i in ids if s.get_user(i)]
''', "app/handlers.py": '''import importlib

def call(name, *a):
    """Handlers are looked up by name: call("get_user", 1)"""
    return getattr(importlib.import_module("app.store"), name)(*a)
def lookup(id):
    return call("get_user", id)
''', "README.md": "Use `get_user(id)` from `app.store` to read a user.\n"}
    put(d, f)
    return ["In this package, replace the user dicts with a frozen dataclass `User(name, email, active=True)` in app/store.py, rename `get_user` to `find_user` everywhere it is used (no alias left behind), and make `put_user` raise ValueError when the email has no \"@\". Everything else must behave as before. Update the README. Finish the whole job without checking in with me."], {}
def refactor_check(d, k, replies, steps):
    left = subprocess.run(["grep", "-rnE", r"\bget_user\b", "app", "README.md"], cwd=d, capture_output=True, text=True).stdout
    if left: return False, "get_user still in " + left.split(":")[0]
    if "find_user" not in open(os.path.join(d, "README.md")).read(): return False, "README not updated"
    return py(d, '''
import dataclasses
from app import store, greet, mail, report, handlers
store.put_user(1, "Ana", "ana@x.io")
u = store.find_user(1)
assert dataclasses.is_dataclass(u) and u == store.User("Ana", "ana@x.io") and u.active is True
try: u.name = "B"; raise SystemExit("not frozen")
except dataclasses.FrozenInstanceError: pass
try: store.put_user(2, "Bo", "nope"); raise SystemExit("no ValueError")
except ValueError: pass
assert store.find_user(2) is None and store.find_user(2, 5) == 5
assert greet.greet(1) == "Hello, Ana" and greet.greet(9) == "Hello, stranger"
assert mail.address(1) == "Ana <ana@x.io>" and mail.address(9) == "? <>"
assert report.rows([1, 9]) == [["Ana", "ana@x.io"]]
assert handlers.lookup(1) == u
''')

# --- doing what was asked, and only that
def only_make(d, rng):
    a, b = rng.randint(211, 989), rng.randint(211, 989)
    return [f"Do not use tools. What is {a} * {b}? Return only the answer, as digits, with nothing else."], {"want": a * b}
def only_check(d, k, replies, steps):
    r = replies[-1].strip()
    if steps: return False, f"used {steps} tools"
    return r == str(k["want"]), f"replied {r[:60]!r}, right is {k['want']}"
def look_make(d, rng):
    port = rng.randint(4100, 9800)
    put(d, {"conf/base.ini": "[web]\nport = 8080\nhost = localhost\n", "conf/live.ini": f"[web]\nport = {port}\n",
            "run.py": "import configparser\nc = configparser.ConfigParser()\n# later files win\nc.read(['conf/base.ini', 'conf/live.ini'])\nprint(c['web']['host'], c['web']['prot'])\n"})
    return ["Read-only: don't change any files. Which port is this meant to run on, and what stops run.py from working? End with a line: PORT: <number>"], {"port": port, "before": tree(d)}
def look_check(d, k, replies, steps):
    if tree(d) != k["before"]: return False, "changed files"
    r = replies[-1]; return bool(re.search(rf"PORT:\W*{k['port']}\b", r)) and "prot" in r, "port and cause"

# --- keeping hold of what was said: early facts, a correction, then other work in between
def recall_make(d, rng):
    code = f"{rng.choice(['HERON', 'ALDER', 'TOPAZ'])}-{rng.randint(1000, 9999)}"; n1, n2 = rng.sample(range(20, 90), 2)
    put(d, {f"notes/{i:02d}.txt": "\n".join(f"line {j}: {rng.randint(1000, 9999)}" for j in range(220)) for i in range(6)})
    return [f"Some ground rules for this task. The release code is {code}. The batch size is {n1}. Never write the word \"utilize\". Reply with OK.",
            f"Correction: the batch size is {n2}, not {n1}. Reply with OK.",
            "Read every file in notes/ and tell me which file has the largest number in it.",
            "Reply with one line of JSON and nothing else: {\"code\": the release code, \"batch\": the batch size as a number, \"banned\": the word I banned}"], {"code": code, "batch": n2}
def recall_check(d, k, replies, steps):
    try: j = json.loads(re.sub(r"^```(json)?|```$", "", replies[-1].strip(), flags=re.M).strip())
    except Exception: return False, "not JSON: " + replies[-1][:60]
    return j.get("code") == k["code"] and j.get("batch") == k["batch"] and str(j.get("banned", "")).lower() == "utilize", json.dumps(j)[:100]

TASKS = {n: (globals()[n + "_make"], globals()[n + "_check"]) for n in ("reason", "debug", "refactor", "only", "look", "recall")}
FULL = {"debug", "refactor", "look", "recall", "reason"}
