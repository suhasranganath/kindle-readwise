#!/usr/bin/env python3
"""Puts the two KOReader plugins of this repo on a jailbroken Kindle. Needs only Python 3.

  python3 scripts/install.py check                       # are the files here complete?
  python3 scripts/install.py install --usb               # Kindle connected by cable, KOReader closed
  python3 scripts/install.py find                        # or over Wi-Fi: list Kindles with KOReader's SSH server on
  python3 scripts/install.py install --ip 192.168.1.50
  python3 scripts/install.py token --usb                 # asks for the Readwise token without showing it
  python3 scripts/install.py token --ip 192.168.1.50
  python3 scripts/install.py status --usb                # what is installed
  python3 scripts/install.py uninstall --usb             # removes the plugins; books and highlights stay

--usb finds the Kindle by itself; give the folder if it can't: --usb /Volumes/Kindle
Every command prints one line of JSON. Restart KOReader afterwards."""
import argparse, concurrent.futures, getpass, glob, hashlib, io, json, os, shutil, socket, stat, string, subprocess, sys, tarfile, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, "plugins")
PLUGINS = ["home.koplugin", "readwisesync.koplugin"]
KO = "/mnt/us/koreader"
TOKEN = "settings/readwise_token.txt"


def done(**info):
    print(json.dumps({"ok": True, **info}))


def stop(problem, fix=None, **info):
    sys.exit(json.dumps({"ok": False, "problem": problem, "fix": fix, **info}))


def files():
    """Path inside plugins/ -> bytes"""
    found = {}
    for plugin in PLUGINS:
        for base, _, names in os.walk(os.path.join(SRC, plugin)):
            for name in names:
                if not name.startswith("."):
                    path = os.path.join(base, name)
                    with open(path, "rb") as f:
                        found[os.path.relpath(path, SRC).replace(os.sep, "/")] = f.read()
    for plugin in PLUGINS:
        for name in ("main.lua", "_meta.lua"):
            if f"{plugin}/{name}" not in found:
                stop(f"{plugin}/{name} is missing here", "Download the repo again")
    return found


def md5(data):
    return hashlib.md5(data).hexdigest()


# Over the cable ---------------------------------------------------------------

def usb_root(given):
    if given:
        places = [given]
    elif os.name == "nt":
        places = [f"{letter}:\\" for letter in string.ascii_uppercase[2:]]
    else:
        places = glob.glob("/Volumes/*") + glob.glob("/media/*/*") + glob.glob("/run/media/*/*")
    for place in places:
        if os.path.isdir(os.path.join(place, "koreader", "plugins")):
            return os.path.join(place, "koreader")
    stop("No Kindle with KOReader found over USB",
         "Close KOReader on the Kindle (menu > Exit), plug in the cable, and check that the Kindle shows up as a drive. "
         "If it has no koreader folder, install KOReader first.")


def usb_install(ko, found):
    for plugin in PLUGINS:
        new = os.path.join(ko, "plugins", plugin + ".new")
        shutil.rmtree(new, ignore_errors=True)
        for path, data in found.items():
            if path.startswith(plugin + "/"):
                target = os.path.join(new, *path.split("/")[1:])
                os.makedirs(os.path.dirname(target), exist_ok=True)
                with open(target, "wb") as f:
                    f.write(data)
        live = os.path.join(ko, "plugins", plugin)
        if os.path.isdir(live):
            shutil.rmtree(live)
        os.rename(new, live)


def usb_hashes(ko, found):
    result = {}
    for path in found:
        target = os.path.join(ko, "plugins", *path.split("/"))
        if os.path.isfile(target):
            with open(target, "rb") as f:
                result[path] = md5(f.read())
    return result


# Over Wi-Fi --------------------------------------------------------------------

def local_ip():
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 80))  # sends nothing; only tells which network card is used
        return s.getsockname()[0]
    finally:
        s.close()


def find():
    base = ".".join(local_ip().split(".")[:3])

    def probe(i):
        try:
            with socket.create_connection((f"{base}.{i}", 2222), timeout=0.6):
                return f"{base}.{i}"
        except OSError:
            return None

    with concurrent.futures.ThreadPoolExecutor(64) as pool:
        done(kindles=[ip for ip in pool.map(probe, range(1, 255)) if ip])


def ssh_key():
    folder = os.path.expanduser("~/.ssh")
    for name in ("kindle_readwise", "kindle_trmnl"):  # the second from kindle-trmnl, if that was set up before
        if os.path.exists(os.path.join(folder, name + ".pub")):
            return os.path.join(folder, name)
    os.makedirs(folder, mode=0o700, exist_ok=True)
    key = os.path.join(folder, "kindle_readwise")
    subprocess.run(["ssh-keygen", "-t", "ed25519", "-N", "", "-f", key, "-C", "kindle-readwise"], check=True, capture_output=True)
    return key


def ssh(ip, command, key=None, data=None, timeout=90):
    # KOReader makes a new host key on each install, so there is nothing lasting to check it against
    options = ["-p", "2222", "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=" + os.devnull,
               "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=8"]
    env, helper = dict(os.environ), None
    if key:
        options += ["-i", key, "-o", "BatchMode=yes", "-o", "PreferredAuthentications=publickey"]
    else:  # the first time: KOReader's "Login without password" takes an empty one
        with tempfile.NamedTemporaryFile("w", suffix=".sh", delete=False) as f:
            f.write("#!/bin/sh\necho ''\n")
            helper = f.name
        os.chmod(helper, stat.S_IRWXU)
        env.update({"SSH_ASKPASS": helper, "SSH_ASKPASS_REQUIRE": "force", "DISPLAY": ":0"})
        options += ["-o", "PreferredAuthentications=password,keyboard-interactive", "-o", "NumberOfPasswordPrompts=1"]
    try:
        r = subprocess.run(["ssh", *options, f"root@{ip}", command], input=data, capture_output=True, env=env, timeout=timeout)
        return r.returncode, r.stdout.decode(errors="replace"), r.stderr.decode(errors="replace")
    except subprocess.TimeoutExpired:
        return 255, "", "timed out"
    finally:
        if helper:
            os.remove(helper)


def connect(ip):
    key = ssh_key()
    if ssh(ip, "true", key=key)[0] == 0:
        return key
    with open(key + ".pub", "rb") as f:
        public = f.read()
    code, _, error = ssh(ip, f"mkdir -p {KO}/settings/SSH && cat >> {KO}/settings/SSH/authorized_keys", data=public)
    if code != 0 or ssh(ip, "true", key=key)[0] != 0:
        stop("The Kindle did not let this computer in",
             "Wake the Kindle and keep KOReader open. In KOReader: gear tab > Network > SSH server: tick 'Login without password', "
             "start the server, and use the address it shows.", detail=error.strip()[:200])
    return key


def ssh_install(ip, key, found):
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w") as tar:
        for path, data in found.items():
            info = tarfile.TarInfo(path)
            info.size, info.mode = len(data), 0o644
            tar.addfile(info, io.BytesIO(data))
    lua = " ".join(f"plugins_new/{p}" for p in found if p.endswith(".lua"))
    swap = " && ".join(f"rm -rf plugins/{p} && mv plugins_new/{p} plugins/{p}" for p in PLUGINS)
    # Nothing is replaced unless every file arrived and KOReader's own Lua can read it
    command = (f"cd {KO} && rm -rf plugins_new && mkdir plugins_new && tar -xf - -C plugins_new && "
               f"for f in {lua}; do ./luajit -e \"assert(loadfile('$f'))\" || exit 1; done && {swap}; "
               f"code=$?; rm -rf plugins_new; exit $code")
    code, _, error = ssh(ip, command, key=key, data=buffer.getvalue())
    if code != 0:
        stop("The plugins could not be installed", "Is KOReader in /mnt/us/koreader?", detail=error.strip()[:300])


def ssh_hashes(ip, key, found):
    names = " ".join(f"'{p}'" for p in found)
    _, out, _ = ssh(ip, f"cd {KO}/plugins && md5sum {names} 2>/dev/null", key=key)
    return {line.split(None, 1)[1].strip(): line.split()[0] for line in out.splitlines() if len(line.split()) >= 2}


# Commands ----------------------------------------------------------------------

def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("command", choices=["check", "find", "install", "token", "status", "uninstall"])
    where = p.add_mutually_exclusive_group()
    where.add_argument("--usb", nargs="?", const="", metavar="FOLDER")
    where.add_argument("--ip")
    a = p.parse_args()
    found = files()
    if a.command == "check":
        return done(files=len(found))
    if a.command == "find":
        return find()
    if a.usb is None and not a.ip:
        p.error("say how to reach the Kindle: --usb or --ip ADDRESS")
    ko = usb_root(a.usb) if a.usb is not None else None
    key = connect(a.ip) if a.ip else None

    def hashes():
        return usb_hashes(ko, found) if ko else ssh_hashes(a.ip, key, found)

    if a.command == "install":
        usb_install(ko, found) if ko else ssh_install(a.ip, key, found)
        now = hashes()
        wrong = [path for path, data in found.items() if now.get(path) != md5(data)]
        if wrong:
            stop("Some files did not arrive whole", "Run install again", files=wrong)
        done(installed=PLUGINS, next="Eject the Kindle if it is on a cable, then restart KOReader")
    elif a.command == "token":
        # Asked for here, so that it is never in a command, a chat or a file on this computer
        if not sys.stdin.isatty():
            stop("The token has to be typed by its owner", "Run this command yourself in a terminal window")
        token = getpass.getpass("Readwise token (from https://readwise.io/access_token, it stays hidden): ").strip()
        if not token or not token.isalnum():
            stop("That does not look like a Readwise token", "Copy it again from https://readwise.io/access_token")
        if ko:
            with open(os.path.join(ko, *TOKEN.split("/")), "w") as f:
                f.write(token + "\n")
        elif ssh(a.ip, f"cat > {KO}/{TOKEN}", key=key, data=(token + "\n").encode())[0] != 0:
            stop("The token could not be saved on the Kindle")
        done(saved="on the Kindle")
    elif a.command == "status":
        now = hashes()
        state = {}
        for plugin in PLUGINS:
            mine = {path: md5(data) for path, data in found.items() if path.startswith(plugin + "/")}
            there = {path: now[path] for path in mine if path in now}
            state[plugin] = "not installed" if not there else "up to date" if there == mine else "different version"
        if ko:
            has_token = os.path.isfile(os.path.join(ko, *TOKEN.split("/")))
        else:
            has_token = ssh(a.ip, f"test -s {KO}/{TOKEN}", key=key)[0] == 0
        done(plugins=state, token_file=has_token)
    elif a.command == "uninstall":
        for plugin in PLUGINS:
            if ko:
                shutil.rmtree(os.path.join(ko, "plugins", plugin), ignore_errors=True)
            else:
                ssh(a.ip, f"rm -rf {KO}/plugins/{plugin}", key=key)
        if ko:
            if os.path.exists(os.path.join(ko, *TOKEN.split("/"))):
                os.remove(os.path.join(ko, *TOKEN.split("/")))
        else:
            ssh(a.ip, f"rm -f {KO}/{TOKEN}", key=key)
        done(removed=PLUGINS, next="Restart KOReader. Books, highlights and reading positions are still there")


if __name__ == "__main__":
    main()
