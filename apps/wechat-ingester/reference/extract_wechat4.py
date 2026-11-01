#!/usr/bin/env python3
"""Reference extractor for WeChat 4.x decrypted databases.

The Python reference the Go `store` mirrors. Reads already-decrypted plaintext
SQLite databases (see DecryptToFile for the decryption step) and emits
per-conversation manifests.

Schema CONFIRMED against a live WeChat 4.1.x account (218 conversations,
209k messages):

  message_N.db  (messages span message_0.db, message_1.db, …; union by table)
    Name2Id(user_name, …)              -- sender resolved by ROWID:
                                          real_sender_id == Name2Id.rowid
    Msg_<md5(talker)>(local_id, server_id, local_type, sort_seq,
        real_sender_id, create_time, status, upload_status, download_status,
        server_seq, origin_source, source, message_content,
        compress_content, packed_info_data, WCDB_CT_message_content,
        WCDB_CT_source)
      message_content is ZSTD-compressed when WCDB_CT_message_content == 4.
      real_sender_id == 0, or a rowid resolving to the owner wxid, means self.
      The table suffix md5(talker username) is the SAME hash as the
      msg/attach/<hash>/ media folder.
  contact.db
    contact(username, alias, nick_name, remark, …)   -- snake_case
      display priority: remark > nick_name > alias > username.

Media: image/video refs are in the content XML (md5) and/or packed_info_data
(protobuf); files live under msg/<kind>/… keyed by md5(talker).
"""
import sqlite3, hashlib, os, json, re, sys, datetime

try:
    import zstandard
    _zd = zstandard.ZstdDecompressor()
except Exception:
    _zd = None

TYPE = {1: "text", 3: "image", 34: "voice", 43: "video", 49: "appmsg",
        47: "sticker", 10000: "system"}
MEDIA_TYPES = {3, 34, 43, 49, 47}


def unzstd(blob, flag):
    if blob is None:
        return ""
    if isinstance(blob, str):
        return blob
    if flag == 4 and _zd is not None:
        try:
            return _zd.decompress(blob).decode("utf-8", "replace")
        except Exception:
            import io
            try:
                return _zd.stream_reader(io.BytesIO(blob)).read().decode("utf-8", "replace")
            except Exception:
                return ""
    try:
        return bytes(blob).decode("utf-8", "replace")
    except Exception:
        return ""


def load_contacts(contact_db):
    names = {}
    c = sqlite3.connect(contact_db)
    try:
        for uname, alias, nick, remark in c.execute(
            "SELECT username, alias, nick_name, remark FROM contact"
        ):
            if not uname:
                continue
            names[uname] = {
                "display": remark or nick or alias or uname,
                "is_room": str(uname).endswith("@chatroom"),
            }
    finally:
        c.close()
    return names


def md5hex(s):
    return hashlib.md5(s.encode()).hexdigest()


def extract(message_dbs, contact_db, owner_wxid, out_dir, msg_dir=None):
    """Extract conversations across one or more message DBs.

    Returns a list of (display, is_room, count, talker) summaries, and writes a
    per-conversation manifest JSON into out_dir.
    """
    contacts = load_contacts(contact_db)
    hash2user = {md5hex(u): u for u in contacts}
    os.makedirs(out_dir, exist_ok=True)

    # suffix -> list of (row, name2id-map) gathered across every message DB
    by_conv = {}
    for mdb in message_dbs:
        m = sqlite3.connect(mdb)
        n2 = {}
        try:
            for rowid, un in m.execute("SELECT rowid, user_name FROM Name2Id"):
                n2[rowid] = un
        except sqlite3.OperationalError:
            pass
        tables = [r[0] for r in m.execute(
            "SELECT name FROM sqlite_master WHERE type='table' "
            "AND name LIKE 'Msg\\_%' ESCAPE '\\'")]
        for t in tables:
            suffix = t[4:]
            for row in m.execute(
                f'SELECT local_id, sort_seq, create_time, status, local_type, '
                f'real_sender_id, message_content, WCDB_CT_message_content '
                f'FROM "{t}"'
            ):
                by_conv.setdefault(suffix, []).append((row, n2))
        m.close()

    summary = []
    for suffix, rows in by_conv.items():
        talker = hash2user.get(suffix, suffix)
        info = contacts.get(talker, {"display": talker,
                                      "is_room": talker.endswith("@chatroom")})
        msgs = []
        for row, n2 in rows:
            lid, seq, ctime, status, ltype, sid, content, flag = row
            if ltype == 10000:
                continue
            from_me = (sid == 0) or (n2.get(sid) == owner_wxid)
            text = "" if ltype in MEDIA_TYPES else unzstd(content, flag)
            sender = owner_wxid if from_me else n2.get(sid, talker)
            msgs.append({
                "seq": seq, "time": ctime, "from_me": from_me,
                "sender": contacts.get(sender, {}).get("display", sender),
                "type": TYPE.get(ltype, ltype), "text": text,
            })
        msgs.sort(key=lambda x: x["seq"])
        conv = {"talker": talker, "display_name": info["display"],
                "is_room": info["is_room"], "message_count": len(msgs),
                "messages": msgs}
        with open(os.path.join(out_dir, md5hex(talker) + ".json"), "w") as f:
            json.dump(conv, f, ensure_ascii=False, indent=2)
        summary.append((info["display"], info["is_room"], len(msgs), talker))
    summary.sort(key=lambda x: -x[2])
    return summary


if __name__ == "__main__":
    # usage: extract_wechat4.py OWNER_WXID CONTACT_DB OUT_DIR MESSAGE_DB [MESSAGE_DB ...]
    owner, contact_db, out_dir = sys.argv[1:4]
    message_dbs = sys.argv[4:]
    summary = extract(message_dbs, contact_db, owner, out_dir)
    total = sum(s[2] for s in summary)
    print(f"conversations: {len(summary)}   total messages: {total}")
    for disp, room, n, _ in summary[:15]:
        print(f"  {'[room]' if room else '      '} {disp[:30]:30s} {n:7d}")
