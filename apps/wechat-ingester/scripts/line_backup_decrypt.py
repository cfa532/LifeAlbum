#!/usr/bin/env python3
# Decrypt LINE's files out of an ENCRYPTED iOS (Finder) backup, read-only.
# Pulls only the com.linecorp.line domain files, writes them to an output dir.
# The backup password is read from a file (never printed, never in argv).
#
# Usage:
#   python3 -I line_backup_decrypt.py <backup_dir> <password_file> <out_dir>
#
# Implements the standard iOS encrypted-backup scheme:
#   Manifest.plist -> BackupKeyBag (class keys) + ManifestKey
#   password -> (double PBKDF2) KEK -> RFC3394 unwrap class keys
#   ManifestKey -> decrypt Manifest.db (AES-CBC) -> file list
#   per file: NSKeyedArchiver blob -> EncryptionKey -> AES-CBC decrypt
import os, sys, struct, sqlite3, plistlib, tempfile, hashlib
from Crypto.Cipher import AES

def pbkdf2(pw, salt, iters, dklen, prf):
    return hashlib.pbkdf2_hmac(prf, pw, salt, iters, dklen)

# RFC 3394 AES key unwrap
def aes_unwrap(kek, wrapped):
    n = len(wrapped) // 8 - 1
    R = [b'\0'*8] + [wrapped[8*(i+1):8*(i+2)] for i in range(n)]
    A = int.from_bytes(wrapped[:8], 'big')
    c = AES.new(kek, AES.MODE_ECB)
    for j in range(5, -1, -1):
        for i in range(n, 0, -1):
            todec = ((A ^ (n*j+i)).to_bytes(8,'big')) + R[i]
            B = c.decrypt(todec)
            A = int.from_bytes(B[:8],'big')
            R[i] = B[8:]
    if A != 0xa6a6a6a6a6a6a6a6:
        raise ValueError('key unwrap failed (wrong password?)')
    return b''.join(R[1:])

CLASSKEY_TAGS = {b'CLAS',b'WRAP',b'WPKY',b'KTYP',b'PBKY'}

def parse_keybag(blob):
    i, out, cur = 0, {'classes':{}}, None
    while i+8 <= len(blob):
        tag = blob[i:i+4]; ln = struct.unpack('>I', blob[i+4:i+8])[0]
        val = blob[i+8:i+8+ln]; i += 8+ln
        if tag == b'UUID' and cur is None:
            cur = None  # backup keybag UUID
        if tag in (b'DATA',): continue
        if tag == b'TYPE': out['type']=struct.unpack('>I',val)[0]
        elif tag == b'UUID': pass
        elif tag == b'WRAP' and cur is None: out['wrap']=struct.unpack('>I',val)[0]
        elif tag == b'SALT': out['salt']=val
        elif tag == b'ITER': out['iter']=struct.unpack('>I',val)[0]
        elif tag == b'DPSL': out['dpsl']=val
        elif tag == b'DPIC': out['dpic']=struct.unpack('>I',val)[0]
        elif tag == b'CLAS':
            cur = struct.unpack('>I',val)[0]
            out['classes'].setdefault(cur, {})
        elif tag in (b'WPKY',) and cur is not None:
            out['classes'][cur]['wpky']=val
        elif tag == b'WRAP' and cur is not None:
            out['classes'][cur]['wrap']=struct.unpack('>I',val)[0]
    return out

def derive_classkeys(kb, password):
    if 'dpsl' in kb and 'dpic' in kb:
        first = pbkdf2(password, kb['dpsl'], kb['dpic'], 32, 'sha256')
    else:
        first = password
    kek = pbkdf2(first, kb['salt'], kb['iter'], 32, 'sha1')
    keys = {}
    for cls, d in kb['classes'].items():
        w = d.get('wpky')
        if w and d.get('wrap',0) & 2:
            try: keys[cls] = aes_unwrap(kek, w)
            except Exception: pass
    return keys

def decrypt_cbc(key, data):
    return AES.new(key, AES.MODE_CBC, b'\0'*16).decrypt(data)

def manifest_key_unwrap(classkeys, manifestkey):
    cls = struct.unpack('<I', manifestkey[:4])[0]
    return aes_unwrap(classkeys[cls], manifestkey[4:])

def file_enckey(classkeys, file_bplist):
    p = plistlib.loads(file_bplist)
    objs = p['$objects']
    top = objs[p['$top']['root'].data]
    prot = top['ProtectionClass']
    ek = objs[top['EncryptionKey'].data]['NS.data']
    size = top['Size']
    cls = struct.unpack('<I', ek[:4])[0]
    return aes_unwrap(classkeys[cls], ek[4:]), size

def main():
    backup, pwfile, out = sys.argv[1], sys.argv[2], sys.argv[3]
    with open(pwfile,'rb') as f: password = f.read().rstrip(b'\r\n')
    mani = plistlib.load(open(os.path.join(backup,'Manifest.plist'),'rb'))
    if not mani.get('IsEncrypted'):
        print('Backup is NOT encrypted; Manifest.db is plain. Aborting (use plain path).'); return
    kb = parse_keybag(mani['BackupKeyBag'])
    classkeys = derive_classkeys(kb, password)
    mkey = manifest_key_unwrap(classkeys, mani['ManifestKey'])
    enc = open(os.path.join(backup,'Manifest.db'),'rb').read()
    dec = decrypt_cbc(mkey, enc)
    tmpdb = os.path.join(tempfile.mkdtemp(), 'Manifest.db')
    open(tmpdb,'wb').write(dec)
    con = sqlite3.connect(tmpdb); con.row_factory = sqlite3.Row
    rows = con.execute(
      "select fileID, domain, relativePath, file from Files "
      "where domain like '%linecorp.line%' and flags=1 order by relativePath").fetchall()
    print('LINE files in backup:', len(rows))
    os.makedirs(out, exist_ok=True)
    thumbs = os.path.join(out, 'thumbs')
    os.makedirs(thumbs, exist_ok=True)
    manifest = []
    nthumb = 0
    for r in rows:
        rel = r['relativePath'] or ''
        manifest.append(rel)
        is_db = rel.endswith('.sqlite') or rel.endswith('.sqlite-wal') or rel.endswith('.sqlite-shm')
        # Message thumbnails are keyed by message id: .../Message Thumbnails/<chat>/<ZID>.thumb
        is_thumb = ('Message Thumbnails/' in rel) and rel.endswith('.thumb')
        if not (is_db or is_thumb):
            continue
        key, size = file_enckey(classkeys, r['file'])
        enc = open(os.path.join(backup, r['fileID'][:2], r['fileID']),'rb').read()
        data = decrypt_cbc(key, enc)[:size]
        if is_thumb:
            # Flatten to thumbs/<ZID>.thumb so the extractor finds it by id.
            open(os.path.join(thumbs, os.path.basename(rel)),'wb').write(data)
            nthumb += 1
            continue
        dst = os.path.join(out, rel.replace('/','__'))
        open(dst,'wb').write(data)
        print('  wrote', os.path.basename(dst), size, 'bytes')
    open(os.path.join(out,'_line_filelist.txt'),'w').write('\n'.join(manifest))
    print('Full LINE file list ->', os.path.join(out,'_line_filelist.txt'))
    print('Decrypted .sqlite files ->', out)
    print('Message thumbnails ->', thumbs, f'({nthumb} files)')

if __name__ == '__main__':
    main()
