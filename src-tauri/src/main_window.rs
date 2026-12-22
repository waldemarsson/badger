//! The main window. On macOS closing it only hides it (`flush_guard::close_action`), so the
//! reminder scheduler, the menu-bar item and the global shortcut keep running; the Dock, the
//! menu bar, notifications and the floating palette bring the same window back.

use std::sync::atomic::{AtomicBool, Ordering};

use tauri::{AppHandle, Manager, RunEvent, Runtime};

pub const LABEL: &str = "main";

/// A hide waiting for the window to leave full screen.
static HIDE_AFTER_FULL_SCREEN: AtomicBool = AtomicBool::new(false);

fn step(what: &str, result: tauri::Result<()>) {
    if let Err(e) = result {
        tracing::debug!("Main window: {} failed: {}", what, e);
    }
}

/// Hides the window. A full-screen window leaves full screen first, because hiding it in place
/// leaves a blank Space behind; [`observe_full_screen_exit`] hides it once it is out.
pub fn hide<R: Runtime>(app: &AppHandle<R>) {
    let Some(window) = app.get_webview_window(LABEL) else {
        return;
    };
    if window.is_fullscreen().unwrap_or(false) {
        HIDE_AFTER_FULL_SCREEN.store(true, Ordering::SeqCst);
        step("leave full screen", window.set_fullscreen(false));
    } else {
        hide_now(app);
    }
}

fn hide_now<R: Runtime>(app: &AppHandle<R>) {
    let Some(window) = app.get_webview_window(LABEL) else {
        return;
    };
    step("hide", window.hide());
    // Also hide the app (like ⌘H), so the app behind gets the keyboard back and Badger is not
    // frontmost: macOS shows no notification banner for the frontmost app.
    #[cfg(target_os = "macos")]
    step("hide app", app.hide());
}

/// Shows, unminimizes and focuses the window.
pub fn show<R: Runtime>(app: &AppHandle<R>) {
    HIDE_AFTER_FULL_SCREEN.store(false, Ordering::SeqCst);
    let Some(window) = app.get_webview_window(LABEL) else {
        return;
    };
    // A hidden app's windows can't be focused.
    #[cfg(target_os = "macos")]
    step("show app", app.show());
    step("show", window.show());
    step("unminimize", window.unminimize());
    step("focus", window.set_focus());
}

/// Run-event hook: a Dock click brings the hidden (or minimized) window back.
pub fn on_run_event<R: Runtime>(app: &AppHandle<R>, event: &RunEvent) {
    // Not `has_visible_windows`: that also counts the floating palette.
    #[cfg(target_os = "macos")]
    if let RunEvent::Reopen { .. } = event {
        let visible = app
            .get_webview_window(LABEL)
            .is_some_and(|w| w.is_visible().unwrap_or(false));
        if !visible {
            show(app);
        }
    }
    #[cfg(not(target_os = "macos"))]
    let _ = (app, event);
}

/// Finishes a [`hide`] that had to leave full screen first. Tauri has no event for that, so
/// this observes AppKit's notification; only the main window goes full screen. Call once, on
/// the main thread.
#[cfg(target_os = "macos")]
pub fn observe_full_screen_exit(app: &AppHandle) {
    use tauri_nspanel::objc2::rc::Retained;
    use tauri_nspanel::objc2::{define_class, msg_send, sel, AnyThread, DefinedClass};
    use tauri_nspanel::objc2_app_kit::NSWindowDidExitFullScreenNotification;
    use tauri_nspanel::objc2_foundation::{NSNotification, NSNotificationCenter, NSObject};

    define_class!(
        #[unsafe(super(NSObject))]
        #[ivars = AppHandle]
        struct FullScreenObserver;

        impl FullScreenObserver {
            #[unsafe(method(didExitFullScreen:))]
            fn did_exit_full_screen(&self, _: &NSNotification) {
                if HIDE_AFTER_FULL_SCREEN.swap(false, Ordering::SeqCst) {
                    hide_now(self.ivars());
                }
            }
        }
    );

    let this = FullScreenObserver::alloc().set_ivars(app.clone());
    // SAFETY: NSObject's designated initializer.
    let observer: Retained<FullScreenObserver> = unsafe { msg_send![super(this), init] };
    // SAFETY: the selector takes the one NSNotification argument it is sent with.
    unsafe {
        NSNotificationCenter::defaultCenter().addObserver_selector_name_object(
            &observer,
            sel!(didExitFullScreen:),
            Some(NSWindowDidExitFullScreenNotification),
            None,
        );
    }
    // The notification center doesn't retain observers, and this one lives as long as the app.
    std::mem::forget(observer);
}
