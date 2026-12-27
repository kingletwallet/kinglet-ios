#!/usr/bin/env python3
"""Lists English text in the app's code that is not in its String Catalog (db-41).

The catalog holds what the compiler saw as localizable. A sentence missing from it is shown
as written in every language: passed on as a plain String (a `?? "…"` fallback, a
`LabeledContent(value:)`, a UIKit label), or dropped by the compiler's extraction (it lists
only the first literal of a switch expression whose type is optional). Debug-only code is
skipped, and a line ending in `// verbatim` is text that is the same in every language.

    scripts/strings-literals.py    exits 1 and lists them if there are any
"""
import json
import pathlib
import re
import sys

REPO = pathlib.Path(__file__).resolve().parent.parent
CATALOG = REPO / "App/Resources/Localizable.xcstrings"
SOURCES = REPO / "App/Sources"
DEBUG_ONLY = {"PreviewSupport.swift", "BroadcastFault.swift"}
# Not text: AppStorage keys and the like.
IGNORED = {"showDetails", "CFBundleShortVersionString", "CFBundleVersion", "KingletCommit"}


def literals(line):
    """The string literals on a line, each with its interpolations replaced by \\0."""
    i = 0
    while (start := line.find('"', i)) != -1:
        out, j, depth = [], start + 1, 0
        while j < len(line):
            c = line[j]
            if depth == 0 and c == "\\" and line[j + 1:j + 2] == "(":
                depth, j = 1, j + 2
                out.append("\0")
                continue
            if depth:
                depth += {"(": 1, ")": -1}.get(c, 0)
            elif c == "\\":
                out.append(line[j + 1:j + 2])
                j += 1
            elif c == '"':
                break
            else:
                out.append(c)
            j += 1
        yield "".join(out)
        i = j + 1


def main():
    keys = json.loads(CATALOG.read_text())["strings"]
    # A key's format specifiers stand for the code's interpolations, and "%%" for a plain "%".
    known = {re.sub(r"%(lld|llu|@)", "\0", k).replace("%%", "%") for k in keys}
    missing = []
    for path in sorted(SOURCES.glob("*.swift")):
        if path.name in DEBUG_ONLY:
            continue
        debug = False
        for number, line in enumerate(path.read_text().splitlines(), 1):
            code = line.strip()
            if code.startswith("#if DEBUG"):
                debug = True
            elif code.startswith("#endif"):
                debug = False
            if debug or code.startswith("//") or code.endswith("// verbatim"):
                continue
            # A translator's comment is not shown to anyone.
            for text in literals(re.sub(r'comment:\s*"(?:[^"\\]|\\.)*"', "", line)):
                if re.search(r"[A-Z][a-z]", text) and text not in IGNORED and text not in known:
                    missing.append(f"{path.relative_to(REPO)}:{number}: {text[:100]!r}")
    if missing:
        print("Text not in App/Resources/Localizable.xcstrings, so never translated:")
        print("\n".join(missing))
        return 1
    print("Every text in the app's code is in its String Catalog")
    return 0


if __name__ == "__main__":
    sys.exit(main())
