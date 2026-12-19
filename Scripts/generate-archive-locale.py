#!/usr/bin/env python3
import ctypes
import locale
from pathlib import Path
import struct


def main():
    locale.setlocale(locale.LC_CTYPE, "C")
    mask_rune = ctypes.CDLL(None).__maskrune
    mask_rune.argtypes = [ctypes.c_int, ctypes.c_ulong]
    mask_rune.restype = ctypes.c_ulong

    # Darwin 的 RuneMagA 是大端序，三张 256 项表分别存类型、转小写、转大写。
    data = bytearray(3164)
    data[:8] = b"RuneMagA"
    data[8:13] = b"UTF-8"
    struct.pack_into(">I", data, 48, 0xFFFD)
    types = [mask_rune(value, 0xFFFFFFFF) if value < 128 else 0 for value in range(256)]
    lower = [ord(chr(value).lower()) if value < 128 else value for value in range(256)]
    upper = [ord(chr(value).upper()) if value < 128 else value for value in range(256)]
    for offset, table in zip((52, 1076, 2100), (types, lower, upper)):
        struct.pack_into(">256I", data, offset, *table)

    repo = Path(__file__).resolve().parents[1]
    resource = repo / "Packages/FilaKit/Sources/FilaFormats/ArchiveLocales/UTF-8/LC_CTYPE"
    resource.parent.mkdir(parents=True, exist_ok=True)
    resource.write_bytes(data)


if __name__ == "__main__":
    main()
