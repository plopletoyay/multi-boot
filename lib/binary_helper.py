#!/usr/bin/env python3
import argparse
import difflib
import json
import os
import plistlib
import re
import struct
import sys
import tempfile
import uuid
import zlib
from typing import Dict, List, Optional, Sequence, Set, Tuple, Union

try:
    import lzma
except ImportError:
    lzma = None

HBIN_BASE = 0x1000
REGF_MAGIC = b"regf"
BCD_BOOTMGR_GUID = "{9dea862c-5cdd-4e70-acc1-f32b344d4795}"
BCD_OSLOADER_TYPE = 0x10200003
UNIT_SEP = "\x1f"
MAX_HIVE_NODES = 65536
EFIVARFS_PREFIX = "/sys/firmware/efi/efivars"

CTRL_RE = re.compile(r"[\x00-\x1f\x7f]+")
VER_RE = re.compile(r"(\d+\.\d+\.\d+(?:\.\d+)?)")
KVER_BYTES_RE = re.compile(rb"Linux version (\d+\.\d+\.\d+[^\s\x00]*)")
KVER_STR_RE = re.compile(r"^\d+\.\d+\.\d+")
GUID_INNER_RE = re.compile(r"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
TOKEN_RE = re.compile(r"[a-z0-9]+")
GRUB_SEARCH_VALUE_OPTS = frozenset(
    ("--set", "-s", "--hint", "--hint-bios", "--hint-efi", "--hint-baremetal", "--hint-ieee1275", "-h")
)
UNIX_EFI_SIGS: Tuple[Tuple[bytes, str], ...] = (
    (b"ghostbsd", "freebsd|GhostBSD"),
    (b"nomadbsd", "freebsd|NomadBSD"),
    (b"midnightbsd", "freebsd|MidnightBSD"),
    (b"hardenedbsd", "freebsd|HardenedBSD"),
    (b"opnsense", "freebsd|OPNsense"),
    (b"pfsense", "freebsd|pfSense"),
    (b"truenas", "freebsd|TrueNAS CORE"),
    (b"openindiana", "illumos|OpenIndiana"),
    (b"omnios", "illumos|OmniOS"),
    (b"tribblix", "illumos|Tribblix"),
    (b"dragonfly/x86", "dragonfly|DragonFly BSD"),
    (b"dragonfly bsd", "dragonfly|DragonFly BSD"),
    (b"dragonfly efi", "dragonfly|DragonFly BSD"),
    (b"freebsd/x86", "freebsd|FreeBSD"),
    (b"freebsd/amd64", "freebsd|FreeBSD"),
    (b"freebsd/arm64", "freebsd|FreeBSD"),
    (b"freebsd/efi", "freebsd|FreeBSD"),
    (b"freebsd efi", "freebsd|FreeBSD"),
    (b"freebsd loader", "freebsd|FreeBSD"),
    (b"openbsd/amd64", "openbsd|OpenBSD"),
    (b"openbsd/arm64", "openbsd|OpenBSD"),
    (b"openbsd/i386", "openbsd|OpenBSD"),
    (b"openbsd/riscv64", "openbsd|OpenBSD"),
    (b">> openbsd", "openbsd|OpenBSD"),
    (b"openbsd boot", "openbsd|OpenBSD"),
    (b"netbsd/x86", "netbsd|NetBSD"),
    (b"netbsd/amd64", "netbsd|NetBSD"),
    (b"netbsd/evbarm", "netbsd|NetBSD"),
    (b"netbsd/efi", "netbsd|NetBSD"),
    (b"netbsd efi", "netbsd|NetBSD"),
    (b"illumos/x86", "illumos|illumos"),
    (b"illumos loader", "illumos|illumos"),
    (b"illumos/efi", "illumos|illumos"),
    (b"oracle solaris", "solaris|Oracle Solaris"),
    (b"solaris efi", "solaris|Oracle Solaris"),
    (b"haiku_loader", "haiku|Haiku OS"),
    (b"haiku boot loader", "haiku|Haiku OS"),
    (b"haiku_kernel", "haiku|Haiku OS"),
    (b"redox os", "redox|Redox OS"),
    (b"redox bootloader", "redox|Redox OS"),
    (b"9front", "plan9|9front"),
    (b"plan 9 from bell labs", "plan9|9front"),
    (b"qnx neutrino", "qnx|QNX Neutrino"),
    (b"minix 3", "minix|MINIX 3"),
)
UNIX_EFI_SIGS_WITH_UTF16: Tuple[Tuple[bytes, bytes, str], ...] = tuple(
    (needle, needle.decode("ascii").encode("utf-16le"), label) for needle, label in UNIX_EFI_SIGS
)


def sanitize_field(value: str) -> str:
    if not value:
        return ""
    return " ".join(CTRL_RE.sub(" ", value).split()).strip()


def normalize_guid(raw: str, braced: bool = True) -> str:
    text = raw.strip().lower()
    if not text:
        return ""
    if text.startswith("{") or text.endswith("}"):
        if not (text.startswith("{") and text.endswith("}")):
            return ""
        inner = text[1:-1]
    else:
        inner = text
    if not GUID_INNER_RE.match(inner):
        return ""
    return f"{{{inner}}}" if braced else inner


def is_efivarfs_path(dest_path: str) -> bool:
    abs_dest = os.path.abspath(dest_path)
    if abs_dest == EFIVARFS_PREFIX or abs_dest.startswith(EFIVARFS_PREFIX + os.sep):
        return True
    parent_real = os.path.realpath(os.path.dirname(abs_dest) or ".")
    return parent_real == EFIVARFS_PREFIX or parent_real.startswith(EFIVARFS_PREFIX + os.sep)


def fsync_directory(dir_path: str) -> None:
    dir_fd: Optional[int] = None
    try:
        dir_fd = os.open(dir_path, os.O_RDONLY)
        os.fsync(dir_fd)
    except OSError:
        pass
    finally:
        if dir_fd is not None:
            try:
                os.close(dir_fd)
            except OSError:
                pass


def atomic_write_bytes(dest_path: str, payload: bytes) -> None:
    abs_dest = os.path.abspath(dest_path)
    parent = os.path.dirname(abs_dest) or "."
    existing_mode: Optional[int] = None
    try:
        existing_mode = os.stat(abs_dest).st_mode & 0o777
    except OSError:
        existing_mode = None
    fd, tmp_path = tempfile.mkstemp(prefix=".mb_tmp_", dir=parent)
    try:
        with os.fdopen(fd, "wb") as handle:
            handle.write(payload)
            handle.flush()
            os.fsync(handle.fileno())
        target_mode = existing_mode if existing_mode is not None else 0o644
        try:
            os.chmod(tmp_path, target_mode)
        except OSError:
            pass
        os.replace(tmp_path, abs_dest)
        fsync_directory(parent)
    except Exception:
        try:
            os.unlink(tmp_path)
        except OSError:
            tmp_path = ""
        raise


def write_efivar_bytes(dest_path: str, payload: bytes) -> None:
    if not is_efivarfs_path(dest_path):
        atomic_write_bytes(dest_path, payload)
        return
    abs_dest = os.path.abspath(dest_path)
    fd = os.open(abs_dest, os.O_WRONLY | os.O_CREAT, 0o644)
    try:
        written = os.write(fd, payload)
        if written != len(payload):
            raise OSError("Short write to efivarfs")
    finally:
        os.close(fd)


def read_u16z_aligned(buf: bytes, pos: int, limit: int) -> Tuple[str, int]:
    end = pos
    while end + 1 < limit and buf[end : end + 2] != b"\x00\x00":
        end += 2
    txt = buf[pos:end].decode("utf-16le", errors="ignore")
    nxt = end + 2 if end + 2 <= limit else limit
    return txt, (nxt + 3) & ~3


def parse_version_strings(buf: bytes, start: int, end: int, out: Dict[str, str]) -> None:
    stack: List[Tuple[int, int]] = [(start, end)]
    steps = 0
    while stack and steps < 4096:
        pos, limit = stack.pop()
        while pos + 6 <= limit and steps < 4096:
            steps += 1
            wlen, wvlen, wtype = struct.unpack_from("<HHH", buf, pos)
            if wlen < 6 or pos + wlen > limit:
                break
            node_end = pos + wlen
            key, val_pos = read_u16z_aligned(buf, pos + 6, node_end)
            if wtype == 1 and wvlen > 0 and val_pos < node_end:
                max_bytes = min(wvlen * 2, node_end - val_pos)
                val = buf[val_pos : val_pos + max_bytes].decode("utf-16le", errors="ignore").rstrip("\x00").strip()
                if key and val:
                    out[key] = sanitize_field(val)
            elif key in ("StringFileInfo", "StringTable") or (
                len(key) == 8 and all(c in "0123456789abcdefABCDEF" for c in key)
            ):
                if val_pos < node_end:
                    stack.append((val_pos, node_end))
            nxt = (node_end + 3) & ~3
            if nxt <= pos:
                break
            pos = nxt


def extract_vs_version_info(search_space: bytes) -> Tuple[str, Dict[str, str]]:
    fixed_ver = ""
    str_kv: Dict[str, str] = {}
    idx = search_space.find("VS_VERSION_INFO".encode("utf-16le"))
    if idx == -1 or idx < 6:
        return fixed_ver, str_kv
    vs_start = idx - 6
    vs_len = struct.unpack_from("<H", search_space, vs_start)[0]
    vs_end = min(len(search_space), vs_start + vs_len) if vs_len >= 40 else len(search_space)
    magic_pos = search_space.find(b"\xbd\x04\xef\xfe", idx, min(len(search_space), idx + 128))
    if magic_pos != -1 and magic_pos + 52 <= len(search_space):
        _, _, f_ms, f_ls, p_ms, p_ls = struct.unpack_from("<IIIIII", search_space, magic_pos)
        pmaj, pmin = (p_ms >> 16) & 0xFFFF, p_ms & 0xFFFF
        pbld, prev = (p_ls >> 16) & 0xFFFF, p_ls & 0xFFFF
        if pmaj > 0:
            fixed_ver = f"{pmaj}.{pmin}.{pbld}.{prev}"
        else:
            fmaj, fmin = (f_ms >> 16) & 0xFFFF, f_ms & 0xFFFF
            fbld, frev = (f_ls >> 16) & 0xFFFF, f_ls & 0xFFFF
            if fmaj > 0:
                fixed_ver = f"{fmaj}.{fmin}.{fbld}.{frev}"
        children_pos = (magic_pos + 52 + 3) & ~3
        if children_pos < vs_end:
            parse_version_strings(search_space, children_pos, vs_end, str_kv)
    return fixed_ver, str_kv


def parse_pe_sections(fp, file_size: int) -> Optional[Dict[str, Tuple[int, int]]]:
    if file_size < 64:
        return None
    fp.seek(0)
    dos = fp.read(64)
    if len(dos) < 64 or dos[:2] != b"MZ":
        return None
    pe_off = struct.unpack_from("<I", dos, 0x3C)[0]
    if pe_off < 64 or pe_off + 24 > file_size:
        return None
    fp.seek(pe_off)
    coff = fp.read(24)
    if len(coff) < 24 or coff[:4] != b"PE\x00\x00":
        return None
    num_sec = struct.unpack_from("<H", coff, 6)[0]
    opt_size = struct.unpack_from("<H", coff, 20)[0]
    if num_sec == 0 or num_sec > 256 or opt_size > 4096:
        return None
    sec_off = pe_off + 24 + opt_size
    table_size = num_sec * 40
    if sec_off + table_size > file_size:
        return None
    fp.seek(sec_off)
    table = fp.read(table_size)
    if len(table) < table_size:
        return None
    sections: Dict[str, Tuple[int, int]] = {}
    for i in range(num_sec):
        off = i * 40
        raw_name = table[off : off + 8].split(b"\x00", 1)[0].decode("latin1", errors="ignore")
        virt_size, _, raw_size, raw_ptr = struct.unpack_from("<IIII", table, off + 8)
        if 0 < raw_ptr < file_size and raw_size > 0:
            capped_raw = min(raw_size, file_size - raw_ptr)
            eff_size = min(virt_size, capped_raw) if virt_size > 0 else capped_raw
            sections[raw_name] = (raw_ptr, eff_size)
    return sections


def parse_osrel_blob(raw_blob: bytes) -> Tuple[str, str, str]:
    os_id, os_pretty, os_ver_id = "", "", ""
    cleaned = raw_blob.rstrip(b"\x00").replace(b"\x00", b"\n").decode("utf-8", errors="ignore")
    for line in cleaned.splitlines():
        s = line.strip()
        if s.startswith("ID="):
            os_id = sanitize_field(s[3:].strip().strip('"').strip("'").lower())
        elif s.startswith("PRETTY_NAME="):
            os_pretty = sanitize_field(s[12:].strip().strip('"').strip("'"))
        elif s.startswith("VERSION_ID="):
            os_ver_id = sanitize_field(s[11:].strip().strip('"').strip("'"))
    return os_id, os_pretty, os_ver_id


def scan_kernel_banner_in_stream(fp, base_off: int, region_size: int, max_scan: int = 4194304) -> str:
    to_scan = min(region_size, max_scan)
    if to_scan <= 0:
        return ""
    prev_tail = b""
    scanned = 0
    fp.seek(base_off)
    while scanned < to_scan:
        block = fp.read(min(262144, to_scan - scanned))
        if not block:
            break
        scanned += len(block)
        window = prev_tail + block
        m = KVER_BYTES_RE.search(window)
        if m:
            cand = m.group(1).decode("ascii", errors="ignore").strip()
            if KVER_STR_RE.match(cand):
                return sanitize_field(cand)
        prev_tail = window[-128:] if len(window) > 128 else window
    return ""


def scan_gzip_kernel_stream(fp, base_off: int, region_size: int, max_decomp: int = 16777216) -> str:
    fp.seek(base_off)
    decomp = zlib.decompressobj(16 + zlib.MAX_WBITS)
    prev_tail = b""
    total_out = 0
    remaining = min(region_size, 8388608)
    try:
        while remaining > 0 and total_out < max_decomp:
            raw = fp.read(min(65536, remaining))
            if not raw:
                break
            remaining -= len(raw)
            out = decomp.decompress(raw, max_decomp - total_out)
            if out:
                total_out += len(out)
                window = prev_tail + out
                m = KVER_BYTES_RE.search(window)
                if m:
                    cand = m.group(1).decode("ascii", errors="ignore").strip()
                    if KVER_STR_RE.match(cand):
                        return sanitize_field(cand)
                prev_tail = window[-128:] if len(window) > 128 else window
            if decomp.eof:
                break
    except zlib.error:
        return ""
    return ""


def scan_xz_kernel_stream(fp, base_off: int, region_size: int, max_decomp: int = 16777216) -> str:
    if lzma is None:
        return ""
    fp.seek(base_off)
    decomp = lzma.LZMADecompressor()
    prev_tail = b""
    total_out = 0
    remaining = min(region_size, 8388608)
    try:
        while remaining > 0 and total_out < max_decomp:
            raw = fp.read(min(65536, remaining))
            if not raw:
                break
            remaining -= len(raw)
            out = decomp.decompress(raw, max_length=max_decomp - total_out)
            if out:
                total_out += len(out)
                window = prev_tail + out
                m = KVER_BYTES_RE.search(window)
                if m:
                    cand = m.group(1).decode("ascii", errors="ignore").strip()
                    if KVER_STR_RE.match(cand):
                        return sanitize_field(cand)
                prev_tail = window[-128:] if len(window) > 128 else window
            if decomp.eof:
                break
    except lzma.LZMAError:
        return ""
    return ""


def extract_kernel_version_region(fp, base_off: int, region_size: int) -> str:
    if region_size < 64:
        return ""
    fp.seek(base_off)
    head = fp.read(min(64, region_size))
    if len(head) >= 3 and head[:3] == b"\x1f\x8b\x08":
        ver = scan_gzip_kernel_stream(fp, base_off, region_size)
        if ver:
            return ver
    if len(head) >= 6 and head[:6] == b"\xfd7zXZ\x00":
        ver = scan_xz_kernel_stream(fp, base_off, region_size)
        if ver:
            return ver
    if len(head) >= 56 and head[4:8] == b"zimg":
        z_off, z_sz = struct.unpack_from("<II", head, 8)
        z_comp = head[24:56].split(b"\x00", 1)[0].lower()
        if 0 < z_off < region_size and z_sz > 0:
            if z_comp == b"gzip":
                ver = scan_gzip_kernel_stream(fp, base_off + z_off, min(z_sz, region_size - z_off))
                if ver:
                    return ver
            elif z_comp in (b"xz", b"lzma"):
                ver = scan_xz_kernel_stream(fp, base_off + z_off, min(z_sz, region_size - z_off))
                if ver:
                    return ver
    if region_size >= 530:
        fp.seek(base_off + 514)
        hdr = fp.read(16)
        if len(hdr) >= 14 and hdr[:4] == b"HdrS":
            ver_off = struct.unpack_from("<H", hdr, 12)[0]
            if 0 < ver_off < 65536 and ver_off + 512 < region_size:
                fp.seek(base_off + ver_off + 512)
                raw = fp.read(min(128, region_size - (ver_off + 512)))
                txt = raw.split(b"\x00", 1)[0].decode("ascii", errors="ignore").strip()
                first = txt.split()[0] if txt else ""
                if KVER_STR_RE.match(first):
                    return sanitize_field(first)
    if region_size >= 64 and head[56:60] == b"ARM\x64":
        ver = scan_kernel_banner_in_stream(fp, base_off, region_size, max_scan=8388608)
        if ver:
            return ver
    return scan_kernel_banner_in_stream(fp, base_off, region_size, max_scan=4194304)


def detect_loader_signature(fp, file_size: int) -> str:
    fp.seek(0)
    raw = fp.read(min(file_size, 4194304))
    low = raw.lower()
    if b"systemd-boot" in low or b"s\x00y\x00s\x00t\x00e\x00m\x00d\x00-\x00b\x00o\x00o\x00t\x00" in low:
        return "systemd-boot"
    if b"grub" in low and (b"grub_prefix" in low or b"gnu grub" in low or b"grub.cfg" in low):
        return "grub"
    if b"refind" in low or b"r\x00e\x00f\x00i\x00n\x00d\x00" in low:
        return "refind"
    if b"limine" in low or b"l\x00i\x00m\x00i\x00n\x00e\x00" in low:
        return "limine"
    if b"opencore" in low or b"o\x00p\x00e\x00n\x00c\x00o\x00r\x00e\x00" in low:
        return "opencore"
    if b"clover" in low or b"c\x00l\x00o\x00v\x00e\x00r\x00" in low:
        return "clover"
    return ""


def cmd_inspect_efi(path: str) -> int:
    if not os.path.isfile(path):
        return 1
    try:
        file_size = os.path.getsize(path)
        if file_size < 64:
            return 1
        with open(path, "rb") as fp:
            dos = fp.read(64)
            if len(dos) < 64 or dos[:2] != b"MZ":
                return 1
            pe_off = struct.unpack_from("<I", dos, 0x3C)[0]
            if pe_off < 64 or pe_off + 6 > file_size:
                return 1
            fp.seek(pe_off)
            if fp.read(4) != b"PE\x00\x00":
                return 1
            fp.seek(0)
            low = fp.read(min(file_size, 4194304)).lower()
    except OSError:
        return 1
    for needle, needle_u16, label in UNIX_EFI_SIGS_WITH_UTF16:
        if needle in low or needle_u16 in low:
            print(label)
            return 0
    return 1


def cmd_pe_details(path: str) -> int:
    if not os.path.isfile(path):
        return 1
    try:
        file_size = os.path.getsize(path)
        if file_size < 64:
            return 1
        with open(path, "rb") as fp:
            sections = parse_pe_sections(fp, file_size)
            if sections is None:
                return 1
            blobs: Dict[str, bytes] = {}
            limits = {".rsrc": 16777216, ".osrel": 262144, ".cmdline": 262144, ".uname": 16384}
            for name, cap in limits.items():
                if name in sections:
                    ptr, sz = sections[name]
                    fp.seek(ptr)
                    blobs[name] = fp.read(min(sz, cap))
            if ".rsrc" in blobs:
                fixed_ver, str_kv = extract_vs_version_info(blobs[".rsrc"])
            else:
                fp.seek(0)
                fixed_ver, str_kv = extract_vs_version_info(fp.read(min(file_size, 2097152)))
            uname_txt = (
                sanitize_field(blobs[".uname"].split(b"\x00", 1)[0].decode("utf-8", errors="ignore"))
                if ".uname" in blobs
                else ""
            )
            if not uname_txt and ".linux" in sections:
                l_ptr, l_sz = sections[".linux"]
                uname_txt = extract_kernel_version_region(fp, l_ptr, l_sz)
            loader_sig = detect_loader_signature(fp, file_size)
    except OSError:
        return 1

    os_id, os_pretty, os_ver_id = parse_osrel_blob(blobs[".osrel"]) if ".osrel" in blobs else ("", "", "")
    cmd_txt = (
        sanitize_field(blobs[".cmdline"].split(b"\x00", 1)[0].decode("utf-8", errors="ignore"))
        if ".cmdline" in blobs
        else ""
    )
    best_ver = fixed_ver
    if not best_ver:
        for cand in (str_kv.get("ProductVersion", ""), str_kv.get("FileVersion", "")):
            m = VER_RE.search(cand)
            if m:
                best_ver = m.group(1)
                break

    print(f"VERSION={sanitize_field(best_ver)}")
    print(f"PRODUCT_NAME={sanitize_field(str_kv.get('ProductName', ''))}")
    print(f"FILE_DESC={sanitize_field(str_kv.get('FileDescription', ''))}")
    print(f"OS_ID={os_id}")
    print(f"OS_PRETTY={os_pretty}")
    print(f"OS_VER_ID={os_ver_id}")
    print(f"CMDLINE={cmd_txt}")
    print(f"UNAME={uname_txt}")
    print(f"LOADER_SIG={loader_sig}")
    return 0


def cmd_kernel_version(path: str) -> int:
    if not os.path.isfile(path):
        return 1
    try:
        file_size = os.path.getsize(path)
        if file_size < 64:
            return 1
        with open(path, "rb") as fp:
            sections = parse_pe_sections(fp, file_size)
            if sections is not None:
                if ".uname" in sections:
                    ptr, sz = sections[".uname"]
                    fp.seek(ptr)
                    uname_raw = fp.read(min(sz, 16384)).split(b"\x00", 1)[0].decode("utf-8", errors="ignore").strip()
                    first = uname_raw.split()[0] if uname_raw else ""
                    if KVER_STR_RE.match(first):
                        print(sanitize_field(first))
                        return 0
                if ".linux" in sections:
                    ptr, sz = sections[".linux"]
                    ver = extract_kernel_version_region(fp, ptr, sz)
                    if ver:
                        print(ver)
                        return 0
            ver = extract_kernel_version_region(fp, 0, file_size)
            if ver:
                print(ver)
                return 0
    except OSError:
        return 1
    return 1


class RegfHive:
    def __init__(self, raw: Union[bytes, bytearray]) -> None:
        if len(raw) < HBIN_BASE + 32 or raw[:4] != REGF_MAGIC:
            raise ValueError("Invalid regf hive header")
        self.data = raw
        self.root_rel = struct.unpack_from("<I", self.data, 0x24)[0]

    def cell_bounds(self, rel_off: int) -> Optional[Tuple[int, int]]:
        if rel_off == 0xFFFFFFFF or rel_off < 0x20:
            return None
        abs_off = HBIN_BASE + rel_off
        if abs_off < HBIN_BASE or abs_off + 8 > len(self.data):
            return None
        raw_size = struct.unpack_from("<i", self.data, abs_off)[0]
        if raw_size >= 0:
            return None
        size = -raw_size
        if size < 8 or abs_off + size > len(self.data):
            return None
        return abs_off + 4, size - 4

    def nk_name(self, nk_rel: int) -> str:
        bounds = self.cell_bounds(nk_rel)
        if bounds is None:
            return ""
        p, cap = bounds
        if cap < 76 or self.data[p : p + 2] != b"nk":
            return ""
        flags = struct.unpack_from("<H", self.data, p + 2)[0]
        name_len = struct.unpack_from("<H", self.data, p + 72)[0]
        if 76 + name_len > cap:
            return ""
        raw_name = bytes(self.data[p + 76 : p + 76 + name_len])
        return raw_name.decode("latin1", errors="ignore") if (flags & 0x0020) else raw_name.decode("utf-16le", errors="ignore")

    def iter_subkeys(self, nk_rel: int) -> List[int]:
        bounds = self.cell_bounds(nk_rel)
        if bounds is None:
            return []
        p, cap = bounds
        if cap < 76 or self.data[p : p + 2] != b"nk":
            return []
        sub_count = struct.unpack_from("<I", self.data, p + 20)[0]
        list_rel = struct.unpack_from("<I", self.data, p + 28)[0]
        if sub_count == 0 or list_rel == 0xFFFFFFFF:
            return []
        result: List[int] = []
        visited: Set[int] = set()
        stack: List[int] = [list_rel]
        while stack and len(visited) < MAX_HIVE_NODES:
            cur_rel = stack.pop()
            if cur_rel in visited or cur_rel == 0xFFFFFFFF:
                continue
            visited.add(cur_rel)
            lb = self.cell_bounds(cur_rel)
            if lb is None:
                continue
            lp, lcap = lb
            if lcap < 4:
                continue
            sig = bytes(self.data[lp : lp + 2])
            count = struct.unpack_from("<H", self.data, lp + 2)[0]
            if sig in (b"lf", b"lh"):
                for i in range(min(count, (lcap - 4) // 8)):
                    result.append(struct.unpack_from("<I", self.data, lp + 4 + i * 8)[0])
            elif sig == b"li":
                for i in range(min(count, (lcap - 4) // 4)):
                    result.append(struct.unpack_from("<I", self.data, lp + 4 + i * 4)[0])
            elif sig == b"ri":
                for i in range(min(count, (lcap - 4) // 4) - 1, -1, -1):
                    stack.append(struct.unpack_from("<I", self.data, lp + 4 + i * 4)[0])
        return result

    def find_subkey(self, nk_rel: int, target_name: str) -> Optional[int]:
        want = target_name.lower()
        for child_rel in self.iter_subkeys(nk_rel):
            if self.nk_name(child_rel).lower() == want:
                return child_rel
        return None

    def resolve_path(self, parts: Sequence[str]) -> Optional[int]:
        cur: Optional[int] = self.root_rel
        for part in parts:
            if cur is None:
                return None
            cur = self.find_subkey(cur, part)
        return cur

    def iter_values(self, nk_rel: int) -> List[Tuple[str, int, int, int, int]]:
        bounds = self.cell_bounds(nk_rel)
        if bounds is None:
            return []
        p, cap = bounds
        if cap < 76 or self.data[p : p + 2] != b"nk":
            return []
        val_count = struct.unpack_from("<I", self.data, p + 36)[0]
        val_list_rel = struct.unpack_from("<I", self.data, p + 40)[0]
        if val_count == 0 or val_list_rel == 0xFFFFFFFF:
            return []
        vlb = self.cell_bounds(val_list_rel)
        if vlb is None:
            return []
        vlp, vlcap = vlb
        out: List[Tuple[str, int, int, int, int]] = []
        for i in range(min(val_count, vlcap // 4)):
            vk_rel = struct.unpack_from("<I", self.data, vlp + i * 4)[0]
            vkb = self.cell_bounds(vk_rel)
            if vkb is None:
                continue
            vp, vcap = vkb
            if vcap < 20 or self.data[vp : vp + 2] != b"vk":
                continue
            name_len, raw_len, data_off, reg_type, flags = struct.unpack_from("<HIIIH", self.data, vp + 2)
            if 20 + name_len > vcap:
                continue
            raw_name = bytes(self.data[vp + 20 : vp + 20 + name_len])
            name = raw_name.decode("latin1", errors="ignore") if (flags & 1) else raw_name.decode("utf-16le", errors="ignore")
            out.append((name, vp, raw_len, data_off, reg_type))
        return out

    def read_vk_bytes(self, raw_len: int, data_off: int) -> bytes:
        if raw_len & 0x80000000:
            return struct.pack("<I", data_off)[: min(raw_len & 0x7FFFFFFF, 4)]
        size = raw_len & 0x7FFFFFFF
        if size == 0:
            return b""
        db = self.cell_bounds(data_off)
        if db is None:
            return b""
        dp, dcap = db
        if size > 16344 and dcap >= 8 and self.data[dp : dp + 2] == b"db":
            seg_count = struct.unpack_from("<H", self.data, dp + 2)[0]
            seg_list_rel = struct.unpack_from("<I", self.data, dp + 4)[0]
            slb = self.cell_bounds(seg_list_rel)
            if slb is None:
                return b""
            slp, slcap = slb
            chunks: List[bytes] = []
            remaining = size
            for i in range(min(seg_count, slcap // 4)):
                sb = self.cell_bounds(struct.unpack_from("<I", self.data, slp + i * 4)[0])
                if sb is None:
                    break
                sp, scap = sb
                take = min(scap, remaining)
                chunks.append(bytes(self.data[sp : sp + take]))
                remaining -= take
                if remaining <= 0:
                    break
            return b"".join(chunks)
        return bytes(self.data[dp : dp + min(size, dcap)])

    def get_value_bytes(self, nk_rel: int, value_name: str) -> Optional[bytes]:
        want = value_name.lower()
        for name, _, raw_len, data_off, _ in self.iter_values(nk_rel):
            if name.lower() == want:
                return self.read_vk_bytes(raw_len, data_off)
        return None

    def get_value_string(self, nk_rel: int, value_name: str) -> str:
        raw = self.get_value_bytes(nk_rel, value_name)
        if not raw:
            return ""
        return sanitize_field(raw.decode("utf-16le", errors="ignore").split("\x00", 1)[0])

    def get_value_multisz(self, nk_rel: int, value_name: str) -> List[str]:
        raw = self.get_value_bytes(nk_rel, value_name)
        if not raw:
            return []
        return [sanitize_field(part) for part in raw.decode("utf-16le", errors="ignore").split("\x00") if part.strip()]

    def get_value_dword(self, nk_rel: int, value_name: str) -> Optional[int]:
        raw = self.get_value_bytes(nk_rel, value_name)
        return struct.unpack_from("<I", raw, 0)[0] if raw and len(raw) >= 4 else None

    def patch_value_bytes(self, nk_rel: int, value_name: str, new_payload: bytes, strict: bool = True) -> bool:
        if not isinstance(self.data, bytearray):
            raise TypeError("Hive data must be mutable bytearray for patching")
        want = value_name.lower()
        for name, vp, raw_len, data_off, _ in self.iter_values(nk_rel):
            if name.lower() != want:
                continue
            if raw_len & 0x80000000:
                if len(new_payload) > 4:
                    if strict:
                        raise ValueError(f"Inline value {value_name} cannot exceed 4 bytes")
                    return False
                struct.pack_into("<I", self.data, vp + 4, 0x80000000 | len(new_payload))
                self.data[vp + 8 : vp + 12] = new_payload.ljust(4, b"\x00")
                return True
            old_size = raw_len & 0x7FFFFFFF
            db = self.cell_bounds(data_off)
            if db is None:
                if old_size == 0 and len(new_payload) <= 4:
                    struct.pack_into("<I", self.data, vp + 4, 0x80000000 | len(new_payload))
                    self.data[vp + 8 : vp + 12] = new_payload.ljust(4, b"\x00")
                    return True
                if strict:
                    raise ValueError(f"Invalid external cell for {value_name}")
                return False
            dp, dcap = db
            if old_size > 16344 and dcap >= 8 and self.data[dp : dp + 2] == b"db":
                if strict:
                    raise ValueError(f"Big-data cell patching unsupported for {value_name}")
                return False
            if len(new_payload) > dcap:
                if strict:
                    raise ValueError(f"Cell capacity {dcap} smaller than {len(new_payload)} for {value_name}")
                return False
            self.data[dp : dp + len(new_payload)] = new_payload
            if len(new_payload) < dcap:
                self.data[dp + len(new_payload) : dp + dcap] = b"\x00" * (dcap - len(new_payload))
            struct.pack_into("<I", self.data, vp + 4, len(new_payload))
            return True
        return False

    def finalize_header(self) -> None:
        if not isinstance(self.data, bytearray):
            raise TypeError("Hive data must be mutable bytearray for finalizing")
        seq1, seq2 = struct.unpack_from("<II", self.data, 4)
        nxt = (max(seq1, seq2) + 1) & 0xFFFFFFFF
        struct.pack_into("<II", self.data, 4, nxt, nxt)
        chk = 0
        for off in range(0, 508, 4):
            chk ^= struct.unpack_from("<I", self.data, off)[0]
        if chk == 0xFFFFFFFF:
            chk = 0xFFFFFFFE
        elif chk == 0x00000000:
            chk = 0x00000001
        struct.pack_into("<I", self.data, 508, chk)


def extract_bcd_partuuid(blob: Optional[bytes]) -> str:
    if not blob or len(blob) < 0x38:
        return ""
    dev_type = struct.unpack_from("<I", blob, 0x10)[0]
    if (dev_type == 6 or (dev_type == 2 and len(blob) >= 0x48)) and struct.unpack_from("<I", blob, 0x34)[0] == 0:
        raw_guid = blob[0x20:0x30]
        if any(b != 0 for b in raw_guid):
            return str(uuid.UUID(bytes_le=raw_guid)).lower()
    elif dev_type == 3 and len(blob) >= 0x58:
        inner_type = struct.unpack_from("<I", blob, 0x30)[0]
        if (inner_type == 6 or (inner_type == 2 and len(blob) >= 0x68)) and struct.unpack_from("<I", blob, 0x54)[0] == 0:
            raw_guid = blob[0x40:0x50]
            if any(b != 0 for b in raw_guid):
                return str(uuid.UUID(bytes_le=raw_guid)).lower()
    return ""


def cmd_win_software(path: str) -> int:
    if not os.path.isfile(path):
        return 1
    try:
        with open(path, "rb") as fp:
            raw = fp.read()
        hive = RegfHive(raw)
    except (OSError, ValueError):
        return 1
    cv_nk = hive.resolve_path(("Microsoft", "Windows NT", "CurrentVersion"))
    if cv_nk is None:
        return 1
    prod_name = hive.get_value_string(cv_nk, "ProductName")
    display_ver = hive.get_value_string(cv_nk, "DisplayVersion") or hive.get_value_string(cv_nk, "ReleaseId")
    build = hive.get_value_string(cv_nk, "CurrentBuildNumber") or hive.get_value_string(cv_nk, "CurrentBuild")
    edition = hive.get_value_string(cv_nk, "EditionID")
    inst_type = hive.get_value_string(cv_nk, "InstallationType")
    cur_ver = hive.get_value_string(cv_nk, "CurrentVersion")
    maj = hive.get_value_dword(cv_nk, "CurrentMajorVersionNumber")
    minor = hive.get_value_dword(cv_nk, "CurrentMinorVersionNumber")
    ubr = hive.get_value_dword(cv_nk, "UBR")

    version = ""
    if maj is not None and minor is not None and build.isdigit():
        version = f"{maj}.{minor}.{build}.{ubr if ubr is not None else 0}"
    elif cur_ver and build.isdigit():
        version = f"{cur_ver}.{build}.{ubr if ubr is not None else 0}"

    print(f"VERSION={sanitize_field(version)}")
    print(f"PRODUCT_NAME={prod_name}")
    print(f"DISPLAY_VERSION={display_ver}")
    print(f"BUILD={build}")
    print(f"UBR={'' if ubr is None else ubr}")
    print(f"EDITION={edition}")
    print(f"INSTALLATION_TYPE={inst_type}")
    return 0


def cmd_bcd_parse(path: str) -> int:
    if not os.path.isfile(path):
        return 1
    try:
        with open(path, "rb") as fp:
            raw = fp.read()
        hive = RegfHive(raw)
    except (OSError, ValueError):
        return 1
    objs_nk = hive.resolve_path(("Objects",))
    if objs_nk is None:
        return 1

    default_guid = ""
    display_order: List[str] = []
    bootmgr_nk = hive.find_subkey(objs_nk, BCD_BOOTMGR_GUID)
    if bootmgr_nk is not None:
        bm_elems = hive.find_subkey(bootmgr_nk, "Elements")
        if bm_elems is not None:
            def_nk = hive.find_subkey(bm_elems, "23000003")
            if def_nk is not None:
                default_guid = normalize_guid(hive.get_value_string(def_nk, "Element"), braced=True)
            ord_nk = hive.find_subkey(bm_elems, "24000001")
            if ord_nk is not None:
                for g in hive.get_value_multisz(ord_nk, "Element"):
                    ng = normalize_guid(g, braced=True)
                    if ng:
                        display_order.append(ng)

    order_rank = {g: idx for idx, g in enumerate(display_order)}
    entries: List[Tuple[int, str, str, str, str, str, str, str, str]] = []
    for obj_nk in hive.iter_subkeys(objs_nk):
        guid_str = normalize_guid(hive.nk_name(obj_nk), braced=True)
        if not guid_str:
            continue
        desc_nk = hive.find_subkey(obj_nk, "Description")
        obj_type = hive.get_value_dword(desc_nk, "Type") if desc_nk is not None else None
        elems_nk = hive.find_subkey(obj_nk, "Elements")
        if elems_nk is None:
            continue
        desc, app_path, sysroot, app_pu, os_pu = "", "", "", "", ""
        for elem_nk in hive.iter_subkeys(elems_nk):
            ename = hive.nk_name(elem_nk).lower()
            if ename == "12000004":
                desc = hive.get_value_string(elem_nk, "Element")
            elif ename == "12000002":
                app_path = hive.get_value_string(elem_nk, "Element")
            elif ename == "22000002":
                sysroot = hive.get_value_string(elem_nk, "Element")
            elif ename == "11000001":
                app_pu = extract_bcd_partuuid(hive.get_value_bytes(elem_nk, "Element"))
            elif ename == "21000001":
                os_pu = extract_bcd_partuuid(hive.get_value_bytes(elem_nk, "Element"))
        if obj_type != BCD_OSLOADER_TYPE and "winload" not in app_path.lower():
            continue
        is_def = "1" if guid_str == default_guid else "0"
        in_ord = "1" if guid_str in order_rank else "0"
        sort_key = -1 if is_def == "1" else order_rank.get(guid_str, 10000)
        entries.append((sort_key, guid_str, desc, app_path, sysroot, os_pu, app_pu, is_def, in_ord))

    entries.sort(key=lambda item: (item[0], item[1]))
    for item in entries:
        print(UNIT_SEP.join(item[1:]))
    return 0


def cmd_bcd_patch(src_path: str, dst_path: str, target_guid_raw: str, timeout_sec: int) -> int:
    target_guid = normalize_guid(target_guid_raw, braced=True)
    if not target_guid:
        print("Invalid target GUID", file=sys.stderr)
        return 2
    if not os.path.isfile(src_path):
        print("Source BCD file not found", file=sys.stderr)
        return 1
    try:
        with open(src_path, "rb") as fp:
            raw = bytearray(fp.read())
        hive = RegfHive(raw)
        objs_nk = hive.resolve_path(("Objects",))
        if objs_nk is None or hive.find_subkey(objs_nk, target_guid) is None:
            raise ValueError(f"Target GUID {target_guid} not found in BCD")
        bm_elems = hive.resolve_path(("Objects", BCD_BOOTMGR_GUID, "Elements"))
        if bm_elems is None:
            raise ValueError("Missing Boot Manager Elements in BCD")
        def_nk = hive.find_subkey(bm_elems, "23000003")
        if def_nk is None:
            raise ValueError("Missing DefaultObject (23000003) in BCD")
        if not hive.patch_value_bytes(def_nk, "Element", (target_guid + "\x00").encode("utf-16le"), strict=True):
            raise ValueError("Failed to patch DefaultObject Element")
        ord_nk = hive.find_subkey(bm_elems, "24000001")
        if ord_nk is not None:
            hive.patch_value_bytes(ord_nk, "Element", (target_guid + "\x00\x00").encode("utf-16le"), strict=True)
        tmo_nk = hive.find_subkey(bm_elems, "25000004")
        if tmo_nk is not None and timeout_sec >= 0:
            hive.patch_value_bytes(tmo_nk, "Element", struct.pack("<Q", timeout_sec), strict=False)
        disp_nk = hive.find_subkey(bm_elems, "26000020")
        if disp_nk is not None:
            hive.patch_value_bytes(disp_nk, "Element", b"\x00", strict=False)
        hive.finalize_header()
        atomic_write_bytes(dst_path, bytes(hive.data))
    except Exception as exc:
        print(f"BCD patch error: {exc}", file=sys.stderr)
        return 1
    return 0


def scan_grub_line(line: str) -> Tuple[str, int, int, int]:
    out: List[str] = []
    in_single = False
    in_double = False
    escaped = False
    var_depth = 0
    opens = 0
    closes = 0
    first_open_idx = -1
    n = len(line)
    i = 0
    while i < n:
        ch = line[i]
        if escaped:
            out.append(ch)
            escaped = False
            i += 1
            continue
        if in_single:
            out.append(ch)
            if ch == "'":
                in_single = False
            i += 1
            continue
        if ch == "\\":
            out.append(ch)
            escaped = True
            i += 1
            continue
        if in_double:
            out.append(ch)
            if ch == '"':
                in_double = False
            i += 1
            continue
        if ch == "#" and (i == 0 or line[i - 1].isspace() or line[i - 1] in (";", "{", "}")):
            break
        if ch == "'":
            in_single = True
            out.append(ch)
            i += 1
            continue
        if ch == '"':
            in_double = True
            out.append(ch)
            i += 1
            continue
        if ch == "$" and i + 1 < n and line[i + 1] == "{":
            var_depth += 1
            out.append("${")
            i += 2
            continue
        if var_depth > 0:
            out.append(ch)
            if ch == "{":
                var_depth += 1
            elif ch == "}":
                var_depth -= 1
            i += 1
            continue
        if ch == "{":
            if first_open_idx == -1:
                first_open_idx = len(out)
            opens += 1
        elif ch == "}":
            closes += 1
        out.append(ch)
        i += 1
    joined = "".join(out)
    stripped = joined.lstrip()
    lead = len(joined) - len(stripped)
    adj_idx = first_open_idx - lead if first_open_idx >= lead else -1
    return stripped.rstrip(), opens, closes, adj_idx


def split_grub_statements(body: str) -> List[str]:
    stmts: List[str] = []
    cur: List[str] = []
    in_single = False
    in_double = False
    escaped = False
    for ch in body:
        if escaped:
            cur.append(ch)
            escaped = False
            continue
        if in_single:
            cur.append(ch)
            if ch == "'":
                in_single = False
            continue
        if ch == "\\":
            cur.append(ch)
            escaped = True
            continue
        if in_double:
            cur.append(ch)
            if ch == '"':
                in_double = False
            continue
        if ch == "'":
            in_single = True
            cur.append(ch)
            continue
        if ch == '"':
            in_double = True
            cur.append(ch)
            continue
        if ch == ";":
            stmts.append("".join(cur))
            cur = []
            continue
        cur.append(ch)
    if cur:
        stmts.append("".join(cur))
    return stmts


def strip_trailing_block_braces(stmt: str) -> str:
    in_single = False
    in_double = False
    escaped = False
    var_depth = 0
    brace_depth = 0
    n = len(stmt)
    i = 0
    while i < n:
        ch = stmt[i]
        if escaped:
            escaped = False
            i += 1
            continue
        if in_single:
            if ch == "'":
                in_single = False
            i += 1
            continue
        if ch == "\\":
            escaped = True
            i += 1
            continue
        if in_double:
            if ch == '"':
                in_double = False
            i += 1
            continue
        if ch == "'":
            in_single = True
            i += 1
            continue
        if ch == '"':
            in_double = True
            i += 1
            continue
        if ch == "$" and i + 1 < n and stmt[i + 1] == "{":
            var_depth += 1
            i += 2
            continue
        if var_depth > 0:
            if ch == "{":
                var_depth += 1
            elif ch == "}":
                var_depth -= 1
            i += 1
            continue
        if ch == "{":
            brace_depth += 1
        elif ch == "}":
            if brace_depth == 0:
                return stmt[:i].strip()
            brace_depth -= 1
        i += 1
    return stmt.strip()


def tokenize_grub_args(text: str) -> List[str]:
    tokens: List[str] = []
    cur: List[str] = []
    in_single = False
    in_double = False
    escaped = False
    has_token = False
    for ch in text:
        if escaped:
            cur.append(ch)
            escaped = False
            has_token = True
            continue
        if in_single:
            if ch == "'":
                in_single = False
            else:
                cur.append(ch)
            continue
        if ch == "\\":
            escaped = True
            has_token = True
            continue
        if in_double:
            if ch == '"':
                in_double = False
            else:
                cur.append(ch)
            continue
        if ch == "'":
            in_single = True
            has_token = True
            continue
        if ch == '"':
            in_double = True
            has_token = True
            continue
        if ch.isspace() or ch in ("{", "}", ";"):
            if has_token:
                tokens.append("".join(cur))
                cur = []
                has_token = False
            if ch == "{":
                break
            continue
        cur.append(ch)
        has_token = True
    if has_token:
        tokens.append("".join(cur))
    return tokens


def parse_grub_header(code: str) -> Tuple[str, str]:
    tokens = tokenize_grub_args(code)
    if len(tokens) < 2:
        return "", ""
    title, entry_id = "", ""
    i = 1
    while i < len(tokens):
        tok = tokens[i]
        if tok in ("--id", "$menuentry_id_option") and i + 1 < len(tokens):
            entry_id = tokens[i + 1]
            i += 2
        elif tok.startswith("--id="):
            entry_id = tok[5:]
            i += 1
        elif tok in ("--class", "--users", "--hotkey") and i + 1 < len(tokens):
            i += 2
        elif tok.startswith("--"):
            i += 1
        else:
            if not title:
                title = tok
            i += 1
    return sanitize_field(title), sanitize_field(entry_id)


def parse_grub_body_statements(body: str, entry: Dict[str, str]) -> None:
    for raw_stmt in split_grub_statements(body):
        s = strip_trailing_block_braces(raw_stmt.strip())
        if not s:
            continue
        m_lin = re.match(r"^(?:linux|linux16|linuxefi|linux_efi)\s+(\S+)(?:\s+(.*))?$", s)
        if m_lin and not entry["kernel"]:
            entry["kernel"] = m_lin.group(1).strip("'\"")
            entry["options"] = (m_lin.group(2) or "").strip()
            continue
        m_ch = re.match(r"^chainloader\s+(?:--\S+\s+)*(\S+)", s)
        if m_ch and not entry["chainloader"]:
            entry["chainloader"] = m_ch.group(1).strip("'\"")
            continue
        if s.startswith("search ") or s.startswith("search\t"):
            mode, val = "", ""
            args = tokenize_grub_args(s)[1:]
            idx = 0
            while idx < len(args):
                tok = args[idx]
                if tok in ("--fs-uuid", "-u"):
                    mode = "uuid"
                    idx += 1
                elif tok in ("--part-uuid", "--partuuid"):
                    mode = "partuuid"
                    idx += 1
                elif tok in GRUB_SEARCH_VALUE_OPTS:
                    idx += 2
                elif tok.startswith("-"):
                    idx += 1
                else:
                    if not val:
                        val = tok
                    idx += 1
            if val:
                if mode == "uuid" and not entry["search_uuid"]:
                    entry["search_uuid"] = val
                elif mode == "partuuid" and not entry["search_partuuid"]:
                    entry["search_partuuid"] = val


def cmd_grub_parse(path: str) -> int:
    if not os.path.isfile(path):
        return 1
    try:
        with open(path, "r", encoding="utf-8", errors="ignore") as fp:
            lines = fp.readlines()
    except OSError:
        return 1

    depth = 0
    submenu_stack: List[Tuple[int, str, str]] = []
    cur_entry: Optional[Dict[str, str]] = None
    cur_entry_depth = 0
    pending: Tuple[str, str, str] = ("", "", "")
    results: List[Tuple[str, ...]] = []

    def finalize_entry() -> None:
        nonlocal cur_entry, cur_entry_depth
        if cur_entry is None:
            return
        sub_prefix = ">".join(s[2] or s[1] for s in submenu_stack if s[2] or s[1])
        raw_id = cur_entry["id"] or cur_entry["title"]
        full_id = f"{sub_prefix}>{raw_id}" if sub_prefix else raw_id
        results.append(
            (
                sanitize_field(full_id),
                sanitize_field(cur_entry["title"]),
                sanitize_field(cur_entry["kernel"]),
                sanitize_field(cur_entry["options"]),
                sanitize_field(cur_entry["chainloader"]),
                sanitize_field(cur_entry["search_uuid"]),
                sanitize_field(cur_entry["search_partuuid"]),
                sanitize_field(sub_prefix),
            )
        )
        cur_entry = None
        cur_entry_depth = 0

    for raw_line in lines:
        code, opens, closes, first_open = scan_grub_line(raw_line)
        if not code:
            continue
        inline_body = ""
        if pending[0] and opens > 0:
            if pending[0] == "submenu":
                submenu_stack.append((depth + 1, pending[1], pending[2]))
            else:
                cur_entry = {
                    "id": pending[2],
                    "title": pending[1],
                    "kernel": "",
                    "options": "",
                    "chainloader": "",
                    "search_uuid": "",
                    "search_partuuid": "",
                }
                cur_entry_depth = depth + 1
                inline_body = code[first_open + 1 :] if first_open >= 0 else ""
            pending = ("", "", "")
        elif re.match(r"^submenu(?:\s|$)", code):
            title, sub_id = parse_grub_header(code)
            if opens > 0:
                submenu_stack.append((depth + 1, title, sub_id))
            else:
                pending = ("submenu", title, sub_id)
        elif re.match(r"^menuentry(?:\s|$)", code):
            if cur_entry is not None:
                finalize_entry()
            title, ent_id = parse_grub_header(code)
            if opens > 0:
                cur_entry = {
                    "id": ent_id,
                    "title": title,
                    "kernel": "",
                    "options": "",
                    "chainloader": "",
                    "search_uuid": "",
                    "search_partuuid": "",
                }
                cur_entry_depth = depth + 1
                inline_body = code[first_open + 1 :] if first_open >= 0 else ""
            else:
                pending = ("menuentry", title, ent_id)
        elif cur_entry is not None:
            inline_body = code

        if cur_entry is not None and inline_body:
            parse_grub_body_statements(inline_body, cur_entry)

        depth = max(0, depth + opens - closes)
        if cur_entry is not None and depth < cur_entry_depth:
            finalize_entry()
        while submenu_stack and depth < submenu_stack[-1][0]:
            submenu_stack.pop()

    if cur_entry is not None:
        finalize_entry()
    for row in results:
        print(UNIT_SEP.join(row))
    return 0


def parse_refind_file(path: str, base_dir: str, depth_limit: int, visited: Set[str], out: List[Tuple[str, ...]]) -> None:
    if depth_limit <= 0:
        return
    real = os.path.realpath(path)
    if real in visited or not os.path.isfile(real):
        return
    visited.add(real)
    try:
        with open(real, "r", encoding="utf-8", errors="ignore") as fp:
            lines = fp.readlines()
    except OSError:
        return

    brace_depth = 0
    cur_entry: Optional[Dict[str, str]] = None
    entry_depth = 0
    in_submenu = False
    submenu_depth = 0
    pending_title: Optional[str] = None
    pending_submenu = False

    def flush_refind() -> None:
        nonlocal cur_entry, entry_depth
        if cur_entry is None:
            return
        out.append(
            (
                sanitize_field(cur_entry["title"]),
                sanitize_field(cur_entry["loader"]),
                sanitize_field(cur_entry["options"]),
                sanitize_field(cur_entry["volume"]),
                sanitize_field(cur_entry["ostype"]),
                cur_entry["disabled"],
            )
        )
        cur_entry = None
        entry_depth = 0

    for raw_line in lines:
        code, opens, closes, _ = scan_grub_line(raw_line)
        if not code:
            continue
        if pending_title is not None and opens > 0:
            cur_entry = {"title": pending_title, "loader": "", "options": "", "volume": "", "ostype": "", "disabled": "0"}
            entry_depth = brace_depth + 1
            pending_title = None
        elif pending_submenu and opens > 0:
            in_submenu = True
            submenu_depth = brace_depth + 1
            pending_submenu = False
        else:
            toks = tokenize_grub_args(code)
            if toks:
                kw = toks[0].lower()
                if cur_entry is None and kw == "include" and len(toks) >= 2:
                    inc_rel = toks[1].replace("\\", "/")
                    if ".." not in inc_rel.split("/"):
                        inc_path = os.path.realpath(os.path.join(os.path.dirname(real), inc_rel))
                        try:
                            if os.path.commonpath([base_dir, inc_path]) == base_dir:
                                parse_refind_file(inc_path, base_dir, depth_limit - 1, visited, out)
                        except ValueError:
                            inc_path = ""
                elif kw == "menuentry" and len(toks) >= 2:
                    if opens > 0:
                        cur_entry = {"title": toks[1], "loader": "", "options": "", "volume": "", "ostype": "", "disabled": "0"}
                        entry_depth = brace_depth + 1
                    else:
                        pending_title = toks[1]
                elif cur_entry is not None:
                    if kw == "submenuentry":
                        if opens > 0:
                            in_submenu = True
                            submenu_depth = brace_depth + 1
                        else:
                            pending_submenu = True
                    elif not in_submenu:
                        if kw == "loader" and len(toks) >= 2:
                            cur_entry["loader"] = toks[1]
                        elif kw == "options" and len(toks) >= 2:
                            cur_entry["options"] = " ".join(toks[1:])
                        elif kw == "volume" and len(toks) >= 2:
                            cur_entry["volume"] = toks[1]
                        elif kw == "ostype" and len(toks) >= 2:
                            cur_entry["ostype"] = toks[1]
                        elif kw == "disabled":
                            cur_entry["disabled"] = "1"
        brace_depth = max(0, brace_depth + opens - closes)
        if in_submenu and brace_depth < submenu_depth:
            in_submenu = False
            submenu_depth = 0
        if cur_entry is not None and brace_depth < entry_depth:
            flush_refind()


def cmd_refind_parse(path: str) -> int:
    if not os.path.isfile(path):
        return 1
    real = os.path.realpath(path)
    out: List[Tuple[str, ...]] = []
    parse_refind_file(real, os.path.dirname(real), 4, set(), out)
    for row in out:
        print(UNIT_SEP.join(row))
    return 0


def cmd_limine_parse(path: str) -> int:
    if not os.path.isfile(path):
        return 1
    try:
        with open(path, "r", encoding="utf-8", errors="ignore") as fp:
            lines = fp.readlines()
    except OSError:
        return 1

    entries: List[Dict[str, str]] = []
    cur: Optional[Dict[str, str]] = None
    idx = 0
    for raw_line in lines:
        s = raw_line.strip()
        if not s or s.startswith("#"):
            continue
        if s.startswith("/") or s.startswith(":"):
            title = s.lstrip("/:").strip()
            if title.startswith("+"):
                title = title[1:].strip()
            if cur is not None:
                entries.append(cur)
            idx += 1
            cur = {"index": str(idx), "title": sanitize_field(title), "protocol": "", "path": "", "cmdline": ""}
            continue
        if cur is None:
            continue
        c_pos, e_pos = s.find(":"), s.find("=")
        if c_pos != -1 and (e_pos == -1 or c_pos < e_pos):
            key, val = s[:c_pos], s[c_pos + 1 :]
        elif e_pos != -1:
            key, val = s[:e_pos], s[e_pos + 1 :]
        else:
            continue
        key = key.strip().lower()
        val = sanitize_field(val.strip())
        if key == "protocol":
            cur["protocol"] = val.lower()
        elif key in ("path", "kernel_path", "image_path") and not cur["path"]:
            cur["path"] = val
        elif key in ("cmdline", "kernel_cmdline"):
            cur["cmdline"] = f"{cur['cmdline']} {val}".strip() if cur["cmdline"] else val

    if cur is not None:
        entries.append(cur)
    for ent in entries:
        print(UNIT_SEP.join((ent["index"], ent["title"], ent["protocol"], ent["path"], ent["cmdline"])))
    return 0


def cmd_plist_parse(path: str) -> int:
    if not os.path.isfile(path):
        return 1
    try:
        with open(path, "rb") as fp:
            data = plistlib.load(fp)
    except Exception:
        return 1
    if not isinstance(data, dict):
        return 1
    for key in ("ProductName", "ProductVersion", "ProductUserVisibleVersion", "ProductBuildVersion"):
        raw_val = data.get(key)
        val_str = "" if raw_val is None else str(raw_val)
        print(f"{key.upper()}={sanitize_field(val_str)}")
    return 0


def cmd_efivar_encode(text: str, add_null: bool, attrs_hex: str, out_path: str) -> int:
    payload = (text + ("\x00" if add_null else "")).encode("utf-16le")
    if attrs_hex:
        try:
            payload = bytes.fromhex(attrs_hex) + payload
        except ValueError:
            print("Invalid hex attributes", file=sys.stderr)
            return 2
    if out_path:
        try:
            write_efivar_bytes(out_path, payload)
        except OSError as exc:
            print(f"Failed writing efivar: {exc}", file=sys.stderr)
            return 1
    else:
        sys.stdout.buffer.write(payload)
        sys.stdout.buffer.flush()
    return 0


def cmd_efivar_decode(hex_str: str, file_path: str, skip_attrs: bool) -> int:
    raw = b""
    if file_path:
        if not os.path.isfile(file_path):
            return 1
        try:
            with open(file_path, "rb") as fp:
                raw = fp.read()
        except OSError:
            return 1
        if skip_attrs and len(raw) >= 4:
            raw = raw[4:]
    else:
        cleaned = re.sub(r"0[xX]", "", hex_str)
        cleaned = re.sub(r"[^0-9a-fA-F]", "", cleaned)
        if not cleaned or len(cleaned) % 2 != 0:
            return 1
        try:
            raw = bytes.fromhex(cleaned)
        except ValueError:
            return 1
    if not raw:
        return 0
    if len(raw) >= 2 and len(raw) % 2 == 0 and raw[1::2].count(0) >= max(1, len(raw) // 4):
        decoded = raw.decode("utf-16le", errors="ignore")
    else:
        decoded = raw.decode("utf-8", errors="ignore")
    print(sanitize_field(decoded))
    return 0


def cmd_json_emit(version: str, current_id: str, next_id: str, default_id: str) -> int:
    targets: List[Dict[str, object]] = []
    for raw_line in sys.stdin:
        line = raw_line.rstrip("\r\n")
        if not line:
            continue
        fields = line.split(UNIT_SEP)
        if len(fields) < 15:
            fields.extend([""] * (15 - len(fields)))
        targets.append(
            {
                "index": int(fields[0]) if fields[0].isdigit() else len(targets) + 1,
                "backend": fields[1],
                "id": fields[2],
                "active": fields[3] == "1",
                "default": fields[4] == "1",
                "current": fields[5] == "1",
                "name": fields[6],
                "version": fields[7],
                "distro": fields[8],
                "family": fields[9],
                "flavor": fields[10],
                "label": fields[11],
                "loader": fields[12],
                "partuuid": fields[13],
                "options": fields[14],
            }
        )
    doc = {
        "version": version,
        "boot_current": current_id,
        "boot_next": next_id,
        "boot_default": default_id,
        "count": len(targets),
        "targets": targets,
    }
    print(json.dumps(doc, indent=2, ensure_ascii=False))
    return 0


def cmd_fuzzy_match(query: str, limit: int, threshold: float) -> int:
    q = sanitize_field(query).lower()
    if not q:
        return 0
    q_tokens = set(TOKEN_RE.findall(q))
    scored: List[Tuple[float, int, str, str]] = []
    for raw_line in sys.stdin:
        line = raw_line.rstrip("\r\n")
        if not line:
            continue
        parts = line.split(UNIT_SEP)
        if len(parts) < 4:
            continue
        idx_int = int(parts[0]) if parts[0].isdigit() else 0
        tid, name = parts[1], parts[2]
        hay_name = name.lower()
        hay_all = f"{tid} {name} {' '.join(parts[3:])}".lower()
        best = difflib.SequenceMatcher(None, q, hay_name).ratio()
        if tid:
            best = max(best, difflib.SequenceMatcher(None, q, tid.lower()).ratio())
        if q in hay_name:
            best = max(best, 0.85)
        elif q in hay_all:
            best = max(best, 0.72)
        if q_tokens:
            c_tokens = set(TOKEN_RE.findall(hay_all))
            if c_tokens:
                exact_hits = len(q_tokens & c_tokens)
                prefix_hits = sum(
                    1 for qt in q_tokens if len(qt) >= 2 and any(ct.startswith(qt) for ct in c_tokens)
                )
                if exact_hits > 0:
                    best = max(best, 0.45 + 0.55 * (exact_hits / float(len(q_tokens | c_tokens))))
                if prefix_hits > 0:
                    best = max(best, 0.40 + 0.45 * (prefix_hits / float(len(q_tokens))))
        if best >= threshold:
            scored.append((best, idx_int, tid, name))
    scored.sort(key=lambda item: (-item[0], item[1]))
    for score, idx_int, tid, name in scored[: max(1, limit)]:
        print(UNIT_SEP.join((str(idx_int), f"{score:.3f}", tid, name)))
    return 0


def build_synthetic_regf_with_ri(target_guid: str) -> bytearray:
    buf = bytearray(0x2000)
    buf[0:4] = REGF_MAGIC
    struct.pack_into("<II", buf, 4, 1, 1)
    struct.pack_into("<I", buf, 0x24, 0x20)
    struct.pack_into("<I", buf, 0x28, 0x1000)
    buf[0x1000:0x1004] = b"hbin"
    struct.pack_into("<II", buf, 0x1004, 0, 0x1000)
    cursor = 0x80

    def alloc_cell(payload: bytes) -> int:
        nonlocal cursor
        raw_sz = ((len(payload) + 4 + 7) // 8) * 8
        rel = cursor
        pos = HBIN_BASE + rel
        struct.pack_into("<i", buf, pos, -raw_sz)
        buf[pos + 4 : pos + 4 + len(payload)] = payload
        cursor += raw_sz
        return rel

    def make_vk(name: str, data_bytes: bytes, reg_type: int) -> int:
        d_rel = alloc_cell(data_bytes)
        nb = name.encode("latin1")
        vp = bytearray(20 + len(nb))
        vp[0:2] = b"vk"
        struct.pack_into("<HIIIH", vp, 2, len(nb), len(data_bytes), d_rel, reg_type, 1)
        vp[20:] = nb
        return alloc_cell(bytes(vp))

    def make_nk(name: str, sub_rel: int, sub_cnt: int, val_rel: int, val_cnt: int) -> int:
        nb = name.encode("latin1")
        np = bytearray(76 + len(nb))
        np[0:2] = b"nk"
        struct.pack_into("<H", np, 2, 0x0020)
        struct.pack_into("<I", np, 20, sub_cnt)
        struct.pack_into("<I", np, 28, sub_rel)
        struct.pack_into("<I", np, 36, val_cnt)
        struct.pack_into("<I", np, 40, val_rel)
        struct.pack_into("<H", np, 72, len(nb))
        np[76:] = nb
        return alloc_cell(bytes(np))

    def make_list(sig: bytes, rels: Sequence[int]) -> int:
        stride = 8 if sig in (b"lf", b"lh") else 4
        p = bytearray(4 + stride * len(rels))
        p[0:2] = sig
        struct.pack_into("<H", p, 2, len(rels))
        for i, r in enumerate(rels):
            struct.pack_into("<I", p, 4 + i * stride, r)
        return alloc_cell(bytes(p))

    other_guid = "{11111111-2222-3333-4444-555555555555}"
    nk_def = make_nk(
        "23000003",
        0xFFFFFFFF,
        0,
        alloc_cell(struct.pack("<I", make_vk("Element", (other_guid + "\x00").encode("utf-16le"), 1))),
        1,
    )
    nk_ord = make_nk(
        "24000001",
        0xFFFFFFFF,
        0,
        alloc_cell(struct.pack("<I", make_vk("Element", (other_guid + "\x00" + target_guid + "\x00\x00").encode("utf-16le"), 7))),
        1,
    )
    nk_bm = make_nk(
        BCD_BOOTMGR_GUID,
        make_list(b"li", [make_nk("Elements", make_list(b"lh", [nk_def, nk_ord]), 2, 0xFFFFFFFF, 0)]),
        1,
        0xFFFFFFFF,
        0,
    )
    nk_desc = make_nk(
        "Description",
        0xFFFFFFFF,
        0,
        alloc_cell(struct.pack("<I", make_vk("Type", struct.pack("<I", BCD_OSLOADER_TYPE), 4))),
        1,
    )
    nk_lbl = make_nk(
        "12000004",
        0xFFFFFFFF,
        0,
        alloc_cell(struct.pack("<I", make_vk("Element", "Windows 11\x00".encode("utf-16le"), 1))),
        1,
    )
    nk_app = make_nk(
        "12000002",
        0xFFFFFFFF,
        0,
        alloc_cell(struct.pack("<I", make_vk("Element", "\\Windows\\system32\\winload.efi\x00".encode("utf-16le"), 1))),
        1,
    )
    nk_target = make_nk(
        target_guid,
        make_list(b"lh", [nk_desc, make_nk("Elements", make_list(b"lf", [nk_lbl, nk_app]), 2, 0xFFFFFFFF, 0)]),
        2,
        0xFFFFFFFF,
        0,
    )
    ri_list = make_list(b"ri", [make_list(b"lh", [nk_bm]), make_list(b"li", [nk_target])])
    root_sub = make_list(b"lh", [make_nk("Objects", ri_list, 2, 0xFFFFFFFF, 0)])

    root_np = bytearray(80)
    root_np[0:2] = b"nk"
    struct.pack_into("<H", root_np, 2, 0x0020)
    struct.pack_into("<I", root_np, 20, 1)
    struct.pack_into("<I", root_np, 28, root_sub)
    struct.pack_into("<I", root_np, 40, 0xFFFFFFFF)
    struct.pack_into("<H", root_np, 72, 4)
    root_np[76:80] = b"ROOT"
    struct.pack_into("<i", buf, HBIN_BASE + 0x20, -0x60)
    buf[HBIN_BASE + 0x24 : HBIN_BASE + 0x24 + len(root_np)] = root_np

    hive = RegfHive(buf)
    hive.finalize_header()
    return hive.data


def cmd_self_test() -> int:
    target_guid = "{aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee}"
    if normalize_guid("{aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee") != "":
        return 1
    if normalize_guid("{{aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee}}") != "":
        return 1
    if normalize_guid("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", braced=True) != target_guid:
        return 1

    os_id, os_pretty, os_ver = parse_osrel_blob(b'ID=arch\nPRETTY_NAME="Arch Linux"\x00\x00\x00')
    if os_id != "arch" or os_pretty != "Arch Linux" or os_ver != "":
        return 1

    entry_probe = {"kernel": "", "options": "", "chainloader": "", "search_uuid": "", "search_partuuid": ""}
    parse_grub_body_statements(
        'search --no-floppy --fs-uuid --set root 1234-ABCD --hint hd0,gpt2; linux /vmlinuz root=UUID=1234 "a;b" ${extra_args} }',
        entry_probe,
    )
    if entry_probe["search_uuid"] != "1234-ABCD":
        return 1
    if entry_probe["kernel"] != "/vmlinuz" or entry_probe["options"] != 'root=UUID=1234 "a;b" ${extra_args}':
        return 1

    hive_bytes = build_synthetic_regf_with_ri(target_guid)
    with tempfile.TemporaryDirectory(prefix="mb_selftest_") as tmpd:
        src_bcd = os.path.join(tmpd, "BCD")
        dst_bcd = os.path.join(tmpd, "BCD_ISO")
        with open(src_bcd, "wb") as fp:
            fp.write(hive_bytes)
        if cmd_bcd_patch(src_bcd, dst_bcd, target_guid, 0) != 0:
            return 1
        with open(dst_bcd, "rb") as fp:
            patched = RegfHive(fp.read())
        bm_el = patched.resolve_path(("Objects", BCD_BOOTMGR_GUID, "Elements"))
        if bm_el is None:
            return 1
        def_nk = patched.find_subkey(bm_el, "23000003")
        ord_nk = patched.find_subkey(bm_el, "24000001")
        if def_nk is None or ord_nk is None:
            return 1
        if patched.get_value_string(def_nk, "Element").lower() != target_guid:
            return 1
        if patched.get_value_multisz(ord_nk, "Element") != [target_guid]:
            return 1
        if patched.iter_values(ord_nk)[0][2] != len((target_guid + "\x00\x00").encode("utf-16le")):
            return 1

        code_line, op, cl, _ = scan_grub_line('linux /vmlinuz-linux root=UUID=1234 rw ${extra_args} "a } b"')
        if op != 0 or cl != 0 or "${extra_args}" not in code_line:
            return 1

        refind_cfg = os.path.join(tmpd, "refind.conf")
        with open(refind_cfg, "w", encoding="utf-8") as fp:
            fp.write('menuentry "Arch Linux"\n{\n    loader /vmlinuz-linux\n    submenuentry "Fallback"\n    {\n        loader /vmlinuz-fallback\n    }\n}\n')
        refind_out: List[Tuple[str, ...]] = []
        parse_refind_file(refind_cfg, tmpd, 4, set(), refind_out)
        if len(refind_out) != 1 or refind_out[0][0] != "Arch Linux" or refind_out[0][1] != "/vmlinuz-linux":
            return 1

        bz = bytearray(1024)
        bz[514:518] = b"HdrS"
        struct.pack_into("<H", bz, 526, 128)
        bz[640:664] = b"6.12.9-arch1-1 (root@h)\x00"
        bz_path = os.path.join(tmpd, "vmlinuz")
        with open(bz_path, "wb") as fp:
            fp.write(bz)
        with open(bz_path, "rb") as fp:
            if extract_kernel_version_region(fp, 0, len(bz)) != "6.12.9-arch1-1":
                return 1

        fbsd = bytearray(256)
        fbsd[0:2] = b"MZ"
        struct.pack_into("<I", fbsd, 0x3C, 64)
        fbsd[64:68] = b"PE\x00\x00"
        struct.pack_into("<H", fbsd, 68, 0x8664)
        fbsd[96:114] = b"FreeBSD/x86 loader"
        fbsd_path = os.path.join(tmpd, "loader.efi")
        with open(fbsd_path, "wb") as fp:
            fp.write(fbsd)
        if cmd_inspect_efi(fbsd_path) != 0:
            return 1

        fbsd_u16 = bytearray(256)
        fbsd_u16[0:2] = b"MZ"
        struct.pack_into("<I", fbsd_u16, 0x3C, 64)
        fbsd_u16[64:68] = b"PE\x00\x00"
        struct.pack_into("<H", fbsd_u16, 68, 0x8664)
        sig_u16 = "FreeBSD/x86 loader".encode("utf-16le")
        fbsd_u16[96 : 96 + len(sig_u16)] = sig_u16
        fbsd_u16_path = os.path.join(tmpd, "loader_u16.efi")
        with open(fbsd_u16_path, "wb") as fp:
            fp.write(fbsd_u16)
        if cmd_inspect_efi(fbsd_u16_path) != 0:
            return 1
    print("SELF_TEST=PASS")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="binary_helper.py", add_help=True)
    parser.add_argument("--inspect-efi", dest="inspect_efi", default="")
    sub = parser.add_subparsers(dest="cmd", required=False)
    sub.add_parser("inspect-efi").add_argument("file")
    sub.add_parser("pe-details").add_argument("file")
    sub.add_parser("kernel-version").add_argument("file")
    sub.add_parser("win-software").add_argument("file")
    sub.add_parser("bcd-parse").add_argument("file")
    p_bpatch = sub.add_parser("bcd-patch")
    p_bpatch.add_argument("src")
    p_bpatch.add_argument("dst")
    p_bpatch.add_argument("guid")
    p_bpatch.add_argument("--timeout", type=int, default=0)
    sub.add_parser("grub-parse").add_argument("file")
    sub.add_parser("refind-parse").add_argument("file")
    sub.add_parser("limine-parse").add_argument("file")
    sub.add_parser("plist-parse").add_argument("file")
    p_ee = sub.add_parser("efivar-encode")
    p_ee.add_argument("text")
    p_ee.add_argument("--null", action="store_true")
    p_ee.add_argument("--attrs", default="")
    p_ee.add_argument("--out", default="")
    p_ed = sub.add_parser("efivar-decode")
    p_ed.add_argument("--hex", dest="hex_str", default="")
    p_ed.add_argument("--file", dest="file_path", default="")
    p_ed.add_argument("--skip-attrs", action="store_true")
    p_js = sub.add_parser("json-emit")
    p_js.add_argument("--version", default="")
    p_js.add_argument("--current", default="")
    p_js.add_argument("--next", default="")
    p_js.add_argument("--default", default="")
    p_fz = sub.add_parser("fuzzy-match")
    p_fz.add_argument("query")
    p_fz.add_argument("--limit", type=int, default=5)
    p_fz.add_argument("--threshold", type=float, default=0.35)
    sub.add_parser("self-test")
    return parser


def main(argv: Sequence[str]) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.inspect_efi:
        return cmd_inspect_efi(args.inspect_efi)
    if not args.cmd:
        parser.print_usage(sys.stderr)
        return 2
    if args.cmd == "inspect-efi":
        return cmd_inspect_efi(args.file)
    if args.cmd == "pe-details":
        return cmd_pe_details(args.file)
    if args.cmd == "kernel-version":
        return cmd_kernel_version(args.file)
    if args.cmd == "win-software":
        return cmd_win_software(args.file)
    if args.cmd == "bcd-parse":
        return cmd_bcd_parse(args.file)
    if args.cmd == "bcd-patch":
        return cmd_bcd_patch(args.src, args.dst, args.guid, args.timeout)
    if args.cmd == "grub-parse":
        return cmd_grub_parse(args.file)
    if args.cmd == "refind-parse":
        return cmd_refind_parse(args.file)
    if args.cmd == "limine-parse":
        return cmd_limine_parse(args.file)
    if args.cmd == "plist-parse":
        return cmd_plist_parse(args.file)
    if args.cmd == "efivar-encode":
        return cmd_efivar_encode(args.text, args.null, args.attrs, args.out)
    if args.cmd == "efivar-decode":
        return cmd_efivar_decode(args.hex_str, args.file_path, args.skip_attrs)
    if args.cmd == "json-emit":
        return cmd_json_emit(args.version, args.current, args.next, args.default)
    if args.cmd == "fuzzy-match":
        return cmd_fuzzy_match(args.query, args.limit, args.threshold)
    if args.cmd == "self-test":
        return cmd_self_test()
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
