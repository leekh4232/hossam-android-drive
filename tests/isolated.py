"""시험마다 새 홈 폴더를 쓴다. 설치해 쓰고 있는 앱과 통로, 볼륨, 설정을 나누면 `hafs stop`과 뒷정리가 그 앱의 기기를 꺼낸다.

가져오기만 해도 hafs의 홈이 바뀐다. hafs를 부르기 전에 가져온다. HOME 환경 변수는 adb 등이 쓰므로 바꾸지 않는다.
"""
import os, shutil, subprocess, tempfile

# /tmp는 바로 가기라, 마운트한 경로가 hafs가 아는 경로와 달라진다.
HOME = tempfile.mkdtemp(prefix="hafs-test-", dir=os.path.expanduser("~"))
os.environ["CFFIXED_USER_HOME"] = HOME
POINT = f"{HOME}/hafs/Phone"
SUPPORT = f"{HOME}/Library/Application Support/hafs"


def source():
    """이 시험이 마운트한 볼륨의 주소. 없으면 None"""
    for line in subprocess.run(["/sbin/mount"], capture_output=True, text=True).stdout.splitlines():
        if f" on {POINT} (nfs" in line: return line.split(" on ")[0]

def mounted(): return source() is not None

def watchdog(*limits):
    """watchdog.sh는 HOME의 볼륨을 강제로 꺼내므로 이 시험의 홈을 준다."""
    return subprocess.Popen([os.path.join(os.path.dirname(os.path.abspath(__file__)), "watchdog.sh"), *map(str, limits)],
                            stdout=open("/tmp/hafs-watchdog.log", "a"), stderr=subprocess.STDOUT, env={**os.environ, "HOME": HOME})

def remove():
    if mounted(): print(f"볼륨이 남아 있어 홈 폴더를 지우지 않음: {HOME}") # 지우면 기기의 파일까지 지운다.
    else: shutil.rmtree(HOME)
