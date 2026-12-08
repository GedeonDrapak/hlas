//! Use the same file transcription and model download path as Windows.

pub fn run(args: &[String]) -> i32 {
    if crate::app::cli::wants_cli(args) {
        crate::app::cli::run(args)
    } else {
        eprintln!("unknown command, see --help");
        2
    }
}
