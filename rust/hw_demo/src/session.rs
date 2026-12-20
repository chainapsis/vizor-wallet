//! One demo per process, for the app's bridge. Every call returns the snapshot as
//! JSON.

use std::{
    fs,
    path::{Path, PathBuf},
    sync::Mutex,
};

use crate::Demo;

/// The open demo and the folder it saves to.
static SESSION: Mutex<Option<(Demo, PathBuf)>> = Mutex::new(None);

/// Opens the demo saved in `dir`, or starts one there, compiling the circuits on
/// first use. Returns its snapshot.
pub fn open(dir: &str) -> Result<String, String> {
    let mut session = SESSION.lock().map_err(|_| "demo lock poisoned")?;
    if session.is_none() {
        fs::create_dir_all(dir).map_err(|error| error.to_string())?;
        *session = Some((Demo::open(Some(Path::new(dir)))?, PathBuf::from(dir)));
    }
    let (demo, _) = session.as_ref().expect("opened");
    Ok(demo.snapshot().to_string())
}

/// Runs `action` and returns the new snapshot. `reset` deletes the saved demo and
/// starts a new one.
pub fn run(action: &str) -> Result<String, String> {
    let mut session = SESSION.lock().map_err(|_| "demo lock poisoned")?;
    let (demo, dir) = session.as_mut().ok_or("open the demo first")?;
    if action == "reset" {
        let _ = fs::remove_file(dir.join("hw-demo-state.json"));
        *demo = Demo::open(Some(dir))?;
    } else {
        demo.run(action);
    }
    Ok(demo.snapshot().to_string())
}
