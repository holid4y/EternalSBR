#!/usr/bin/env python3
"""Writes the server's current state to the FastDL folder and to R2, for the site.

It is a script, not JSON, because the site loads it from another domain: a <script> tag
doesn't need CORS on the bucket. Runs every minute from eternal-status.timer.
"""
import json
import os
import socket
import struct
import subprocess
import time

FASTDL = "/srv/tf2/fastdl"
PUBLIC = "/run/eternal-status"            # nginx serves the site's copy from here
ADDRESS_FILE = "/srv/tf2/public-address"   # what players type after connect, one line
QUERY = b"\xff\xff\xff\xffTSource Engine Query\x00"


def query(host="127.0.0.1", port=27015):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    s.settimeout(2)
    s.bind(("127.0.0.2", 0))   # srcds doesn't answer queries coming from 127.0.0.1
    s.sendto(QUERY, (host, port))
    data, _ = s.recvfrom(1400)
    if data[4:5] == b"A":   # challenge
        s.sendto(QUERY + data[5:9], (host, port))
        data, _ = s.recvfrom(1400)
    pos = 6

    def string():
        nonlocal pos
        end = data.index(b"\0", pos)
        text = data[pos:end].decode("utf-8", "replace")
        pos = end + 1
        return text

    name, map_, _folder, _game = string(), string(), string(), string()
    _appid, players, maxplayers, bots = struct.unpack_from("<hBBB", data, pos)
    return {"name": name, "map": map_, "humans": players - bots, "bots": bots, "max": maxplayers}


def main():
    state = {"online": False, "at": int(time.time())}
    try:
        state.update(query(), online=True)
        # the mode is the part of the hostname in brackets
        state["mode"] = state["name"].split("[", 1)[1].split("]", 1)[0] if "[" in state["name"] else ""
    except (OSError, ValueError, IndexError, struct.error):
        pass
    try:
        with open(ADDRESS_FILE) as f:
            state["address"] = f.read().strip()
    except OSError:
        pass

    text = "window.eternalStatus = " + json.dumps(state, ensure_ascii=False) + ";\n"
    for folder in (FASTDL, PUBLIC):
        if not os.path.isdir(folder):
            continue
        path = os.path.join(folder, "status.js")
        with open(path + ".tmp", "w") as f:
            f.write(text)
        os.chmod(path + ".tmp", 0o644)
        os.replace(path + ".tmp", path)
    subprocess.run(["/srv/tf2/scripts/fastdl-r2.sh", "--only", "status.js"], check=False,
                   stdout=subprocess.DEVNULL)


if __name__ == "__main__":
    main()
