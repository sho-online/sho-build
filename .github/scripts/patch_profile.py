"""Rewrite the workspace release profile for size (gym-size workflow)."""
import io, re, sys

p = sys.argv[1] if len(sys.argv) > 1 else "Cargo.toml"
s = io.open(p, encoding="utf-8").read()

new = (
    '[profile.release]\n'
    'opt-level = "z"\n'
    'lto = "fat"\n'
    'codegen-units = 1\n'
    'strip = true\n'
    'panic = "abort"\n'
    'debug = 0\n'
)

s = re.sub(r'(?ms)^\[profile\.release\]\s*\n(?:(?!^\[profile\.).*\n)*', new, s, count=1)
s = re.sub(r'(?ms)^\[profile\.release\.package\.(?:windows|windows-core)\]\s*\n(?:(?!^\[).*\n)*', '', s)
io.open(p, "w", encoding="utf-8", newline="\n").write(s)
print("rewritten:", p)
