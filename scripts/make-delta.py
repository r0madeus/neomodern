#!/usr/bin/env python3
"""Generate a verified NMD1 binary delta patch between two release files.

Format (NMD1):
  - Header (76 bytes):
      magic      : 4 bytes  ("NMD1")
      old_sha256 : 32 bytes
      new_sha256 : 32 bytes
      new_size   : 8 bytes  (uint64 little-endian)
  - Body (gzip-compressed op stream):
      0x01 + offset(u64 LE) + length(u32 LE) : copy `length` bytes from old_file[offset..]
      0x02 + length(u32 LE) + raw bytes      : insert `length` literal bytes
      0x00                                   : end of stream
"""

import gzip
import hashlib
import os
import struct
import sys

MAGIC = b"NMD1"
OP_EOF = 0x00
OP_COPY = 0x01
OP_INSERT = 0x02

STRIDE = 4096
PROBE_LEN = 32
MIN_MATCH = 64
MAX_CHUNK = 0x3FFFFFFF  # fits safely in u32


def _flush_insert(gz, buf: bytearray) -> None:
    if not buf:
        return
    with memoryview(buf) as view:
        offset = 0
        total = len(buf)
        while offset < total:
            n = min(total - offset, MAX_CHUNK)
            gz.write(struct.pack("<BI", OP_INSERT, n))
            gz.write(view[offset : offset + n])
            offset += n
    buf.clear()


def _emit_copy(gz, old_offset: int, length: int) -> None:
    while length > 0:
        n = min(length, MAX_CHUNK)
        gz.write(struct.pack("<BQI", OP_COPY, old_offset, n))
        old_offset += n
        length -= n


def make_delta(old_path: str, new_path: str, out_path: str) -> None:
    with open(old_path, "rb") as f:
        old_data = f.read()
    with open(new_path, "rb") as f:
        new_data = f.read()

    old_sha = hashlib.sha256(old_data).digest()
    new_sha = hashlib.sha256(new_data).digest()
    new_len = len(new_data)
    old_len = len(old_data)

    with open(out_path, "wb") as raw_out:
        raw_out.write(MAGIC)
        raw_out.write(old_sha)
        raw_out.write(new_sha)
        raw_out.write(struct.pack("<Q", new_len))

        with gzip.GzipFile(fileobj=raw_out, mode="wb", compresslevel=6, mtime=0) as gz:
            pending = bytearray()
            pos = 0
            last_old_hint = 0

            while pos < new_len:
                if pos + PROBE_LEN > new_len:
                    pending.extend(new_data[pos:new_len])
                    break

                probe = new_data[pos : pos + PROBE_LEN]
                # Check near the previous match first (fast path for sequential blocks)
                hit = old_data.find(probe, last_old_hint)
                if hit == -1 and last_old_hint > 0:
                    hit = old_data.find(probe, 0, min(old_len, last_old_hint + PROBE_LEN))

                if hit == -1:
                    step = min(STRIDE, new_len - pos)
                    pending.extend(new_data[pos : pos + step])
                    pos += step
                    continue

                # Extend match backward into `pending`
                back = 0
                max_back = min(len(pending), hit)
                while back < max_back and pending[len(pending) - 1 - back] == old_data[hit - 1 - back]:
                    back += 1

                if back > 0:
                    del pending[len(pending) - back :]
                    hit -= back
                    pos -= back

                # Extend match forward (in 4KB chunks for speed, then byte-by-byte)
                fwd = PROBE_LEN + back
                while (
                    pos + fwd + 4096 <= new_len
                    and hit + fwd + 4096 <= old_len
                    and new_data[pos + fwd : pos + fwd + 4096]
                    == old_data[hit + fwd : hit + fwd + 4096]
                ):
                    fwd += 4096
                while (
                    pos + fwd < new_len
                    and hit + fwd < old_len
                    and new_data[pos + fwd] == old_data[hit + fwd]
                ):
                    fwd += 1

                if fwd < MIN_MATCH:
                    step = min(STRIDE, new_len - pos)
                    pending.extend(new_data[pos : pos + step])
                    pos += step
                    continue

                _flush_insert(gz, pending)
                _emit_copy(gz, hit, fwd)
                pos += fwd
                last_old_hint = hit + fwd

            _flush_insert(gz, pending)
            gz.write(struct.pack("<B", OP_EOF))


def main() -> int:
    if len(sys.argv) != 4:
        print(f"Usage: {sys.argv[0]} <old_file> <new_file> <out_patch>", file=sys.stderr)
        return 2
    old_path, new_path, out_path = sys.argv[1], sys.argv[2], sys.argv[3]
    make_delta(old_path, new_path, out_path)
    old_sz = os.path.getsize(old_path)
    new_sz = os.path.getsize(new_path)
    patch_sz = os.path.getsize(out_path)
    ratio = (patch_sz / new_sz * 100.0) if new_sz else 0.0
    print(
        f"Delta patch written: {out_path} ({patch_sz:,} bytes vs {new_sz:,} bytes full, {ratio:.1f}%, old={old_sz:,})"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
