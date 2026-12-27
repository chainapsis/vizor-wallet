//! Records which revisions of the pinned crates this build links, so the demo can
//! show them. The pins themselves live in `rust/Cargo.toml`.

use std::{env, fs, path::Path};

/// Emits `HW_DEMO_PINS`: one `name version source` line per pinned crate, read from
/// the workspace lockfile.
fn main() {
    let lock = Path::new(&env::var("CARGO_MANIFEST_DIR").unwrap()).join("../Cargo.lock");
    println!("cargo:rerun-if-changed={}", lock.display());
    let text = fs::read_to_string(&lock).unwrap_or_default();
    let mut pins = Vec::new();
    for package in text.split("[[package]]") {
        let field = |key: &str| {
            package
                .lines()
                .find_map(|line| line.strip_prefix(&format!("{key} = \"")))
                .map(|value| value.trim_end_matches('"').to_string())
        };
        let Some(name) = field("name") else { continue };
        let source = field("source").unwrap_or_else(|| "path".into());
        // The wallet also links crates.io releases of these.
        if source.starts_with("git+")
            && matches!(
                name.as_str(),
                "zakura-orchard"
                    | "zakura-halo2-proofs"
                    | "zakura-halo2-gadgets"
                    | "zakura-hinoki"
                    | "zakura-primitives"
            )
        {
            let version = field("version").unwrap_or_default();
            pins.push(format!("{name} {version} {source}"));
        }
    }
    println!("cargo:rustc-env=HW_DEMO_PINS={}", pins.join(";"));
}
