//! The app's memory, as iOS and macOS count it against an app's limit.

#[cfg(target_vendor = "apple")]
extern "C" {
    fn proc_pid_rusage(pid: i32, flavor: i32, info: *mut u64) -> i32;
    fn proc_reset_footprint_interval(pid: i32) -> i32;
}

/// Starts a new measurement for [`peak`].
pub fn reset() {
    #[cfg(target_vendor = "apple")]
    // SAFETY: it only takes a process id.
    unsafe {
        proc_reset_footprint_interval(std::process::id() as i32);
    }
}

/// The most the app has used since [`reset`], in MB, on a platform that says.
pub fn peak() -> Option<u64> {
    #[cfg(target_vendor = "apple")]
    {
        // `rusage_info_v4` is a 16 byte UUID and 35 `u64` fields, the last but one of them
        // `ri_interval_max_phys_footprint`.
        const FLAVOR: i32 = 4;
        let mut info = [0; 37];
        // SAFETY: the buffer is as long as the struct this flavor fills.
        let failed =
            unsafe { proc_pid_rusage(std::process::id() as i32, FLAVOR, info.as_mut_ptr()) != 0 };
        (!failed).then_some(info[35] / 1_000_000)
    }
    #[cfg(not(target_vendor = "apple"))]
    None
}
