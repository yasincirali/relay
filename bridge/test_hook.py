"""Hook'un repo izleme davranışı: açılışta repo yoksa ilk araçla duyurur, kapanışta her repoya 'bitti' der.
Sahte yerel sunucuya karşı koşar; ağ gerekmez. CI: python3 bridge/test_hook.py"""
import http.server, json, os, subprocess, sys, tempfile, threading

got = []
class H(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        b = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        got.extend((self.headers["X-Relay-Repo"], e["type"], e["from_actor_id"]) for e in b["events"])
        self.send_response(200); self.end_headers(); self.wfile.write(b"{}")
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
    subprocess.run([sys.executable, here, "hook"], input=json.dumps(d), text=True, env=env, check=True)

hook(hook_event_name="SessionStart", cwd=home)                     # repo yok: sessiz
hook(hook_event_name="PostToolUse", cwd=home, tool_input={"file_path": os.path.join(home, "alfa", "yeni", "x.txt")})
hook(hook_event_name="PostToolUse", cwd=os.path.join(home, "alfa"), tool_input={})  # aynı repo: tekrar yok
hook(hook_event_name="SubagentStart", cwd=home, agent_id="a1")     # son repoya gider
hook(hook_event_name="PostToolUse", cwd=os.path.join(home, "beta"), tool_input={})
hook(hook_event_name="SessionEnd", cwd=home)
srv.shutdown()
want = [("alfa", "session.started", "claude-oturum"), ("alfa", "agent.started", "claude-oturum/a1"),
        ("beta", "session.started", "claude-oturum"), ("alfa", "session.ended", "claude-oturum"),
        ("beta", "session.ended", "claude-oturum")]
assert got == want, got
assert not os.listdir(os.path.join(home, ".claude", "relay-durum")), "kapanışta durum silinmeli"
print("ok")
