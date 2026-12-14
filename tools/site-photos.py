#!/usr/bin/env python3
"""Takes the map pictures for the site: one TF2 client spectates the server from each map's
observer cameras, with the HUD off, and saves a screenshot per camera.

    python3 tools/site-photos.py map [map ...]
    python3 tools/site-photos.py --restore      # only puts the server back to normal

Run it with the server empty and TF2 closed: it locks the server with a password, turns on
sv_cheats (cl_drawhud needs it), unloads StAC and changes the map for each picture. Everything
goes back when it ends, even after Ctrl+C. Needs tools/deploy.env (SERVER) and Steam open.

Screenshots land in the client's tf/screenshots, named after the map.
"""
import json
import secrets
import socket
import subprocess
import sys
import time
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
TF2 = Path.home() / ".local/share/Steam/steamapps/common/Team Fortress 2"
NETCON = ("127.0.0.1", 27099)
CONSOLE = "sudo -n -u tf2server /srv/tf2/scripts/tf2-console.sh"


def env():
    values = {}
    for line in (REPO / "tools" / "deploy.env").read_text().splitlines():
        if "=" in line and not line.lstrip().startswith("#"):
            key, value = line.split("=", 1)
            values[key.strip()] = value.strip().strip("'\"")
    return values


SERVER = env()["SERVER"]


def ssh(script, check=True):
    return subprocess.run(["ssh", SERVER, "bash -s"], input=script, text=True,
                          capture_output=True, check=check).stdout


def server(*commands):
    ssh("\n".join(f"{CONSOLE} {json.dumps(c)} >/dev/null" for c in commands))


def server_status():
    """Lines of `status` from the server console."""
    out = ssh(f"""{CONSOLE} status >/dev/null; sleep 1.5
journalctl -u tf2server --since -3s -o cat | sed 's/\\x1b\\[[0-9;]*m//g'""")
    return [l for l in out.splitlines() if l.startswith("#")]


def cameras(map_name):
    """Observer cameras of a map, read from the .bsp entity lump on the server.
    The one the map shows on joining (defaultwelcome) comes first."""
    out = ssh(f"""python3 -I - <<'PY'
import json, lzma, re, struct
with open("/srv/tf2/server/tf/maps/{map_name}.bsp", "rb") as f:
    head = f.read(8 + 16)
    offset, length = struct.unpack_from("<ii", head, 8)
    f.seek(offset)
    lump = f.read(length)
if lump[:4] == b"LZMA":   # Valve's header: real size, packed size, 5 bytes of properties
    size = struct.unpack_from("<I", lump, 4)[0]
    lump = lzma.decompress(lump[12:17] + struct.pack("<Q", size) + lump[17:], format=lzma.FORMAT_ALONE)
text = lump.decode("latin-1")
points = []
for block in re.findall(r"\\{{([^{{}}]*)\\}}", text):
    keys = dict(re.findall(r'"([^"]*)"\\s+"([^"]*)"', block))
    if keys.get("classname") == "info_observer_point" and "origin" in keys:
        points.append({{"origin": keys["origin"], "angles": keys.get("angles", "0 0 0"),
                        "welcome": keys.get("defaultwelcome") == "1"}})
points.sort(key=lambda p: not p["welcome"])
print(json.dumps(points))
PY""", check=False)
    try:
        return json.loads(out)
    except json.JSONDecodeError:
        return []


class Client:
    def __init__(self, password):
        self.password = password
        self.sock = None

    def start(self):
        args = ["-windowed", "-noborder", "-w", "1920", "-h", "1080", "-novid", "-nojoy",
                "-netconport", str(NETCON[1]), "-netconpassword", self.password]
        subprocess.Popen(["steam", "-applaunch", "440", *args],
                         stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        for _ in range(120):
            try:
                self.sock = socket.create_connection(NETCON, timeout=2)
                self.send(f"PASS {self.password}")
                return
            except OSError:
                time.sleep(2)
        sys.exit("site-photos: TF2 did not open its remote console")

    def send(self, *commands):
        for command in commands:
            self.sock.sendall((command + "\n").encode())
            time.sleep(0.15)

    def quit(self):
        if self.sock:
            try:
                self.send("quit")
            except OSError:
                pass


def wait_in_game(timeout=240):
    """Until the one human on the server is fully in."""
    end = time.time() + timeout
    while time.time() < end:
        humans = [l for l in server_status() if "BOT" not in l and " active" in l]
        if humans:
            return True
        time.sleep(4)
    return False


def lock(password):
    server(f'sv_password "{password}"', "sm plugins unload stac", "sv_cheats 1")


def restore():
    server('sv_password ""', "sv_cheats 0", "sm plugins load stac", "changelevel cp_badlands")


def main():
    if sys.argv[1:] == ["--restore"]:
        restore()
        return
    maps = sys.argv[1:]
    if not maps:
        sys.exit(__doc__)
    humans = [l for l in server_status() if "BOT" not in l and "userid" not in l]
    if humans:
        sys.exit("site-photos: there are people on the server, try later")

    password = secrets.token_hex(6)
    lock(password)
    client = Client(password)
    try:
        client.start()
        address = ssh("tailscale ip -4 2>/dev/null").split()[0]
        first = True
        for map_name in maps:
            points = cameras(map_name)
            if not points:
                print(f"{map_name}: no observer cameras, skipped")
                continue
            server(f"changelevel {map_name}")
            if first:
                time.sleep(8)
                client.send(f"password {password}", f"connect {address}:27015")
                first = False
            if not wait_in_game():
                print(f"{map_name}: client did not get in, skipped")
                continue
            lock(password)   # server.cfg turns sv_cheats off and SourceMod reloads StAC on every map
            time.sleep(1)
            client.send("jointeam spectator", "cl_drawhud 0", "r_drawviewmodel 0", "net_graph 0",
                        "cl_showfps 0", "hud_saytext_time 0", "jpeg_quality 95", "spec_mode 6")
            time.sleep(3)
            for i, point in enumerate(points[:4]):
                pitch, yaw, roll = point["angles"].split()
                client.send(f"spec_goto {point['origin']} {pitch} {yaw} {roll}")
                time.sleep(2.5)   # textures stream in after the camera moves
                client.send("jpeg")
                time.sleep(0.8)
            print(f"{map_name}: {min(len(points), 4)} pictures")
    finally:
        client.quit()
        time.sleep(3)
        restore()
        print("server back to normal")


if __name__ == "__main__":
    main()
