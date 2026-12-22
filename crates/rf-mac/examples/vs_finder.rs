//! The numbers in the README's "Deep Files vs Finder": Deep Files' Rust core against what macOS
//! does for the same job, on the same files, warm cache, best of `rounds` (the two take turns
//! going first). See scripts/bench-vs-finder.sh, which makes the test files and runs this.
//! `cargo run --release --manifest-path crates/rf-mac/Cargo.toml --example vs_finder -- <work-dir> <tree> <rounds>`

use std::path::Path;
use std::process::{Command, Stdio};
use std::time::Instant;

use rf_mac::{Archive, Folder, SearchJob, SortColumn, folder_size_with};

fn secs(f: &mut dyn FnMut()) -> f64 {
    let t = Instant::now();
    f();
    t.elapsed().as_secs_f64()
}

fn run(cmd: &str, args: &[&str]) {
    let ok = Command::new(cmd).args(args).stdout(Stdio::null()).stderr(Stdio::null()).status().is_ok_and(|s| s.success());
    assert!(ok, "{cmd} {args:?} failed");
}

/// Best time of each, taking turns, after one warm-up round.
fn race(label: &str, rounds: usize, ours: impl FnMut(), theirs: Vec<(&str, Box<dyn FnMut() + '_>)>) {
    race_after(label, rounds, || {}, ours, theirs);
}

/// `race`, with `reset` run before each of their turns and left out of the time.
fn race_after(
    label: &str, rounds: usize, mut reset: impl FnMut(), mut ours: impl FnMut(), mut theirs: Vec<(&str, Box<dyn FnMut() + '_>)>,
) {
    ours();
    for (_, f) in theirs.iter_mut() {
        reset();
        f();
    }
    let mut best_ours = f64::MAX;
    let mut best_theirs = vec![f64::MAX; theirs.len()];
    for r in 0..rounds {
        if r % 2 == 0 {
            best_ours = best_ours.min(secs(&mut ours));
        }
        for (i, (_, f)) in theirs.iter_mut().enumerate() {
            reset();
            best_theirs[i] = best_theirs[i].min(secs(f.as_mut()));
        }
        if r % 2 == 1 {
            best_ours = best_ours.min(secs(&mut ours));
        }
    }
    println!("{label}");
    println!("  Deep Files            {:>9.1} ms", best_ours * 1e3);
    for (i, (name, _)) in theirs.iter().enumerate() {
        println!("  {name:<21} {:>9.1} ms   ({:.1}x)", best_theirs[i] * 1e3, best_theirs[i] / best_ours);
    }
}

fn main() {
    let mut a = std::env::args().skip(1);
    let work = a.next().expect("work dir");
    let tree = a.next().expect("tree");
    let rounds: usize = a.next().expect("rounds").parse().unwrap();
    let w = Path::new(&work);

    // ls, du, find and ditto are separate programs and Deep Files' core is called in-process, so
    // what it costs just to start a program is printed first: subtract it for a like-for-like time.
    let mut start = f64::MAX;
    for _ in 0..rounds.max(20) {
        start = start.min(secs(&mut || run("/usr/bin/true", &[])));
    }
    println!("Starting a program (/usr/bin/true)  {:>9.1} ms\n", start * 1e3);

    for n in ["10000", "100000"] {
        let dir = w.join(format!("files-{n}"));
        let d = dir.to_str().unwrap().to_string();
        let script = format!("tell application \"Finder\" to get name of every item of (POSIX file \"{d}\" as alias)");
        let mut theirs: Vec<(&str, Box<dyn FnMut()>)> = vec![("ls -l", Box::new(|| run("ls", &["-l", &d])))];
        if n == "10000" {
            theirs.push(("Finder (AppleScript)", Box::new(move || run("osascript", &["-e", &script]))));
        }
        race(&format!("List and sort a folder of {n} files"), rounds, || {
            Folder::open(d.clone(), SortColumn::Name, true, true, false).unwrap();
        }, theirs);
    }

    race(&format!("Size of a folder ({tree})"), rounds, || {
        folder_size_with(tree.clone(), false);
    }, vec![("du -sk", Box::new(|| run("du", &["-sk", &tree])))]);

    race("Find every file named *readme* in it", rounds, || {
        let job = SearchJob::start(tree.clone(), "readme".into(), false);
        while !job.is_done() {
            std::thread::sleep(std::time::Duration::from_micros(200));
        }
    }, vec![
        ("find -iname", Box::new(|| run("find", &[&tree, "-iname", "*readme*"]))),
        ("Spotlight (mdfind)", Box::new(|| run("mdfind", &["-onlyin", &tree, "-name", "readme"]))),
    ]);

    let zip = w.join("tree.zip").to_str().unwrap().to_string();
    let out = w.join("unzipped").to_str().unwrap().to_string();
    // the last round's files are deleted before the clock starts: Finder doesn't have to do that
    race_after("Open a zip to look inside", rounds, || {
        let _ = std::fs::remove_dir_all(&out);
    }, || {
        Archive::open(zip.clone(), None).unwrap();
    }, vec![("Finder unzips (ditto)", Box::new(|| {
        run("ditto", &["-x", "-k", &zip, &out]);
    }))]);
    let _ = std::fs::remove_dir_all(&out);
}
