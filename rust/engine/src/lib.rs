//! Everything the Comic apps share: opening comics, finding panels, the library and its web pages.
//! Comics are only ever read, never written.
pub mod api;
pub mod book;
pub mod http;
pub mod library;
pub mod look;
pub mod names;
pub mod panels;
pub mod password;
pub mod picture;
pub mod reader;
mod zip;

pub type Result<T> = std::result::Result<T, String>;

/// A mutex that carries on if a thread broke while holding it: one bad comic must not stop the rest.
pub(crate) fn lock<T: ?Sized>(m: &std::sync::Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// Damaged files can break the code that unpacks them. That is an error like any other.
pub(crate) fn guarded<T>(f: impl FnOnce() -> Result<T>) -> Result<T> {
    std::panic::catch_unwind(std::panic::AssertUnwindSafe(f)).unwrap_or_else(|_| Err("This file is damaged".into()))
}
