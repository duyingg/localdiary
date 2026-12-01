"""Inspect APK bytes and stripped Dart libraries; never launches the app."""

import argparse
import hashlib
import json
from pathlib import Path
import struct
import zipfile


def sections(data):
    if data[:4] != b"\x7fELF" or data[4] not in (1, 2) or data[5] not in (1, 2):
        raise ValueError("Invalid ELF header")
    endian = "<" if data[5] == 1 else ">"
    wide = data[4] == 2

    def read(offset, kind):
        return struct.unpack_from(endian + kind, data, offset)[0]

    table = read(40 if wide else 32, "Q" if wide else "I")
    width = read(58 if wide else 46, "H")
    count = read(60 if wide else 48, "H")
    strings = read(62 if wide else 50, "H")
    if not count or strings >= count or width < (64 if wide else 40):
        raise ValueError("Unsupported ELF section table")
    if table + width * count > len(data):
        raise ValueError("Truncated ELF section table")
    entry = table + width * strings
    offset = read(entry + (24 if wide else 16), "Q" if wide else "I")
    size = read(entry + (32 if wide else 20), "Q" if wide else "I")
    if offset + size > len(data):
        raise ValueError("Truncated ELF string table")
    names = data[offset : offset + size]
    result = []
    for index in range(count):
        start = read(table + width * index, "I")
        if start >= len(names):
            raise ValueError("Invalid ELF section name")
        result.append(names[start:].split(b"\0", 1)[0].decode("ascii"))
    return result


def inspect(apk, stripped_root):
    libraries = []
    with zipfile.ZipFile(apk) as package:
        damaged = package.testzip()
        if damaged:
            raise ValueError(f"ZIP CRC failure: {damaged}")
        entries = package.namelist()
        if len(entries) != len(set(entries)):
            raise ValueError("Duplicate ZIP paths")
        private_files = [
            name for name in entries
            if name.lower().endswith((".jks", ".keystore", ".pem", ".key", ".pfx", ".p12", ".spaces", ".backup"))
        ]
        if private_files:
            raise ValueError(f"Unexpected private file paths: {private_files}")
        for name in entries:
            if not name.startswith("lib/") or not name.endswith("/libapp.so"):
                continue
            data = package.read(name)
            forbidden = [section for section in sections(data)
                         if section == ".symtab" or section.startswith((".debug", ".zdebug"))]
            if forbidden:
                raise ValueError(f"Unstripped Dart library {name}: {forbidden}")
            counterpart = stripped_root / name.removeprefix("lib/")
            if data != counterpart.read_bytes():
                raise ValueError(f"Dart library differs from stripped build output: {name}")
            libraries.append({"path": name, "bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()})
    if not libraries:
        raise ValueError("No Dart AOT libraries found")
    with apk.open("rb") as stream:
        checksum = hashlib.sha256()
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            checksum.update(chunk)
        digest = checksum.hexdigest()
    return {
        "apk": str(apk.resolve()), "bytes": apk.stat().st_size,
        "sha256": digest,
        "zip_crc": "passed", "private_file_paths": [],
        "dart_libraries": libraries,
        "scope": "Static package inspection only; no app execution or regression tests.",
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    parser.add_argument("--stripped-root", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    result = inspect(args.apk, args.stripped_root)
    args.output.write_text(json.dumps(result, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps({"apk": result["apk"], "sha256": result["sha256"], "libraries": len(result["dart_libraries"])}, ensure_ascii=False))


if __name__ == "__main__":
    main()
