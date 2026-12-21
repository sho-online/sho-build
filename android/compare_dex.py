#!/usr/bin/env python3
"""Compare the DEX code of two APKs: class descriptors and, per class, method names.

Exit 0 only when both sides carry exactly the same classes and, for every class,
the same multiset of method names. Any difference is printed by name and exits 1.

No external tools needed: this reads classes*.dex straight out of each APK.
"""
import sys
import zipfile


def uleb(b, o):
    r = s = 0
    while True:
        x = b[o]
        o += 1
        r |= (x & 0x7F) << s
        if not x & 0x80:
            return r, o
        s += 7


def parse(b):
    (string_ids_size, string_ids_off, type_ids_size, type_ids_off,
     proto_ids_size, proto_ids_off, method_ids_size, method_ids_off,
     class_defs_size, class_defs_off) = [int.from_bytes(b[i:i + 4], "little")
                                         for i in (56, 60, 64, 68, 72, 76, 88, 92, 96, 100)]
    strings = []
    for i in range(string_ids_size):
        o = int.from_bytes(b[string_ids_off + 4 * i:string_ids_off + 4 * i + 4], "little")
        _, o = uleb(b, o)
        e = b.index(b"\x00", o)
        strings.append(b[o:e].decode("utf-8", "replace"))
    types = []
    for i in range(type_ids_size):
        o = type_ids_off + 4 * i
        types.append(strings[int.from_bytes(b[o:o + 4], "little")])
    methods = []
    for i in range(method_ids_size):
        o = method_ids_off + 8 * i
        cls = int.from_bytes(b[o:o + 2], "little")
        name = int.from_bytes(b[o + 4:o + 8], "little")
        methods.append((types[cls], strings[name]))
    out = {}
    for i in range(class_defs_size):
        o = class_defs_off + 32 * i
        desc = types[int.from_bytes(b[o:o + 4], "little")]
        cdo = int.from_bytes(b[o + 24:o + 28], "little")
        names = []
        if cdo:
            p = cdo
            sf, p = uleb(b, p)
            inf, p = uleb(b, p)
            dm, p = uleb(b, p)
            vm, p = uleb(b, p)
            for _ in range(sf + inf):
                _, p = uleb(b, p)
                _, p = uleb(b, p)
            for count in (dm, vm):
                idx = 0
                for _ in range(count):
                    d, p = uleb(b, p)
                    idx += d
                    _, p = uleb(b, p)
                    _, p = uleb(b, p)
                    names.append(methods[idx][1])
        out.setdefault(desc, []).extend(names)
    return out


def read_apk(path):
    res = {}
    with zipfile.ZipFile(path) as z:
        dexes = sorted(n for n in z.namelist()
                       if n.startswith("classes") and n.endswith(".dex"))
        if not dexes:
            raise SystemExit("no classes*.dex in %s" % path)
        for n in dexes:
            for k, v in parse(z.read(n)).items():
                res.setdefault(k, []).extend(v)
    return res


def main():
    if len(sys.argv) != 3:
        raise SystemExit("usage: compare_dex.py NEW.apk SHIPPED.apk")
    new, old = read_apk(sys.argv[1]), read_apk(sys.argv[2])
    bad = False
    for label, a, b in (("new", new, old), ("shipped", old, new)):
        only = sorted(set(a) - set(b))
        if only:
            bad = True
            print("%s: %d class(es) not in the other side" % (label, len(only)))
            for c in only:
                print("  %s" % c)
    for c in sorted(set(new) & set(old)):
        from collections import Counter
        cn, co = Counter(new[c]), Counter(old[c])
        if cn != co:
            bad = True
            print("class %s: methods differ" % c)
            for m in sorted(set(cn) - set(co)):
                print("  only in new:     %s" % m)
            for m in sorted(set(co) - set(cn)):
                print("  only in shipped: %s" % m)
            for m in sorted(set(cn) & set(co)):
                if cn[m] != co[m]:
                    print("  count differs:   %s new=%d shipped=%d" % (m, cn[m], co[m]))
    ncm = sum(len(v) for v in new.values())
    ocm = sum(len(v) for v in old.values())
    print("classes new=%d shipped=%d | methods new=%d shipped=%d"
          % (len(new), len(old), ncm, ocm))
    print("DEX_PARITY %s" % ("NO" if bad else "YES"))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
