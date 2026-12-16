// Engineer build spots, computed from the loaded map and the live objective state.
// Travel distances come from a Dijkstra over the nav mesh seeded at each team's active
// spawns. Candidate areas around an objective are scored on sentry sight lines over the
// enemy approach, exposure to fire from beyond sentry range, cover and height. TFBot
// engineers then get the chosen area as their home area, which is where
// CTFBotEngineerMoveToBuild places the sentry (dispenser and exit follow the sentry).
// Loaded each round by atlas_mapintel.smx; all work runs in ~1 ms slices on a think.

::AtlasEngi <- {
	RED = 2, BLU = 3,
	RANGE = 1100.0,             // sentry gun range
	APPROACH_RADIUS = 2000.0,   // enemy approach sampled within this distance of the objective
	MAX_SAMPLES = 64,
	MIN_SPACING = 500.0,        // teammates' sentries at least this far apart
	RELOCATE = 1200.0,          // a sentry this far from its engineer's spot gets rebuilt there when safe
	SLICE = 30,                 // cost units per think slice (1 unit ~ one trace)
	MASK_SIGHT = 0x4003,        // solid | window | moveable: what blocks sentry fire
	MASK_HULL = 0x1400B,        // player-solid brushes and props
	ATTR_SPAWN = 6,             // TF_NAV_SPAWN_ROOM_RED | TF_NAV_SPAWN_ROOM_BLUE
	ATTR_SENTRY_SPOT = 0x400000,

	think = null, job = null, queue = [],
	adj = {}, center = {}, byId = {},
	dist = {}, spawnSig = {},
	spots = {},                 // objective key -> ranked [{area, pos, score}]
	objectives = {},            // team -> [{key, pos, mode}]
	objSig = "",
	assigned = {},              // player entindex -> {team, key, area, pos}
	noBuild = [],
	mid = null,                 // contested area for maps without points, carts or flags
	rally = null,               // MvM: where RED's bots wait for the robots
	front = null,               // MvM: what RED's first engineer holds on maps without gates
	hasObjectives = false,
	humans = {},                // team -> [[pos, weight]]: sentries real engineers kept (demos.tf)
	humanKit = {},              // "D"/"E"/"X" + team -> [[pos, weight]]: their dispensers and teleporters
	arranged = {},              // building entindex -> handle already put in place
	stats = { traces = 0, slices = 0 }
};

function AtlasEngi::Log(msg) { printl("[atlas_engi] " + msg); }

// scriptdata/atlas_humans_<map>.txt, written by humanexport.py from competitive demos:
//   S <red|blue> x y z weight   (weight: minutes alive x level, plus kills)
function AtlasEngi::LoadHumans(map)
{
	humans = {};
	humans[RED] <- []; humans[BLU] <- [];
	humanKit = {};
	local text = FileToString("atlas_humans_" + map + ".txt");
	if (text == null) return;
	foreach (line in split(text, "\n")) {
		local f = split(line, " ");
		if (f.len() < 6) continue;
		local team = f[1] == "red" ? RED : f[1] == "blue" ? BLU : 0;
		if (team == 0) continue;
		local spot = [Vector(f[2].tofloat(), f[3].tofloat(), f[4].tofloat()), f[5].tofloat()];
		if (f[0] == "S") humans[team].append(spot);
		else if (f[0] == "D" || f[0] == "E" || f[0] == "X") {
			local k = f[0] + team;
			if (!(k in humanKit)) humanKit[k] <- [];
			humanKit[k].append(spot);
		}
	}
	local kit = 0; foreach (k, l in humanKit) kit += l.len();
	Log("human sentry spots: " + humans[RED].len() + " red, " + humans[BLU].len() + " blue; " + kit + " dispenser/teleporter spots");
}

// how strongly real engineers of this team favoured this place: weight fading to 0 at 400u,
// saturating so a famous spot helps a lot and a one-off helps a little
function AtlasEngi::HumanBonus(team, c)
{
	local sum = 0.0;
	foreach (h in humans[team]) {
		local d = (h[0] - c).Length();
		if (d < 400.0) sum += h[1] * (1.0 - d / 400.0);
	}
	return 3.0 * sum / (sum + 10.0);
}

function AtlasEngi::SaveCache()
{
	local c = ::AtlasEngiCache;
	c.adj = adj; c.dist = dist; c.spawnSig = spawnSig; c.spots = spots; c.assigned = assigned;
}

function AtlasEngi::Init()
{
	for (local e; e = Entities.FindByName(null, "atlas_engi_think");) e.Kill();
	job = null; queue = []; adj = {}; center = {}; byId = {};
	dist = {}; spawnSig = {}; spots = {}; objectives = {}; objSig = "";
	assigned = {}; arranged = {}; mid = null; rally = null; front = null;
	stats = { traces = 0, slices = 0 };

	if (NavMesh.GetNavAreaCount() == 0) { Log("no nav mesh, engineers keep default placement"); return; }

	// the map does not change between rounds: keep distances, scores and assignments so engineers
	// get a spot in the first second of a round instead of after a rescore
	local map = GetMapName();
	if ("AtlasEngiCache" in getroottable() && ::AtlasEngiCache.map == map) {
		local c = ::AtlasEngiCache;
		adj = c.adj; dist = c.dist; spawnSig = c.spawnSig; spots = c.spots; assigned = c.assigned;
	}
	else
		::AtlasEngiCache <- { map = map, adj = adj, dist = dist, spawnSig = spawnSig, spots = spots, assigned = assigned };

	local all = {};
	NavMesh.GetAllAreas(all);
	foreach (a in all) { local id = a.GetID(); byId[id] <- a; center[id] <- a.GetCenter(); }

	noBuild = [];
	foreach (cls in ["func_nobuild", "func_respawnroom", "trigger_capture_area"]) {
		local pad = cls == "func_respawnroom" ? 64.0 : 24.0;
		for (local e = null; e = Entities.FindByClassname(e, cls);) {
			if (cls == "func_nobuild" && NetProps.GetPropBool(e, "m_bAllowSentry")) continue;
			local o = e.GetOrigin();
			// a func_nobuild can be several brushes far apart, so its box alone says too much
			noBuild.append([o + e.GetBoundingMins() - Vector(pad, pad, pad), o + e.GetBoundingMaxs() + Vector(pad, pad, pad),
				cls == "func_nobuild" ? e : null]);
		}
	}

	LoadHumans(map);

	hasObjectives = false;
	foreach (cls in ["team_control_point", "item_teamflag", "mapobj_cart_dispenser"])
		if (Entities.FindByClassname(null, cls) != null) hasObjectives = true;

	think = SpawnEntityFromTable("info_target", { targetname = "atlas_engi_think" });
	think.ValidateScriptScope();
	think.GetScriptScope().Think <- function() { return ::AtlasEngi.Tick(); };
	AddThinkToEnt(think, "Think");
	Log("ready: " + byId.len() + " nav areas");
}

// ---------------------------------------------------------------- objectives

// Mirrors CTeamplayRules::TeamMayCapturePoint. m_bTeamCanCap is the map's static permission
// (it reads all false during setup, so it is only trusted while the round is live).
function AtlasEngi::CanCap(res, i, team, live)
{
	if (NetProps.GetPropIntArray(res, "m_iOwner", i) == team) return false;
	if (live && !NetProps.GetPropBoolArray(res, "m_bTeamCanCap", i + team * 8)) return false;
	local mini = NetProps.GetPropBool(res, "m_bPlayingMiniRounds");
	if (mini && !NetProps.GetPropBoolArray(res, "m_bInMiniRound", i)) return false;
	if (Convars.GetInt("tf_caplinear") == 0) return true;
	local first = NetProps.GetPropIntArray(res, "m_iPreviousPoints", i * 3 + team * 24);
	if (first == i) return true;
	if (first == -1) {
		if (mini) return true;
		// linear maps: the point next to the farthest point owned from the team's base
		local far = Farthest(res, team);
		return abs(far - i) <= 1;
	}
	for (local k = 0; k < 3; k++) {
		local prev = NetProps.GetPropIntArray(res, "m_iPreviousPoints", k + i * 3 + team * 24);
		if (prev >= 0 && NetProps.GetPropIntArray(res, "m_iOwner", prev) != team) return false;
	}
	return true;
}

// CTeamplayRoundBasedRules::GetFarthestOwnedControlPoint without the spawn-point filter
function AtlasEngi::Farthest(res, team)
{
	local home = NetProps.GetPropIntArray(res, "m_iBaseControlPoints", team);
	if (home == -1) return -1;
	local n = NetProps.GetPropInt(res, "m_iNumControlPoints");
	local walk = home != 0 ? -1 : 1, enemyEnd = home != 0 ? 0 : n - 1, far = home;
	for (local p = home; p != enemyEnd; p += walk) {
		if (NetProps.GetPropIntArray(res, "m_iOwner", p) != team) break;
		far = p;
	}
	return far;
}

function AtlasEngi::Cart(team)
{
	for (local e = null; e = Entities.FindByClassname(e, "mapobj_cart_dispenser");)
		if (e.GetTeam() == team) return e;
	return null;
}

// Returns team -> [{key, pos, mode}], defend objectives first.
function AtlasEngi::ReadObjectives()
{
	local out = {};
	out[RED] <- []; out[BLU] <- [];

	local res = Entities.FindByClassname(null, "tf_objective_resource");
	local n = 0;
	for (local e = null; e = Entities.FindByClassname(e, "team_control_point");) n++;
	if (res != null && n > 0) {
		local pos = {};
		for (local e = null; e = Entities.FindByClassname(e, "team_control_point");)
			pos[NetProps.GetPropInt(e, "m_iPointIndex")] <- e.GetOrigin();
		local rules = Entities.FindByClassname(null, "tf_gamerules");
		local live = GetRoundState() == 4 && !(rules != null && NetProps.GetPropBool(rules, "m_bInSetup"));
		foreach (team in [RED, BLU]) {
			local enemy = team == RED ? BLU : RED;
			foreach (i, p in pos) {
				if (!NetProps.GetPropBoolArray(res, "m_bCPIsVisible", i)) continue;
				if (NetProps.GetPropIntArray(res, "m_iOwner", i) == team && CanCap(res, i, enemy, live)) {
					// the last point a team holds is where its engineers dig in together
					local held = 0;
					foreach (j, q in pos)
						if (NetProps.GetPropBoolArray(res, "m_bCPIsVisible", j) && NetProps.GetPropIntArray(res, "m_iOwner", j) == team) held++;
					out[team].insert(0, { key = "cp" + i + "d" + team, pos = p, mode = "defend", nest = held == 1 });
				}
				else if (CanCap(res, i, team, live)) {
					local cart = Cart(team);
					if (cart != null) {
						local c = cart.GetOrigin();
						local snap = Vector((c.x / 768).tointeger() * 768, (c.y / 768).tointeger() * 768, c.z);
						out[team].append({ key = "cart" + team + "_" + snap.x + "_" + snap.y, pos = c, mode = "escort" });
					}
					else
						out[team].append({ key = "cp" + i + "a" + team, pos = p, mode = "attack" });
				}
			}
		}
	}

	local rules = Entities.FindByClassname(null, "tf_gamerules");
	// MvM: RED holds the gates (the points above, on maps that have them) and then the bomb hatch.
	// The robots' engineers go to their own nests, so BLU gets nothing from here.
	if (rules != null && NetProps.GetPropBool(rules, "m_bPlayingMannVsMachine")) {
		out[BLU] = [];
		for (local z = null; z = Entities.FindByClassname(z, "func_capturezone");)
			out[RED].append({ key = "hatch" + z.entindex(), pos = z.GetCenter(), mode = "defend", nest = out[RED].len() == 0 });
		return out;
	}

	// intel only matters in CTF; other modes can carry helper flags that are not objectives
	local ctf = rules != null && NetProps.GetPropInt(rules, "m_nGameType") == 1;
	for (local f = null; ctf && (f = Entities.FindByClassname(f, "item_teamflag"));) {
		local team = f.GetTeam();
		if (team != RED && team != BLU) continue;
		local home = NetProps.GetPropVector(f, "m_vecResetPos");
		if (home.LengthSqr() < 1.0) home = f.GetOrigin();
		out[team].insert(0, { key = "flag" + team, pos = home, mode = "defend" });
	}
	return out;
}

// ---------------------------------------------------------------- travel distances

function AtlasEngi::SpawnAreas(team)
{
	local ids = [];
	for (local e = null; e = Entities.FindByClassname(e, "info_player_teamspawn");) {
		if (e.GetTeam() != team || NetProps.GetPropBool(e, "m_bDisabled")) continue;
		local a = NavMesh.GetNearestNavArea(e.GetOrigin(), 200.0, false, true);
		if (a != null && ids.find(a.GetID()) == null) ids.append(a.GetID());
	}
	ids.sort();
	return ids;
}

function AtlasEngi::Neighbors(id)
{
	if (id in adj) return adj[id];
	local list = [], a = byId[id], c = center[id];
	for (local dir = 0; dir < 4; dir++) {
		local t = {};
		a.GetAdjacentAreas(dir, t);
		foreach (b in t) {
			local bid = b.GetID();
			if (!(bid in center)) continue;
			local d = center[bid] - c;
			// climbing costs more than walking, dropping costs less
			list.append([bid, d.Length() + (d.z > 18.0 ? d.z * 2.0 : 0.0)]);
		}
	}
	adj[id] <- list;
	return list;
}

function AtlasEngi::DijkstraJob(team, sources)
{
	local d = {}, heap = [];
	foreach (id in sources) { d[id] <- 0.0; heap.append([0.0, id]); }
	local ops = 0;
	while (heap.len() > 0) {
		// pop min
		local top = heap[0], last = heap.pop();
		if (heap.len() > 0) {
			heap[0] = last;
			local i = 0, n = heap.len();
			while (true) {
				local l = i * 2 + 1, r = l + 1, m = i;
				if (l < n && heap[l][0] < heap[m][0]) m = l;
				if (r < n && heap[r][0] < heap[m][0]) m = r;
				if (m == i) break;
				local tmp = heap[i]; heap[i] = heap[m]; heap[m] = tmp; i = m;
			}
		}
		local cost = top[0], id = top[1];
		if (cost > d[id]) continue;
		ops += id in adj ? 1 : 4;
		foreach (e in Neighbors(id)) {
			local nc = cost + e[1], bid = e[0];
			if (bid in d && d[bid] <= nc) continue;
			d[bid] <- nc;
			heap.append([nc, bid]);
			local i = heap.len() - 1;
			while (i > 0) {
				local p = (i - 1) / 2;
				if (heap[p][0] <= heap[i][0]) break;
				local tmp = heap[i]; heap[i] = heap[p]; heap[p] = tmp; i = p;
			}
		}
		if (ops >= SLICE) { ops = 0; yield; }
	}
	dist[team] <- d;
	spawnSig[team] <- sources.reduce(@(a, b) a + "," + b);
	SaveCache();
}

// A point on the shortest spawn-to-spawn route. share is how much of it RED walks: at 0.5 both teams
// get there at about the same time.
function AtlasEngi::Middle(share)
{
	local best = null, bestCost = 1e12, dR = dist[RED], dB = dist[BLU];
	foreach (id, r in dR) {
		if (!(id in dB) || byId[id].HasAttributeTF(ATTR_SPAWN)) continue;
		local b = dB[id];
		local cost = r + b + 4.0 * fabs(r * (1.0 - share) - b * share);
		if (cost < bestCost) { bestCost = cost; best = id; }
	}
	return best == null ? null : center[best];
}

// ---------------------------------------------------------------- scoring

function AtlasEngi::InNoBuild(p)
{
	foreach (b in noBuild)
		if (p.x >= b[0].x && p.x <= b[1].x && p.y >= b[0].y && p.y <= b[1].y && p.z >= b[0].z && p.z <= b[1].z)
			if (b[2] == null || !b[2].IsValid() || InBrush(b[2], p + Vector(0, 0, 24))) return true;
	return false;
}

// Triggers don't stop traces: for one trace the brush is made solid, then put back as it was.
function AtlasEngi::InBrush(e, p)
{
	local flags = NetProps.GetPropInt(e, "m_Collision.m_usSolidFlags"), solid = e.GetSolid();
	e.SetSolid(1);                           // SOLID_BSP
	e.SetSolidFlags(flags & ~(4 | 8));       // without FSOLID_NOT_SOLID and FSOLID_TRIGGER
	local t = { start = p, end = p + Vector(0, 0, 1), mask = -1 };
	TraceLineEx(t);
	e.SetSolid(solid);
	e.SetSolidFlags(flags);
	return ("startsolid" in t && t.startsolid) || ("enthit" in t && t.enthit == e);
}

// Points a sentry should see: the floor of the capture zone (or the objective's own area).
function AtlasEngi::Targets(pos, oa)
{
	local zone = null, best = 1e9;
	for (local e = null; e = Entities.FindByClassname(e, "trigger_capture_area");) {
		local d = (e.GetCenter() - pos).Length();
		if (d < best) { best = d; zone = e; }
	}
	local areas = {};
	if (zone != null && best < 600.0) NavMesh.GetNavAreasOverlappingEntityExtent(zone, areas);
	local list = [pos + Vector(0, 0, 40)];
	foreach (a in areas) {
		list.append(center[a.GetID()] + Vector(0, 0, 40));
		if (list.len() >= 6) break;
	}
	if (list.len() == 1) list.append(center[oa.GetID()] + Vector(0, 0, 40));
	return list;
}

function AtlasEngi::Clear(from, to)
{
	stats.traces++;
	local t = { start = from, end = to, mask = MASK_SIGHT };
	TraceLineEx(t);
	return !t.hit || t.fraction > 0.99;
}

function AtlasEngi::ScoreJob(team, obj)
{
	local enemy = team == RED ? BLU : RED;
	local dT = dist[team], dE = dist[enemy];
	local oa = NavMesh.GetNearestNavArea(obj.pos, 512.0, false, true);
	if (oa == null || !(oa.GetID() in dT) || !(oa.GetID() in dE)) {
		spots[obj.key] <- [];
		Log(obj.key + ": objective not on a reachable nav area");
		return;
	}
	local dEo = dE[oa.GetID()], dTo = dT[oa.GetID()];
	local targets = Targets(obj.pos, oa);
	// defend: close in on the point; attack: stay back on our side; escort: beside the cart,
	// a little ahead is fine since the cart brings the team forward
	local attack = obj.mode != "defend";
	local ideal = { defend = 550.0, attack = 850.0, escort = 450.0 }[obj.mode];
	local band = { defend = 650.0, attack = 450.0, escort = 400.0 }[obj.mode];
	local minD = { defend = 160.0, attack = 400.0, escort = 150.0 }[obj.mode];
	local maxSide = { defend = 100.0, attack = -300.0, escort = 150.0 }[obj.mode];
	local ops = 0;
	yield;

	// one chunked pass over the mesh instead of two engine radius queries
	local near = [], cands = [];
	local r2a = APPROACH_RADIUS * APPROACH_RADIUS, r2c = RANGE * RANGE;
	foreach (id, c in center) {
		if (++ops >= SLICE * 6) { ops = 0; yield; }
		local d2 = (c - obj.pos).LengthSqr();
		if (d2 <= r2a) near.append(id);
		if (d2 <= r2c) cands.append(id);
	}

	// enemy approach: areas on the enemy's side of the objective (evenly subsampled)
	local approach = [];
	foreach (id in near) {
		if (++ops >= SLICE) { ops = 0; yield; }
		local a = byId[id];
		if (!(id in dE) || a.HasAttributeTF(ATTR_SPAWN)) continue;
		local ahead = dEo - dE[id];            // how far the enemy still has to walk
		if (ahead < -150.0) continue;
		approach.append([ahead, id, a.IsBottleneck()]);
	}
	yield;
	local samples = [], step = approach.len() > MAX_SAMPLES ? approach.len().tofloat() / MAX_SAMPLES : 1.0;
	for (local f = 0.0; f < approach.len(); f += step) {
		local s = approach[f.tointeger()];
		local w = 1.0 + (s[0] < 800.0 ? 1.0 - s[0] / 800.0 : 0.0) + (s[2] ? 0.5 : 0.0);
		samples.append([center[s[1]] + Vector(0, 0, 60), w]);
	}

	yield;
	local ranked = [];
	local why = { nodist = 0, attr = 0, range = 0, side = 0, flat = 0, hull = 0, sight = 0 };
	// a second, looser pass when nothing passes (an MvM hatch right next to RED's spawn): sloped
	// ground and spots a bit further towards the enemy are fine there
	for (local loose = 0; loose < 2 && ranked.len() == 0 && (loose == 0 || !attack); loose++)
	foreach (id in cands) {
		if (ops >= SLICE) { ops = 0; yield; }
		local a = byId[id];
		ops++;
		if (!(id in dT) || !(id in dE)) { why.nodist++; continue; }
		if (a.HasAttributeTF(ATTR_SPAWN) || a.IsUnderwater() || a.IsDamaging() || a.IsBlocked(team, false)) { why.attr++; continue; }
		local c = center[id];
		local d = (c - obj.pos).Length();
		if (d < minD || d > RANGE) { why.range++; continue; }
		// side > 0: nearer the enemy spawn (relative to our own) than the objective is
		local side = (dT[id] - dE[id]) - (dTo - dEo);
		if (side > maxSide + loose * 900.0 || dT[id] > dTo + 800.0 + loose * 800.0) { why.side++; continue; }
		if ((!loose && !a.IsFlat()) || InNoBuild(c)) { why.flat++; continue; }

		stats.traces++;
		ops += 2;
		local h = { start = c + Vector(0, 0, 24), end = c + Vector(0, 0, 25), hullmin = Vector(-20, -20, -16), hullmax = Vector(20, 20, 56), mask = MASK_HULL };
		TraceHull(h);
		if (("startsolid" in h && h.startsolid) || h.fraction < 1.0) { why.hull++; continue; }

		local eye = c + Vector(0, 0, 44);
		local sees = 0;
		foreach (t in targets) if (Clear(eye, t)) sees++;
		ops += targets.len();
		if (sees == 0) { why.sight++; continue; }

		local walls = 0;
		for (local k = 0; k < 8; k++) {
			local ang = k * PI / 4.0;
			if (!Clear(c + Vector(0, 0, 40), c + Vector(cos(ang) * 160.0, sin(ang) * 160.0, 40))) walls++;
		}

		local covered = 0.0, total = 0.0, far = 0, exposed = 0;
		foreach (s in samples) {
			local sd = (s[0] - eye).Length();
			if (sd <= RANGE) {
				total += s[1];
				if (Clear(eye, s[0])) covered += s[1];
			} else {
				far++;
				if (Clear(eye, s[0])) exposed++;
			}
		}
		ops += 8 + samples.len();

		local cov = total > 0.0 ? covered / total : 0.0;
		local exp = far > 0 ? exposed.tofloat() / far : 0.0;
		local pref = 1.0 - fabs(d - ideal) / band; if (pref < 0.0) pref = 0.0;
		local wallScore = walls == 0 ? 0.0 : walls <= 5 ? walls / 5.0 : (8 - walls) / 3.0;
		// a little height helps; a perch far above the floor is a prop top or ledge bots fumble
		local rise = c.z - obj.pos.z;
		local height = rise > 300.0 ? -0.5 : rise / 300.0; if (height > 0.6) height = 0.6; if (height < -1.0) height = -1.0;
		// out in front of the objective the sentry eats every spam before it shoots anything
		local ahead = side > 0.0 ? side / 300.0 : 0.0;
		local score = 3.0 * cov + 0.5 * sees / targets.len() - (attack ? 2.0 : 2.5) * exp - 0.8 * ahead + pref + 0.8 * wallScore + 0.5 * height
			+ HumanBonus(team, c);
		ranked.append({ area = a, pos = c, score = score, marked = a.HasAttributeTF(ATTR_SENTRY_SPOT) });
	}
	// spots the nav's author marked as sentry spots are where players actually build a defence; when
	// enough of them pass the checks they come first and the computed ranking fills in after them
	local marked = attack ? [] : ranked.filter(@(i, r) r.marked);
	if (marked.len() >= 2) {
		marked.sort(@(x, y) y.score <=> x.score);
		local rest = ranked.filter(@(i, r) !r.marked);
		rest.sort(@(x, y) y.score <=> x.score);
		ranked = marked;
		ranked.extend(rest);
	}
	else
		ranked.sort(@(x, y) y.score <=> x.score);
	if (ranked.len() > 24) ranked.resize(24);
	spots[obj.key] <- ranked;
	SaveCache();
	Log(obj.key + " (" + obj.mode + " team " + team + "): " + ranked.len() + " spots from " + samples.len()
		+ " approach samples (" + marked.len() + " marked), rejected " + WhyText(why) + (ranked.len() ? ", best " + ranked[0].pos + " score " + format("%.2f", ranked[0].score) : ""));
}

function AtlasEngi::WhyText(why)
{
	local out = "";
	foreach (k, v in why) if (v > 0) out += k + "=" + v + " ";
	return out;
}

// ---------------------------------------------------------------- assignment

function AtlasEngi::UserId(p)
{
	local pm = Entities.FindByClassname(null, "tf_player_manager");
	return pm == null ? -1 : NetProps.GetPropIntArray(pm, "m_iUserID", p.entindex());
}

function AtlasEngi::Record(p, team)
{
	local idx = p.entindex();
	if (!assigned.rawin(idx)) return null;
	local rec = assigned[idx];
	if (rec.uid != UserId(p) || rec.team != team) { delete assigned[idx]; return null; }
	return rec;
}

function AtlasEngi::Engineers(team)
{
	local list = [];
	for (local i = 1; i <= MaxClients().tointeger(); i++) {
		local p = PlayerInstanceFromIndex(i);
		if (p == null || !IsPlayerABot(p) || p.GetTeam() != team) continue;
		if (p.GetPlayerClass() != Constants.ETFClass.TF_CLASS_ENGINEER) continue;
		list.append(p);
	}
	return list;
}

// TFBot drops its dispenser and teleporter exit wherever it stands. Once each is up it goes where
// real engineers put theirs on this map (demos), or else behind the sentry: closer to our spawn,
// out of sight of where the enemy comes from, on free floor.
function AtlasEngi::Arrange(p, team, sentry, own)
{
	foreach (b in own) {
		if (!b.IsValid()) continue;
		local cls = b.GetClassname();
		local kind = cls == "obj_dispenser" ? "D" : cls == "obj_teleporter" && NetProps.GetPropInt(b, "m_iObjectMode") == 1 ? "X" : null;
		if (kind == null) continue;
		local idx = b.entindex();
		if (idx in arranged && arranged[idx] == b) continue;
		if (NetProps.GetPropBool(b, "m_bCarried") || NetProps.GetPropBool(b, "m_bPlacing")) continue;
		local to = KitSpot(team, sentry.GetOrigin(), kind);
		if (to == null || (to - b.GetOrigin()).Length() < 48.0) { arranged[idx] <- b; continue; }
		if (PlayerNear(to, 64.0)) continue;
		arranged[idx] <- b;
		b.SetAbsOrigin(to);
		local d = sentry.GetOrigin() - to;
		b.SetAbsAngles(QAngle(0, atan2(d.y, d.x) * 180.0 / PI, 0));
		Log(NetProps.GetPropString(p, "m_szNetname") + " " + (kind == "D" ? "dispenser" : "teleporter exit") + " -> " + to);
	}
}

function AtlasEngi::PlayerNear(pos, r)
{
	for (local q = null; q = Entities.FindByClassnameWithin(q, "player", pos, r);)
		if (q.IsAlive()) return true;
	return false;
}

function AtlasEngi::FreeFloor(c, size)
{
	if (InNoBuild(c)) return false;
	local h = { start = c + Vector(0, 0, 8), end = c + Vector(0, 0, 9), hullmin = Vector(-size, -size, 0), hullmax = Vector(size, size, 64), mask = MASK_HULL };
	TraceHull(h);
	return !("startsolid" in h && h.startsolid) && h.fraction >= 1.0;
}

function AtlasEngi::KitSpot(team, s, kind)
{
	local near = kind == "D" ? 500.0 : 900.0, size = kind == "D" ? 24.0 : 28.0;
	// what humans did with a sentry around here
	local k = kind + team, best = null, bw = 0.0;
	if (k in humanKit)
		foreach (h in humanKit[k]) {
			local d = (h[0] - s).Length();
			if (d < 64.0 || d > near || h[1] <= bw) continue;
			if (!FreeFloor(h[0], size)) continue;
			best = h[0]; bw = h[1];
		}
	if (best != null) return best;

	// otherwise read the mesh
	local enemy = team == RED ? BLU : RED;
	if (!(team in dist) || !(enemy in dist)) return null;
	local dT = dist[team], dE = dist[enemy];
	local sa = NavMesh.GetNearestNavArea(s, 256.0, false, true);
	if (sa == null || !(sa.GetID() in dT) || !(sa.GetID() in dE)) return null;
	local sT = dT[sa.GetID()], sE = dE[sa.GetID()];
	local rmin = kind == "D" ? 80.0 : 150.0, rmax = kind == "D" ? 240.0 : 480.0, ideal = kind == "D" ? 140.0 : 300.0;
	// where the enemy looks from: areas on their side of the sentry
	local eyes = [], cands = [];
	foreach (id, c in center) {
		local d = (c - s).Length();
		if (d >= rmin && d <= rmax) cands.append(id);
		else if (d > 300.0 && d < 1600.0 && id in dE && dE[id] < sE - 250.0 && eyes.len() < 10 && RandomInt(0, 3) == 0)
			eyes.append(c + Vector(0, 0, 60));
	}
	local top = -1e9;
	foreach (id in cands) {
		if (!(id in dT) || !(id in dE)) continue;
		local a = byId[id], c = center[id];
		if (a.HasAttributeTF(ATTR_SPAWN) || !a.IsFlat() || a.IsDamaging() || a.IsUnderwater()) continue;
		if (dT[id] > sT + 50.0 || fabs(c.z - s.z) > (kind == "D" ? 72.0 : 160.0)) continue;
		if (!FreeFloor(c, size)) continue;
		local seen = 0;
		foreach (e in eyes) if (Clear(e, c + Vector(0, 0, 40))) seen++;
		local hidden = eyes.len() ? 1.0 - seen.tofloat() / eyes.len() : 1.0;
		local back = (dE[id] - sE) / 300.0; if (back > 1.0) back = 1.0;
		local fit = 1.0 - fabs((c - s).Length() - ideal) / ideal;
		local score = 2.0 * hidden + 0.5 * back + fit;
		if (score > top) { top = score; best = c; }
	}
	return best;
}

function AtlasEngi::OwnBuildings(p)
{
	local list = [];
	foreach (cls in ["obj_sentrygun", "obj_dispenser", "obj_teleporter"])
		for (local e = null; e = Entities.FindByClassname(e, cls);)
			if (e.IsValid() && NetProps.GetPropEntity(e, "m_hBuilder") == p) list.append(e);
	return list;
}

function AtlasEngi::EnemyNear(pos, team, range)
{
	for (local i = 1; i <= MaxClients().tointeger(); i++) {
		local q = PlayerInstanceFromIndex(i);
		if (q != null && q.IsAlive() && q.GetTeam() != team && q.GetTeam() > 1 && (q.GetOrigin() - pos).Length() < range) return true;
	}
	return false;
}

// TFBot engineers stand in their home area, so the home must stay with a living sentry or the
// engineer walks off and never repairs or upgrades it. A sentry that sits far from the spot for the
// current objective is torn down once nobody is around (bots cannot carry buildings) and rebuilt there.
function AtlasEngi::Apply(p, rec, team)
{
	local sentry = null;
	local own = OwnBuildings(p);
	foreach (b in own) if (b.IsValid() && b.GetClassname() == "obj_sentrygun" && !NetProps.GetPropBool(b, "m_bCarried")) sentry = b;
	if (sentry == null || (sentry.GetOrigin() - rec.pos).Length() <= RELOCATE) {
		if (p.GetHomeArea() != rec.area) p.SetHomeArea(rec.area);
		if (sentry != null) Arrange(p, team, sentry, own);
		return;
	}
	local sp = sentry.GetOrigin();
	if (!rec.moved && !EnemyNear(sp, team, 1500.0)) {
		foreach (b in own) {
			if (!b.IsValid() || NetProps.GetPropBool(b, "m_bCarried")) continue;
			// the entrance stays at spawn; everything that belonged to the old nest goes
			if (b.GetClassname() == "obj_teleporter" && NetProps.GetPropInt(b, "m_iObjectMode") == 0) continue;
			EntFireByHandle(b, "RemoveHealth", "9999", 0.0, null, null);
		}
		rec.moved = true;
		p.SetHomeArea(rec.area);
		Log(NetProps.GetPropString(p, "m_szNetname") + " rebuilds at " + rec.pos + " (" + rec.key + ")");
		return;
	}
	local here = NavMesh.GetNearestNavArea(sp, 200.0, false, true);
	if (here != null && p.GetHomeArea() != here) p.SetHomeArea(here);
}

// Spots for SourceMod (eternal_mvmred). In MvM the other RED bots wait at atlas_rally_red while no robot
// is out. atlas_defend_red, the best spot for the objective in play, is for maps where that isn't known.
function AtlasEngi::Mark(name, pos)
{
	local m = Entities.FindByName(null, name);
	if (m == null) SpawnEntityFromTable("info_target", { targetname = name, origin = pos });
	else if ((m.GetOrigin() - pos).Length() > 1.0) m.SetAbsOrigin(pos);
}

function AtlasEngi::IsMvM()
{
	local rules = Entities.FindByClassname(null, "tf_gamerules");
	return rules != null && NetProps.GetPropBool(rules, "m_bPlayingMannVsMachine");
}

function AtlasEngi::Assign()
{
	if (RED in dist && BLU in dist && IsMvM()) {
		if (rally == null) rally = Middle(0.65);
		if (rally != null) Mark("atlas_rally_red", rally);
	}
	foreach (team in [RED, BLU]) {
		local objs = objectives[team];
		if (objs.len() == 0) continue;
		if (team == RED && objs[0].key in spots && spots[objs[0].key].len() > 0)
			Mark("atlas_defend_red", spots[objs[0].key][0].pos);
		local engs = Engineers(team);
		local taken = [];
		// engineers already placed for a still-valid objective keep their spot
		foreach (p in engs) {
			local rec = Record(p, team);
			if (rec != null && objs.filter(@(i, o) o.key == rec.key).len() > 0)
				taken.append(rec.pos);
		}
		local slot = 0;
		foreach (p in engs) {
			local idx = p.entindex();
			local rec = Record(p, team);
			if (rec != null && objs.filter(@(i, o) o.key == rec.key).len() > 0) {
				Apply(p, rec, team);
				slot++;
				continue;
			}
			local obj = objs[slot++ % objs.len()];
			if (!(obj.key in spots)) continue;
			// a nest packs teammates' sentries 150-450u from the first one; elsewhere they spread out
			local nest = ("nest" in obj) && obj.nest && taken.len() > 0;
			local pick = [];
			foreach (s in spots[obj.key]) {
				local ok = true, close = !nest;
				foreach (t in taken) {
					local d = (t - s.pos).Length();
					if (d < (nest ? 150.0 : MIN_SPACING)) { ok = false; break; }
					if (d <= 450.0) close = true;
				}
				if (ok && close) pick.append(s);
				if (pick.len() == 3) break;
			}
			if (pick.len() == 0 && nest)
				foreach (s in spots[obj.key]) {
					local ok = true;
					foreach (t in taken) if ((t - s.pos).Length() < MIN_SPACING) { ok = false; break; }
					if (ok) pick.append(s);
					if (pick.len() == 3) break;
				}
			if (pick.len() == 0) continue;
			// weighted 3:2:1 among the best three so rounds differ
			local r = RandomInt(1, pick.len() == 1 ? 3 : pick.len() == 2 ? 5 : 6);
			local s = r <= 3 ? pick[0] : r <= 5 ? pick[1] : pick[2];
			assigned[idx] <- { team = team, uid = UserId(p), key = obj.key, area = s.area, pos = s.pos, moved = false };
			Apply(p, assigned[idx], team);
			taken.append(s.pos);
		}
	}
}

// ---------------------------------------------------------------- scheduling

function AtlasEngi::Plan()
{
	local objs = ReadObjectives();
	local sig = "";
	foreach (team in [RED, BLU]) {
		local sp = SpawnAreas(team);
		local s = sp.len() ? sp.reduce(@(a, b) a + "," + b) : "";
		if (sp.len() == 0) { objectives[team] <- []; continue; }
		if (!(team in spawnSig) || spawnSig[team] != s) {
			queue.append(["dist", team, sp]);
			spots = {};
			mid = null;
			rally = null;
			front = null;
			SaveCache();
		}
		sig += team + ":" + s + ";";
		foreach (o in objs[team]) sig += o.key + ";";
	}
	// dm/tow/vsh and any map without points, carts or flags: hold the middle
	if (!hasObjectives && RED in dist && BLU in dist) {
		if (mid == null) {
			mid = Middle(0.5);
			if (mid != null) Log("no objective entities, holding the middle at " + mid);
		}
		if (mid != null)
			foreach (team in [RED, BLU]) {
				objs[team].append({ key = "mid" + team, pos = mid, mode = "defend" });
				sig += "mid" + team + ";";
			}
	}
	// the hatch is the last stand, so the first engineer meets the robots halfway
	if (RED in dist && BLU in dist && objs[RED].len() > 0 && objs[RED][0].key.find("hatch") == 0) {
		if (front == null) front = Middle(0.5);
		if (front != null) {
			objs[RED].insert(0, { key = "front", pos = front, mode = "defend" });
			sig += "front;";
		}
	}
	objectives = objs;
	if (sig == objSig) return;
	objSig = sig;
	foreach (team in [RED, BLU])
		foreach (o in objs[team])
			if (!(o.key in spots)) queue.append(["score", team, o]);
}

function AtlasEngi::Tick()
{
	if (job != null) {
		stats.slices++;
		try { resume job; } catch (e) { Log("job failed: " + e); job = null; return 0.0; }
		if (job.getstatus() == "dead") job = null;
		return 0.0;
	}
	if (queue.len() > 0) {
		local q = queue.remove(0);
		// distances must exist for both teams before any scoring
		if (q[0] == "score" && (!(RED in dist) || !(BLU in dist))) { queue.append(q); return 0.0; }
		job = q[0] == "dist" ? DijkstraJob(q[1], q[2]) : ScoreJob(q[1], q[2]);
		return 0.0;
	}
	Plan();
	if (queue.len() == 0)
		try { Assign(); } catch (e) { Log("assign failed: " + e); }
	return 1.0;
}

function AtlasEngi::Report()
{
	foreach (k, list in spots) Log("spots " + k + ": " + list.len() + (list.len() ? " best " + list[0].pos : ""));
	foreach (idx, rec in assigned) {
		local p = PlayerInstanceFromIndex(idx);
		if (p != null) Log(NetProps.GetPropString(p, "m_szNetname") + " -> " + rec.key + " " + rec.pos);
	}
	Log("traces " + stats.traces + " slices " + stats.slices);
}

AtlasEngi.Init();
