#!/usr/bin/env python3
"""Reference extractor for WeChat 4.x decrypted databases.

This is the Python reference the Go `store` mirrors. It reads already-decrypted
plaintext SQLite databases (see DecryptToFile for the decryption step) and
emits per-conversation manifests.

WeChat 4.x schema (confirmed layout):
  message_0.db
    Name2Id(id, user_name)            -- sender id -> wxid
    Msg_<md5(talker)>(local_id, server_id, sort_seq, create_time, status,
        local_type, real_sender_id, message_content BLOB,
        WCDB_CT_message_content, compress_content, packed_info_data)
      message_content is ZSTD-compressed when WCDB_CT_message_content == 4.
      The table suffix md5(talker username) is the SAME hash used for the
      msg/attach/<hash>/ media folder, which links a conversation to its media.
  contact.db
    contact(username, alias, NickName, Remark, SmallHeadURL)
      display name priority: Remark > NickName > alias > username.

Media: image/video/file references live in the content XML and/or the
packed_info_data protobuf; files are under msg/<kind>/... keyed by md5(talker).
"""
import sqlite3, hashlib, os, json, re, sys

try:
    import zstandard
    _zd = zstandard.ZstdDecompressor()
except Exception:
    _zd = None

# WeChat message type (local_type) -> our kind
TYPE_TEXT, TYPE_IMAGE, TYPE_VOICE, TYPE_VIDEO, TYPE_APPFILE, TYPE_SYS = 1, 3, 34, 43, 49, 10000


def decompress(blob, flag):
    if blob is None:
        return ""
    if isinstance(blob, str):
        return blob
    if flag == 4:  # ZSTD
        if _zd is None:
            return ""  # decoder unavailable
        try:
            return _zd.decompress(blob).decode("utf-8", "replace")
        except Exception:
            # some rows store raw zstd frames without content size; stream it
            try:
                return _zd.stream_reader(__import__("io").BytesIO(blob)).read().decode("utf-8", "replace")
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
        for username, alias, nick, remark in c.execute(
            "SELECT username, alias, NickName, Remark FROM contact"
        ):
            disp = remark or nick or alias or username
            names[username] = {"display": disp, "is_room": str(username).endswith("@chatroom")}
    finally:
        c.close()
    return names


def md5hex(s):
    return hashlib.md5(s.encode()).hexdigest()


IMG_MD5 = re.compile(r'md5\s*=\s*"([0-9a-fA-F]{8,})"')


def extract(message_db, contact_db, msg_dir, out_dir):
    contacts = load_contacts(contact_db)
    # reverse map md5(username) -> username, to name the Msg_<md5> tables
    hash2user = {md5hex(u): u for u in contacts}

    m = sqlite3.connect(message_db)
    # sender id -> wxid
    id2user = {}
    try:
        for i, u in m.execute("SELECT id, user_name FROM Name2Id"):
            id2user[i] = u
    except sqlite3.OperationalError:
        pass

    tables = [r[0] for r in m.execute(
        "SELECT name FROM sqlite_master WHERE type='table' AND name LIKE 'Msg\\_%' ESCAPE '\\'")]
    os.makedirs(out_dir, exist_ok=True)
    summary = []

    for t in tables:
        suffix = t[4:]
        talker = hash2user.get(suffix, suffix)  # fall back to the hash if unknown
        info = contacts.get(talker, {"display": talker, "is_room": talker.endswith("@chatroom")})
        msgs = []
        for row in m.execute(
            f'SELECT local_id, sort_seq, create_time, status, local_type, '
            f'real_sender_id, message_content, WCDB_CT_message_content '
            f'FROM "{t}" ORDER BY sort_seq'
        ):
            local_id, seq, ctime, status, ltype, sid, content, flag = row
            if ltype == TYPE_SYS:
                continue
            text = decompress(content, flag)
            from_me = (sid == 0) or (status == 2)
            sender = "wxid_me" if from_me else id2user.get(sid, "")
            sender_disp = "me" if from_me else contacts.get(sender, {}).get("display", sender)

            media = None
            if ltype == TYPE_IMAGE:
                md5 = (IMG_MD5.search(text or "") or [None, None])[1]
                media = resolve_media(msg_dir, talker, "Img", md5, ctime)
                text = ""  # image carries no text body
            elif ltype == TYPE_VIDEO:
                media = resolve_media(msg_dir, talker, "Video", None, ctime)
            elif ltype == TYPE_APPFILE:
                media = {"kind": "file", "note": "path in packed_info_data (protobuf) — TODO"}

            msgs.append({
                "seq": seq, "time": ctime, "from_me": from_me,
                "sender": sender_disp, "type": ltype,
                "text": text, "media": media,
            })

        conv = {"talker": talker, "display_name": info["display"],
                "is_room": info["is_room"], "message_count": len(msgs), "messages": msgs}
        path = os.path.join(out_dir, md5hex(talker) + ".json")
        with open(path, "w") as f:
            json.dump(conv, f, ensure_ascii=False, indent=2)
        summary.append((info["display"], len(msgs), path))
    m.close()
    return summary


def resolve_media(msg_dir, talker, sub, md5, ctime):
    import datetime
    month = datetime.datetime.fromtimestamp(ctime).strftime("%Y-%m")
    base = os.path.join(msg_dir, "attach", md5hex(talker), month, sub)
    if md5:
        for name in (md5, md5 + ".dat"):
            p = os.path.join(base, name)
            if os.path.exists(p):
                return {"kind": sub.lower(), "path": p, "md5": md5}
    if os.path.isdir(base):
        files = [f for f in os.listdir(base) if not f.endswith("_t")]
        if len(files) == 1:
            return {"kind": sub.lower(), "path": os.path.join(base, files[0]), "md5": md5}
    return {"kind": sub.lower(), "md5": md5, "missing": True}


if __name__ == "__main__":
    message_db, contact_db, msg_dir, out_dir = sys.argv[1:5]
    summary = extract(message_db, contact_db, msg_dir, out_dir)
    for disp, n, path in summary:
        print(f"  {disp:20s} {n:4d} msgs -> {os.path.basename(path)}")
    print("conversations:", len(summary))
