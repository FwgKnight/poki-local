//! Headless Project Poki command entry point for Windows. Status: IMPLEMENTED_UNVERIFIED.
//! It builds and runs its unit tests on Linux; it has never run on a real Windows PC.

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let (code, output) = poki_cli::run(&args);
    if code == 0 {
        println!("{output}");
    } else {
        eprintln!("{output}");
    }
    std::process::exit(code);
}
