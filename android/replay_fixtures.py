#!/usr/bin/env python3
"""Replay the captured worker fixtures against a running sho-serve and fail on
any difference.

    python3 replay_fixtures.py --base http://127.0.0.1:18080 --fixtures tests/fixtures/api.json

The cases come from the original worker (v31.46 under miniflare), so a match
means the Rust core behaves like the app the shop actually uses.

Kept from the fixtures' own rules: the cases run in order against one empty
database, the session from login is carried on every later request, and ids and
timestamps are ignored because they change on every run of the worker too.
"""
import argparse
import json
import re
import sys
import urllib.error
import urllib.request

IGNORED_KEYS = {
    "id", "ts", "createdAt", "invoiceId", "saleId", "debtId", "invNo",
    "cashier", "hasImage", "session", "code", "expiresAt", "token",
}


def call(url, method, body, session):
    data = None if body is None else json.dumps(body).encode()
    headers = {"Content-Type": "application/json"}
    if session:
        headers["Cookie"] = "bel_session=" + session
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw else None), r.headers
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, (json.loads(raw) if raw else None), e.headers
        except Exception:
            return e.code, None, e.headers


def diff(a, b, path="", out=None):
    if out is None:
        out = []
    if len(out) >= 200:
        return out
    if isinstance(a, dict) and isinstance(b, dict):
        for k in sorted(set(a) | set(b)):
            if k in IGNORED_KEYS:
                continue
            p = f"{path}.{k}" if path else k
            if k not in a:
                out.append(f"{p}: extra in core")
            elif k not in b:
                out.append(f"{p}: missing in core")
            else:
                diff(a[k], b[k], p, out)
    elif isinstance(a, list) and isinstance(b, list):
        if len(a) != len(b):
            out.append(f"{path}: {len(a)} in worker, {len(b)} in core")
        for i in range(min(len(a), len(b))):
            diff(a[i], b[i], f"{path}[{i}]", out)
    elif a != b:
        out.append(f"{path}: worker={json.dumps(a, ensure_ascii=False)[:70]} core={json.dumps(b, ensure_ascii=False)[:70]}")
    return out


def newest_codes(base, session):
    status, js, _ = call(base + "/api/bootstrap", "GET", None, session)
    if status != 200 or not isinstance(js, dict):
        return []
    state = js.get("state") or {}
    out = []
    for key in ("sales", "invoices"):
        for row in (state.get(key) or []):
            if isinstance(row, dict) and row.get("code"):
                out.append(row["code"])
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", default="http://127.0.0.1:18080")
    ap.add_argument("--fixtures", default="tests/fixtures/api.json")
    ap.add_argument("--show", type=int, default=8)
    args = ap.parse_args()

    cases = json.load(open(args.fixtures, encoding="utf-8"))["cases"]
    session = ""
    product_map = {}
    sale_alias = {}
    rows = []
    bad = 0
    total = 0

    for c in cases:
        path = c["path"]
        body = c["body"]

        # a fixture id we made up on an earlier run: use the one the core made
        m = re.match(r"^/api/sales/([^/]+)/returns$", path)
        if m and m.group(1) in sale_alias:
            path = path.replace(m.group(1), sale_alias[m.group(1)])
        if isinstance(body, dict) and body.get("productId") in product_map:
            body = dict(body, productId=product_map[body["productId"]])

        status, js, headers = call(args.base + path, c["method"], body, session)

        if c["name"] == "login-ok" and isinstance(js, dict) and js.get("session"):
            session = js["session"]
        if not session and headers is not None:
            cookie = headers.get("Set-Cookie") or ""
            hit = re.search(r"bel_session=([^;]+)", cookie)
            if hit:
                session = hit.group(1)

        # remember ids the core invented so later cases can point at them
        if isinstance(js, dict) and isinstance(js.get("product"), dict):
            fix = (c.get("json") or {}).get("product") if isinstance(c.get("json"), dict) else None
            if isinstance(fix, dict) and fix.get("id"):
                product_map[fix["id"]] = js["product"].get("id")
        if c["name"] == "bootstrap-one-product" and isinstance(js, dict):
            try:
                core_pid = js["state"]["products"][0]["id"]
                fix_pid = c["json"]["state"]["products"][0]["id"]
                product_map[fix_pid] = core_pid
            except Exception:
                pass
        if m and m.group(1) not in sale_alias:
            codes = newest_codes(args.base, session)
            if codes:
                sale_alias[m.group(1)] = codes[0]

        if status != c["status"]:
            said = ""
            if isinstance(js, dict):
                said = str(js.get("error") or js)[:160]
            elif js is not None:
                said = str(js)[:160]
            d = [f"status: worker={c['status']} core={status}  core said: {said}"]
        else:
            d = diff(c.get("json"), js)
        total += len(d)
        if d:
            bad += 1
        rows.append((c["name"], c["status"], status, d))

    print(f"{'case':30} {'worker':>7} {'core':>7} {'diffs':>6}")
    print("-" * 58)
    for name, ws, cs, d in rows:
        print(f"{name:30} {ws:>7} {cs:>7} {len(d):>6}")
        for line in d[: args.show]:
            print(f"    - {line}")
    print("-" * 58)
    print(f"cases: {len(rows)}   cases with differences: {bad}   differing fields: {total}")
    print(f"FIXTURES {'NO' if bad else 'YES'}")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
