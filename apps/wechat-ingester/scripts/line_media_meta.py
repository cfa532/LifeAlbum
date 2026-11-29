#!/usr/bin/env python3
# Emit per-message media metadata from Line.sqlite as JSON, so the Go extractor
# can attach media without parsing NSKeyedArchiver. One object per media
# message: {pk, zid, type, kind, name, size}. kind is image|video|audio|sticker|
# file|other; name and size are the original filename and byte size for files
# (size lets the Go side match a user-exported file to its message). No message
# text is emitted.
import sys, json, sqlite3, plistlib

KIND = {1: "image", 3: "audio", 7: "sticker", 14: "file"}

def unarchive(objs, uid):
    o = objs[uid.data] if isinstance(uid, plistlib.UID) else uid
    if isinstance(o, dict) and "NS.keys" in o:
        return {unarchive(objs, k): unarchive(objs, v) for k, v in zip(o["NS.keys"], o["NS.objects"])}
    if isinstance(o, dict) and "$class" in o:
        return {k: unarchive(objs, v) for k, v in o.items() if not k.startswith("$")}
    return o

def main():
    db = sys.argv[1]
    # Plain read-write open (the decrypted DB is a disposable copy): read-only
    # cannot open a WAL-journaled database, and the Line.sqlite the decrypt
    # writes keeps its -wal/-shm, so we let SQLite replay the WAL. A plain path
    # also sidesteps file: URI space-encoding.
    con = sqlite3.connect(db)
    out = []
    for pk, zid, ct, blob in con.execute(
        "select Z_PK, ZID, ZCONTENTTYPE, ZCONTENTMETADATA from ZMESSAGE where ZCONTENTTYPE in (1,3,7,14)"):
        rec = {"pk": pk, "zid": str(zid) if zid is not None else "", "type": ct, "kind": KIND.get(ct, "other"), "name": "", "size": 0}
        if ct == 14 and blob:
            try:
                d = plistlib.loads(blob)
                root = unarchive(d["$objects"], d["$top"]["root"]) if isinstance(d.get("$top"), dict) else {}
                if isinstance(root, dict):
                    rec["name"] = str(root.get("FILE_NAME", "") or "")
                    try:
                        rec["size"] = int(str(root.get("FILE_SIZE", "") or "0"))
                    except (TypeError, ValueError):
                        rec["size"] = 0
            except Exception:
                pass
        out.append(rec)
    json.dump(out, sys.stdout)

if __name__ == "__main__":
    main()
