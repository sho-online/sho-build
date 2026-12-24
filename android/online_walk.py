#!/usr/bin/env python3
"""Walk the app on a running emulator and keep a screenshot of every screen.

    python3 ui_walk.py OUTDIR

Prints the visible text of each screen so the walk can be judged without
guessing, and writes one PNG per step. Taps are found by text, not coordinates,
so a layout change shows up as "not found" instead of a wrong tap.

Two things make the activation gate walkable in one run:

  * the device code on screen is published to the repo (android/device_code.txt)
    as soon as it is read, so a licence can be issued for THIS running device;
  * the walk then waits (up to SHO_WAIT_MIN minutes) for the issued activation
    code to appear in android/code.txt, so the code never has to outlive the
    emulator it was issued for.
"""
import base64
import json
import os
import re
import subprocess
import sys
import time
import urllib.request
import xml.etree.ElementTree as ET

OUT = sys.argv[1] if len(sys.argv) > 1 else "shots"
REPO = os.environ.get("SHO_REPO", "sho-online/sho-build")
TOKEN = os.environ.get("SHO_GH_TOKEN", "").strip()
WAIT_MIN = int(os.environ.get("SHO_WAIT_MIN", "45"))
DEVICE_FILE = "android/online_device_code.txt"
CODE_FILE = "android/online_code.txt"
# the number the walk types in the gate; the licence is issued for the same one
# the licence for the test device is registered under this number; the gate
# refuses a code whose number does not match it ("الرقم مش مطابق للرخصة")
ACTIVATION_PHONE = os.environ.get("SHO_PHONE", "01234567890")
# the test shop this walk creates on the server: never the owner's number
ACC_NAME = os.environ.get("SHO_ACC_NAME", "ShoTest")
ACC_SHOP = os.environ.get("SHO_ACC_SHOP", "ShoTestShop")
ACC_PHONE = os.environ.get("SHO_ACC_PHONE", "01122334455")
ACC_PASS = os.environ.get("SHO_ACC_PASS", "sho12345")
# 480dpi on a 1080px screen is the 360dp phone width the shop asked for
DPI = os.environ.get("SHO_DPI", "480")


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
        if (t or d or "WebView" in cls) and b:
            m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", b)
            if m:
                x1, y1, x2, y2 = map(int, m.groups())
                nodes.append({"text": t or d, "cls": cls, "x": (x1 + x2) // 2, "y": (y1 + y2) // 2,
                              "x1": x1, "y1": y1, "x2": x2, "y2": y2})
    return nodes


def screen_width():
    # "Physical size: 320x640" and "Override size: 1080x2340" can both be printed;
    # the override is the one the app is laid out on, so prefer it.
    out = adb("shell", "wm", "size").stdout
    m = re.search(r"Override size:\s*(\d+)x(\d+)", out) or re.search(r"(\d+)x(\d+)", out)
    return int(m.group(1)) if m else 0


def screen_size():
    out = adb("shell", "wm", "size").stdout
    m = re.search(r"Override size:\s*(\d+)x(\d+)", out) or re.search(r"(\d+)x(\d+)", out)
    return (int(m.group(1)), int(m.group(2))) if m else (0, 0)


def tap_frac(fx, fy):
    """Tap by position as a fraction of the screen, so the same script works on a
    320x640 AVD and on a real 1080x1920 phone."""
    w, h = screen_size()
    x, y = int(w * fx), int(h * fy)
    adb("shell", "input", "tap", str(x), str(y))
    print(f"[tap] frac {fx:.3f},{fy:.3f} -> {x},{y}")
    time.sleep(0.8)


def window_bounds():
    """The window the Activity is drawing in, and the display it sits on.
    If mAppBounds is narrower than the display, a gap on screen is the window,
    not the page."""
    out = adb("shell", "dumpsys", "window").stdout
    app = re.findall(r"mAppBounds=Rect\((\d+), (\d+) - (\d+), (\d+)\)", out)
    bounds = re.findall(r"mBounds=Rect\((\d+), (\d+) - (\d+), (\d+)\)", out)
    return app, bounds


def layout_report(label, nodes):
    w, h = screen_size()
    app, bounds = window_bounds()
    print(f"[window] {label}: display={w}x{h} mAppBounds={app[:2]} mBounds={bounds[:2]}")
    if nodes and w:
        widest = max(nodes, key=lambda n: n["x2"])
        over = [n for n in nodes if n["x2"] > w + 1]
        print(f"[edges] {label}: display_width={w} widest_right_edge={widest['x2']} "
              f"({widest['text'][:40]!r}) elements_past_right_edge={len(over)}")
        for n in over[:5]:
            print(f"[edges] {label}: PAST EDGE x2={n['x2']} text={n['text'][:50]!r}")
        left = min(n["x1"] for n in nodes)
        print(f"[edges] {label}: leftmost_edge={left} rightmost_edge={widest['x2']} "
              f"covered={widest['x2'] - left}px of {w}px")


def show(label):
    nodes = dump()
    print(f"[screen] {label}: " + " | ".join(n["text"] for n in nodes)[:900])
    layout_report(label, nodes)
    return nodes


def tap_text(label, exact=False, bottom=False):
    """Tap the element whose text matches, then re-dump and say whether the
    screen changed. bottom=True takes the lowest match, which is the tab bar
    rather than a same-named item inside an open drawer."""
    before = dump()
    hits = [n for n in before if ((n["text"] == label) if exact else (label in n["text"]))]
    if not hits:
        print(f"[tap] NOT FOUND: {label}")
        return False
    n = max(hits, key=lambda h: h["y"]) if bottom else hits[0]
    adb("shell", "input", "tap", str(n["x"]), str(n["y"]))
    print(f"[tap] {label} at {n['x']},{n['y']} (y1={n['y1']} y2={n['y2']})")
    time.sleep(2.0)
    after = dump()
    a = " ".join(x["text"] for x in before)[:400]
    b = " ".join(x["text"] for x in after)[:400]
    print(f"[tap] {label}: screen changed={'yes' if a != b else 'NO'}")
    return True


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


def api(path, method="GET", body=None):
    req = urllib.request.Request(
        f"https://api.github.com/repos/{REPO}/contents/{path}", method=method
    )
    if TOKEN:
        req.add_header("Authorization", f"Bearer {TOKEN}")
    req.add_header("Accept", "application/vnd.github+json")
    data = None
    if body is not None:
        data = json.dumps(body).encode()
        req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, data=data, timeout=20) as r:
        return json.loads(r.read().decode())


def publish(path, text, message):
    """Write a small text file to the repo through the contents API."""
    if not TOKEN:
        print(f"[publish] no token, cannot publish {path}")
        return False
    for attempt in range(3):
        try:
            sha = None
            try:
                sha = api(path).get("sha")
            except Exception:
                sha = None
            body = {
                "message": message,
                "content": base64.b64encode(text.encode()).decode(),
            }
            if sha:
                body["sha"] = sha
            api(path, "PUT", body)
            print(f"[publish] {path} = {text.strip()[:80]}")
            return True
        except Exception as e:
            print(f"[publish] retry {attempt}: {e}")
            time.sleep(3)
    return False


def read_code():
    """The issued activation code, through the API so no cache can hide it."""
    if TOKEN:
        try:
            got = base64.b64decode(api(CODE_FILE)["content"]).decode().strip()
            if got and got.lower() != "none" and "-" in got:
                return got
            # the API answered: "none" means no code has been issued yet, and a
            # cached raw.githubusercontent copy must not be allowed to stand in
            return ""
        except Exception as e:
            print("[code] api:", e)
    try:
        url = f"https://raw.githubusercontent.com/{REPO}/main/{CODE_FILE}"
        got = urllib.request.urlopen(url + "?t=" + str(int(time.time())), timeout=10).read().decode().strip()
        if got and got.lower() != "none" and "-" in got:
            return got
    except Exception as e:
        print("[code] raw:", e)
    return ""


def main():
    os.makedirs(OUT, exist_ok=True)
    adb("shell", "svc", "power", "stayon", "true")
    adb("shell", "settings", "put", "system", "screen_off_timeout", "1800000")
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
    adb("shell", "am", "force-stop", "com.sho.accounts.online")
    if os.path.exists(key):
        adb("push", key, "/data/local/tmp/devkey.json")
        adb("root")
        time.sleep(2)
        adb("shell", "mkdir", "-p", "/data/data/com.sho.accounts.online/files/state")
        adb("shell", "cp", "/data/local/tmp/devkey.json", "/data/data/com.sho.accounts.online/files/state/devkey.json")
        uid = adb("shell", "stat", "-c", "%u", "/data/data/com.sho.accounts.online").stdout.strip()
        gid = adb("shell", "stat", "-c", "%g", "/data/data/com.sho.accounts.online").stdout.strip()
        if uid:
            adb("shell", "chown", "-R", uid + ":" + gid, "/data/data/com.sho.accounts.online/files/state")
            adb("shell", "chmod", "600", "/data/data/com.sho.accounts.online/files/state/devkey.json")
        print("[key] restored")
    # 480dpi on the 1080px screen is the 360dp phone width, set BEFORE the app
    # starts so the gate and the app are both laid out at the width being judged
    adb("shell", "wm", "density", DPI)
    time.sleep(3)
    print("[display] wm density:", adb("shell", "wm", "density").stdout.strip().replace("\n", " | "))
    adb("shell", "am", "start", "-W", "-n", "com.sho.accounts.online/com.sho.app.MainActivity")
    time.sleep(25)
    shot("01-start")
    nodes = show("start")
    # a Chrome first-run screen can steal the foreground and every measurement
    # then describes Chrome, not the app: dismiss it and bring the app back
    first = " ".join(n["text"] for n in nodes)
    # an ANR dialog ("... isn't responding") steals the screen the same way
    if "isn't responding" in first or "Not Responding" in first:
        print("[walk] ANR dialog on screen - dismissing")
        adb("shell", "input", "keyevent", "4")
        time.sleep(2)
        adb("shell", "am", "start", "-W", "-n", "com.sho.accounts.online/com.sho.app.MainActivity")
        time.sleep(20)
        nodes = show("start-retry")
        first = " ".join(n["text"] for n in nodes)
    if "Welcome to Chrome" in first or "أهلاً بك في Chrome" in first:
        print("[walk] chrome welcome stole the screen - dismissing")
        for _ in range(3):
            adb("shell", "input", "keyevent", "4")
            time.sleep(1)
        adb("shell", "am", "start", "-W", "-n", "com.sho.accounts.online/com.sho.app.MainActivity")
        time.sleep(20)
        nodes = show("start-retry")
    print("[diag] " + adb("logcat", "-d", "-s", "ShoDiag:I").stdout.replace("\n", " || ")[:2000])
    if not os.path.exists(key):
        adb("root")
        time.sleep(2)
        got = adb("shell", "cat", "/data/data/com.sho.accounts.online/files/state/devkey.json").stdout.strip()
        print("[key] pulled:", got[:400])

    # publish the device code this emulator is showing, so a licence can be
    # issued for the device that is actually running
    device = ""
    for n in nodes:
        m = re.search(r"SHO-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}", n["text"])
        if m:
            device = m.group(0)
            break
    if not device:
        for _ in range(6):
            for n in dump():
                m = re.search(r"SHO-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}", n["text"])
                if m:
                    device = m.group(0)
                    break
            if device:
                break
            time.sleep(5)
    print("[device]", device or "NOT FOUND")
    published = False
    if device:
        with open(f"{OUT}/device-code.txt", "w") as f:
            f.write(device + "\n")
        published = publish(DEVICE_FILE, device + "\n", "ci: device code for this run")
    if device and not published:
        # no point waiting: nobody can issue a licence for a code that never
        # left this machine
        print("[act] device code could not be published - stopping instead of waiting")

    # activation gate: phone, then the issued code, then the button
    code = os.environ.get("SHO_CODE", "").strip()
    if not code and device and published:
        deadline = time.time() + WAIT_MIN * 60
        while time.time() < deadline:
            code = read_code()
            if code:
                print("[code] got one")
                break
            print("[code] waiting for the licence to be issued")
            time.sleep(15)
    if code:
        # The gate is a web page inside the WebView: uiautomator sees one web
        # node, not EditTexts, so the fields are tapped by their place on the
        # 320x640 screen (see shots/01-start.png) and typed into with `input
        # text`, which goes to the focused field.
        tap_frac(0.5, float(os.environ.get("SHO_GATE_PHONE_Y") or "0.620"))   # the phone field
        type_text(ACTIVATION_PHONE)
        # Tab moves the web form's focus to the next field: tapping by place
        # missed it once the on-screen keyboard had shifted the page
        adb("shell", "input", "keyevent", "61")
        time.sleep(0.6)
        type_text(code.replace("-", ""))
        shot("02-code-filled")
        # Submit with Enter: the button node's bounds come back inverted on some
        # layouts (y1 > y2), so a tap computed from them misses. Enter submits the
        # web form from the field that has focus, whatever the layout is.
        adb("shell", "input", "keyevent", "66")
        time.sleep(6)
        if "لسه مش مفعّل" in " ".join(n["text"] for n in dump()):
            # the soft keyboard swallows the Enter; close it, then tap the button,
            # and fall back to a fractional tap when uiautomator returns inverted bounds
            adb("shell", "input", "keyevent", "4")
            time.sleep(2)
            if not tap_text("فعّل الجهاز") or "لسه مش مفعّل" in " ".join(n["text"] for n in dump()):
                tap_frac(0.5, float(os.environ.get("SHO_GATE_BTN_Y") or "0.84"))
            time.sleep(6)
        print("[act] gate text: " + " | ".join(n["text"] for n in dump())[:400])
        shot("03-after-activation")
        show("after activation")
        if not tap_text("تحقق من التفعيل"):
            print("[act] no verify button")
        time.sleep(8)
        shot("04-verified")
        show("after verify")
    else:
        print("[act] no activation code arrived in time")
        return

    gate = " ".join(n["text"] for n in dump())
    if "لسه مش مفعّل" in gate or "كود التفعيل (من المالك)" in gate:
        print("[act] the gate is still up - activation did not take")
        return

    # first run: name / phone / password. The page is a web form, so Tab walks
    # the fields and Enter submits - no coordinates needed.
    # Field order on the page: name, shop name, shop phone (optional), shop
    # address (optional), phone, password, then the button. `input text` only
    # carries ASCII, so the test account uses Latin words - Arabic typed this
    # way arrives empty, which is why the first attempt left the name blank.
    def tab(n=1, wait=0.5):
        for _ in range(n):
            adb("shell", "input", "keyevent", "61")
            time.sleep(wait)

    page_now = " ".join(n["text"] for n in dump())
    if "تسجيل الدخول" in page_now:
        # The server already holds a shop for this phone (the licence was reissued for
        # the same number), so the app opens the sign-in form instead of the setup form.
        # The fields are a web form: tap the two boxes where they sit on a 360dp phone,
        # with the keyboard closed so the page is not pushed up.
        print("[login] this phone already has a shop - signing in")
        adb("shell", "input", "keyevent", "4")
        time.sleep(1.5)
        tap_frac(0.5, 0.40)
        type_text(ACC_PHONE)
        adb("shell", "input", "keyevent", "4")
        time.sleep(1.0)
        tap_frac(0.5, 0.55)
        type_text(ACC_PASS)
        adb("shell", "input", "keyevent", "4")
        time.sleep(1.0)
        shot("05-filled")
        if not tap_text("ادخل"):
            adb("shell", "input", "keyevent", "66")
        time.sleep(14)
        shot("06-after-setup")
        show("after sign-in")
    else:
        tab()
        type_text(ACC_NAME)
        tab()
        type_text(ACC_SHOP)
        # three Tabs: shop phone, shop address, then the phone field itself
        tab(3)
        type_text(ACC_PHONE)
        tab()
        type_text(ACC_PASS)
        shot("05-filled")
        tab()
        adb("shell", "input", "keyevent", "66")
        time.sleep(10)
        shot("06-after-setup")
        show("after setup")

    # The gate and the setup form are tapped by their place on the small
    # emulator screen; the app's own screens are laid out for a phone, and on a
    # 320x640 screen the page overflows sideways so element centres fall outside
    # the viewport and taps miss. Switch to a real phone size before walking.
    # No wm size override: on this AVD it produced a 640x1280 framebuffer that is not a
    # phone at all. The runner boots a real phone profile instead (1080px wide), and the
    # density alone decides the dp width: 1080px at 480dpi = 360dp.
    print("[display] wm size:", adb("shell", "wm", "size").stdout.strip().replace("\n", " | "))
    print("[display] wm density:", adb("shell", "wm", "density").stdout.strip().replace("\n", " | "))
    shot("09-phone-size")
    show("phone size")

    # A drawer left open from an earlier stray tap swallows the tab taps: every
    # label also exists inside it. Close it first, then tap the tab bar itself.
    # ONE back press: the app asks for a second press inside 2s before it leaves,
    # so a second press here closed the app and every tab tap after it missed.
    adb("shell", "input", "keyevent", "4")
    time.sleep(2.5)
    shot("08-closed")
    show("drawer closed")
    for i, label in enumerate(("المبيعات", "المخزن", "الديون", "التقارير", "الخزنة", "الإعدادات", "الرئيسية")):
        if tap_text(label, bottom=True):
            time.sleep(3)
            shot(f"1{i}-{label}")
            show(label)
    # the diag build samples the page for five minutes; dump the buffer now that
    # the app's own screens have been walked, so the home-screen numbers are in
    # the run log and not just on a dead emulator
    diag_all = adb("logcat", "-d", "-s", "ShoDiag:I").stdout
    open("shots/diag.txt", "w", encoding="utf8").write(diag_all)
    print("[diag-home] " + diag_all.replace("\n", " || "))
    try:
        ltr_pass()
    except Exception as e:
        print("[diag-ltr] failed:", e)


def ltr_pass():
    """Restart the same apk with forceLtr and measure again: if the dark band
    moves, it is the container; if it stays, it is the page."""
    adb("shell", "am", "force-stop", "com.sho.accounts.online")
    time.sleep(2)
    adb("shell", "am", "start", "-W", "-n", "com.sho.accounts.online/com.sho.app.MainActivity", "--ez", "forceLtr", "true")
    time.sleep(15)
    shot("20-ltr")
    show("ltr")
    print("[diag-ltr] " + adb("logcat", "-d", "-s", "ShoDiag:I").stdout.replace("\n", " || ")[:2000])


if __name__ == "__main__":
    main()
