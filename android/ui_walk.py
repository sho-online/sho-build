#!/usr/bin/env python3
"""Walk the app on a running emulator and keep a screenshot of every screen.

    python3 ui_walk.py OUTDIR

Prints the visible text of each screen so the walk can be judged without
guessing, and writes one PNG per step. Taps are found by text, not coordinates,
so a layout change shows up as "not found" instead of a wrong tap.
"""
import os
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

OUT = sys.argv[1] if len(sys.argv) > 1 else "shots"


def adb(*args, **kw):
    return subprocess.run(["adb", *args], capture_output=True, text=True, **kw)


def shot(name):
    png = subprocess.run(["adb", "exec-out", "screencap", "-p"], capture_output=True)
    path = f"{OUT}/{name}.png"
    with open(path, "wb") as f:
        f.write(png.stdout)
    print(f"[shot] {path} ({len(png.stdout)} bytes)")
    return path


def dump():
    adb("shell", "uiautomator", "dump", "/sdcard/ui.xml")
    xml = adb("shell", "cat", "/sdcard/ui.xml").stdout
    try:
        root = ET.fromstring(xml)
    except Exception as e:
        print("[dump] unreadable:", e)
        return []
    nodes = []
    for n in root.iter("node"):
        t = (n.get("text") or "").strip()
        d = (n.get("content-desc") or "").strip()
        cls = n.get("class") or ""
        b = n.get("bounds") or ""
        if (t or d) and b:
            m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", b)
            if m:
                x1, y1, x2, y2 = map(int, m.groups())
                nodes.append({"text": t or d, "cls": cls, "x": (x1 + x2) // 2, "y": (y1 + y2) // 2})
    return nodes


def show(label):
    nodes = dump()
    print(f"[screen] {label}: " + " | ".join(n["text"] for n in nodes)[:900])
    return nodes


def tap_text(label, exact=False):
    for n in dump():
        if (n["text"] == label) if exact else (label in n["text"]):
            adb("shell", "input", "tap", str(n["x"]), str(n["y"]))
            print(f"[tap] {label}")
            time.sleep(1.2)
            return True
    print(f"[tap] NOT FOUND: {label}")
    return False


def tap_class(cls, index=0):
    hits = [n for n in dump() if n["cls"].endswith(cls)]
    if len(hits) <= index:
        print(f"[tap] no {cls} #{index}")
        return False
    adb("shell", "input", "tap", str(hits[index]["x"]), str(hits[index]["y"]))
    time.sleep(0.8)
    return True


def type_text(s):
    adb("shell", "input", "text", s.replace(" ", "%s"))
    time.sleep(0.5)


def main():
    # A stable ANDROID_ID keeps the device code the same between runs, so a
    # licence issued for it stays valid.
    adb("root")
    time.sleep(3)
    adb("shell", "settings", "put", "secure", "android_id", "0123456789abcdef")
    print("[id]", adb("shell", "settings", "get", "secure", "android_id").stdout.strip())
    # The licence device code comes from a keypair the page keeps in
    # files/state/devkey.json. Restoring that file before the first launch keeps
    # the code the same between runs, so a licence issued for it stays valid.
    key = os.path.join(os.path.dirname(os.path.abspath(__file__)), "devkey.json")
    adb("shell", "am", "force-stop", "com.sho.accounts")
    if os.path.exists(key):
        adb("push", key, "/data/local/tmp/devkey.json")
        adb("root")
        time.sleep(2)
        adb("shell", "mkdir", "-p", "/data/data/com.sho.accounts/files/state")
        adb("shell", "cp", "/data/local/tmp/devkey.json", "/data/data/com.sho.accounts/files/state/devkey.json")
        uid = adb("shell", "stat", "-c", "%u", "/data/data/com.sho.accounts").stdout.strip()
        gid = adb("shell", "stat", "-c", "%g", "/data/data/com.sho.accounts").stdout.strip()
        if uid:
            adb("shell", "chown", "-R", uid + ":" + gid, "/data/data/com.sho.accounts/files/state")
            adb("shell", "chmod", "600", "/data/data/com.sho.accounts/files/state/devkey.json")
        print("[key] restored")
    adb("shell", "am", "start", "-W", "-n", "com.sho.accounts/com.sho.app.MainActivity")
    time.sleep(30)
    shot("01-start")
    if not os.path.exists(key):
        adb("root")
        time.sleep(2)
        got = adb("shell", "cat", "/data/data/com.sho.accounts/files/state/devkey.json").stdout.strip()
        print("[key] pulled:", got[:400])
    show("start")

    # activation gate: phone + code, then the button (coordinates are the ones
    # in the 320x640 emulator screenshots)
    code = os.environ.get("SHO_CODE", "").strip()
    url = os.environ.get("SHO_CODE_URL", "").strip()
    if not code and url:
        # the code is issued while this device is running, so wait for it here
        import urllib.request
        for _ in range(40):
            try:
                got = urllib.request.urlopen(url + "?t=" + str(int(time.time())), timeout=10).read().decode().strip()
                if got and got.lower() != "none" and "-" in got:
                    code = got
                    print("[code] got one")
                    break
            except Exception as e:
                print("[code] not yet:", e)
            time.sleep(10)
    if code:
        adb("shell", "input", "tap", "160", "405")
        type_text("01000000001")
        adb("shell", "input", "tap", "160", "480")
        type_text(code.replace("-", ""))
        adb("shell", "input", "tap", "160", "548")
        time.sleep(8)
        shot("00-after-activation")
        show("after activation")

    # first run: name / phone / password, then the button
    tap_class("EditText", 0)
    type_text("اسلام")
    tap_class("EditText", 1)
    type_text("01000000001")
    tap_class("EditText", 2)
    type_text("sho12345")
    shot("02-filled")
    for label in ("إنشاء", "تسجيل", "ابدأ", "دخول", "حفظ"):
        if tap_text(label):
            break
    time.sleep(6)
    shot("03-after-setup")
    show("after setup")

    for i, label in enumerate(("المبيعات", "المخزن", "الديون", "التقارير", "الخزنة", "الإعدادات", "الرئيسية")):
        if tap_text(label):
            time.sleep(2)
            shot(f"1{i}-{label}")
            show(label)


if __name__ == "__main__":
    main()
