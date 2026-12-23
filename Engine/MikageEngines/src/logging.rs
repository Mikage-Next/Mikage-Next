// SPDX-License-Identifier: GPL-3.0-or-later
//! The one `log` logger of the library. Siglus, FVP, YU-RIS and SoftPAL each
//! install a logger of their own when they are alone in a library; here the
//! first one would take the records of all of them, so the app sets this one
//! before anything else and every record says which engine it is from.

use std::ffi::{c_char, CStr, CString};
use std::sync::{Once, PoisonError, RwLock};

use log::{Level, LevelFilter, Log, Metadata, Record};

/// `engine` is `Siglus`, `FVP`, `YURIS`, `SOFTPAL` or `Engines` (a crate
/// several of them use, such as wgpu, or a panic). `level` is 1 error, 2
/// warning, 3 information. The strings are UTF-8 and valid during the call,
/// which can come from any thread.
pub type LogCallback = extern "C" fn(
    engine: *const c_char,
    level: i32,
    target: *const c_char,
    message: *const c_char,
);

static CALLBACK: RwLock<Option<LogCallback>> = RwLock::new(None);

struct Router;
static ROUTER: Router = Router;

/// The engine a record's target belongs to, and the least severe level
/// wanted from it: Siglus and FVP log per frame at `Info`.
fn route(target: &str) -> (&'static CStr, LevelFilter) {
    let krate = target.split("::").next().unwrap_or_default();
    let starts = |prefixes: &[&str]| prefixes.iter().any(|prefix| krate.starts_with(prefix));
    // YU-RIS names its targets by hand, with dashes.
    if starts(&["yu-", "yu_", "yuris"]) {
        (c"YURIS", LevelFilter::Info)
    } else if starts(&["sena", "pal_"]) {
        (c"SOFTPAL", LevelFilter::Info)
    } else if starts(&["siglus", "shion_xfile"]) {
        (c"Siglus", LevelFilter::Warn)
    } else if starts(&["rfvp"]) {
        (c"FVP", LevelFilter::Warn)
    } else {
        (c"Engines", LevelFilter::Warn)
    }
}

fn send(engine: &CStr, level: Level, target: &str, message: &str) {
    // Copied out, so the app is called without the lock held.
    let callback = *CALLBACK.read().unwrap_or_else(PoisonError::into_inner);
    let Some(callback) = callback else { return };
    let text = |s: &str| CString::new(s.replace('\0', " ")).unwrap_or_default();
    let (target, message) = (text(target), text(message));
    callback(engine.as_ptr(), level as i32, target.as_ptr(), message.as_ptr());
}

impl Log for Router {
    fn enabled(&self, metadata: &Metadata) -> bool {
        metadata.level() <= route(metadata.target()).1
    }

    fn log(&self, record: &Record) {
        let (engine, limit) = route(record.target());
        if record.level() <= limit {
            send(engine, record.level(), record.target(), &record.args().to_string());
        }
    }

    fn flush(&self) {}
}

/// Sends the engines' log records, and panics, to `callback`; NULL stops
/// them. Call it before any engine's own function: the first logger set in a
/// process stays.
#[no_mangle]
pub extern "C" fn mikage_engines_set_log_callback(callback: Option<LogCallback>) {
    static INSTALL: Once = Once::new();
    *CALLBACK.write().unwrap_or_else(PoisonError::into_inner) = callback;
    INSTALL.call_once(|| {
        if log::set_logger(&ROUTER).is_err() {
            return;
        }
        let previous = std::panic::take_hook();
        std::panic::set_hook(Box::new(move |info| {
            send(c"Engines", Level::Error, "panic", &info.to_string());
            previous(info);
        }));
    });
    log::set_max_level(if callback.is_some() { LevelFilter::Info } else { LevelFilter::Off });
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    static SEEN: Mutex<Vec<(String, i32, String, String)>> = Mutex::new(Vec::new());

    extern "C" fn collect(engine: *const c_char, level: i32, target: *const c_char, message: *const c_char) {
        // SAFETY: the router passes NUL-terminated strings.
        let text = |p| unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned();
        SEEN.lock().unwrap().push((text(engine), level, text(target), text(message)));
    }

    extern "C" fn unused(_: i32, _: *const c_char, _: *const c_char, _: *mut std::ffi::c_void) {
        panic!("the engine's own logger was installed");
    }

    #[test]
    fn every_engine_is_named() {
        mikage_engines_set_log_callback(Some(collect));
        // An engine's own setter must not take over.
        yuris_mobile::yuris_set_log_callback(Some(unused), std::ptr::null_mut(), 3);
        log::warn!(target: "siglus_scene_vm::vm", "a");
        log::info!(target: "siglus_scene_vm::vm", "per-frame");
        log::error!(target: "rfvp::script", "b");
        log::info!(target: "yu-kernel", "c");
        log::info!(target: "pal_vm::vm", "d");
        log::info!(target: "wgpu_core::device", "chatter");
        log::warn!(target: "wgpu_core::device", "e");
        let _ = std::panic::catch_unwind(|| panic!("boom"));
        mikage_engines_set_log_callback(None);
        log::error!(target: "rfvp", "after");

        let seen = SEEN.lock().unwrap();
        let short: Vec<_> = seen.iter().map(|(e, l, _, m)| (e.as_str(), *l, m.lines().last().unwrap())).collect();
        assert_eq!(
            short,
            [("Siglus", 2, "a"), ("FVP", 1, "b"), ("YURIS", 3, "c"), ("SOFTPAL", 3, "d"), ("Engines", 2, "e"), ("Engines", 1, "boom")]
        );
    }
}
