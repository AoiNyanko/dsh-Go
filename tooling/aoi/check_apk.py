"""Check the final Aoi APK, including the files Gradle actually packaged."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import zipfile


EXPORTS = {
    "neko_host_command", "neko_ensure_identity", "neko_connect_bridge",
    "neko_cancel_connect", "neko_bridge_alive", "neko_bridge_requests",
    "neko_bridge_close", "neko_string_free",
}


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def check_file(apk, name, size, digest):
    require(apk.getinfo(name).file_size == size, f"Incorrect size: {name}")
    with apk.open(name) as stream:
        actual = hashlib.file_digest(stream, "sha256").hexdigest()
    require(actual == digest, f"Incorrect SHA-256: {name}")


def check_contents(apk, abi):
    source = Path(__file__).resolve().parents[2] / "app/android/app/src/main/assets/neko"
    for asset in ("package.json", "guest.mjs", "sdk.mjs", "bridge/harness.mjs",
                  "bridge/lending.mjs", "bridge/network.mjs", "bridge/settings-client.js"):
        require(apk.read(f"assets/neko/{asset}") == (source / asset).read_bytes(),
                f"Stale or incomplete Android NekoTunnel guest: {asset}")
    libs = {p.split("/")[1] for p in apk.namelist() if p.startswith("lib/") and p.endswith(".so")}
    require(libs == {abi}, f"Expected only {abi}, found {sorted(libs)}")
    base = "assets/runtime/"
    manifest = json.loads(apk.read(base + "manifest.json"))
    require(manifest["abi"] == abi, "Wrong engine ABI")
    check_file(apk, base + manifest["rootfs"], manifest["rootfsBytes"], manifest["rootfsSha256"])
    for name, entry in manifest["jniLibs"].items():
        check_file(apk, f"lib/{abi}/{name}", entry["bytes"], entry["sha256"])
    with tempfile.TemporaryDirectory() as work:
        lib = Path(work) / "libnekotunnel.so"
        lib.write_bytes(apk.read(f"lib/{abi}/{lib.name}"))
        # ELF64, little endian, e_machine = EM_AARCH64 or EM_X86_64.
        with lib.open("rb") as f:
            header = f.read(20)
        machine = 183 if abi == "arm64-v8a" else 62
        require(header[:6] == b"\x7fELF\x02\x01" and int.from_bytes(header[18:20], "little") == machine,
                "Wrong NekoTunnel native architecture")
        nm = "nm"
        if os.name == "nt":
            nm = str(Path(os.environ["ANDROID_NDK_HOME"]) / "toolchains/llvm/prebuilt/windows-x86_64/bin/llvm-nm.exe")
        symbols = subprocess.check_output([nm, "-D", "--defined-only", str(lib)], text=True)
        missing = EXPORTS - {line.split()[-1] for line in symbols.splitlines() if line.strip()}
        require(not missing, f"Missing NekoTunnel exports: {sorted(missing)}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk")
    parser.add_argument("abi", choices=["arm64-v8a", "x86_64"])
    parser.add_argument("code", type=int)
    args = parser.parse_args()
    badging = subprocess.check_output(["aapt", "dump", "badging", args.apk], encoding="utf-8")
    app_id = "io.aoinyanko.dshapp.test"
    expected = f"package: name='{app_id}' versionCode='{args.code}' "
    require(badging.startswith(expected), "Wrong package or versionCode")
    require(re.search(r"^application-debuggable", badging, re.MULTILINE), "Expected Debug APK")
    xml = subprocess.check_output(["aapt", "dump", "xmltree", args.apk, "res/xml/shortcuts.xml"], text=True)
    targets = [line for line in xml.splitlines() if "android:targetPackage" in line]
    require(targets and all(f'"{app_id}"' in line for line in targets), "Incorrect shortcut targets")
    with zipfile.ZipFile(args.apk) as apk:
        check_contents(apk, args.abi)
    subprocess.run(["zipalign", "-c", "-P", "16", "4", args.apk], check=True)
    signature = subprocess.check_output([
        shutil.which("apksigner") or "apksigner", "verify", "--verbose", "--print-certs",
        "--v4-signature-file", args.apk + ".idsig", args.apk,
    ], text=True)
    for scheme in (2, 3, 4):
        require(f"Verified using v{scheme} scheme (APK Signature Scheme v{scheme}): true" in signature,
                f"APK signature v{scheme} missing or invalid")
    certs = re.findall(r"^Signer #\d+ certificate SHA-256 digest: (\w+)", signature, re.MULTILINE)
    require(certs == ["a40da80a59d170caa950cf15c18c454d47a39b26989d8b640ecd745ba71bf5dc"],
            "Expected only the AOSP test certificate")
    print(f"Verified {args.apk} ({args.abi}, {args.code})")


if __name__ == "__main__":
    main()
