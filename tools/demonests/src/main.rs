//! Reads STV demos and prints where engineers kept their buildings, weighted by how long each one
//! stood finished: "<kind> <team> <x> <y> <z> <seconds>", kind S sentry, D dispenser,
//! E teleporter entrance, X teleporter exit. tools/demo-nests.py merges the output per map.

use std::collections::HashMap;
use std::env;
use std::fs;

use tf_demo_parser::demo::data::game_state::Building;
use tf_demo_parser::demo::parser::analyser::Team;
use tf_demo_parser::demo::parser::gamestateanalyser::GameStateAnalyser;
use tf_demo_parser::{Demo, DemoParser};

struct Kept {
    kind: char,
    team: &'static str,
    pos: (f32, f32, f32),
    secs: f32,
}

fn main() {
    for path in env::args().skip(1) {
        if let Err(e) = run(&path) {
            eprintln!("{path}: {e}");
        }
    }
}

fn run(path: &str) -> Result<(), Box<dyn std::error::Error>> {
    let file = fs::read(path)?;
    let demo = Demo::new(&file);
    let (_, mut ticker) = DemoParser::new_with_analyser(demo.get_stream(), GameStateAnalyser::new()).ticker()?;
    let mut kept: HashMap<u32, Kept> = HashMap::new();
    let mut last_tick: Option<u32> = None;
    while let Some(tick) = ticker.next()? {
        let state = tick.state;
        let now = u32::from(state.tick);
        let dt = match last_tick {
            Some(t) if now > t => (now - t) as f32 * state.interval_per_tick,
            _ => 0.0,
        };
        last_tick = Some(now);
        if dt <= 0.0 || dt > 1.0 {
            continue;
        }
        for (id, b) in &state.buildings {
            if b.construction_progress() < 1.0 || b.health() == 0 {
                continue;
            }
            let kind = match b {
                Building::Sentry(s) if !s.is_mini => 'S',
                Building::Sentry(_) => continue,
                Building::Dispenser(_) => 'D',
                Building::Teleporter(t) if t.is_entrance => 'E',
                Building::Teleporter(_) => 'X',
                _ => continue,
            };
            let team = match b.team() {
                Team::Red => "red",
                Team::Blue => "blue",
                _ => continue,
            };
            let p = b.position();
            // an entity index is reused after a building dies: a new spot starts a new record
            let key = u32::from(*id) * 1000 + (kind as u32);
            let e = kept.entry(key).or_insert(Kept { kind, team, pos: (p.x, p.y, p.z), secs: 0.0 });
            let moved = (e.pos.0 - p.x).abs() + (e.pos.1 - p.y).abs() + (e.pos.2 - p.z).abs() > 64.0;
            if moved {
                print_kept(e);
                *e = Kept { kind, team, pos: (p.x, p.y, p.z), secs: 0.0 };
            }
            e.secs += dt;
        }
    }
    for e in kept.values() {
        print_kept(e);
    }
    Ok(())
}

fn print_kept(e: &Kept) {
    if e.secs >= 10.0 {
        println!("{} {} {:.0} {:.0} {:.0} {:.1}", e.kind, e.team, e.pos.0, e.pos.1, e.pos.2, e.secs);
    }
}
