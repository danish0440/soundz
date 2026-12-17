//! `soundz-cli`: SoundZ without a window. See the library crate for the commands.

#![deny(clippy::unwrap_used, clippy::expect_used, clippy::panic, clippy::unimplemented, clippy::todo, clippy::unreachable)]

fn main() {
    let args: Vec<std::ffi::OsString> = std::env::args_os().skip(1).collect();
    // A plugin-scan helper started by this program (`soundz_vst3_host::isolated`): answer and exit.
    if let Some(code) = soundz_vst3_host::isolated::worker_main(&args).or_else(|| soundz_clap_host::isolated::worker_main(&args)) {
        std::process::exit(code);
    }
    // Scan VST3 and CLAP plugins in helper copies of this program, so a plugin that crashes while it
    // loads is skipped instead of aborting the command (no cache: the CLI has no settings folder).
    if let Ok(exe) = std::env::current_exe() {
        soundz_vst3_host::isolated::enable(exe.clone(), None);
        soundz_clap_host::isolated::enable(exe, None);
    }
    soundz_cli::logger::install();
    // `args_os`, not `args`: a non-Unicode argument must reach clap, not panic before anything is printed.
    let code = soundz_cli::run(std::env::args_os().skip(1), &mut std::io::stdout(), &mut std::io::stderr());
    // The subcommand's engine and its plugin instances are gone by now. This is process teardown,
    // so it lives here and not in `run`, which tests call many times in one process.
    soundz_engine::shutdown_plugin_hosts();
    std::process::exit(code);
}
