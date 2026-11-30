#!/bin/zsh
# Lists every UI text that has no Catalan translation yet.
# Keys come from SwiftUI literals (the compiler's own list) and from L("...") / Lf("...") calls.
# Usage: tools/check-strings.sh [--keys]   (--keys prints all keys instead of checking)
cd "${0:A:h}/.." || exit 1
strings=Resources/ca.lproj/Localizable.strings

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

swift build -c release -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$tmp" >"$tmp/build.log" 2>&1 \
  || { tail -20 "$tmp/build.log"; echo "build failed"; exit 1; }

/usr/bin/python3 - "$tmp" "$strings" "${1:-}" <<'PY'
import glob, json, re, subprocess, sys

tmp, strings, mode = sys.argv[1:4]
keys = set()

# SwiftUI keys
for path in glob.glob(tmp + "/**/*.stringsdata", recursive=True):
    data = json.load(open(path))
    for entries in data.get("tables", {}).get("Localizable", []):
        keys.add(entries["key"])

# L("...") and Lf("...") literals
lit = re.compile(r'\bLf?\(\s*"((?:[^"\\]|\\.)*)"')
for path in glob.glob("Sources/Veu/*.swift"):
    code = "\n".join(l for l in open(path, encoding="utf-8").read().split("\n") if not l.lstrip().startswith("//"))
    for m in lit.finditer(code):
        text = m.group(1)
        text = text.replace('\\"', '"').replace("\\n", "\n").replace("\\\\", "\\")
        keys.add(text)

def relevant(k):
    if not re.search(r"[^\W\d_]", k):  # no letters
        return False
    return bool(re.sub(r"%(@|lld|lf|d|\.\d+f)|\s", "", k)) and bool(re.search(r"[^\W\d_]", re.sub(r"%(@|lld|lf|d)", "", k)))

keys = sorted(k for k in keys if k and relevant(k))
if mode == "--keys":
    print("\n".join(keys))
    sys.exit(0)

lint = subprocess.run(["plutil", "-lint", strings], capture_output=True, text=True)
if lint.returncode != 0:
    print(lint.stdout + lint.stderr)
    sys.exit(1)
have = json.loads(subprocess.run(["plutil", "-convert", "json", "-o", "-", strings],
                                 capture_output=True, text=True, check=True).stdout)
missing = [k for k in keys if k not in have or not have[k]]
for k in missing:
    print("missing:", json.dumps(k, ensure_ascii=False))
# Keep format specifiers in step with the English.
bad = 0
for k in keys:
    if k in have and re.findall(r"%(?:@|lld|lf|%)", k) != re.findall(r"%(?:@|lld|lf|%)", have[k]):
        print("format mismatch:", json.dumps(k, ensure_ascii=False))
        bad += 1
print(f"{len(keys)} keys, {len(missing)} missing, {bad} format mismatches")
sys.exit(1 if missing or bad else 0)
PY
