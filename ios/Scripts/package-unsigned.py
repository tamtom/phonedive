#!/usr/bin/env python3
"""Package a compiled PhoneDive.app into an unsigned sideloadable .ipa and verify no private AVConference symbols."""
import hashlib
import stat
import sys
import zipfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
candidates = [
    root / "DerivedData/Build/Products/Release-iphoneos/PhoneDive.app",
    root / "DerivedData/Build/Products/Debug-iphoneos/PhoneDive.app",
]
if len(sys.argv) > 1:
    candidates.insert(0, Path(sys.argv[1]))

app = next((p for p in candidates if p.is_dir() and (p / "PhoneDive").is_file()), None)
if app is None:
    raise SystemExit("Compiled PhoneDive.app not found; run tools/ios-build.sh first.")

# Scan executables & frameworks to guard against private AVConference references.
scan_targets = [app / "PhoneDive", *app.glob("*.dylib"), *app.glob("PlugIns/*.appex/*")]
for binary in scan_targets:
    if not binary.is_file():
        continue
    data = binary.read_bytes()
    if b"AVConference.framework/" in data or b"DHAVConferenceReceiver" in data:
        raise SystemExit(f"Unexpected private AVConference reference in {binary.name}")

out_dir = root / ".build"
out_dir.mkdir(parents=True, exist_ok=True)
output = out_dir / "PhoneDive-unsigned.ipa"

with zipfile.ZipFile(output, "w", compression=zipfile.ZIP_DEFLATED) as archive:
    for path in sorted(app.rglob("*")):
        # Strip personal signing artifacts if packaging from a locally signed build.
        if "_CodeSignature" in path.parts or path.name == "embedded.mobileprovision":
            continue
        rel = "Payload/PhoneDive.app/" + path.relative_to(app).as_posix()
        if path.is_symlink():
            info = zipfile.ZipInfo(rel)
            info.create_system = 3
            info.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(info, str(path.readlink()))
        elif path.is_file():
            archive.write(path, rel)

sha = hashlib.sha256(output.read_bytes()).hexdigest()
(out_dir / "SHA256SUMS").write_text(f"{sha}  {output.name}\n")
print(f"Created {output} ({output.stat().st_size // 1024} KB)")
print(f"SHA-256: {sha}")
