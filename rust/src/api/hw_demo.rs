//! The hardware-wallet key switch demo in `rust/hw_demo`. Only builds with the
//! `hw-demo` feature carry it; any other build answers with an error. Calls run
//! on the bridge's worker pool, so proving doesn't block the UI.

#[cfg(not(feature = "hw-demo"))]
const NOT_BUILT: &str = "this build doesn't include the hardware wallet demo";

/// Opens the demo saved in `dir`, or starts one there, and returns its snapshot as
/// JSON. The first call compiles the circuits, which takes a while.
pub fn hw_demo_open(dir: String) -> Result<String, String> {
    #[cfg(feature = "hw-demo")]
    return hw_demo::session::open(&dir);
    #[cfg(not(feature = "hw-demo"))]
    {
        let _ = dir;
        Err(NOT_BUILT.into())
    }
}

/// Runs one demo action, such as `key_switch` or `device_confirm`, and returns the
/// new snapshot as JSON.
pub fn hw_demo_run(action: String) -> Result<String, String> {
    #[cfg(feature = "hw-demo")]
    return hw_demo::session::run(&action);
    #[cfg(not(feature = "hw-demo"))]
    {
        let _ = action;
        Err(NOT_BUILT.into())
    }
}
