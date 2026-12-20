"""Build the public Sileo source from published GitHub assets, never from a developer's build folder."""
import bz2
from email.utils import formatdate
import gzip
import hashlib
import json
import lzma
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "build/sileo"
REPO = os.environ.get("GITHUB_REPOSITORY", "synistr/FrankenHub")
URL = f"https://{REPO.split('/')[0].lower()}.github.io/{REPO.split('/')[1]}/"
ARCHES = ("iphoneos-arm64", "iphoneos-arm")
PACKAGE = "org.frankenhub.tweak"


def latest_release():
    # The GitHub "latest" endpoint excludes prereleases. Skip drafts and source-only tags.
    lines = subprocess.check_output([
        "gh", "api", f"repos/{REPO}/releases?per_page=100", "--paginate",
        "--jq", '.[] | select(.draft == false) | {tag_name,published_at,assets: [.assets[] | select(.name | endswith(".deb"))]}',
    ], text=True).splitlines()
    releases = [json.loads(line) for line in lines]
    return max((r for r in releases if r["assets"]), key=lambda r: r["published_at"])


def download(asset, pool):
    name = asset["name"]
    if not re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._+~-]*\.deb", name) or asset["state"] != "uploaded":
        raise ValueError(f"Unexpected release asset: {name}")
    content = subprocess.check_output([
        "gh", "api", f"repos/{REPO}/releases/assets/{asset['id']}",
        "-H", "Accept: application/octet-stream",
    ])
    digest = hashlib.sha256(content).hexdigest()
    if asset.get("digest") != "sha256:" + digest or len(content) != asset["size"]:
        raise ValueError(f"GitHub asset digest or size mismatch for {name}")
    path = pool / name
    path.write_bytes(content)
    control = subprocess.check_output(["dpkg-deb", "--field", path], text=True).rstrip()
    fields = dict(line.split(": ", 1) for line in control.splitlines() if not line.startswith(" "))
    if fields["Package"] != PACKAGE or fields["Architecture"] not in ARCHES:
        raise ValueError(f"Unexpected package or architecture in {name}")
    print(f"{fields['Architecture']} {fields['Version']} {digest}  {name}")
    stanza = "\n".join([
        control,
        f"Filename: ./pool/{name}",
        f"Size: {len(content)}",
        f"SHA256: {digest}",
        f"SHA512: {hashlib.sha512(content).hexdigest()}",
        f"Icon: {URL}CydiaIcon.png",
        f"Homepage: https://github.com/{REPO}",
        f"Depiction: https://github.com/{REPO}#install",
        f"SileoDepiction: {URL}depiction.json",
    ])
    return fields["Architecture"], fields["Version"], stanza


def write_index(site, release):
    pool = site / "pool"
    pool.mkdir()
    if len(release["assets"]) != 2:
        raise ValueError("Publish one rootless and one rootful .deb in the same release")
    entries = {}
    versions = set()
    for asset in release["assets"]:
        arch, version, stanza = download(asset, pool)
        entries[arch] = stanza
        versions.add(version)
    if set(entries) != set(ARCHES) or len(versions) != 1:
        raise ValueError("Need both architectures at exactly the same package version")

    data = "".join(entries[arch] + "\n\n" for arch in ARCHES).encode()
    indexes = {
        "Packages": data,
        "Packages.xz": lzma.compress(data),
        "Packages.bz2": bz2.compress(data),
        "Packages.gz": gzip.compress(data, mtime=0),
    }
    for name, blob in indexes.items():
        (site / name).write_bytes(blob)
    fields = [
        "Origin: FrankenHub", "Label: FrankenHub", "Suite: stable", "Codename: ios",
        "Architectures: " + " ".join(ARCHES), "Components: main",
        "Description: FrankenHub for jailbroken iPhones and iPads",
        "Date: " + formatdate(usegmt=True),
    ]
    for algorithm in ("SHA256", "SHA512"):
        fields.append(algorithm + ":")
        for name, blob in indexes.items():
            digest = hashlib.new(algorithm.lower(), blob).hexdigest()
            fields.append(f" {digest} {len(blob)} {name}")
    (site / "Release").write_text("\n".join(fields) + "\n")


def main():
    release = latest_release()
    tag = release["tag_name"]
    if not re.fullmatch(r"[a-zA-Z0-9._+-]+", tag):
        raise ValueError("Use a version tag containing letters, numbers, dots, pluses or dashes")
    print(f"Publishing {REPO} {tag} at {URL}")
    OUT.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=OUT.parent) as tmp:
        site = Path(tmp) / "site"
        site.mkdir()
        write_index(site, release)
        shutil.copyfile(ROOT / "assets/frankenhub.png", site / "CydiaIcon.png")
        for name in ("index.html", "depiction.json"):
            template = (ROOT / "repo" / name).read_text()
            (site / name).write_text(template.replace("@SOURCE@", URL).replace("@REPO@", REPO).replace("@TAG@", tag))
        if OUT.exists():
            shutil.rmtree(OUT)
        site.rename(OUT)


if __name__ == "__main__":
    main()
