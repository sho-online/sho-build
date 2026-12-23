#!/usr/bin/env python3
"""Let an old Android WebView create the owner account.

The app's page asks for `crypto.randomUUID` while it builds the setup request.
That function arrived in Chrome/WebView 92; an older WebView throws
"crypto.randomUUID is not a function" and the page turns it into
«مشكلة في السيرفر» - a server error that never reached the server.

This adds a UUID v4 built from `crypto.getRandomValues` (with a last-resort
fallback) to the page and to its worker. Nothing else about the page changes:
the script is prepended to the worker and injected as the first script in the
page, before the app's own code runs.

    python3 webview_polyfill.py <assets/app directory>
"""
import os
import sys

MARK = "/* sho-webview-polyfill */"
POLYFILL = MARK + r"""
(function () {
  var c = (typeof crypto !== 'undefined') ? crypto : null;
  if (!c) { return; }
  if (typeof c.randomUUID === 'function') { return; }
  c.randomUUID = function () {
    var b = new Uint8Array(16);
    if (typeof c.getRandomValues === 'function') {
      c.getRandomValues(b);
    } else {
      for (var i = 0; i < 16; i++) { b[i] = Math.floor(Math.random() * 256); }
    }
    b[6] = (b[6] & 0x0f) | 0x40;   /* version 4 */
    b[8] = (b[8] & 0x3f) | 0x80;   /* variant 10 */
    var h = [];
    for (var i = 0; i < 16; i++) { h.push((b[i] + 0x100).toString(16).slice(1)); }
    return h.slice(0, 4).join('') + '-' + h.slice(4, 6).join('') + '-' +
           h.slice(6, 8).join('') + '-' + h.slice(8, 10).join('') + '-' +
           h.slice(10, 16).join('');
  };
})();
"""


def inject(app_dir):
    changed = []
    # the worker is worker.mjs in the Android tree and worker.js in the v31.x
    # offline tree; both need the polyfill because both call crypto.randomUUID
    for name in ("worker.mjs", "worker.js"):
        worker = os.path.join(app_dir, name)
        if not os.path.exists(worker):
            continue
        src = open(worker, encoding="utf-8").read()
        if MARK not in src:
            open(worker, "w", encoding="utf-8").write(POLYFILL + src)
            changed.append((name, len(src), os.path.getsize(worker)))
    index = os.path.join(app_dir, "index.html")
    if os.path.exists(index):
        src = open(index, encoding="utf-8").read()
        if MARK not in src:
            tag = "<script>" + POLYFILL + "</script>"
            low = src.lower()
            at = low.find("<head>")
            if at >= 0:
                at += len("<head>")
            else:
                at = 0
            out = src[:at] + tag + src[at:]
            open(index, "w", encoding="utf-8").write(out)
            changed.append(("index.html", len(src), len(out)))
    return changed


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("usage: webview_polyfill.py <assets/app directory>")
        raise SystemExit(2)
    for name, before, after in inject(sys.argv[1]):
        print(f"[polyfill] {name}: {before} -> {after} bytes")
    if not os.path.exists(os.path.join(sys.argv[1], "index.html")):
        print("[polyfill] no index.html found")
        raise SystemExit(1)
