#!/usr/bin/env python3
"""Read the values csw copies from Claude Code out of a Claude Code binary.

    python3 -I tools/upstream-values.py /path/to/claude CLIENT_ID

CLIENT_ID is csw's current client id (see below). Prints KEY=VALUE lines (USAGE_URL,
TOKEN_URL, CLIENT_ID, BETA) and exits 0, or prints what it couldn't find and exits 1.
The binary is memory-mapped and only searched, never executed. CI tooling only (csw
itself stays POSIX sh).

Two layouts are understood:

1. Plain JavaScript (older builds): the OAuth settings are one object, e.g.
     {BASE_API_URL:"https://api.anthropic.com", ..., TOKEN_URL:"...", CLIENT_ID:"...", ...}
   There can be other such objects (other environments): the production one is the
   object whose BASE_API_URL is https://api.anthropic.com.
2. Bytecode (builds from late 2026; 2.1.340 already): the strings sit in a string table, packed end to end with no
   quotes and no key names. Values with a distinctive shape are still found by it
   (https://HOST/v1/oauth/token, oauth-YYYY-MM-DD, /api/oauth/*usage*). A client id is
   only a UUID among others (placeholders, other clients' ids), so it is never picked:
   csw's own id must still be in the binary, and if it is gone the UUIDs next to the
   OAuth URLs are listed for a human. The live token-endpoint probe in
   tests/upstream.sh checks separately that the id is still accepted.

Exactly one distinct answer is required for each value; anything ambiguous is
reported, never guessed.
"""
import mmap
import re
import sys

PROD_API = b"https://api.anthropic.com"
UUID = rb"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"


def object_values(m):
    """Layout 1: TOKEN_URL and CLIENT_ID of the production settings object, or None."""
    blocks = []
    # Each settings object starts at its BASE_API_URL key. Read key:"value" pairs from
    # there until a key repeats (the next object has begun).
    for hit in re.finditer(rb'BASE_API_URL:"([^"]{1,200})"', m):
        if hit.group(1) != PROD_API:
            continue
        pairs, seen = {}, set()
        for k, v in re.findall(rb'([A-Z_]{3,40}):"([^"]{1,300})"', m[hit.start():hit.start() + 3000]):
            if k in seen:
                break
            seen.add(k)
            pairs[k] = v
        if b"TOKEN_URL" in pairs and b"CLIENT_ID" in pairs:
            blocks.append((pairs[b"TOKEN_URL"], pairs[b"CLIENT_ID"]))
    distinct = set(blocks)
    return distinct.pop() if len(distinct) == 1 else None


def main(path: str, client_id: str) -> int:
    found, problems = {}, []
    with open(path, "rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as m:
        obj = object_values(m)
        if obj:
            found["TOKEN_URL"], found["CLIENT_ID"] = obj[0].decode(), obj[1].decode()
        else:
            # Layout 2. The host is bounded by "https://" and the path, so a neighbouring
            # string in the table can't run into it.
            tokens = sorted({t.decode() for t in re.findall(rb"https://[a-z0-9.-]+\.[a-z]{2,}/v1/oauth/token", m)})
            if len(tokens) == 1:
                found["TOKEN_URL"] = tokens[0]
            else:
                problems.append(f"expected exactly one https://HOST/v1/oauth/token, found {tokens}")
            if re.fullmatch(UUID.decode(), client_id) and m.find(client_id.encode()) != -1:
                found["CLIENT_ID"] = client_id
            else:
                near = set()
                for a in re.finditer(rb"/oauth/authorize", m):
                    near.update(u.decode() for u in re.findall(UUID, m[max(0, a.start() - 600):a.start() + 600])
                                if not u.startswith(b"00000000-"))
                problems.append(f"csw's client id {client_id} is no longer in Claude Code; "
                                f"UUIDs next to its OAuth URLs: {sorted(near)}")
        # both layouts: in quotes (1) or packed (2); no digit may follow the date
        betas = sorted({b.decode() for b in re.findall(rb"oauth-\d{4}-\d{2}-\d{2}(?!\d)", m)})
        paths = {p.decode() for p in re.findall(rb"/api/oauth/[A-Za-z0-9_]*usage[A-Za-z0-9_]*", m)}
        # packed strings can run into each other ("/api/oauth/usage" + "cli_menu"): a candidate that only extends
        # another one is such a run-on. A rename still shows (the old path is gone); a different path stays ambiguous.
        paths = sorted(p for p in paths if not any(p != q and p.startswith(q) for q in paths))
    if len(betas) == 1:
        found["BETA"] = betas[0]
    else:
        problems.append(f"expected exactly one oauth-YYYY-MM-DD beta header, found {betas}")
    if len(paths) == 1:
        found["USAGE_URL"] = PROD_API.decode() + paths[0]
    else:
        problems.append(f"expected exactly one /api/oauth/*usage* path, found {paths}")
    if problems:
        for p in problems:
            print(f"error: {p}", file=sys.stderr)
        return 1
    for k in ("USAGE_URL", "TOKEN_URL", "CLIENT_ID", "BETA"):
        print(f"{k}={found[k]}")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1], sys.argv[2]))
