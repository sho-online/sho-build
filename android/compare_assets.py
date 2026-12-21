import hashlib
import sys
import zipfile

new, old = zipfile.ZipFile(sys.argv[1]), zipfile.ZipFile(sys.argv[2])


def assets(z):
    return {n: hashlib.md5(z.read(n)).hexdigest() for n in z.namelist() if n.startswith("assets/")}


a, b = assets(new), assets(old)
same = [n for n in sorted(set(a) & set(b)) if a[n] == b[n]]
diff = [n for n in sorted(set(a) & set(b)) if a[n] != b[n]]
only_new = sorted(set(a) - set(b))
only_old = sorted(set(b) - set(a))
print(f"assets same={len(same)} diff={len(diff)} only_in_new={only_new} only_in_shipped={only_old}")
for n in diff:
    print("DIFF", n, a[n], b[n])
print("ASSET_PARITY", "YES" if not diff and not only_new and not only_old else "NO")
