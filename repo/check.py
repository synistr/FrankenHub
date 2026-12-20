"""Verify the Pages output locally or over HTTPS without installing any package."""
import bz2
from email.parser import Parser
import gzip
import hashlib
import json
import lzma
from pathlib import Path
import subprocess
import sys
import tempfile
import urllib.request

from build import ARCHES, PACKAGE, URL


def check(source):
    def read(name):
        if source.startswith("https://"):
            with urllib.request.urlopen(source.rstrip("/") + "/" + name, timeout=30) as response:
                return response.read()
        return (Path(source) / name).read_bytes()

    page = read("index.html").decode()
    assert f'href="sileo://source/{URL}"' in page
    assert f'id="source">{URL}</code>' in page
    assert read("CydiaIcon.png") == (Path(__file__).resolve().parents[1] / "assets/frankenhub.png").read_bytes()
    depiction = json.loads(read("depiction.json"))
    assert depiction["class"] == "DepictionTabView" and depiction["tabs"][0]["views"]
    assert "@TAG@" not in page and "@REPO@" not in json.dumps(depiction)
    release = Parser().parsestr(read("Release").decode())
    assert set(release["Architectures"].split()) == set(ARCHES)
    assert release["Components"] and release["Origin"] == "FrankenHub"
    packages = read("Packages")
    for suffix, unpack in [("", None), (".xz", lzma.decompress), (".bz2", bz2.decompress), (".gz", gzip.decompress)]:
        filename = "Packages" + suffix
        raw = read(filename) if suffix else packages
        for algo in ("SHA256", "SHA512"):
            entry = f"{hashlib.new(algo.lower(), raw).hexdigest()} {len(raw)} {filename}"
            assert entry in map(str.strip, release[algo].splitlines())
        if unpack:
            assert unpack(raw) == packages

    layouts = {}
    for stanza in packages.decode().strip().split("\n\n"):
        fields = Parser().parsestr(stanza)
        assert fields["Package"] == PACKAGE
        assert fields["Icon"] == URL + "CydiaIcon.png"
        assert fields["SileoDepiction"] == URL + "depiction.json"
        arch = fields["Architecture"]
        assert arch in ARCHES and arch not in layouts
        layouts[arch] = fields["Version"]
        filename = fields["Filename"]
        assert filename.startswith("./pool/") and Path(filename).parent == Path("pool")
        deb = read(filename[2:])
        assert len(deb) == int(fields["Size"])
        for algo in ("SHA256", "SHA512"):
            assert fields[algo] == hashlib.new(algo.lower(), deb).hexdigest()
        # Some dpkg-deb versions require a seekable input for archive size checks.
        with tempfile.NamedTemporaryFile(suffix=".deb") as package:
            package.write(deb)
            package.flush()
            actual = subprocess.check_output(["dpkg-deb", "--field", package.name])
        control = Parser().parsestr(actual.decode())
        for field in ("Package", "Architecture", "Version", "Depends"):
            assert fields[field] == control[field]
    assert set(layouts) == set(ARCHES) and len(set(layouts.values())) == 1
    print(f"Verified Sileo links, metadata, all index formats and both downloads at {source}: {layouts}")


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run this check without Python optimization flags")
    check(sys.argv[1])
