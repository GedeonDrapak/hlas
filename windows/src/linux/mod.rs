//! Headless Linux entry point. Desktop integration is not implemented yet.

mod cli;
pub mod hotkey;
pub mod inject;
pub mod overlay;
pub mod platform;
pub mod ui;

pub fn main() -> i32 {
    let args: Vec<String> = std::env::args().collect();
    if args.len() == 1 {
        eprintln!("desktop mode is not implemented on Linux yet, see --help");
        return 2;
    }
    cli::run(&args)
}
