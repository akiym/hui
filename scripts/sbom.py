#!/usr/bin/env python3
"""hui.app に入る第三者の成果物の一覧を SPDX 2.3 の JSON で書き出す。

    scripts/sbom.py build/hui-v0.1.0.spdx.json

syft のような汎用の道具は Package.resolved しか読めず、Ghostty と zig が取ってくる依存を拾えないので、
ライセンス本文の同梱(scripts/third-party-licenses.sh)と同じ材料から組む:

  - SwiftPM の依存: Package.resolved
  - Ghostty: submodule vendor/ghostty の commit
  - GhosttyKit の依存と同梱リソース: scripts/build-ghostty.sh が vendor/ghostty-resources/licenses/ に
    ライセンス本文を集めたもの。取得元は vendor/ghostty/build.zig.zon.json
  - libghostty-vt とその依存: scripts/build-ghostty-vt.sh が vendor/ghostty-vt/<os>-<arch>/ に置く
    third-party.json

なので scripts/build-ghostty.sh と scripts/build-ghostty-vt.sh を回した後でないと動かない。
標準ライブラリだけで書く(リリースの runner に何も足さないため)。
"""

import datetime
import json
import os
import platform
import re
import subprocess
import sys

NAME = "hui"
REPO = "akiym/hui"
LICENSE = "Apache-2.0"

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# SwiftPM の依存のライセンス。Package.resolved には書かれていないので、依存を足したらここにも足す
SWIFTPM_LICENSES = {
    "tomldecoder": "MIT",
}

# vendor/ghostty-resources/licenses/<名前> ごとのライセンスと、GhosttyKit との関係。
#   linked:   GhosttyKit に静的リンクされる
#   build:    ビルドにだけ使われ、成果物には入らない
#   resource: hui.app に別ファイルとして同梱される、または GhosttyKit に埋め込まれるデータ
# 本文から機械的には決められないので、Ghostty を上げて依存が増えたらここに足す(無い名前があれば止まる)。
# license が None のものは 1 つの式にまとめられないので NOASSERTION にし、comment で本文を指す
GHOSTTY_DEPS = {
    "aro": ("MIT AND Unicode-3.0", "build", None),
    "breakpad": ("BSD-3-Clause", "linked", None),
    "fonts": (
        "OFL-1.1 AND MIT AND BSD-2-Clause",
        "resource",
        "The fonts embedded in GhosttyKit, listed in fonts/README.md of the bundled license texts.",
    ),
    "freetype": ("FTL OR GPL-2.0-or-later", "linked", None),
    "gettext": (
        "LGPL-2.1-or-later",
        "linked",
        "Only libintl is linked. The rest of GNU gettext is GPL-3.0-or-later and is not used.",
    ),
    "glslang": (None, "linked", "Several licenses apply; see glslang/LICENSE.txt in the bundled license texts."),
    "highway": ("Apache-2.0 OR BSD-3-Clause", "linked", None),
    "imgui": ("MIT", "linked", None),
    "jetbrains_mono": ("OFL-1.1", "resource", None),
    "libpng": ("libpng-2.0", "linked", None),
    "libxev": ("MIT", "linked", None),
    "nerd-fonts": (
        None,
        "build",
        "The glyph tables under vendor/nerd-fonts of Ghostty; see nerd-fonts/LICENSE in the bundled license texts.",
    ),
    "nerd_fonts_symbols_only": ("MIT", "resource", None),
    "oniguruma": ("BSD-2-Clause", "linked", None),
    "pixels": ("CC0-1.0", "build", None),
    "sentry": ("MIT", "linked", None),
    "shell-integration": (
        "GPL-3.0-only AND MIT",
        "resource",
        "The shell integration scripts of Ghostty for bash and zsh (derived from Kitty, GPL-3.0) and "
        "bash-preexec (MIT). Separate files that the shell of a pane sources; hui does not link them.",
    ),
    "spirv_cross": ("Apache-2.0 OR MIT", "linked", None),
    "translate_c": ("MIT", "linked", None),
    "uucode": ("MIT AND Unicode-3.0", "linked", None),
    "vaxis": ("MIT", "linked", None),
    "wuffs": ("Apache-2.0 OR MIT", "linked", None),
    "z2d": ("MPL-2.0", "linked", None),
    "zf": ("MIT", "linked", None),
    "zig_objc": ("MIT", "linked", None),
    "zigimg": ("MIT", "linked", None),
    "zlib": ("Zlib", "linked", None),
}


# 上流の版が URL にも zig の hash にも出ない依存は、Ghostty の pkg/<ディレクトリ>/build.zig.zon の .version が上流の版に
# なっているので、そこから読む(ここに無い名前の pkg の .version は包みの版で、上流の版ではない)
GHOSTTY_PKG_DIRS = {
    "freetype": "freetype",
    "glslang": "glslang",
    "highway": "highway",
    "imgui": "dcimgui",
    "libpng": "libpng",
    "oniguruma": "oniguruma",
    "sentry": "sentry",
    "spirv_cross": "spirv-cross",
    "zlib": "zlib",
}


def fail(message):
    print(f"error: {message}", file=sys.stderr)
    sys.exit(1)


def git(*args):
    return subprocess.run(
        ["git", "-C", ROOT, *args], check=True, capture_output=True, text=True
    ).stdout.strip()


def spdx_id(*parts):
    return "SPDXRef-" + "-".join(re.sub(r"[^A-Za-z0-9.]+", "-", p).strip("-") for p in parts)


def package(ident, name, version, license_, location, comment=None, purl=None):
    p = {
        "SPDXID": ident,
        "name": name,
        "downloadLocation": location or "NOASSERTION",
        "filesAnalyzed": False,
        "licenseConcluded": license_ or "NOASSERTION",
        "licenseDeclared": license_ or "NOASSERTION",
        "copyrightText": "NOASSERTION",
    }
    if version:
        p["versionInfo"] = version
    if comment:
        p["comment"] = comment
    if purl:
        p["externalRefs"] = [
            {"referenceCategory": "PACKAGE-MANAGER", "referenceType": "purl", "referenceLocator": purl}
        ]
    return p


def own_version():
    for dirpath, _, files in os.walk(os.path.join(ROOT, "Sources")):
        if "Version.swift" in files:
            text = open(os.path.join(dirpath, "Version.swift"), encoding="utf-8").read()
            m = re.search(r'^ *public static let version = "([^"]*)"$', text, re.M)
            if m:
                return m.group(1)
    fail("cannot read the version from Sources/*/Version.swift")


def zig_version(entry, source):
    """zig の hash(name-version-...)、Ghostty の pkg、URL の順に版を探す。どこにも無ければ URL の commit。"""
    m = re.match(r"^[A-Za-z0-9_]+-(\d+\.\d+\.\d+)-", entry["zig_hash"])
    if m and m.group(1) != "0.0.0":
        return m.group(1)
    pkg = GHOSTTY_PKG_DIRS.get(entry["name"])
    if pkg:
        zon = open(os.path.join(source, "pkg", pkg, "build.zig.zon"), encoding="utf-8").read()
        return re.search(r'^\s*\.version = "([^"]*)"', zon, re.M).group(1)
    url = entry.get("url", "")
    m = re.search(r"-v?(\d+(?:\.\d+)+)\.t", url)
    if m:
        return m.group(1)
    m = re.search(r"[#-]([0-9a-f]{40})(?:\.tar|$)", url)
    if m:
        return m.group(1)
    return None


def swiftpm(packages, relationships, root_id):
    resolved = json.load(open(os.path.join(ROOT, "Package.resolved"), encoding="utf-8"))
    for pin in resolved["pins"]:
        identity = pin["identity"]
        if identity not in SWIFTPM_LICENSES:
            fail(f"{identity} is not in SWIFTPM_LICENSES of scripts/sbom.py")
        state = pin["state"]
        version = state.get("version") or state["revision"]
        location = pin["location"].removesuffix(".git")
        ident = spdx_id("swiftpm", identity)
        packages.append(
            package(
                ident,
                location.rsplit("/", 1)[-1],
                version,
                SWIFTPM_LICENSES[identity],
                f"git+{location}@{state['revision']}",
                purl=f"pkg:swift/{location.removeprefix('https://')}@{version}",
            )
        )
        relationships.append((root_id, "STATIC_LINK", ident))


def ghostty(packages, relationships, root_id):
    source = os.path.join(ROOT, "vendor", "ghostty")
    licenses = os.path.join(ROOT, "vendor", "ghostty-resources", "licenses")
    if not os.path.isdir(licenses):
        fail(f"{licenses} is missing; run scripts/build-ghostty.sh first")
    commit = git("rev-parse", "HEAD:vendor/ghostty")
    zon = open(os.path.join(source, "build.zig.zon"), encoding="utf-8").read()
    version = re.search(r'^\s*\.version = "([^"]*)"', zon, re.M).group(1)
    ghostty_id = spdx_id("ghostty")
    packages.append(
        package(
            ghostty_id,
            "ghostty",
            version,
            "MIT",
            f"git+https://github.com/ghostty-org/ghostty@{commit}",
            comment="Built into GhosttyKit.xcframework by scripts/build-ghostty.sh and statically linked into hui.",
            purl=f"pkg:github/ghostty-org/ghostty@{commit}",
        )
    )
    relationships.append((root_id, "STATIC_LINK", ghostty_id))

    fetched = {}
    for zig_hash, entry in json.load(open(os.path.join(source, "build.zig.zon.json"), encoding="utf-8")).items():
        fetched.setdefault(entry["name"], {**entry, "zig_hash": zig_hash})
    for name in sorted(os.listdir(licenses)):
        if name not in GHOSTTY_DEPS:
            fail(f"{name} is not in GHOSTTY_DEPS of scripts/sbom.py")
        license_, kind, comment = GHOSTTY_DEPS[name]
        entry = fetched.get(name)
        ident = spdx_id("ghostty", name)
        packages.append(
            package(
                ident,
                name,
                zig_version(entry, source) if entry else None,
                license_,
                entry["url"] if entry else None,
                comment=comment,
            )
        )
        if kind == "linked":
            relationships.append((ghostty_id, "STATIC_LINK", ident))
        elif kind == "build":
            relationships.append((ident, "BUILD_TOOL_OF", ghostty_id))
        else:
            relationships.append((root_id, "CONTAINS", ident))

    # テーマは tarball にライセンス本文が無く上の一覧に出ないが、Contents/Resources/ghostty/themes に同梱している
    themes = fetched.get("iterm2_themes")
    if themes and os.path.isdir(os.path.join(ROOT, "vendor", "ghostty-resources", "ghostty", "themes")):
        ident = spdx_id("ghostty", "iterm2_themes")
        packages.append(
            package(
                ident,
                "iterm2_themes",
                zig_version(themes, source),
                "MIT",
                themes["url"],
                comment="The themes of iTerm2-Color-Schemes as packaged by Ghostty.",
            )
        )
        relationships.append((root_id, "CONTAINS", ident))


def ghostty_vt(packages, relationships, root_id):
    arch = platform.machine()
    out = os.path.join(ROOT, "vendor", "ghostty-vt", f"{platform.system()}-{arch}")
    manifest = os.path.join(out, "third-party.json")
    if not os.path.isfile(manifest):
        fail(f"{manifest} is missing; run scripts/build-ghostty-vt.sh first")
    version = open(os.path.join(out, "VERSION"), encoding="utf-8").read().split()[0]
    vt_id = spdx_id("libghostty-vt")
    packages.append(
        package(
            vt_id,
            "libghostty-vt",
            version,
            "MIT",
            f"https://release.files.ghostty.org/libghostty-vt/{version}/libghostty-vt-{version}.tar.gz",
            comment="Statically linked into huid (the helper inside hui.app); not linked into the hui executable.",
        )
    )
    relationships.append((root_id, "CONTAINS", vt_id))
    for entry in json.load(open(manifest, encoding="utf-8"))["third_party"]:
        ident = spdx_id("libghostty-vt", entry["name"])
        packages.append(package(ident, entry["name"], entry.get("version"), entry.get("license"), entry.get("url")))
        if entry["use"] == "linked":
            relationships.append((vt_id, "STATIC_LINK", ident))
        else:
            relationships.append((ident, "BUILD_TOOL_OF", vt_id))


def main():
    if len(sys.argv) != 2:
        print("usage: sbom.py OUTPUT", file=sys.stderr)
        sys.exit(2)
    version = own_version()
    commit = git("rev-parse", "HEAD")
    # 同じ commit からは同じ内容が出るよう、作成時刻は commit の時刻にする
    created = datetime.datetime.fromtimestamp(int(git("log", "-1", "--format=%ct")), datetime.timezone.utc)

    root_id = spdx_id(NAME)
    packages = [
        package(
            root_id,
            NAME,
            version,
            LICENSE,
            f"git+https://github.com/{REPO}@{commit}",
            purl=f"pkg:github/{REPO}@v{version}",
        )
    ]
    relationships = [("SPDXRef-DOCUMENT", "DESCRIBES", root_id)]
    swiftpm(packages, relationships, root_id)
    ghostty(packages, relationships, root_id)
    ghostty_vt(packages, relationships, root_id)

    document = {
        "spdxVersion": "SPDX-2.3",
        "dataLicense": "CC0-1.0",
        "SPDXID": "SPDXRef-DOCUMENT",
        "name": f"{NAME}-v{version}",
        "documentNamespace": f"https://github.com/{REPO}/sbom/{NAME}-v{version}-{commit}",
        "creationInfo": {
            "created": created.strftime("%Y-%m-%dT%H:%M:%SZ"),
            "creators": [f"Tool: {NAME}-scripts-sbom"],
        },
        "packages": packages,
        "relationships": [
            {"spdxElementId": a, "relationshipType": kind, "relatedSpdxElement": b} for a, kind, b in relationships
        ],
    }
    with open(sys.argv[1], "w", encoding="utf-8") as f:
        json.dump(document, f, indent=2, ensure_ascii=False)
        f.write("\n")
    print(f"wrote {sys.argv[1]} ({len(packages)} packages)")


if __name__ == "__main__":
    main()
