#!/usr/bin/env python3
"""Integration regressions against freshly built products; writes only in tmp."""
import hashlib
import json
import plistlib
import zipfile
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parent.parent
SCRIPTS = ROOT / "Scripts"
if len(sys.argv) != 3:
    sys.exit("usage: test-packaging.py <full products> <sandboxed products>")
# The .deb and .tipa come out of the full build, the .ipa out of the
# sandboxed one; each packager refuses the other's directory.
products = Path(sys.argv[1]).resolve()
sandboxed = Path(sys.argv[2]).resolve()
version = subprocess.check_output(["make", "--no-print-directory", "print-version"], cwd=ROOT, text=True).strip()


def run(args, *, success=True, env=None):
    result = subprocess.run([str(a) for a in args], cwd=ROOT, env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    if (result.returncode == 0) != success:
        raise AssertionError(result.stdout)
    return result.stdout


with tempfile.TemporaryDirectory(prefix="fila-package-test-") as workspace:
    work = Path(workspace)
    run(["python3", SCRIPTS / "build-package-inputs.py", "verify", products])
    # A failed build must invalidate its previous receipt, even if products remain.
    failed = work / "failed"
    failed.mkdir()
    (failed / "FilaBuild.json").write_text('{}')
    run(["python3", SCRIPTS / "build-package-inputs.py", "build", failed, "/usr/bin/false"], success=False)
    assert not (failed / "FilaBuild.json").exists()
    print("PASS failed build invalidates receipt")

    copied = work / "products"
    run(["/usr/bin/ditto", products, copied])
    run(["python3", SCRIPTS / "build-package-inputs.py", "verify", copied])
    with (copied / "Fila.app/WebUI/app.js").open("ab") as stream:
        stream.write(b"\n/* test changed product */\n")
    output = run(["python3", SCRIPTS / "build-package-inputs.py", "verify", copied], success=False)
    assert "build products changed" in output
    print("PASS changed build product rejected")
    receipt = copied / "FilaBuild.json"
    value = json.loads(receipt.read_text())
    value["source"] = "different source"
    receipt.write_text(json.dumps(value))
    output = run(["python3", SCRIPTS / "build-package-inputs.py", "verify", copied], success=False)
    assert "source differs" in output
    print("PASS stale source receipt rejected")

    local = work / "local-package-input"
    script = local / "Scripts/build-package-inputs.py"
    dependency = local / "Packages/SMBClient/Sources/LocalFile.swift"
    product = local / "Products/Fila.app/fixture"
    for path in (script, dependency, product):
        path.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(SCRIPTS / script.name, script)
    dependency.write_text("let value = 1\n")
    product.write_text("fixture")
    subprocess.run(["git", "init", "-q", str(local)], check=True)
    subprocess.run(["git", "-C", str(local), "add", "Scripts", "Packages"], check=True)
    receipt_command = ["python3", script, "--products", "Fila.app"]
    run(receipt_command + ["build", product.parent.parent, "/usr/bin/true"])
    run(receipt_command + ["verify", product.parent.parent])
    dependency.write_text("let value = 2\n")
    output = run(receipt_command + ["verify", product.parent.parent], success=False)
    assert "source differs" in output
    print("PASS changed local SMB dependency invalidates receipt")

    good = work / "good.ipa"
    run(["bash", SCRIPTS / "package-ipa.sh", sandboxed / "Fila.app", "ipa", good, version])
    # The full build is not the sandboxed archive, and its directory says so.
    output = run(["bash", SCRIPTS / "package-ipa.sh", products / "Fila.app", "ipa", work / "wrong.ipa", version], success=False)
    assert "other composition" in output, output
    print("PASS full build refused as the sandboxed ipa")
    payload = work / "payload"
    with zipfile.ZipFile(good) as archive:
        archive.extractall(payload)
    app = payload / "Payload/Fila.app"
    # zipfile does not restore Unix executable modes; verification below is
    # concerned with the signed bytes and metadata of this known-good archive.
    verifier = ["python3", SCRIPTS / "verify-payload.py", app, "ipa", version]
    run(verifier)
    translation = app / "Frameworks/Runestone.framework/zh-Hans.lproj/Localizable.strings"
    contents = translation.read_bytes()
    translation.unlink()
    result = run(verifier, success=False)
    assert "zh-Hans.lproj/Localizable.strings" in result, result
    translation.write_bytes(contents)
    print("PASS missing editor localization rejected")
    executable = app / "Fila"
    original = executable.read_bytes()
    changed = bytearray(original)
    changed[32768] ^= 1
    executable.write_bytes(changed)
    result = run(verifier, success=False)
    assert "invalid signature" in result or "modified" in result, result
    executable.write_bytes(original)
    print("PASS altered signed code rejected")
    info_path = app / "Info.plist"
    original_info = info_path.read_bytes()
    info = plistlib.loads(original_info)
    info["CFBundleVersion"] = "999999"
    info_path.write_bytes(plistlib.dumps(info))
    result = run(verifier, success=False)
    assert "CFBundleVersion" in result
    info_path.write_bytes(original_info)
    print("PASS mismatched build number rejected")
    (app / ".jbroot").symlink_to("/nonexistent-fila-test-target")
    result = run(verifier, success=False)
    assert "invalid bundle symlink" in result
    (app / ".jbroot").unlink()
    print("PASS installed-device symlink rejected")

    bundle_id = plistlib.loads((products / "Fila.app/Info.plist").read_bytes())["CFBundleIdentifier"]
    deb = work / "tasks.deb"
    run(["bash", SCRIPTS / "package-deb.sh", products / "Fila.app", products / "filad", products / "fila-archive",
         ROOT / "Packaging/DEBIAN/control", ROOT / "Packaging/Fila.entitlements", ROOT / "Packaging/Filad.entitlements",
         ROOT / "Packaging/wiki.qaq.filad.plist", deb, bundle_id, version, "iphoneos-arm64e", "roothide", ""])
    run(["dpkg-deb", "-x", deb, work / "tasks"])
    tools = work / "tasks/usr/libexec"
    key = "com.apple.private.usernotifications.bundle-identifiers"
    daemon = plistlib.loads(run(["ldid", "-e", tools / "filad"]).encode())
    helper = plistlib.loads(run(["ldid", "-e", tools / "fila-archive"]).encode())
    assert daemon.get(key) == [bundle_id]
    assert key not in helper
    print("PASS task notifications limited to the app's own daemon")

    # Corrupt the packager's output after compression. Both packagers must
    # reject it before replacing an already published artifact.
    wrappers = work / "bin"
    wrappers.mkdir()
    for tool in ("zip", "dpkg-deb"):
        real = shutil.which(tool)
        wrapper = wrappers / tool
        if tool == "zip":
            body = 'if [[ "$1" == -qry ]]; then printf broken > "$2"; exit 0; fi'
        else:
            body = 'if [[ " $* " == *" -b "* ]]; then printf broken > "${@: -1}"; exit 0; fi'
        wrapper.write_text(f'#!/bin/bash\n{body}\nexec "{real}" "$@"\n')
        wrapper.chmod(0o755)
    environment = os.environ.copy()
    environment["PATH"] = str(wrappers) + os.pathsep + environment["PATH"]
    for kind in ("ipa", "deb"):
        output = work / f"published.{kind}"
        output.write_bytes(b"previous verified artifact")
        previous = hashlib.sha256(output.read_bytes()).digest()
        if kind == "ipa":
            command = ["bash", SCRIPTS / "package-ipa.sh", sandboxed / "Fila.app", kind, output, version]
        else:
            command = ["bash", SCRIPTS / "package-deb.sh", products / "Fila.app", products / "filad", products / "fila-archive",
                       ROOT / "Packaging/DEBIAN/control", ROOT / "Packaging/Fila.entitlements", ROOT / "Packaging/Filad.entitlements",
                       ROOT / "Packaging/wiki.qaq.filad.plist", output, "com.mlgm.fila", version, "iphoneos-arm64", "rootless", "/var/jb"]
        result = run(command, success=False, env=environment)
        assert "Signed" in result, result  # reached compression, not a stale-input rejection
        assert hashlib.sha256(output.read_bytes()).digest() == previous
        assert not list(work.glob(".fila-package.*"))
        print(f"PASS corrupted {kind} rejected; published artifact preserved; staging cleaned")
print("Packaging regression tests passed.")
