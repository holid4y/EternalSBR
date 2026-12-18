# EternalSBR

This is everything behind RedeEternalBR, the Team Fortress 2 server I run at home: the plugins I wrote,
the configs and the scripts that keep it going. Most of the time it's vanilla with bots filling
the empty slots, and players can vote to switch between Vanilla+, Mann vs. Machine, Versus Saxton Hale,
Zombie Infection and Medieval whenever they want.

It runs on a small Linux box with no open ports. Players join through a tunnel or Steam networking (FakeIP)
and custom content is served over HTTPS from Cloudflare R2.

| Folder | What it is |
|---|---|
| [`plugins/scripting`](plugins/scripting) | SourceMod plugins, see below. |
| [`plugins/vsh`](plugins/vsh) | Fork of VSH-Rewrite (pt-BR, bot boss AI, DHooks fixes). |
| [`plugins/vscripts`](plugins/vscripts) | Squirrel VScripts for bot engineer placement and MvM rally spots. |
| [`server/tf`](server/tf) | Configs and translations, copied over the game's `tf` folder. |
| [`server/motd`](server/motd) | Welcome screen HTML, served next to FastDL. |
| [`scripts`](scripts) | Start, update, backup, FastDL, and install scripts that live on the server. |
| [`tools`](tools) | Things I run from my PC: the model importer, mission fetcher, demo nest extractor, deploy, and nav mesh tools. |
| [`systemd`](systemd) | Service and timer units for `srcds` and the live site status updater. |

## Plugins

| Plugin | What it does |
|---|---|
| `eternal` | Vanilla, MvM, Versus Saxton Hale, Medieval, and Zombie Infection modes. The mode follows the map (`mvm_*` is MvM, `vsh_*` and `arena_*` are VSH, `zi_*` is Zombie Infection, and the maps in `mapcycle_medieval.txt` are Medieval), so `!mode` starts a vote to switch, admins use `sm_setmode <vanilla\|mvm\|vsh\|medieval\|zi> [map]`, and each mode runs its own cfg from `cfg/eternal/` and its own map list, which `!rtv` and `!nominate` follow too. When `!mode` passes, a second vote picks the map, and every 30 minutes (`eternal_mode_autovote`) the server asks whether to switch or stay. In MvM the wave starts once more than half of RED is ready (F4 or `!start`), with a countdown on screen (`eternal_start_countdown`), so one player on the loading screen doesn't hold everyone. Robots taken by the head with the Eyelander always give a head. In vanilla, `!scramble` votes to mix the teams. The Call Vote kick is on, but admins can't be voted out. Also `!commands`, `!motd`, `!launcher`, the Call Vote map vote as a plain yes/no, and the first bot on an empty server. Player text is in Portuguese, with aliases like `!modo`, `!iniciar`, `!comandos`, and `!regras`. |
| `tf2_modelmanager` | Players pick a custom model for their class with `!mm`. My fork of FlaminSarge's Model Manager: models load from a main list plus drop-in files, the choice is saved by name, and bots (MvM robots included) are left alone. |
| `eternal_sentinel` | Known cheaters join frozen and can't hurt anyone, and everyone else votes to kick them or turn them into a frog. See [Known cheaters](#known-cheaters). |
| `eternal_loadout` | `!items` (or `!itens`) and `!loadout`: any weapon or cosmetic from the game, per class, saved between visits. VIPs and admins also pick unusual effects, Australium, professional killstreaks, and paint for each item. `scripts/items-export.py` builds the item and effect lists from the server's `items_game.txt` on every install and TF2 update. In VSH only cosmetics apply (VSH balances weapons itself), in Medieval only melee, watches, and items allowed by the mode apply, and in MvM upgrades bought on `!items` weapons persist across respawns. |
| `eternal_sync` | Publishes the `esync:<host>` tag in `sv_tags` and answers `!sync` in game so the Eternal Launcher can install every map, model, and sound before joining. |
| `eternal_novac` | Allows accounts with an old VAC ban on `-insecure` servers so StAC and `eternal_sentinel` handle cheaters instead. |
| `eternal_gifts` | Extra cosmetics for given SteamIDs, from `configs/eternal_gifts.cfg` (server only; see the `.example`). Also keeps the VIP list: `sm_vip`, `sm_unvip` and `sm_vips` (root admins), saved in `data/eternal/vips.txt`. |
| `eternal_robots` | MvM robots spawn with a random stock hat of their class, and some giants with an unusual effect. Only stock items, so nobody downloads anything, and robots the mission already dressed are left alone. |
| `eternal_mvmrobots` | MvM: RED takes 6 and nobody is kicked for a full server. Anyone else plays on BLU as a robot (sigsegv-mvm's blue humans) and picks one with `!robo`: any class, or a giant in waves that have one (one at a time, 2 minutes between them). Robot model, voice lines and, for giants, the boss model, size, health, and speed. Their damage and health follow what RED spent on upgrades. Between waves they wait frozen in their spawn and can change class. |
| `eternal_mvmred` | MvM: sends the RED bots out to wait on the robots' way between waves and to the closest threat during them, readies them with the players and clears what is left of their old wave role. The tank has full health against 6 people on RED and less with fewer; a bot counts as a third of a person. |
| `eternal_sprays` | Sprays come back after a round restart and reach whoever joins later; aiming at one shows who made it. Sprays and picture items (Conscientious Objector, Photo Badge, Clan Pride, Flair!) only reach players who answered 18+ on their first join (`!idade`). |
| `atlas_botskills` | Bots call out spies and sentries, react to taunts, pyros put out teammates, medics and engineers defend themselves. |
| `atlas_behavior` | Changes bot behavior from inside their own decision tree (needs the Actions extension). |
| `eternal_botsense` | RED bots are told where the enemy is: the VSH boss always, MvM robots once they're close. Without it they wait at spawn until the enemy walks into view. |
| `atlas_perception` | Bots notice things more like people: a spy takes a moment to be seen after decloaking, exposed spies are remembered, snipers react with a delay. |
| `atlas_mapintel` | Loads the engineer placement script (`plugins/vscripts`) every round. |
| `atlas_chat` | Bots answer chat through a separate chat service on the same machine. Off by default, it needs that service running. |
| `atlas_navgen`, `atlas_devtools` | Used with `tools/navtools` to rebuild nav meshes. Off by default. |

My bot plugins run in vanilla, and in VSH only `atlas_behavior`, `atlas_botskills` and `atlas_perception`; the MvM cfg unloads them. In MvM the RED bots use Bot Overhaul's MvM plugins instead (I fixed them to build on SourceMod 1.12), and the robots keep the game's own AI plus the Overhaul plugins that understand MvM.

## Custom models

`tools/import-model.py` takes a class replacement mod (a `.vpk`, `.zip` or folder with
`models/player/<class>.mdl`) and turns it into a `!mm` option. It keeps only the player model and
the materials it uses, moves them to `models/eternal/<name>/` and `materials/eternal/<name>/` so
nobody's normal class changes, and writes the config entry and the download list.

```bash
python3 -m venv tools/.venv
tools/.venv/bin/pip install -r tools/requirements.txt

tools/.venv/bin/python tools/import-model.py some_mod.vpk --name femmepyro --title "FemmePyro"
```

Cosmetic refits that come with the mod (`models/player/items`, `models/workshop*/player/items`)
are imported too, under the model's folder. While someone wears the model, the plugin swaps their
cosmetics for the refits, so hats fit the new body and everyone else keeps the stock ones. Gibs,
robots and props inside the mod are skipped. A cosmetic with no refit is hidden instead of
clipping through the body.

Useful options: `--hide-cosmetics`, `--no-refits` (smaller download), `--admin-only`,
`--steamid <id>` (repeat for more people), `--team RED|BLU` and `--deploy`, which sends it to the
server and updates FastDL. The first import creates `tf/custom/eternal_models`, and srcds only
picks up new custom folders when it starts, so restart once after that.

## Community MvM missions

Besides Valve's seven maps, MvM runs community maps from the Workshop with missions from public archives (Potato's [ArchiveAssets](https://github.com/potato-tf/ArchiveAssets) and the LazyPurple repository). Most of them need [sigsegv-mvm](https://github.com/potato-tf/sigsegv-mvm), which is installed on the server by hand; the vanilla cfg turns its gameplay changes off with `sig_vanilla_mode 1`.

`server/mvm-missions.txt` lists the missions. `tools/mvm-missions.py` fetches each one with everything it uses (templates, scripts, robot icons, models, sounds) into `build/missions`, and the deploy copies that to `tf/custom/eternal_mvm` and rebuilds FastDL, so players download it all on their own. Icons that were never published get a stand-in from `server/mvm-icons` that points at the closest stock icon.

```bash
tools/.venv/bin/python tools/mvm-missions.py server/mvm-missions.txt build/missions
tools/deploy.sh
```

Workshop maps carry their nav as `maps/embed.nav`, which the game only reads for maps loaded from the Workshop. Save it next to the map as `<map>.nav`, or the robots won't move.

## Known cheaters

Someone is a known cheater when they're on TF2 Sentinel with high or very high confidence, or when this server already caught them. They aren't banned. They join frozen, nothing they do deals damage, and the players get a vote: kick them, or turn them into a frog with BeFrog. If nobody votes, it's a frog. A frog from a vote stays a frog for 12 hours (`eternal_frog_hold`), across map changes and reconnects, without a new vote. A frog sees itself in third person, can't die, can't block anyone (players walk through it), and bots, sentries, and Medics leave it alone. StAC detections land in the same vote instead of a ban. Everyone gets the news in the middle of the screen. Medium confidence only triggers a chat notice, while low and unscored entries are ignored.

Bans for cheating (StAC, or an admin ban whose reason says cheat, aimbot, hack, and so on) don't turn into real bans. The player is kicked and remembered in `addons/sourcemod/data/eternal/cheaters.txt`, so they go through the vote every time they come back. Other bans work as usual.

- `sm_cheater <player>` marks someone and starts the vote.
- `sm_uncheater <steamid>` takes someone off the server's own list.
- `sm_cheaters_reload` reads both lists again.

The Sentinel list never goes in this repo. Point `SENTINEL_JSON` in `tools/deploy.env` at Sentinel's `docs/data/accounts.json` and every deploy exports it with `tools/sentinel-export.py` and copies it to the server. BeFrog and TF2 Utils (nosoop) have to be on the server; without BeFrog the frog just loses its weapons.

## Running it

The server lives in `/srv/tf2` and runs as the `tf2server` user:

```
/srv/tf2/server        the game (SteamCMD app 232250, 32-bit srcds, SourceMod 1.12)
/srv/tf2/scripts       copied from scripts/
/srv/tf2/fastdl        files for clients and the Eternal Sync list, made by build-fastdl.sh
/srv/tf2/eternal-sync  the Eternal Sync kit, sent by tools/deploy.sh
/srv/tf2/tf2server.env GSLT, FastDL URL and passwords (mode 600, never in git)
```

To deploy from a checkout, copy `tools/deploy.env.example` to `tools/deploy.env`, fill it in and
run `tools/deploy.sh`. It sends the repo, compiles the plugins with the server's own compiler and
copies configs and scripts. The service file is in [`systemd`](systemd).

`tf2server.env` looks like this:

```bash
TF2_GSLT=""            # https://steamcommunity.com/dev/managegameservers, app 440
TF2_FASTDL_URL=""      # ends with /
TF2_RCON_PASSWORD=""
TF2_SV_PASSWORD=""
```

FastDL can also live on a Cloudflare R2 bucket, which is much faster for players than this
machine: put the bucket's keys in `/srv/tf2/r2.env` (see `scripts/fastdl-r2.sh`), install rclone,
point `TF2_FASTDL_URL` at the bucket's public URL and every deploy mirrors the files there.

The server is compatible with [Eternal Sync](https://github.com/holid4y/EternalTF2Launcher/tree/main/eternal-sync):
the launcher installs every map, model and sound before the player joins. `eternal_sync.sp` is built with the rest of the plugins, and pointing `SYNC_KIT` in `tools/deploy.env` at the launcher's `eternal-sync` folder also sends `eternal-sync.py` so `build-fastdl.sh` publishes `eternal-sync.json` with the FastDL.

The site (`docs/` in [EternalTF2Launcher](https://github.com/holid4y/EternalTF2Launcher)) shows the server live. `eternal-status.timer`
runs `scripts/status-r2.py` every minute: it queries the server and writes `status.js` to the bucket and
to `/run/eternal-status/` for the local nginx. The address shown comes from `/srv/tf2/public-address`.

### Versus Saxton Hale

VSH is [VSH Rewrite](https://github.com/redsunservers/VSH-Rewrite) 2.1.1.606 with
[TF2Attributes](https://github.com/FlaminSarge/tf2attributes) and
[TF Econ Data](https://github.com/nosoop/SM-TFEconData). The VSH source lives in
[`plugins/vsh`](plugins/vsh) (GPLv3, like upstream) with my changes, and `scripts/install.sh`
builds it with the other plugins:

- every text players see is in Portuguese, weapon descriptions in `vsh.cfg` included;
- real players go first in the boss queue, a bot only becomes the boss when nobody else can;
- a bot counts as half a player in the boss health;
- a bot boss super-jumps when it's stuck or far from everyone, dashes when close, and if it still
  can't get anywhere it's moved to where a RED player stood a few seconds ago, so it works on any
  map;
- once every real player is dead the round ends (that part is in `eternal`), and `atlas_behavior`
  sends the RED bots after the boss instead of waiting at spawn.

TF2Attributes, TF Econ Data and the VSH sounds, models and materials (`tf/custom/eternal_vsh`)
aren't in this repo; they went in with the server stopped. Maps are community VSH maps from the
Workshop (`cfg/mapcycle_vsh.txt`); TF2's own VScript VSH maps don't work with the plugin.

Updating the game is `scripts/update-tf2.sh`. It also adds any new official MvM map to
`mapcycle_mvm.txt`.

## Credits

- [SourceMod](https://www.sourcemod.net) and [Metamod:Source](https://www.metamodsource.net).
- The Model Manager started as TF2 Equipment Manager by Damizean and Model Manager by FlaminSarge.
- The welcome page uses the Barlow fonts (SIL Open Font License, `server/motd/assets/OFL.txt`) and the look of the Eternal launcher site.
- MvM missions come from their authors through Potato's and LazyPurple's archives; sigsegv-mvm is by sigsegv, rafradek and Potato.
- Frogs come from BeFrog by reBane, which needs [TF2 Utils](https://github.com/nosoop/SM-TFUtils) by nosoop.
- Versus Saxton Hale is VSH Rewrite by 42, Kenzzer and Red Sun; effects and VIP items use TF2Attributes by FlaminSarge and TF Econ Data by nosoop.
- Votes use [NativeVotes](https://github.com/sapphonie/sourcemod-nativevotes-updated), the anticheat is [StAC](https://github.com/sapphonie/StAC-tf2) and chat ads come from [Advertisements](https://github.com/ErikMinekus/sm-advertisements).
- The bots run TF2 Bot Overhaul's configs, navs and its Give Bots plugins, which aren't in this repo.
- The model importer reads and rewrites VPK and MDL files with [valve-parsers](https://github.com/cueki/valve-parsers), and the way it moves materials comes from [casual-pre-loader](https://github.com/cueki/casual-pre-loader).
- `plugins/scripting/include` has copies of the morecolors, NativeVotes, Actions, SteamWorks and TF2Attributes includes so the plugins build on their own.

## License

GPL-3.0, see [LICENSE](LICENSE).
