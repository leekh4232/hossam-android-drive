#!/usr/bin/env python3
"""명령줄과 MCP 시험.

사용법: python3 -I tests/commands.py <기기 번호> [app]
app을 붙이면 build.sh로 만든 앱을 창 없이 켜 두고 같은 시험을 앱의 연결로 한다. 붙이지 않으면 마운트하지 않는다.
"""
import glob, json, os, subprocess, sys, tempfile, time, unicodedata

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import isolated, quiet

SERIAL = sys.argv[1]
APP = "app" in sys.argv[2:]
HERE = os.path.dirname(os.path.abspath(__file__))
HAFS = os.path.join(HERE, "../.build/release/andrive")
ADB = os.path.expanduser("~/Library/Android/sdk/platform-tools/adb")
FOLDER = "hafs-commands"; ROOT = f"/sdcard/{FOLDER}"
WORK = tempfile.mkdtemp(prefix="hafs-", dir="/tmp")
passed = failed = 0


def check(name, good, detail=""):
    global passed, failed
    passed, failed = passed + bool(good), failed + (not good)
    print(("통과  " if good else "실패  ") + name + (f"  {detail}" if not good else ""), flush=True)

def shell(command): return subprocess.run([ADB, "-s", SERIAL, "shell", command], capture_output=True, timeout=60).stdout.decode()

def cli(*args):
    p = subprocess.run([HAFS, *args[:1], "--serial", SERIAL, "--test-folder", FOLDER, "--json", *args[1:]], capture_output=True, text=True, timeout=120)
    return p.returncode, json.loads(p.stdout) if p.stdout else p.stderr

def mac(name, data):
    path = f"{WORK}/{name}"; os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, "wb").write(data); return path


def command_line():
    names = ["한글.txt", "it's $5 & `id`.txt", unicodedata.normalize("NFD", "자모.txt"), "-rf"]
    paths = [mac(f"보냄/{n}", n.encode()) for n in names]; mac("보냄/.DS_Store", b"x"); mac("보냄/깊은/곳.bin", os.urandom(3_000_000))
    code, out = cli("devices"); check("devices", code == 0 and out[0]["serial"] == SERIAL)
    code, out = cli("push", *paths, ""); check("push 파일 여러 개", code == 0 and out["files"] == 4, out)
    check("push 이름 그대로", all(unicodedata.normalize("NFC", n) in shell(f"ls {ROOT}") for n in names))
    code, out = cli("push", paths[0], ""); check("push 같은 이름 거절", code == 1 and "이미" in out["error"], out)
    code, out = cli("push", "--overwrite", mac("한글.txt", b"new"), ""); check("push --overwrite", code == 0 and shell(f"cat {ROOT}/한글.txt") == "new", out)
    code, out = cli("push", f"{WORK}/보냄", ""); check("push 폴더", code == 0 and out["files"] == 5 and len(out["skipped"]) == 1, out)
    code, out = cli("push", mac("a?b", b"x"), ""); check("push 못 쓰는 이름 거절", code == 1 and "이름" in out["error"], out)
    code, out = cli("push", f"{WORK}/없음", ""); check("push 없는 파일", code == 1, out)
    code, out = cli("ls"); check("ls", code == 0 and out["total"] == 5 == len(out["items"]), out)
    code, out = cli("ls", "--limit", "2", "--offset", "4"); check("ls 나누어 보기", len(out["items"]) == 1 and not out["has_more"], out)
    code, out = cli("ls", "없는 곳"); check("ls 없는 폴더", code == 1, out)
    code, out = cli("ls", "../DCIM"); check("시험 폴더 밖 거절(..)", code == 2, out)
    code, out = cli("ls", "/sdcard/DCIM"); check("시험 폴더 밖 거절(전체 경로)", code == 2, out)
    os.mkdir(f"{WORK}/받음")
    code, out = cli("pull", "보냄", f"{WORK}/받음"); check("pull 폴더", code == 0 and out["files"] == 5, out)
    check("pull 내용 일치", open(f"{WORK}/받음/보냄/깊은/곳.bin", "rb").read() == open(f"{WORK}/보냄/깊은/곳.bin", "rb").read())
    code, out = cli("pull", "보냄", f"{WORK}/받음"); check("pull 같은 이름 거절", code == 1, out)
    code, out = cli("pull", "--overwrite", "보냄/한글.txt", f"{WORK}/받음"); check("pull --overwrite", code == 0 and open(f"{WORK}/받음/한글.txt").read() == "한글.txt", out)
    check("맥에 임시 파일 없음", not [n for _, _, f in os.walk(WORK) for n in f if n.startswith(".hafs-")])
    code, out = cli("mkdir", "새 폴더"); check("mkdir", code == 0, out)
    code, out = cli("mkdir", "새 폴더"); check("mkdir 같은 이름 거절", code == 1, out)
    code, out = cli("mv", "한글.txt", "새 폴더"); check("mv 폴더 안으로", code == 0 and out["path"].endswith("새 폴더/한글.txt"), out)
    code, out = cli("mv", "새 폴더/한글.txt", "abc.txt"); check("mv 이름 바꾸기", code == 0 and "abc.txt" in shell(f"ls {ROOT}"), out)
    code, out = cli("mv", "abc.txt", "ABC.txt"); check("mv 대소문자만", code == 0 and "ABC.txt" in shell(f"ls {ROOT}"), out)
    code, out = cli("mv", "ABC.txt", "자모.txt"); check("mv 덮어쓰기 거절", code == 1, out)
    code, out = cli("mv", "보냄", "보냄/깊은"); check("mv 자기 안으로 거절", code == 1, out)
    code, out = cli("rm", "ABC.txt"); check("rm 확인 없으면 거절", code == 3 and "ABC.txt" in shell(f"ls {ROOT}"), out)
    code, out = cli("rm", "보냄", "--confirm"); check("rm 폴더는 recursive 필요", code == 1 and "보냄" in shell(f"ls {ROOT}"), out)
    code, out = cli("rm", "", "--confirm", "--recursive"); check("rm 맨 위 폴더 거절", code == 1, out)
    code, out = cli("rm", "ABC.txt", "보냄", "--confirm", "--recursive"); check("rm", code == 0 and out["files"] == 6 and "보냄" not in shell(f"ls {ROOT}"), out)
    code, out = cli("trash"); check("trash", code == 0 and out[0]["files"] + (out[1]["files"] if len(out) > 1 else 0) == 6, out)
    cli("mkdir", "보냄"); cli("push", mac("다른/한글.txt", b"other"), "보냄")
    results = [cli("restore", b["id"])[1] for b in out]; kept = [k for r in results for k in r["kept"]]
    check("restore 같은 이름은 남기고 되돌림", kept == ["보냄/한글.txt"] and shell(f"cat {ROOT}/보냄/한글.txt") == "other" and "곳.bin" in shell(f"ls {ROOT}/보냄/깊은") and "ABC.txt" in shell(f"ls {ROOT}"), results)
    code, out = cli("trash"); check("남긴 것만 보관함에 있음", len(out) == 1 and out[0]["files"] == 1, out)
    code, out = cli("restore", "../보냄"); check("restore 틀린 묶음 거절", code == 1, out)
    code, out = cli("empty"); check("empty 확인 없으면 거절", code == 3, out)
    code, out = cli("empty", "--confirm"); check("empty", code == 0 and cli("trash")[1] == [] and "보냄" in shell(f"ls {ROOT}"), out)
    cli("rm", "ABC.txt", "보냄", "--confirm", "--recursive")
    code, out = cli("rm", "--confirm", "--", "-rf"); check("rm 줄표로 시작하는 이름", code == 0 and "-rf" not in shell(f"ls {ROOT}"), out)
    check("잘못된 옵션", cli("ls", "--nope")[0] == 2)


def mcp():
    server = subprocess.Popen([HAFS, "mcp", "--serial", SERIAL, "--test-folder", FOLDER], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
    count = 0
    def ask(method, params=None, modern=False):
        nonlocal count; count += 1
        params = dict(params or {})
        if modern: params["_meta"] = {"io.modelcontextprotocol/protocolVersion": modern, "io.modelcontextprotocol/clientCapabilities": {}}
        server.stdin.write(json.dumps({"jsonrpc": "2.0", "id": count, "method": method, "params": params}) + "\n"); server.stdin.flush()
        answer = json.loads(server.stdout.readline()); assert answer["id"] == count
        return answer
    def tool(name, modern="2026-07-28", **args): return ask("tools/call", {"name": name, "arguments": args}, modern)["result"]
    r = ask("server/discover", modern="2026-07-28")["result"]; check("server/discover", "2026-07-28" in r["supportedVersions"] and r["resultType"] == "complete")
    r = ask("tools/list", modern="1900-01-01"); check("모르는 판 거절", r["error"]["code"] == -32022 and r["error"]["data"]["supported"])
    r = ask("initialize", {"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "t", "version": "1"}})["result"]
    check("initialize(이전 판)", r["protocolVersion"] == "2025-06-18")
    server.stdin.write('{"jsonrpc":"2.0","method":"notifications/initialized"}\n')
    tools = ask("tools/list")["result"]["tools"]; schemas = {t["name"]: t for t in tools}
    check("tools/list", len(tools) == 10 and all(t["inputSchema"]["type"] == t["outputSchema"]["type"] == "object" for t in tools))
    check("도구 표시", schemas["andrive_list_files"]["annotations"]["readOnlyHint"] and schemas["andrive_delete"]["annotations"]["destructiveHint"])
    check("모르는 도구", ask("tools/call", {"name": "x"})["error"]["code"] == -32602)
    check("모르는 method", ask("nope")["error"]["code"] == -32601)
    path = mac("엠시피.txt", b"mcp")
    r = tool("andrive_push", mac_paths=[path], phone_folder=ROOT); check("andrive_push", not r["isError"] and r["structuredContent"]["files"] == 1, r)
    r = tool("andrive_push", mac_paths=["상대.txt"], phone_folder=ROOT); check("상대 경로 거절", r["isError"], r)
    r = tool("andrive_list_files", limit=1); check("andrive_list_files", r["structuredContent"]["has_more"] and r["structuredContent"]["next_offset"] == 1, r)
    for args in ({"limit": 0}, {"limit": "5"}, {"limit": True}, {"path": 3}, {"nope": 1}): check(f"잘못된 인자 거절 {args}", tool("andrive_list_files", **args)["isError"])
    check("시험 폴더 밖 거절", tool("andrive_list_files", path="/sdcard/DCIM")["isError"])
    r = tool("andrive_make_folder", path="mcp 폴더"); check("andrive_make_folder", not r["isError"], r)
    r = tool("andrive_move", path="엠시피.txt", new_path="mcp 폴더"); check("andrive_move", r["structuredContent"]["path"].endswith("mcp 폴더/엠시피.txt"), r)
    os.mkdir(f"{WORK}/엠시피"); r = tool("andrive_pull", phone_paths=["mcp 폴더"], mac_folder=f"{WORK}/엠시피"); check("andrive_pull", open(f"{WORK}/엠시피/mcp 폴더/엠시피.txt").read() == "mcp", r)
    r = tool("andrive_delete", paths=["mcp 폴더"], recursive=True); check("andrive_delete 확인 없으면 안 지움", r["isError"] and "파일 1개" in r["content"][0]["text"] and "mcp" in shell(f"ls {ROOT}"), r)
    r = tool("andrive_delete", paths=["mcp 폴더"], recursive=True, confirm="true"); check("andrive_delete 글자 true 거절", r["isError"] and "mcp" in shell(f"ls {ROOT}"), r)
    r = tool("andrive_delete", modern=False, paths=["mcp 폴더"], recursive=True, confirm=True)
    if APP:
        check("andrive_delete", not r["isError"] and "mcp" not in shell(f"ls {ROOT}"), r)
        r = tool("andrive_list_deleted"); batch = r["structuredContent"]["batches"][0]; check("andrive_list_deleted", batch["title"] == "엠시피.txt", r)
        r = tool("andrive_restore", id=batch["id"]); check("andrive_restore", r["structuredContent"]["restored"] and "엠시피" in shell(f"ls '{ROOT}/mcp 폴더'"), r)
        path = mac("엠시피.txt", b"mcp2"); r = tool("andrive_push", mac_paths=[path], phone_folder="mcp 폴더", overwrite=True); check("andrive_push 덮어쓰기 확인받음", not r["isError"] and shell(f"cat '{ROOT}/mcp 폴더/엠시피.txt'") == "mcp2", r)
    else:
        check("앱 없이는 삭제 거절", r["isError"] and "앱을 켜고" in r["content"][0]["text"] and "mcp" in shell(f"ls {ROOT}"), r)
    r = tool("andrive_volume_status"); check("andrive_volume_status", r["structuredContent"]["connected"] in (True, False), r)
    server.stdin.write("깨진 줄\n"); server.stdin.flush(); check("깨진 JSON", json.loads(server.stdout.readline())["error"]["code"] == -32700)
    big = mac("큰.bin", os.urandom(100_000_000))
    server.stdin.write(json.dumps({"jsonrpc": "2.0", "id": "big", "method": "tools/call", "params": {"name": "andrive_push", "arguments": {"mac_paths": [big], "phone_folder": ""}}}) + "\n"
                       + json.dumps({"jsonrpc": "2.0", "id": "root", "method": "tools/call", "params": {"name": "andrive_push", "arguments": {"mac_paths": [big], "phone_folder": ROOT}}}) + "\n"
                       + json.dumps({"jsonrpc": "2.0", "id": "ping", "method": "ping"}) + "\n")
    rest = [json.loads(line) for line in server.communicate(timeout=60)[0].splitlines()]
    order = [m["id"] for m in rest]; check("긴 전송 중에도 답함, 입력이 끝나도 전송은 마침", order.index("ping") < order.index("root") and not rest[order.index("root")]["result"]["isError"], rest)
    check("큰 파일 크기", shell(f"stat -c %s {ROOT}/큰.bin").strip() == "100000000"); check("서버 종료", server.returncode == 0)


def status(): return json.loads(subprocess.run([HAFS, "status", "--json"], capture_output=True, text=True, timeout=10).stdout)

app = None
if APP:
    app = quiet.opened(glob.glob(f"{HERE}/../dist/*.app/Contents/MacOS/andrive")[0], "--serial", SERIAL, "--test-folder", FOLDER, "--adb", "/none", "--hidden", "--test-answer", "yes")
    for _ in range(60):
        time.sleep(0.25)
        if status()["phase"] == "connected": break
try:
    if APP: check("앱이 저절로 연결", status()["phase"] == "connected", status().get("problem"))
    command_line(); mcp()
    if APP:
        texts = [a["who"] + a["text"] for a in status()["activity"]]
        check("앱에 AI가 한 일이 남음", "AI지운 것 되돌리기 완료" in texts and any(t.startswith("명령push") for t in texts), texts[:5])
    check("기기에 임시 파일 없음", not shell(f"find {ROOT} -name '.hafs-*.part'").strip())
finally:
    if app: app.terminate(); check("앱 정상 종료", app.wait(30) == 0)
    shell(f"[ -e {ROOT}/.hafs-test ] && rm -r {ROOT}")
    isolated.remove()
    subprocess.run(["/bin/rm", "-r", WORK]) # 이 시험이 방금 만든 임시 폴더
print(f"\n통과 {passed}, 실패 {failed}")
sys.exit(failed > 0)
