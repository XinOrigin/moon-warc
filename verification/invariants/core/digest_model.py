"""Models for digest/base32.mbt and digest/warc_digest.mbt invariants."""

from __future__ import annotations

import hashlib

from checklib import Harness, eq, main_exit, require, rng

B32_ALPHABET = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"
HEX_ALPHABET = "0123456789abcdef"
DIGEST_ALGO_CHARS = set(
    "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz"
    "!#$%&'*+-.^_`|~"
)
DIGEST_VALUE_CHARS = set(
    "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz+-/=_"
)


def base32_encode(data: bytes) -> str:
    if not data:
        return ""
    out = []
    for i in range(0, len(data), 5):
        b0 = data[i]
        has1 = i + 1 < len(data)
        has2 = i + 2 < len(data)
        has3 = i + 3 < len(data)
        has4 = i + 4 < len(data)
        b1 = data[i + 1] if has1 else 0
        b2 = data[i + 2] if has2 else 0
        b3 = data[i + 3] if has3 else 0
        b4 = data[i + 4] if has4 else 0
        c0 = (b0 >> 3) & 0x1F
        c1 = ((b0 & 0x07) << 2) | ((b1 >> 6) & 0x03)
        c2 = (b1 >> 1) & 0x1F
        c3 = ((b1 & 0x01) << 4) | ((b2 >> 4) & 0x0F)
        c4 = ((b2 & 0x0F) << 1) | ((b3 >> 7) & 0x01)
        c5 = (b3 >> 2) & 0x1F
        c6 = ((b3 & 0x03) << 3) | ((b4 >> 5) & 0x07)
        c7 = b4 & 0x1F
        out.append(B32_ALPHABET[c0])
        out.append(B32_ALPHABET[c1])
        out.append(B32_ALPHABET[c2] if has1 else "=")
        out.append(B32_ALPHABET[c3] if has1 else "=")
        out.append(B32_ALPHABET[c4] if has2 else "=")
        out.append(B32_ALPHABET[c5] if has3 else "=")
        out.append(B32_ALPHABET[c6] if has3 else "=")
        out.append(B32_ALPHABET[c7] if has4 else "=")
    return "".join(out)


def decode_base32_val(code: int) -> int | None:
    if 65 <= code <= 90:
        return code - 65
    if 97 <= code <= 122:
        return code - 97
    if 50 <= code <= 55:
        return code - 50 + 26
    return None


def base32_decode(encoded: str) -> bytes | str:
    raw = encoded
    end = len(raw)
    pad_count = 0
    while end > 0 and raw[end - 1] == "=":
        end -= 1
        pad_count += 1
    if pad_count > 0 and len(raw) % 8 != 0:
        return "Err: padded Base32 length must be a multiple of 8"
    if pad_count > 6:
        return "Err: too many Base32 padding characters"
    if end == 0:
        if pad_count > 0:
            return "Err: Base32 input cannot consist only of padding"
        return b""
    rem = end % 8
    if rem in (1, 3, 6):
        return "Err: invalid Base32 non-padding character count"
    out = bytearray()
    buf_bits = 0
    bits_left = 0
    for i in range(end):
        v = decode_base32_val(ord(raw[i]))
        if v is None:
            return f"Err: invalid Base32 character at index {i}"
        buf_bits = ((buf_bits << 5) | v) & 0xFFFFFFFF
        bits_left += 5
        if bits_left >= 8:
            bits_left -= 8
            out.append((buf_bits >> bits_left) & 0xFF)
    if bits_left > 0:
        mask = (1 << bits_left) - 1
        if (buf_bits & mask) != 0:
            return "Err: non-zero Base32 trailing padding bits"
    return bytes(out)


def decode_base64_val(code: int) -> int | None:
    if 65 <= code <= 90:
        return code - 65
    if 97 <= code <= 122:
        return code - 97 + 26
    if 48 <= code <= 57:
        return code - 48 + 52
    if code in (43, 45):
        return 62
    if code in (47, 95):
        return 63
    return None


def base64_decode(encoded: str) -> bytes | str:
    raw = encoded
    end = len(raw)
    pad_count = 0
    while end > 0 and raw[end - 1] == "=":
        end -= 1
        pad_count += 1
    if pad_count > 0 and len(raw) % 4 != 0:
        return "Err: padded Base64 length must be a multiple of 4"
    if pad_count > 2:
        return "Err: too many Base64 padding characters"
    if end == 0:
        if pad_count > 0:
            return "Err: Base64 input cannot consist only of padding"
        return b""
    if end % 4 == 1:
        return "Err: invalid Base64 non-padding character count"
    out = bytearray()
    buf_bits = 0
    bits_left = 0
    for i in range(end):
        v = decode_base64_val(ord(raw[i]))
        if v is None:
            return f"Err: invalid Base64 character at index {i}"
        buf_bits = ((buf_bits << 6) | v) & 0xFFFFFFFF
        bits_left += 6
        if bits_left >= 8:
            bits_left -= 8
            out.append((buf_bits >> bits_left) & 0xFF)
    if bits_left > 0:
        mask = (1 << bits_left) - 1
        if (buf_bits & mask) != 0:
            return "Err: non-zero Base64 trailing padding bits"
    return bytes(out)


def base64_encode_std(data: bytes) -> str:
    alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
    out = []
    for i in range(0, len(data), 3):
        chunk = data[i : i + 3]
        b0 = chunk[0]
        b1 = chunk[1] if len(chunk) > 1 else 0
        b2 = chunk[2] if len(chunk) > 2 else 0
        out.append(alphabet[b0 >> 2])
        out.append(alphabet[((b0 & 3) << 4) | (b1 >> 4)])
        out.append(alphabet[((b1 & 0xF) << 2) | (b2 >> 6)] if len(chunk) > 1 else "=")
        out.append(alphabet[b2 & 0x3F] if len(chunk) > 2 else "=")
    return "".join(out)


def hex_encode(data: bytes) -> str:
    return "".join(HEX_ALPHABET[b >> 4] + HEX_ALPHABET[b & 0xF] for b in data)


def decode_hex_val(code: int) -> int | None:
    if 48 <= code <= 57:
        return code - 48
    if 97 <= code <= 102:
        return code - 97 + 10
    if 65 <= code <= 70:
        return code - 65 + 10
    return None


def hex_decode(encoded: str) -> bytes | str:
    if len(encoded) % 2 != 0:
        return "Err: hex string must have even length"
    out = bytearray()
    for i in range(0, len(encoded), 2):
        hi = decode_hex_val(ord(encoded[i]))
        lo = decode_hex_val(ord(encoded[i + 1]))
        if hi is None or lo is None:
            return f"Err: invalid hex character near index {i}"
        out.append((hi << 4) | lo)
    return bytes(out)


def is_digest_algo_token(s: str) -> bool:
    return bool(s) and all(ch in DIGEST_ALGO_CHARS for ch in s)


def is_digest_value_token(s: str) -> bool:
    return bool(s) and all(ch in DIGEST_VALUE_CHARS for ch in s)


def parse_warc_digest(header_value: str):
    trimmed = header_value.strip()
    if ":" not in trimmed:
        return ("Err", "InvalidFormat")
    algo_view, val_view = trimmed.split(":", 1)
    algo = algo_view.strip().lower()
    val = val_view.strip()
    if not algo or not val:
        return ("Err", "InvalidFormat")
    if not is_digest_algo_token(algo):
        return ("Err", "InvalidFormat")
    if algo == "md5":
        if len(val) == 32 and val.endswith("======"):
            decoded = base32_decode(val)
        elif len(val) == 32:
            decoded = hex_decode(val)
        elif len(val) == 26:
            decoded = base32_decode(val)
        elif len(val) in (22, 24):
            decoded = base64_decode(val)
        else:
            return ("Err", "InvalidLength")
        if isinstance(decoded, str):
            return ("Err", decoded)
        if len(decoded) != 16:
            return ("Err", "InvalidLength")
        return ("Md5", decoded)
    if algo in ("sha1", "sha-1"):
        if len(val) == 40:
            decoded = hex_decode(val)
        elif len(val) == 32:
            decoded = base32_decode(val)
        elif len(val) in (27, 28):
            decoded = base64_decode(val)
        else:
            return ("Err", "InvalidLength")
        if isinstance(decoded, str):
            return ("Err", decoded)
        if len(decoded) != 20:
            return ("Err", "InvalidLength")
        return ("Sha1", decoded)
    if algo in ("sha256", "sha-256"):
        if len(val) == 64:
            decoded = hex_decode(val)
        elif len(val) in (52, 56):
            decoded = base32_decode(val)
        elif len(val) in (43, 44):
            decoded = base64_decode(val)
        else:
            return ("Err", "InvalidLength")
        if isinstance(decoded, str):
            return ("Err", decoded)
        if len(decoded) != 32:
            return ("Err", "InvalidLength")
        return ("Sha256", decoded)
    if algo in ("sha384", "sha-384"):
        if len(val) == 96:
            decoded = hex_decode(val)
        elif len(val) in (77, 80):
            decoded = base32_decode(val)
        elif len(val) == 64:
            decoded = base64_decode(val)
        else:
            return ("Err", "InvalidLength")
        if isinstance(decoded, str):
            return ("Err", decoded)
        if len(decoded) != 48:
            return ("Err", "InvalidLength")
        return ("Sha384", decoded)
    if algo in ("sha512", "sha-512"):
        if len(val) == 128:
            decoded = hex_decode(val)
        elif len(val) in (103, 104):
            decoded = base32_decode(val)
        elif len(val) in (86, 88):
            decoded = base64_decode(val)
        else:
            return ("Err", "InvalidLength")
        if isinstance(decoded, str):
            return ("Err", decoded)
        if len(decoded) != 64:
            return ("Err", "InvalidLength")
        return ("Sha512", decoded)
    if not is_digest_value_token(val):
        return ("Err", "InvalidFormat")
    return ("Other", algo, val)


def verify_warc_digest(header_value: str, data: bytes):
    parsed = parse_warc_digest(header_value)
    if parsed[0] == "Err":
        return parsed
    kind = parsed[0]
    if kind == "Other":
        return ("Err", "InvalidAlgorithm")
    expected = parsed[1]
    actual = {
        "Md5": hashlib.md5,
        "Sha1": hashlib.sha1,
        "Sha256": hashlib.sha256,
        "Sha384": hashlib.sha384,
        "Sha512": hashlib.sha512,
    }[kind](data).digest()
    return ("Ok", actual == expected)


def check_base32() -> None:
    for length in (0, 1, 2):
        for value in range(256**length):
            data = value.to_bytes(length, "big")
            enc = base32_encode(data)
            eq(len(enc), ((length + 4) // 5) * 8, "base32 length")
            eq(base32_decode(enc), data, f"base32 decode {data!r}")
            eq(base32_decode(enc.lower()), data, f"base32 lower {data!r}")
            eq(base32_decode(enc.rstrip("=")), data, f"base32 unpadded {data!r}")
            if "=" in enc:
                require(isinstance(base32_decode(enc + "="), str), "extra padding accepted")
                if enc.count("=") >= 2:
                    require(isinstance(base32_decode(enc[:-1]), str), "bad padding accepted")
    r = rng(0xB32)
    for _ in range(300):
        data = bytes(r.randrange(256) for _ in range(r.randint(0, 64)))
        enc = base32_encode(data)
        eq(base32_decode(enc), data, "random base32")
        eq(base32_decode(enc.rstrip("=")), data, "random base32 unpadded")
        if enc:
            bad = enc[:-1] + ("1" if enc[-1] != "1" else "0")
            require(isinstance(base32_decode(bad), str), "invalid base32 char accepted")
    alphabet = B32_ALPHABET + "="
    for a in alphabet:
        require(isinstance(base32_decode(a), str), f"1-char base32 accepted: {a}")
    for a in alphabet:
        for b in alphabet:
            text = a + b
            got = base32_decode(text)
            if "=" in text:
                require(isinstance(got, str), f"padded 2-char accepted: {text}")
            else:
                v = B32_ALPHABET.index(a) * 32 + B32_ALPHABET.index(b)
                if v & 3:
                    require(isinstance(got, str), f"non-zero trailing bits accepted: {text}")
                else:
                    eq(got, bytes([v >> 2]), f"2-char base32 {text}")
    for a in alphabet:
        for b in alphabet:
            for c in alphabet:
                require(isinstance(base32_decode(a + b + c), str), f"3-char base32 accepted: {a+b+c}")
    for text in ["", "A", "AAA", "AAAAAA", "========", "A=======", "AB======", "AAA=====", "AAAAAA==", "AA==AA==", "0", "8", "9", "-", "_", " ", "é"]:
        got = base32_decode(text)
        if text == "":
            eq(got, b"", "empty base32")
        elif text in ("AA======",):
            eq(got, b"\x00", "AA padded")
        elif text == "AAAA====":
            eq(got, b"\x00\x00", "AAAA padded")
        elif text == "AAAAA===":
            eq(got, b"\x00\x00\x00", "AAAAA padded")
        elif text == "AAAAAAA=":
            eq(got, b"\x00\x00\x00\x00", "AAAAAAA padded")
        else:
            require(isinstance(got, str), f"malformed base32 accepted: {text!r}")


def check_base64() -> None:
    for length in (0, 1, 2):
        for value in range(256**length):
            data = value.to_bytes(length, "big")
            enc = base64_encode_std(data)
            eq(len(enc) % 4, 0, "base64 length")
            eq(base64_decode(enc), data, f"base64 decode {data!r}")
            eq(base64_decode(enc.rstrip("=")), data, f"base64 unpadded {data!r}")
            url = enc.replace("+", "-").replace("/", "_")
            eq(base64_decode(url), data, f"base64 url-safe {data!r}")
            if "=" in enc:
                require(isinstance(base64_decode(enc + "="), str), "extra base64 padding accepted")
                if enc.count("=") >= 2:
                    require(isinstance(base64_decode(enc[:-1]), str), "bad base64 padding accepted")
    r = rng(0xB64)
    for _ in range(300):
        data = bytes(r.randrange(256) for _ in range(r.randint(0, 64)))
        enc = base64_encode_std(data)
        eq(base64_decode(enc), data, "random base64")
        eq(base64_decode(enc.rstrip("=")), data, "random base64 unpadded")
        if enc:
            bad = enc[:-1] + ("!" if enc[-1] != "!" else "?")
            require(isinstance(base64_decode(bad), str), "invalid base64 char accepted")
    alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/="
    for a in alphabet:
        require(isinstance(base64_decode(a), str), f"1-char base64 accepted: {a}")
    for a in alphabet:
        for b in alphabet:
            text = a + b
            got = base64_decode(text)
            if "=" in text:
                require(isinstance(got, str), f"padded 2-char base64 accepted: {text}")
            else:
                v = alphabet.index(a) * 64 + alphabet.index(b)
                if v & 0xF:
                    require(isinstance(got, str), f"non-zero trailing bits accepted: {text}")
                else:
                    eq(got, bytes([v >> 4]), f"2-char base64 {text}")
    for text in ["", "A", "A===", "====", "AA==", "AB==", "AAA=", "AAB=", "AA=A", "AA==AA==", "AA==\n", "AAAAA", "AAAAAA", "AAAAAAA", "AAAAAAAA"]:
        got = base64_decode(text)
        if text == "":
            eq(got, b"", "empty base64")
        elif text == "AA==":
            eq(got, b"\x00", "AA==")
        elif text == "AAA=":
            eq(got, b"\x00\x00", "AAA=")
        elif text == "AAAA":
            eq(got, b"\x00\x00\x00", "AAAA")
        elif text == "AAAAAA":
            eq(got, b"\x00\x00\x00\x00", "AAAAAA")
        elif text == "AAAAAAA":
            eq(got, b"\x00\x00\x00\x00\x00", "AAAAAAA")
        elif text == "AAAAAAAA":
            eq(got, b"\x00\x00\x00\x00\x00\x00", "AAAAAAAA")
        else:
            require(isinstance(got, str), f"malformed base64 accepted: {text!r}")


def check_hex() -> None:
    for length in (0, 1, 2):
        for value in range(256**length):
            data = value.to_bytes(length, "big")
            enc = hex_encode(data)
            eq(len(enc), length * 2, "hex length")
            eq(hex_decode(enc), data, f"hex decode {data!r}")
            eq(hex_decode(enc.upper()), data, f"hex upper {data!r}")
    for text in ["0", "abc", "gg", "0x10", " 00", "00 ", "éé"]:
        require(isinstance(hex_decode(text), str), f"malformed hex accepted: {text!r}")
    eq(hex_decode(""), b"", "empty hex")


def check_warc_digest() -> None:
    algos = [
        ("md5", "Md5", 16, hashlib.md5),
        ("sha1", "Sha1", 20, hashlib.sha1),
        ("sha-1", "Sha1", 20, hashlib.sha1),
        ("sha256", "Sha256", 32, hashlib.sha256),
        ("sha-256", "Sha256", 32, hashlib.sha256),
        ("sha384", "Sha384", 48, hashlib.sha384),
        ("sha-384", "Sha384", 48, hashlib.sha384),
        ("sha512", "Sha512", 64, hashlib.sha512),
        ("sha-512", "Sha512", 64, hashlib.sha512),
    ]
    samples = [b"", b"abc", b"hello world", bytes(range(256))]
    for algo, kind, size, hasher in algos:
        for data in samples:
            digest = hasher(data).digest()
            encodings = [
                hex_encode(digest),
                base32_encode(digest),
                base32_encode(digest).rstrip("="),
                base64_encode_std(digest),
                base64_encode_std(digest).rstrip("="),
            ]
            for enc in encodings:
                header = f"{algo}:{enc}"
                parsed = parse_warc_digest(header)
                eq(parsed, (kind, digest), f"parse {header}")
                eq(verify_warc_digest(header, data), ("Ok", True), f"verify {header}")
                eq(verify_warc_digest(header, data + b"x"), ("Ok", False), f"verify wrong {header}")
        # wrong lengths fail closed
        for bad_len in [0, 1, size - 1, size + 1, size * 2 + 1]:
            if bad_len < 0:
                continue
            header = f"{algo}:" + "A" * bad_len
            require(parse_warc_digest(header)[0] == "Err", f"wrong length accepted: {algo} {bad_len}")
    for header in [
        "",
        "md5",
        ":abc",
        "md5:",
        "md5: ",
        "md5:zzzz",
        "md5:AAAA",
        "md5:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
        "sha1:00",
        "sha256:00",
        "sha384:00",
        "sha512:00",
        "md5:AAAA======",
        "md5:AB======",
        "md5:AAAAAA==",
        "md5:AA==AA==",
        "md5:AAAA======",
    ]:
        require(parse_warc_digest(header)[0] == "Err", f"malformed digest accepted: {header!r}")
    eq(parse_warc_digest("MD5:" + hex_encode(b"\x00" * 16)), ("Md5", b"\x00" * 16), "case algo")
    eq(parse_warc_digest("  md5 : " + hex_encode(b"\x00" * 16) + "  "), ("Md5", b"\x00" * 16), "trim")
    eq(parse_warc_digest("blake2b:abc_123-+/="), ("Other", "blake2b", "abc_123-+/="), "other algo")
    eq(verify_warc_digest("blake2b:abc", b"x"), ("Err", "InvalidAlgorithm"), "other verify")
    require(parse_warc_digest("blake2b:abc def")[0] == "Err", "other invalid value token")
    require(parse_warc_digest("bad algo:abc")[0] == "Err", "invalid algo token")
    # 32-char hex md5 is accepted; a 32-char base32 value without padding is not
    # silently decoded as base32 unless it is also valid hex (documented ambiguity).
    hex32 = hex_encode(bytes(range(16)))
    eq(parse_warc_digest("md5:" + hex32), ("Md5", bytes(range(16))), "md5 hex32")
    base32_32 = base32_encode(bytes(range(20)))
    require(parse_warc_digest("md5:" + base32_32)[0] == "Err", "md5 32-char base32 accepted")


def main() -> None:
    h = Harness("digest encoding/parsing invariants")
    h.check("base32 roundtrip + exhaustive 1..3 char fail-closed", check_base32)
    h.check("base64 roundtrip + exhaustive 1..2 char fail-closed", check_base64)
    h.check("hex roundtrip + malformed fail-closed", check_hex)
    h.check("WARC digest algorithm/encoding matrix + verify", check_warc_digest)
    main_exit(h)


if __name__ == "__main__":
    main()
