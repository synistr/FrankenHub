"""Inspect the two .deb archives without installing them or running their scripts."""
import io
from pathlib import Path
import plistlib
import re
import struct
import subprocess
import sys
import tarfile

PACKAGE = "org.frankenhub.tweak"
LAYOUTS = {
    "iphoneos-arm": ("", "/Library/MobileSubstrate/DynamicLibraries"),
    "iphoneos-arm64": ("/var/jb", "/usr/lib/TweakInject"),
}


def members(deb, part):
    stream = subprocess.check_output(["dpkg-deb", part, deb])
    files = {}
    with tarfile.open(fileobj=io.BytesIO(stream)) as archive:
        for entry in archive:
            assert entry.uid == entry.gid == 0
            assert not entry.mode & 0o022
            if entry.isdir():
                continue
            assert entry.isfile() and entry.name.startswith("./"), entry.name
            name = entry.name[1:]
            assert name not in files
            files[name] = archive.extractfile(entry).read()
    return files


def check_binary(data, kind, identifier, settings):
    # Both slices must be iOS Mach-O images with an embedded code signature.
    assert struct.unpack_from(">II", data) == (0xCAFEBABE, 2)
    subtypes = set()
    for i in range(2):
        cpu, sub, start, size, _ = struct.unpack_from(">5I", data, 8 + i * 20)
        assert cpu == 0x0100000C
        subtypes.add(sub & 0xFFFFFF)
        image = data[start:start + size]
        assert len(image) == size
        magic, arch, subtype, filetype, count = struct.unpack_from("<5I", image)
        assert (magic, arch, subtype, filetype) == (0xFEEDFACF, cpu, sub, kind)
        commands = {}
        pos = 32
        for _ in range(count):
            cmd, length = struct.unpack_from("<II", image, pos)
            assert 8 <= length <= size - pos
            commands[cmd] = image[pos:pos + length]
            pos += length
        assert struct.unpack_from("<II", commands[0x32], 8) == (2, 0x100200)
        offset, length = struct.unpack_from("<II", commands[0x1D], 8)
        signature = image[offset:offset + length]
        assert len(signature) == length and signature.startswith(bytes.fromhex("fade0cc0"))
        assert identifier.encode() + b"\0" in signature
        assert settings.encode() + b"\0" in image
    assert subtypes == {0, 2}


def check(deb):
    arch = subprocess.check_output(["dpkg-deb", "-f", deb, "Architecture"], text=True).strip()
    prefix, inject = LAYOUTS[arch]
    ctrl = members(deb, "--ctrl-tarfile")
    assert set(ctrl) == {"/control", "/postinst", "/postrm"}
    assert ctrl["/control"] == Path("packaging/control").read_bytes().replace(b"@ARCH@", arch.encode())
    for name in ("postinst", "postrm"):
        expected = Path("packaging", name).read_bytes().replace(b"@PREFIX@", prefix.encode())
        assert ctrl["/" + name] == expected
        assert expected.startswith(f"#!{prefix}/bin/sh\n".encode())
    data = members(deb, "--fsys-tarfile")
    files = {path[len(prefix):]: content for path, content in data.items() if path.startswith(prefix + "/")}
    assert len(files) == len(data)
    for payload in [*ctrl.values(), *files.values()]:
        assert not re.search(rb"/(?:home|Users)/[^/\s]+/|\b[\da-f]{8}-(?:[\da-f]{4}-){3}[\da-f]{12}\b", payload, re.I)
        if not prefix:
            assert b"/var/jb/" not in payload
    for name in ("LICENSE", "NOTICE"):
        assert files.pop(f"/usr/share/doc/{PACKAGE}/{name}") == Path(name).read_bytes()
    target = plistlib.loads(files.pop(inject + "/FrankenHub.plist"))
    assert target == {"Filter": {"Executables": ["homed"]}}
    entry = plistlib.loads(files.pop("/Library/PreferenceLoader/Preferences/FrankenHub.plist"))["entry"]
    bundle = "/Library/PreferenceBundles/" + entry["bundle"] + ".bundle/"
    info = plistlib.loads(files.pop(bundle + "Info.plist"))
    assert info["NSPrincipalClass"] == entry["detail"] == "FHSettingsController"
    assert info["CFBundleIdentifier"] == PACKAGE + ".prefs"
    settings = prefix + "/etc/frankenhub/Settings.plist"
    check_binary(files.pop(inject + "/FrankenHub.dylib"), 6, PACKAGE, settings)
    check_binary(files.pop(bundle + info["CFBundleExecutable"]), 8, PACKAGE + ".prefs", settings)
    assert not files, list(files)
    print(f"Checked {arch} package contents, filters, scripts, CPU slices and signature metadata")
    return arch


if __name__ == "__main__":
    if not __debug__:
        sys.exit("Run the tests without Python optimization flags")
    assert len(sys.argv) == 3
    assert {check(path) for path in sys.argv[1:]} == set(LAYOUTS)
