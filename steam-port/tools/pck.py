#!/usr/bin/env python3
"""Godot 4 (pack format v2) patcher for the Buckshot Roulette Steam build.

The Steam build is one self-contained exe with the PCK embedded. This tool
writes a *patched copy* of that exe, leaving the Steam installation untouched.

Layout, confirmed against both the shipped binary and Godot 4.1.1's
PackedSourcePCK::try_open_pack:

    [exe prefix][ header 100B ][ entry table ][ pad ][ file data ][ trailer ]

  * a file's bytes live at            file_base + entry_offset
  * the trailer is u64 pack_size then u32 'GDPC', where pack_size is the number
    of bytes from the pack header to the end of the file data.

So the entry table sits before the data and growing it moves file_base; every
entry's stored offset can stay exactly as it was, and the data region is copied
byte for byte at its new base.

`--main-pack` is not honoured by this build, so the patched pack is spliced back
into a copy of the executable.

Commands:
    extract <exe> <outdir>
    build   <exe> <out.exe> --overlay <dir> [--no-verify]
    verify  <exe> <out.exe> --overlay <dir>
"""

import argparse
import hashlib
import mmap
import os
import struct
import sys

MAGIC = 0x43504447  # 'GDPC'
HEADER_SIZE = 100
ALIGN = 16
TRAILER_SIZE = 12


def align(n, a=ALIGN):
    return (n + a - 1) // a * a


class Entry:
    __slots__ = ("path", "offset", "size", "md5", "flags")

    def __init__(self, path, offset, size, md5, flags):
        self.path = path
        self.offset = offset  # relative to file_base
        self.size = size
        self.md5 = md5
        self.flags = flags

    def real(self, file_base):
        return file_base + self.offset


def find_header(mm):
    size = len(mm)
    i = 0
    while True:
        i = mm.find(b"GDPC", i)
        if i < 0:
            raise SystemExit("no PCK header found (is this a Godot 4 export?)")
        if i + HEADER_SIZE < size:
            packver, vmaj, vmin, vpat = struct.unpack_from("<4I", mm, i + 4)
            count = struct.unpack_from("<I", mm, i + 96)[0]
            if packver == 2 and 3 <= vmaj <= 5 and 0 < count < 500000:
                return i
        i += 1


def read_pack(mm):
    off = find_header(mm)
    magic, packver, vmaj, vmin, vpat, flags = struct.unpack_from("<6I", mm, off)
    file_base = struct.unpack_from("<Q", mm, off + 24)[0]
    reserved = bytes(mm[off + 32:off + 96])
    count = struct.unpack_from("<I", mm, off + 96)[0]

    p = off + HEADER_SIZE
    entries = []
    for _ in range(count):
        (plen,) = struct.unpack_from("<I", mm, p)
        p += 4
        path = mm[p:p + plen].split(b"\0")[0].decode("utf-8", "replace")
        p += plen
        foff, fsize = struct.unpack_from("<QQ", mm, p)
        p += 16
        md5 = bytes(mm[p:p + 16])
        p += 16
        (eflags,) = struct.unpack_from("<I", mm, p)
        p += 4
        entries.append(Entry(path, foff, fsize, md5, eflags))

    return {
        "offset": off,
        "version": (vmaj, vmin, vpat),
        "pack_version": packver,
        "flags": flags,
        "file_base": file_base,
        "reserved": reserved,
        "entries": entries,
        "table_len": p - (off + HEADER_SIZE),
    }


def data_end(pack):
    return max(file_base_end(pack), max(e.real(pack["file_base"]) + e.size for e in pack["entries"]))


def file_base_end(pack):
    return pack["file_base"]


def serialize_entries(entries):
    out = bytearray()
    for e in entries:
        raw = e.path.encode("utf-8")
        plen = align(len(raw) + 1, 4)
        out += struct.pack("<I", plen)
        out += raw + b"\0" * (plen - len(raw))
        out += struct.pack("<QQ", e.offset, e.size)
        out += e.md5
        out += struct.pack("<I", e.flags)
    return bytes(out)


def res_path(rel):
    return "res://" + rel.replace("\\", "/").lstrip("/")


def collect_overlay(overlay_dir):
    files = {}
    if not overlay_dir:
        return files
    for root, _dirs, names in os.walk(overlay_dir):
        for name in names:
            full = os.path.join(root, name)
            with open(full, "rb") as f:
                files[res_path(os.path.relpath(full, overlay_dir))] = f.read()
    return files


def cmd_extract(args):
    with open(args.exe, "rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as mm:
        pack = read_pack(mm)
        base = pack["file_base"]
        os.makedirs(args.outdir, exist_ok=True)
        for e in pack["entries"]:
            dest = os.path.join(args.outdir, e.path.replace("res://", ""))
            os.makedirs(os.path.dirname(dest) or args.outdir, exist_ok=True)
            with open(dest, "wb") as g:
                g.write(mm[e.real(base):e.real(base) + e.size])
    print(f"extracted {len(pack['entries'])} files -> {args.outdir}")


def build_exe(exe, overlay_dir, out, do_verify=True):
    with open(exe, "rb") as f:
        mm = mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ)
        pack = read_pack(mm)
        off = pack["offset"]
        old_base = pack["file_base"]
        old_table_len = pack["table_len"]
        entries = list(pack["entries"])
        end = data_end(pack)

        prefix = bytes(mm[:off])
        blob = bytes(mm[old_base:end])
        mm.close()
        f.close()

    overlay = collect_overlay(overlay_dir)
    if not overlay:
        raise SystemExit(f"overlay {overlay_dir} has no files")

    by_path = {e.path: e for e in entries}
    added, replaced, pending = [], [], []
    for path, data in sorted(overlay.items()):
        md5 = hashlib.md5(data).digest()
        if path in by_path:
            e = by_path[path]
            pending.append([e, data])
            replaced.append(path)
        else:
            e = Entry(path, 0, 0, md5, 0)
            entries.append(e)
            pending.append([e, data])
            added.append(path)

    # Payloads we supply are appended after the original data region. Their
    # offsets are relative to file_base, like every other entry.
    tail = bytearray()
    for e, data in pending:
        e.size = len(data)
        e.md5 = hashlib.md5(data).digest()
        e.flags = 0
        pad = align(len(blob) + len(tail)) - (len(blob) + len(tail))
        tail += b"\0" * pad
        e.offset = len(blob) + len(tail)
        tail += data

    # The table sits before the data, so growing it shifts file_base by exactly
    # the growth. Stored per-entry offsets are relative and stay valid.
    table = serialize_entries(entries)
    delta = align(len(table)) - old_table_len
    if delta < 0:
        raise SystemExit("entry table shrank; refusing to build")
    new_base = old_base + delta

    header = struct.pack("<6I", MAGIC, pack["pack_version"], *pack["version"], pack["flags"])
    header += struct.pack("<Q", new_base)
    header += pack["reserved"]
    header += struct.pack("<I", len(entries))

    # the stream begins at the pack's own offset; file_base is exe-absolute
    stream = bytearray(header)
    stream += table
    stream += b"\0" * (new_base - off - len(stream))
    stream += blob
    stream += tail

    trailer = struct.pack("<QI", len(stream), MAGIC)
    with open(out, "wb") as h:
        h.write(prefix)
        h.write(stream)
        h.write(trailer)

    print(f"built {out} ({len(prefix) + len(stream) + len(trailer):,} bytes)")
    print(f"  file_base {old_base:,} -> {new_base:,} (table +{delta} bytes)")
    for p in sorted(added):
        print(f"    new  {p}")
    for p in sorted(replaced):
        print(f"    repl {p}")

    if do_verify:
        verify(out, overlay, exe)


def verify(out, overlay, original):
    bad = 0
    with open(original, "rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as mo:
        po = read_pack(mo)
        off_o, base_o = po["offset"], po["file_base"]
        with open(out, "rb") as g, mmap.mmap(g.fileno(), 0, access=mmap.ACCESS_READ) as mn:
            pn = read_pack(mn)
            base_n = pn["file_base"]
            if pn["offset"] != off_o:
                print(f"  pack moved: {off_o} -> {pn['offset']}")
                bad += 1

            # every untouched payload must still be byte-identical, at its new place
            old_entries = {e.path: e for e in po["entries"]}
            for e in pn["entries"]:
                got = mn[e.real(base_n):e.real(base_n) + e.size]
                if e.path in overlay:
                    if got != overlay[e.path]:
                        print(f"  MISMATCH overlay {e.path}")
                        bad += 1
                    continue
                oe = old_entries.get(e.path)
                if oe is None or oe.size != e.size:
                    print(f"  MISMATCH entry {e.path}")
                    bad += 1
                    continue
                if got != mo[oe.real(base_o):oe.real(base_o) + oe.size]:
                    print(f"  MISMATCH original {e.path}")
                    bad += 1
            for p in overlay:
                if p not in {e.path for e in pn["entries"]}:
                    print(f"  MISSING {p}")
                    bad += 1
            # the trailer must point the engine at the header again
            tail_u64 = struct.unpack_from("<Q", mn, len(mn) - TRAILER_SIZE)[0]
            if mn[len(mn) - 4:] != b"GDPC":
                print("  trailer magic missing")
                bad += 1
            if len(mn) - TRAILER_SIZE - tail_u64 != off_o:
                print(f"  trailer size wrong: resolves to {len(mn) - TRAILER_SIZE - tail_u64}, want {off_o}")
                bad += 1
    if bad:
        raise SystemExit(f"verification failed: {bad} problem(s)")
    print(f"  verified {len(pn['entries'])} entries byte for byte")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)

    ex = sub.add_parser("extract", help="extract the embedded pack")
    ex.add_argument("exe")
    ex.add_argument("outdir")
    ex.set_defaults(func=cmd_extract)

    bd = sub.add_parser("build", help="write a patched copy of the exe")
    bd.add_argument("exe")
    bd.add_argument("out")
    bd.add_argument("--overlay", required=True)
    bd.add_argument("--no-verify", action="store_true")
    bd.set_defaults(func=lambda a: build_exe(a.exe, a.overlay, a.out, not a.no_verify))

    vf = sub.add_parser("verify", help="check an already built exe")
    vf.add_argument("exe")
    vf.add_argument("out")
    vf.add_argument("--overlay", required=True)
    vf.set_defaults(func=lambda a: verify(a.out, collect_overlay(a.overlay), a.exe))

    args = ap.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
