"""Hook'un repo izleme davranışı: açılışta repo yoksa ilk araçla duyurur, kapanışta her repoya 'bitti' der.
Sahte yerel sunucuya karşı koşar; ağ gerekmez. CI: python3 bridge/test_hook.py"""
import http.server, json, os, subprocess, sys, tempfile, threading

got, acts = [], []
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        b = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        out = b"{}"
        if self.path == "/v1/bridge/activity":
            acts.append(b)
            out = json.dumps({"notes": [{"body": "testleri unutma"}]}).encode()
        else:
            got.extend((self.headers["X-Relay-Repo"], e["type"], e["from_actor_id"]) for e in b["events"])
        self.send_response(200); self.end_headers(); self.wfile.write(out)
    def log_message(self, *a): pass

srv = http.server.HTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv.serve_forever, daemon=True).start()
home = tempfile.mkdtemp()
# İki sahte repo: biri origin adresli, biri yalnız klasör adıyla.
for name, url in (("alfa", "https://github.com/x/alfa.git"), ("beta", None)):
    d = os.path.join(home, name); os.makedirs(d)
    subprocess.run(["git", "init", "-q", d], check=True)
    if url: subprocess.run(["git", "-C", d, "remote", "add", "origin", url], check=True)
env = dict(os.environ, HOME=home, RELAY_URL=f"http://localhost:{srv.server_port}", RELAY_BRIDGE_TOKEN="t")
env.pop("RELAY_REPO", None); env.pop("RELAY_ACTOR", None)
here = os.path.join(os.path.dirname(os.path.abspath(__file__)), "relay.py")
def hook(**d):
    d.setdefault("session_id", "oturum42")
    return subprocess.run([sys.executable, here, "hook"], input=json.dumps(d), text=True, env=env, check=True, capture_output=True).stdout

hook(hook_event_name="SessionStart", cwd=home)                     # repo yok: sessiz
hook(hook_event_name="PostToolUse", cwd=home, tool_input={"file_path": os.path.join(home, "alfa", "yeni", "x.txt")})
out = hook(hook_event_name="PostToolUse", cwd=os.path.join(home, "alfa"), tool_name="Bash",
           tool_input={"command": "API_KEY=gizli flutter test --dart-define=TOKEN=gizli"})  # aynı repo: tekrar yok
# Canlı iş: yalnız araç adı + komutun ilk sözcüğü gider; argüman ve ortam ataması gitmez. Sahibin notu bağlama döner.
assert acts[-1] == {"actor": "claude-oturum", "activity": {"tool": "Bash", "target": "flutter"}}, acts
assert "gizli" not in json.dumps(acts)
assert "testleri unutma" in json.loads(out)["hookSpecificOutput"]["additionalContext"], out
hook(hook_event_name="SubagentStart", cwd=home, agent_id="a1")     # son repoya gider
hook(hook_event_name="PostToolUse", cwd=os.path.join(home, "beta"), tool_input={})
hook(hook_event_name="SessionEnd", cwd=home)
srv.shutdown()
want = [("alfa", "session.started", "claude-oturum"), ("alfa", "agent.started", "claude-oturum/a1"),
        ("beta", "session.started", "claude-oturum"), ("alfa", "session.ended", "claude-oturum"),
        ("beta", "session.ended", "claude-oturum")]
assert got == want, got
assert not os.listdir(os.path.join(home, ".claude", "relay-durum")), "kapanışta durum silinmeli"
# Anahtarsız: hesap kimliğinin hash'i gider, ham kimlik gitmez.
seen = []
class H2(H):
    def do_POST(self):
        seen.append(dict(self.headers)); H.do_POST(self)
srv2 = http.server.HTTPServer(("127.0.0.1", 0), H2)
threading.Thread(target=srv2.serve_forever, daemon=True).start()
env.update(RELAY_URL=f"http://localhost:{srv2.server_port}", CLAUDE_CODE_ACCOUNT_UUID="hesap-123")
env.pop("RELAY_BRIDGE_TOKEN")
hook(hook_event_name="PostToolUse", session_id="oturum43", cwd=os.path.join(home, "alfa"), tool_input={})
srv2.shutdown()
assert len(seen) == 2 and "Authorization" not in seen[0] and len(seen[0]["X-Relay-Client"]) == 64, seen
assert "hesap-123" not in json.dumps(seen)
print("ok")
# Onay bekleyen istek duyuru sayılmaz: onaydan sonraki ilk araç çağrısı yeniden gönderir.
pend = []
class H3(H):
    def do_POST(self):
        pend.append(1)
        self.rfile.read(int(self.headers["Content-Length"]))
        self.send_response(202); self.end_headers(); self.wfile.write(b'{"pending":true}')
srv3 = http.server.HTTPServer(("127.0.0.1", 0), H3)
threading.Thread(target=srv3.serve_forever, daemon=True).start()
env.update(RELAY_URL=f"http://localhost:{srv3.server_port}")
for _ in range(2):
    hook(hook_event_name="PostToolUse", session_id="oturum44", cwd=os.path.join(home, "alfa"), tool_input={})
srv3.shutdown()
assert len(pend) == 2, pend
print("ok")
# Bekleme sinyali: Stop → cevap bekliyor, izin bildirimi → yalnız araç adı, kullanıcı yazınca kalkar. Mesaj metni gitmez.
acts.clear()
srv4 = http.server.HTTPServer(("127.0.0.1", 0), H)
threading.Thread(target=srv4.serve_forever, daemon=True).start()
env.update(RELAY_URL=f"http://localhost:{srv4.server_port}", RELAY_BRIDGE_TOKEN="t")
hook(hook_event_name="PostToolUse", session_id="oturum45", cwd=os.path.join(home, "alfa"), tool_input={})
hook(hook_event_name="Notification", session_id="oturum45", cwd=home, notification_type="permission_prompt",
     message="Claude needs your permission to use Bash")
hook(hook_event_name="UserPromptSubmit", session_id="oturum45", cwd=home, prompt="gizli istek")
hook(hook_event_name="Stop", session_id="oturum45", cwd=home)
srv4.shutdown()
assert [a["activity"] for a in acts[1:]] == [{"waiting": "permission", "waiting_tool": "Bash"}, {"waiting": "none"}, {"waiting": "input"}], acts
assert "gizli" not in json.dumps(acts) and "needs your" not in json.dumps(acts)
# kur: tüm hook'lar bir kez eklenir, başka hook korunur.
cfg = os.path.join(home, "ayar.json")
json.dump({"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "baska"}]}]}}, open(cfg, "w"))
subprocess.run([sys.executable, "-c", f"import runpy,sys; m=runpy.run_path({here!r}); m['install']({cfg!r}); m['install']({cfg!r})"], check=True)
h = json.load(open(cfg))["hooks"]
assert len(h["Stop"]) == 2 and len(h["PostToolUse"]) == 1 and h["PostToolUse"][0]["matcher"].startswith("Bash"), h
print("ok")
