use std::io::{self, Read};
fn main() {
    let mut source = String::new();
    io::stdin().read_to_string(&mut source).unwrap();
    let mode = std::env::args().nth(1).unwrap_or_default();
    let result = match mode.as_str() {
        "check" => vizor_rust_bridge_guard::check(&source).map(|_| String::new()),
        "guard" => vizor_rust_bridge_guard::guard(&source),
        "project" => vizor_rust_bridge_guard::project(&source),
        _ => Err("Expected check, guard or project".into()),
    };
    match result {
        Ok(output) => print!("{output}"),
        Err(error) => {
            eprintln!("{error}");
            std::process::exit(1);
        }
    }
}
