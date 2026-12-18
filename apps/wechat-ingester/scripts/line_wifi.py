"""One encrypted Wi-Fi snapshot at a time. Finder's backups are never inputs."""
import fcntl
import http.client
import json
import os
from pathlib import Path
import plistlib
import re
import selectors
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit


ROOT = Path.home() / ".lifealbum-line" / "wifi"
SNAPSHOT = ROOT / "snapshot"
STATE = ROOT / "pending.json"
RESERVE = 10 * 1024**3


class Stopped(Exception):
    pass


def log(message):
    print(time.strftime("[%Y-%m-%d %H:%M:%S]"), message, flush=True)


def require(ok, reason):
    if not ok:
        raise Stopped(reason)


def private_dir(path):
    path.mkdir(mode=0o700, exist_ok=True)
    s = path.lstat()
    require(stat.S_ISDIR(s.st_mode) and s.st_uid == os.getuid() and not s.st_mode & 0o077,
            "Expected an owner-only directory, not a link or shared folder.")


def identity(path):
    s = path.lstat()
    require(stat.S_ISDIR(s.st_mode) and s.st_uid == os.getuid(), "Unexpected snapshot directory.")
    return [s.st_dev, s.st_ino]


def save(state):
    with tempfile.NamedTemporaryFile(dir=ROOT, delete=False) as f:
        f.write(json.dumps(state).encode())
        f.flush()
        os.fsync(f.fileno())
    os.replace(f.name, STATE)


def check_snapshot(state, device):
    require(state["device"] == device and identity(SNAPSHOT) == state["directory"],
            "The pending backup directory or phone changed.")
    require(all(p.name == device for p in SNAPSHOT.iterdir()), "Unexpected item in backup directory.")
    phone = SNAPSHOT / device
    if os.path.lexists(phone):
        stamp = identity(phone)
        if "phone" in state:
            require(stamp == state["phone"], "The pending phone folder was replaced.")
    return phone


def validate(phone, device):
    stamp = []
    for name in ("Info.plist", "Manifest.plist", "Status.plist", "Manifest.db"):
        s = (phone / name).lstat()
        require(stat.S_ISREG(s.st_mode) and s.st_size, "Missing or invalid iPhone backup metadata.")
        stamp.append([s.st_ino, s.st_size, s.st_mtime_ns])

    def read(name):
        with (phone / name).open("rb") as f:
            return plistlib.load(f)

    require(read("Info.plist")["Target Identifier"].lower() == device.lower(),
            "The backup belongs to another device.")
    require(read("Manifest.plist").get("IsEncrypted") is True, "iPhone backup is not encrypted.")
    require(read("Status.plist").get("SnapshotState") == "finished", "iPhone backup is incomplete.")
    return stamp


def capture(device):
    def query(*cmd):
        return subprocess.run(cmd, check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              timeout=30, text=True).stdout.strip().lower()

    devices = {line.split()[0] for line in query("idevice_id", "-n").splitlines() if line.strip()}
    if device.lower() not in devices:
        log("Waiting for the configured iPhone on Wi-Fi.")
        return False
    require(query("ideviceinfo", "-n", "-u", device, "-q", "com.apple.mobile.backup",
                  "-k", "WillEncrypt") == "true", "Unlock iPhone and check encrypted local backup in Finder.")
    require(shutil.disk_usage(ROOT).free > RESERVE, "Not enough free space for a phone backup.")
    log("Starting encrypted iPhone backup over Wi-Fi. Approve on the iPhone if prompted.")
    # Consume the tool's output privately. It may contain personal file names.
    # Never pipe a password to the tool or change the phone's encryption settings.
    cmd = ["idevicebackup2", "-n", "-u", device, "backup", str(SNAPSHOT)]
    with selectors.DefaultSelector() as poll, subprocess.Popen(
            cmd, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as p:
        try:
            poll.register(p.stdout, selectors.EVENT_READ)
            tail = b""
            last_check = 0
            while True:
                require(poll.select(timeout=900), "No iPhone backup progress for 15 minutes.")
                data = p.stdout.read1(65536)
                if not data:
                    break
                tail = (tail + data)[-4096:]
                if time.monotonic() - last_check > 2:
                    last_check = time.monotonic()
                    require(shutil.disk_usage(ROOT).free > RESERVE, "Paused to preserve Mac free space.")
            require(p.wait() == 0 and b"Backup Successful." in tail,
                    "Wi-Fi backup did not finish. Check iPhone access, power and free space.")
        finally:
            if p.poll() is None:
                p.terminate()
                try:
                    p.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    p.kill()
    return True


def receiver(endpoint, token_file):
    target = urlsplit(endpoint)
    require(target.scheme == "http" and target.hostname in ("127.0.0.1", "localhost", "::1")
            and target.path == "/chat-ingest" and target.port, "Expected the local SSH backup tunnel.")
    token = Path(token_file).read_text().strip()
    require(token, "Missing receiver token.")

    def request(path, body=None):
        conn = http.client.HTTPConnection(target.hostname, target.port, timeout=600 if body else 60)
        try:
            conn.request("POST" if body else "GET", path, body=body,
                         headers={"Authorization": "Bearer " + token, "Content-Type": "application/json"})
            response = conn.getresponse()
            require(response.status == 200, "Receiver returned HTTP %d." % response.status)
            reply = json.loads(response.read(64 << 20))
            require(reply.get("ok") is True, "Receiver did not acknowledge the request.")
            return reply
        finally:
            conn.close()

    return request


def upload(script, phone, request):
    # Scratch is disposable, including plaintext SQLite. The original encrypted
    # phone backup stays outside it until the matching node reply is verified.
    with tempfile.TemporaryDirectory(prefix="extract-", dir=ROOT) as work:
        run = subprocess.run(["/bin/bash", script, "--snapshot", str(phone), work],
                             stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        lines = run.stdout.splitlines()
        for line in lines:
            if line.startswith(("LINE chat archive:", "receiver needs ", "stored in backup area:",
                                "attachment packs stored on node:", "syncing chat history:")):
                log(line)
        require(run.returncode == 0 and lines and lines[-1] == "pushed LINE chat archive to the node.",
                "LINE extraction or upload was not confirmed. Keeping this iPhone backup for retry.")
        raw = (Path(work) / "archive/manifest.json").read_bytes()
        manifest = json.loads(raw)
        count = int((Path(work) / "message-count").read_text())
        files = manifest["files"]
        require(manifest["app"] == "LINE" and not manifest.get("partial") and
                manifest["messages"] == count > 0 and manifest["conversations"] > 0 and
                any(item["path"] == "index.json.enc" for item in files),
                "LINE archive does not cover the extracted messages.")
        stored = re.findall(r"^stored in backup area: (\d+) files uploaded, (\d+) unchanged$",
                            run.stdout, re.MULTILINE)
        require(stored and sum(map(int, stored[-1])) == len(files), "Incomplete final upload acknowledgement.")
        # A disabled switch also exits zero. Reconcile this exact snapshot with
        # the receiver's live catalog and committed tags before permitting deletion.
        plan = request("/chat-plan", raw)
        require(plan.get("version") == 1 and "needed" in plan and plan["needed"] in (None, []),
                "The node still needs archive files or could not confirm the full snapshot.")
        log("Node confirmed all %d LINE files covering %d messages." % (len(files), count))


def run(script, configured, endpoint, token_file):
    device = Path(configured).name
    require(re.fullmatch(r"(?:[0-9a-fA-F]{8}-[0-9a-fA-F]{16}|[0-9a-fA-F]{40})", device),
            "Invalid configured iPhone identifier.")
    private_dir(ROOT.parent)
    private_dir(ROOT)
    with (ROOT / "run.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            log("Another LINE backup is running.")
            return
        request = receiver(endpoint, token_file)
        if request("/line-control").get("backup") is not True:
            log("Back up LINE is off.")
            return
        if STATE.exists():
            state = json.loads(STATE.read_bytes())
        else:
            # The wrapper must have created this directory. Never adopt or
            # delete an existing Finder backup or an untracked device tree.
            private_dir(SNAPSHOT)
            require(not any(SNAPSHOT.iterdir()), "Untracked backup present. Leaving it untouched.")
            state = {"device": device, "directory": identity(SNAPSHOT), "phase": "capturing"}
            save(state)
        phone = check_snapshot(state, device)
        if state["phase"] == "capturing":
            if not capture(device):
                return
            phone = check_snapshot(state, device)
            state.update(phase="ready", phone=identity(phone), stamp=validate(phone, device))
            save(state)
        if state["phase"] == "ready":
            require(validate(phone, device) == state["stamp"], "Pending iPhone backup changed.")
            log("Uploading LINE changes from the completed encrypted iPhone backup.")
            upload(script, phone, request)
            check_snapshot(state, device)
            require(validate(phone, device) == state["stamp"], "Backup changed during upload.")
            state["phase"] = "confirmed"
            save(state)
        # A crash during removal resumes only this already-confirmed cleanup.
        require(state["phase"] == "confirmed" and "phone" in state, "Invalid pending backup state.")
        phone = check_snapshot(state, device)
        if phone.exists():
            require(shutil.rmtree.avoids_symlink_attacks, "Safe directory removal unavailable.")
            shutil.rmtree(phone)
        STATE.unlink()
        log("Removed this job's confirmed local iPhone backup.")


if __name__ == "__main__":
    os.umask(0o077)
    try:
        run(*sys.argv[1:])
    except Stopped as exc:
        log(str(exc))
        sys.exit(1)
    except Exception as exc:
        # Avoid putting identifiers, private paths or receiver responses in logs.
        log("LINE backup stopped (%s). Pending work will retry." % type(exc).__name__)
        sys.exit(1)
