#!/usr/bin/env python3
"""licenses.py [--check]: writes App/Resources/Licenses.json, the list of what the app is
built from and the license texts that must go with it (db-24). The Licenses screen shows it.

Read from the build itself, never written by hand, so a new or changed dependency shows up:
- Rust: every crate bdk-ffi links on iOS, as cargo tree resolves it with the features
  Kinglet builds with (bootstrap.sh). Proc-macro crates only run at build time and are
  left out, with what only they use.
  License files come from the crate, else from the root of its git checkout or repository,
  else the standard text for its SPDX id in scripts/licenses/, with the crate's authors as
  the copyright line where the license asks for one.
- Swift: BlakeUR at the revision in Package.resolved.
- By hand, as Cargo does not list them: Kinglet itself, the Rust standard library, the
  SQLite that rusqlite compiles in and the Poppins Black font of the large titles, whose
  license is kept next to the standard texts as it came with the font (OFL, with its
  copyright line).

--check only compares with the file in the repository and fails if it is out of date.
Needs Vendor/ from bootstrap.sh and a resolved KingletKit package (BlakeUR checkout).
"""
import hashlib
import json
import os
import re
import subprocess
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FFI = os.path.join(REPO, "Vendor", "xbt-bdk-ffi", "bdk-ffi")
TEXTS = os.path.join(REPO, "scripts", "licenses")
OUT = os.path.join(REPO, "App", "Resources", "Licenses.json")
TARGET = "aarch64-apple-ios"
LICENSE_PREFIXES = ("LICENSE", "LICENCE", "COPYING", "NOTICE", "UNLICENSE")
# Standard texts for crates that ship none. MIT and MITNFA get a copyright line first.
STANDARD = {"MIT": "MIT.txt", "MITNFA": "MITNFA.txt", "Apache-2.0": "Apache-2.0.txt",
            "MPL-2.0": "MPL-2.0.txt", "CC0-1.0": "CC0-1.0.txt"}
NEEDS_COPYRIGHT = {"MIT", "MITNFA"}


def fail(message):
    sys.exit(f"licenses.py: {message}")


def read(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        # Trailing spaces and blank lines at the end differ between copies of one license.
        return "\n".join(line.rstrip() for line in f.read().splitlines()).strip() + "\n"


def license_files(directory):
    if not os.path.isdir(directory):
        return []
    return sorted(os.path.join(directory, name) for name in os.listdir(directory)
                  if name.upper().startswith(LICENSE_PREFIXES)
                  and os.path.isfile(os.path.join(directory, name)))


def checkout_root(path):
    """The top of a git dependency's checkout (~/.cargo/git/checkouts/<repo>/<rev>) or of
    the repository a path dependency lives in."""
    d = os.path.dirname(path)
    while d != os.path.dirname(d):
        if os.path.basename(os.path.dirname(os.path.dirname(d))) == "checkouts" or \
                os.path.exists(os.path.join(d, ".git")):
            return d
        d = os.path.dirname(d)
    return None


def spdx_ids(expression):
    return [t for t in re.split(r"[\s()/]+", expression or "")
            if t and t not in ("OR", "AND", "WITH")]


def standard_texts(expression, authors):
    texts = []
    for spdx in spdx_ids(expression):
        if spdx not in STANDARD:
            fail(f"no standard text for {spdx} (in {expression}); add it to scripts/licenses/")
        text = read(os.path.join(TEXTS, STANDARD[spdx]))
        if spdx in NEEDS_COPYRIGHT and authors:
            # Authors without their e-mail addresses. Without authors no line, as in the
            # MIT file of BDK's own repository.
            names = ", ".join(re.sub(r"\s*<[^>]*>", "", a) for a in authors)
            text = f"Copyright (c) {names}\n\n{text}"
        texts.append(text)
    return texts


def source_url(package):
    source = package.get("source") or ""
    if source.startswith("registry+"):
        return f"https://crates.io/crates/{package['name']}/{package['version']}"
    if source.startswith("git+"):
        url, _, rev = source[4:].partition("#")
        return f"{url.split('?')[0].removesuffix('.git')}/tree/{rev}"
    return None


def cargo_metadata():
    return json.loads(subprocess.run(
        ["cargo", "metadata", "--offline", "--locked", "--format-version", "1",
         "--no-default-features", "--filter-platform", TARGET],
        cwd=FFI, check=True, capture_output=True, text=True).stdout)


def linked_crates():
    """(name, version) of every crate in the library: normal dependencies from bdk-ffi
    down, without proc-macro crates and what only they use. From cargo tree, which resolves
    features as the build does (resolver 2), unlike cargo metadata's resolve."""
    tree = subprocess.run(
        ["cargo", "tree", "--offline", "--locked", "--no-default-features", "--target", TARGET,
         "-e", "normal", "--prefix", "depth", "-f", "{p}"],
        cwd=FFI, check=True, capture_output=True, text=True).stdout
    linked, skip_below = set(), None
    for line in tree.splitlines():
        m = re.match(r"(\d+)(\S+) v(\S+)(.*)", line)
        if not m:
            continue
        depth = int(m.group(1))
        if skip_below is not None and depth > skip_below:
            continue
        skip_below = None
        if "(proc-macro)" in m.group(4):
            skip_below = depth
            continue
        linked.add((m.group(2), m.group(3)))
    return linked


def rust_components(metadata):
    by_name = {(p["name"], p["version"]): p for p in metadata["packages"]}
    linked = [by_name[crate]["id"] for crate in linked_crates()]
    packages = {p["id"]: p for p in metadata["packages"]}

    components = []
    for package_id in linked:
        p = packages[package_id]
        if not p.get("license"):
            fail(f"{p['name']} {p['version']} declares no SPDX license")
        files = license_files(os.path.dirname(p["manifest_path"]))
        if not files:
            top = checkout_root(p["manifest_path"])
            files = license_files(top) if top else []
        texts = [read(f) for f in files] or standard_texts(p["license"], p.get("authors", []))
        # MPL-2.0 must travel with its text. webpki-roots ships only a note on Mozilla's
        # root list.
        if "MPL-2.0" in spdx_ids(p["license"]) and \
                not any("Mozilla Public License Version 2.0" in t for t in texts):
            texts += standard_texts("MPL-2.0", [])
        components.append({"name": p["name"], "version": p["version"], "license": p["license"],
                           "source": source_url(p), "texts": texts,
                           "dir": os.path.dirname(p["manifest_path"])})
    return components


def blakeur_component():
    with open(os.path.join(REPO, "Packages", "KingletKit", "Package.resolved")) as f:
        pin = next(p for p in json.load(f)["pins"] if p["identity"] == "blakeur")
    rev = pin["state"]["revision"]
    candidates = [os.path.join(REPO, "Packages", "KingletKit", ".build", "checkouts", "blakeur")]
    if os.environ.get("BLAKEUR_CHECKOUT"):
        candidates.insert(0, os.environ["BLAKEUR_CHECKOUT"])
    for d in candidates:
        if os.path.isdir(d):
            head = subprocess.run(["git", "-C", d, "rev-parse", "HEAD"],
                                  capture_output=True, text=True).stdout.strip()
            if head != rev:
                fail(f"BlakeUR checkout {d} is at {head}, Package.resolved pins {rev}")
            texts = [read(f) for f in license_files(d)]
            if not texts:
                fail(f"no license file in {d}")
            return {"name": "BlakeUR", "version": rev[:7], "license": "BSD-2-Clause-Patent",
                    "source": f"{pin['location']}/tree/{rev}", "texts": texts}
    fail("no BlakeUR checkout; resolve KingletKit first or set BLAKEUR_CHECKOUT")


def by_hand(rust):
    with open(os.path.join(FFI, "rust-toolchain.toml")) as f:
        toolchain = re.search(r'channel\s*=\s*"([^"]+)"', f.read()).group(1)
    sqlite_sys = next((c for c in rust if c["name"] == "libsqlite3-sys"), None)
    components = [
        {"name": "Kinglet", "version": None, "license": "MIT OR Apache-2.0", "source": None,
         "texts": [read(os.path.join(REPO, "LICENSE-MIT")), read(os.path.join(REPO, "LICENSE-APACHE"))]},
        {"name": "Rust standard library", "version": toolchain, "license": "MIT OR Apache-2.0",
         "source": f"https://github.com/rust-lang/rust/tree/{toolchain}",
         "texts": standard_texts("MIT OR Apache-2.0", ["The Rust Project Developers"])},
    ]
    if os.path.exists(os.path.join(REPO, "App", "Resources", "PoppinsBlack.ttf")):
        components.append({"name": "Poppins", "version": None, "license": "OFL-1.1",
                           "source": "https://github.com/google/fonts/tree/main/ofl/poppins",
                           "texts": [read(os.path.join(TEXTS, "OFL-1.1-Poppins.txt"))]})
    if sqlite_sys:
        # libsqlite3-sys compiles in the SQLite amalgamation (rusqlite "bundled").
        header = os.path.join(sqlite_sys["dir"], "sqlite3")
        with open(os.path.join(header, "sqlite3.h"), encoding="utf-8") as f:
            version = re.search(r'#define SQLITE_VERSION\s+"([^"]+)"', f.read()).group(1)
        with open(os.path.join(header, "sqlite3.c"), encoding="utf-8") as f:
            head = f.read(4000)
        notice = re.search(r"\*\* The author disclaims.*?give\.\n", head, re.S)
        if not notice:
            fail("SQLite's public domain notice not found in sqlite3.c")
        text = "\n".join(line.removeprefix("**").strip() for line in notice.group(0).splitlines())
        components.append({"name": "SQLite", "version": version, "license": "Public domain",
                           "source": "https://sqlite.org", "texts": [text.strip() + "\n"]})
    return components


def build():
    rust = rust_components(cargo_metadata())
    extra = by_hand(rust)
    kinglet, others = extra[0], extra[1:] + [blakeur_component()] + rust
    others.sort(key=lambda c: (c["name"].lower(), c["version"] or ""))

    # Each text once; components refer to it by a short hash.
    texts, components = {}, []
    for c in [kinglet] + others:
        ids = []
        for text in c["texts"]:
            key = hashlib.sha256(text.encode()).hexdigest()[:12]
            texts[key] = text
            ids.append(key)
        entry = {**c, "texts": ids}
        entry.pop("dir", None)
        components.append({k: v for k, v in entry.items() if v is not None})
    return json.dumps({"components": components, "texts": dict(sorted(texts.items()))},
                      indent=1, ensure_ascii=False) + "\n"


def main():
    if not os.path.isdir(FFI):
        fail("Vendor/xbt-bdk-ffi is missing; run scripts/bootstrap.sh")
    result = build()
    if "--check" in sys.argv[1:]:
        current = open(OUT, encoding="utf-8").read() if os.path.exists(OUT) else ""
        if current != result:
            fail("App/Resources/Licenses.json is out of date; run scripts/licenses.py")
        print("Licenses.json is up to date")
        return
    with open(OUT, "w", encoding="utf-8") as f:
        f.write(result)
    data = json.loads(result)
    print(f"wrote {OUT}: {len(data['components'])} components, {len(data['texts'])} texts, "
          f"{len(result) // 1024} KB")


if __name__ == "__main__":
    main()
