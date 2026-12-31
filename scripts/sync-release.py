"""Mirror the latest stable USB Installer release on this Mac."""
import hashlib
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from urllib.request import urlopen

ROOT = Path(__file__).resolve().parents[1]
API = "https://api.github.com/repos/rtmo0/usb-installer"
VERSION = re.compile(r"[0-9]+\.[0-9]+\.[0-9]+")


def metadata(path):
    with urlopen(API + path, timeout=30) as response:
        return json.load(response)


def files(version):
    return [name + suffix for name in (f"USBInstaller-{version}.dmg", "USBInstaller.zip")
            for suffix in ("", ".sha256")]


def matches(path, digest):
    return (not path.is_symlink() and path.is_file() and
            "sha256:" + hashlib.sha256(path.read_bytes()).hexdigest() == digest)


def prune(root, version):
    for old in root.iterdir():
        if old.is_symlink() or not VERSION.fullmatch(old.name) or not (old / "commit").is_file():
            continue
        if tuple(map(int, old.name.split("."))) >= tuple(map(int, version.split("."))):
            continue
        for name in files(old.name) + ["commit"]:
            (old / name).unlink(missing_ok=True)
        if not any(old.iterdir()):
            old.rmdir()


def sync(root):
    release = metadata("/releases/latest")
    tag = release["tag_name"]
    version = tag[1:]
    if not tag.startswith("v") or not VERSION.fullmatch(version):
        raise ValueError(f"Unexpected release tag {tag}")
    dest = root / version
    if root.is_symlink() or dest.is_symlink():
        raise ValueError("Refusing to write through a release directory symlink")
    assets = {a["name"]: a["digest"] for a in release["assets"] if a["state"] == "uploaded"}
    names = files(version)
    if all(matches(dest / name, assets[name]) for name in names) and (dest / "commit").is_file():
        prune(root, version)
        return

    ref = metadata("/git/ref/tags/" + tag)["object"]
    if ref["type"] == "tag":
        ref = metadata("/git/tags/" + ref["sha"])["object"]
    if ref["type"] != "commit" or not re.fullmatch("[0-9a-f]{40}", ref["sha"]):
        raise ValueError("Expected a release commit")
    root.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root) as tmp:
        stage = Path(tmp)
        for name in names:
            url = f"https://github.com/rtmo0/usb-installer/releases/download/{tag}/{name}"
            with urlopen(url, timeout=60) as response, (stage / name).open("wb") as target:
                shutil.copyfileobj(response, target)
            if not matches(stage / name, assets[name]):
                raise ValueError(f"GitHub SHA-256 mismatch for {name}")
        subprocess.run(["bash", str(ROOT / "scripts/check-package.sh"), tmp, version], check=True)
        (stage / "commit").write_text(ref["sha"] + "\n")
        dest.mkdir(exist_ok=True)
        for name in names + ["commit"]:
            (stage / name).replace(dest / name)
    prune(root, version)
    print(f"Verified {tag} in {dest}")


if __name__ == "__main__":
    sync(ROOT / "releases")
