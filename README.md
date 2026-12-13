# EternalSBR

This is everything behind RedeEternalBR, the Team Fortress 2 server I run at home: the plugins I wrote,
the configs and the scripts that keep it going. Most of the time it's vanilla with bots filling
the empty slots, and it can switch to Mann vs. Machine whenever people want to fight robots.

It runs on a small Linux box with no open ports. Players join through Steam networking (FakeIP)
and custom content is served over HTTPS.

| Folder | What it is |
|---|---|
| [`plugins/scripting`](plugins/scripting) | SourceMod plugins, see below. |
| [`server/tf`](server/tf) | Configs, copied over the game's `tf` folder. |
| [`scripts`](scripts) | Start, update, backup, FastDL and install scripts that live on the server. |
| [`tools`](tools) | Things I run from my PC: the model importer, deploy and the nav mesh tools. |

## Plugins

| Plugin | What it does |
|---|---|
| `eternal` | Vanilla and MvM modes. The mode follows the map (`mvm_*` is MvM), so `!mode` starts a vote to switch, admins use `sm_setmode <vanilla\|mvm> [map]`, and each mode runs its own cfg from `cfg/eternal/`. In MvM the wave starts with `!start` instead of the ready button, so nobody is left on the loading screen. Also `!commands`, `!motd`, `!launcher`, the Call Vote map vote as a plain yes/no, and the first bot on an empty server. |
| `tf2_modelmanager` | Players pick a custom model for their class with `!mm`. My fork of FlaminSarge's Model Manager: models load from a main list plus drop-in files, the choice is saved by name, and bots (MvM robots included) are left alone. |
| `eternal_sentinel` | Known cheaters join frozen and can't hurt anyone, and everyone else votes to kick them or turn them into a frog. See [Known cheaters](#known-cheaters). |
| `atlas_botskills` | Bots call out spies and sentries, react to taunts, pyros put out teammates, medics and engineers defend themselves. |
| `atlas_behavior` | Changes bot behaviour from inside their own decision tree (needs the Actions extension). |
| `atlas_perception` | Bots notice things more like people: a spy takes a moment to be seen after decloaking, exposed spies are remembered, snipers react with a delay. |
| `atlas_mapintel` | Loads the engineer placement script (`plugins/vscripts`) every round. |
| `atlas_chat` | Bots answer chat through a separate chat service on the same machine. Off by default, it needs that service running. |
| `atlas_navgen`, `atlas_devtools` | Used with `tools/navtools` to rebuild nav meshes. Off by default. |

My bot plugins only run in vanilla, the MvM cfg unloads them. In MvM the RED bots use Bot Overhaul's MvM plugins instead (I fixed them to build on SourceMod 1.12), and the robots keep the game's own AI plus the Overhaul plugins that understand MvM.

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
robots and props inside the mod are skipped.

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

Someone is a known cheater when they're on TF2 Sentinel with high or very high confidence, or when this server already caught them. They aren't banned. They join frozen, nothing they do deals damage, and the players get a vote: kick them, or turn them into a frog with BeFrog. If nobody votes, it's a frog. Medium confidence only gets a note in chat; low and unscored entries are ignored.

Bans for cheating (StAC, or an admin ban whose reason says cheat, aimbot, hack and so on) don't turn into real bans. The player is kicked and remembered in `addons/sourcemod/data/eternal/cheaters.txt`, so they go through the vote every time they come back. Other bans work as usual.

- `sm_cheater <player>` marks someone and starts the vote.
- `sm_uncheater <steamid>` takes someone off the server's own list.
- `sm_cheaters_reload` reads both lists again.

The Sentinel list never goes in this repo. Point `SENTINEL_JSON` in `tools/deploy.env` at Sentinel's `docs/data/accounts.json` and every deploy exports it with `tools/sentinel-export.py` and copies it to the server. BeFrog and TF2 Utils (nosoop) have to be on the server; without BeFrog the frog just loses its weapons.

## Running it

The server lives in `/srv/tf2` and runs as the `tf2server` user:

```
/srv/tf2/server        the game (SteamCMD app 232250, 32-bit srcds, SourceMod 1.12)
/srv/tf2/scripts       copied from scripts/
/srv/tf2/fastdl        bz2 files for clients, made by build-fastdl.sh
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

Updating the game is `scripts/update-tf2.sh`. It also adds any new official MvM map to
`mapcycle_mvm.txt`.

## Credits

- [SourceMod](https://www.sourcemod.net) and [Metamod:Source](https://www.metamodsource.net).
- The Model Manager started as TF2 Equipment Manager by Damizean and Model Manager by FlaminSarge.
- The welcome page uses the Barlow fonts (SIL Open Font License, `server/motd/assets/OFL.txt`) and the look of the Eternal launcher site.
- MvM missions come from their authors through Potato's and LazyPurple's archives; sigsegv-mvm is by sigsegv, rafradek and Potato.
- Frogs come from BeFrog by reBane, which needs [TF2 Utils](https://github.com/nosoop/SM-TFUtils) by nosoop.
- Votes use [NativeVotes](https://github.com/sapphonie/sourcemod-nativevotes-updated), the anticheat is [StAC](https://github.com/sapphonie/StAC-tf2) and chat ads come from [Advertisements](https://github.com/ErikMinekus/sm-advertisements).
- The bots run TF2 Bot Overhaul's configs, navs and its Give Bots plugins, which aren't in this repo.
- The model importer reads and rewrites VPK and MDL files with [valve-parsers](https://github.com/cueki/valve-parsers), and the way it moves materials comes from [casual-pre-loader](https://github.com/cueki/casual-pre-loader).
- `plugins/scripting/include` has copies of the morecolors, NativeVotes, Actions and SteamWorks includes so the plugins build on their own.

## License

GPL-3.0, see [LICENSE](LICENSE).
