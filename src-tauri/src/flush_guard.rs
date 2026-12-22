//! Quit/close flush guard.
//!
//! On window close or app exit, Rust emits [`FLUSH_REQUEST_EVENT`] so the frontend can save
//! unsaved notes, and waits for the `flush_done` command or [`FLUSH_TIMEOUT`], whichever comes
//! first. Each request has an id that the reply echoes, so overlapping requests don't answer
//! each other.
//!
//! An exit is held until its flush ends. Once it has, further requests pass straight through,
//! so the re-entrant exit we trigger ourselves does not loop. Closing the main window on macOS
//! only hides it ([`crate::main_window`]) and saves alongside, leaving the next quit to flush
//! again. Elsewhere a close is held like an exit, then closes the window.

use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard};
use std::time::Duration;

use tauri::{AppHandle, Emitter, Manager, RunEvent, Runtime, State, WindowEvent};
use tokio::sync::oneshot;

/// Event the frontend layout listens for.
pub const FLUSH_REQUEST_EVENT: &str = "app://flush-request";
/// Upper bound on how long a close or quit waits for the frontend.
pub const FLUSH_TIMEOUT: Duration = Duration::from_secs(2);
/// Custom menu id for the macOS app-menu Quit item (see [`install_quit_menu`]).
pub const QUIT_MENU_ID: &str = "app-quit";

/// What to do with an incoming close or exit request.
#[derive(Debug, PartialEq, Eq)]
pub enum Decision {
    /// A flush already finished; let the request through.
    Allow,
    /// Hold the request. `start_flush` is false when a flush is already running.
    Prevent { start_flush: bool },
}

/// What a window's close request does.
#[derive(Debug, PartialEq, Eq)]
pub enum CloseAction {
    /// The floating palette only hides (palette_window.rs) and holds nothing to save.
    Ignore,
    /// Hide to the menu bar and save pending edits (macOS).
    Hide,
    /// Hold the close until flushed, then close the window.
    FlushThenClose,
}

pub fn close_action(label: &str, macos: bool) -> CloseAction {
    if label == crate::palette_window::LABEL {
        CloseAction::Ignore
    } else if macos {
        CloseAction::Hide
    } else {
        CloseAction::FlushThenClose
    }
}

/// How a flush ended.
#[derive(Debug, PartialEq, Eq)]
pub enum FlushOutcome {
    /// The frontend called `flush_done`.
    Done,
    /// No reply within the timeout.
    TimedOut,
    /// The event could not be emitted; nothing to wait for.
    EmitFailed,
}

#[derive(Default)]
pub struct FlushGuard {
    flushed: AtomicBool,
    in_progress: AtomicBool,
    last_id: AtomicU64,
    /// Requests awaiting their reply, by id.
    pending: Mutex<HashMap<u64, oneshot::Sender<()>>>,
}

impl FlushGuard {
    /// Never panics on a poisoned lock: the map holds no invariant worth protecting.
    fn slots(&self) -> MutexGuard<'_, HashMap<u64, oneshot::Sender<()>>> {
        self.pending.lock().unwrap_or_else(|e| e.into_inner())
    }

    pub fn decide(&self) -> Decision {
        if self.flushed.load(Ordering::SeqCst) {
            return Decision::Allow;
        }
        let start_flush = self
            .in_progress
            .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
            .is_ok();
        Decision::Prevent { start_flush }
    }

    /// One save request: registers a waiter, calls `emit` with its id and waits for
    /// [`FlushGuard::done`] or `timeout`. Leaves [`FlushGuard::decide`] as it was.
    pub async fn save(&self, emit: impl FnOnce(u64) -> bool, timeout: Duration) -> FlushOutcome {
        let (tx, rx) = oneshot::channel();
        let id = self.last_id.fetch_add(1, Ordering::SeqCst);
        self.slots().insert(id, tx);
        let outcome = if !emit(id) {
            FlushOutcome::EmitFailed
        } else {
            match tokio::time::timeout(timeout, rx).await {
                Ok(Ok(())) => FlushOutcome::Done,
                _ => FlushOutcome::TimedOut,
            }
        };
        self.slots().remove(&id);
        outcome
    }

    /// The flush before an exit: [`FlushGuard::save`], after which every request is allowed
    /// through.
    pub async fn flush(&self, emit: impl FnOnce(u64) -> bool, timeout: Duration) -> FlushOutcome {
        let outcome = self.save(emit, timeout).await;
        self.flushed.store(true, Ordering::SeqCst);
        self.in_progress.store(false, Ordering::SeqCst);
        outcome
    }

    /// Wakes the request `id`. Returns false when it was not waiting.
    pub fn done(&self, id: u64) -> bool {
        match self.slots().remove(&id) {
            Some(tx) => tx.send(()).is_ok(),
            None => false,
        }
    }
}

/// Called by the frontend once it has flushed (or had nothing to flush).
#[tauri::command]
pub fn flush_done(id: u64, guard: State<'_, FlushGuard>) {
    if !guard.done(id) {
        tracing::debug!("flush_done({id}) with no pending flush request");
    }
}

fn emit_request<R: Runtime>(app: &AppHandle<R>, id: u64) -> bool {
    match app.emit(FLUSH_REQUEST_EVENT, id) {
        Ok(()) => true,
        Err(e) => {
            tracing::error!("Flush guard: failed to emit flush request: {}", e);
            false
        }
    }
}

/// Asks the frontend to flush and waits (bounded by [`FLUSH_TIMEOUT`]); afterwards every
/// close or exit request passes straight through. For the paths that end the process.
pub(crate) async fn flush_frontend<R: Runtime>(app: &AppHandle<R>) {
    let Some(guard) = app.try_state::<FlushGuard>() else {
        return;
    };
    let outcome = guard.flush(|id| emit_request(app, id), FLUSH_TIMEOUT).await;
    tracing::info!("Flush guard: {:?}", outcome);
}

/// Asks the frontend to save while the app keeps running; the next quit still flushes.
async fn save_pending<R: Runtime>(app: &AppHandle<R>) {
    let Some(guard) = app.try_state::<FlushGuard>() else {
        return;
    };
    let outcome = guard.save(|id| emit_request(app, id), FLUSH_TIMEOUT).await;
    tracing::info!("Flush guard: saved on close: {:?}", outcome);
}

/// Run-event hook: holds app exit until the frontend has flushed, and handles window close.
pub fn on_run_event<R: Runtime>(app: &AppHandle<R>, event: &RunEvent) {
    match event {
        RunEvent::ExitRequested { code, api, .. } => {
            let Some(guard) = app.try_state::<FlushGuard>() else {
                return;
            };
            if let Decision::Prevent { start_flush } = guard.decide() {
                api.prevent_exit();
                if start_flush {
                    let app = app.clone();
                    let code = code.unwrap_or(0);
                    tauri::async_runtime::spawn(async move {
                        flush_frontend(&app).await;
                        app.exit(code);
                    });
                }
            }
        }
        RunEvent::WindowEvent {
            label,
            event: WindowEvent::CloseRequested { api, .. },
            ..
        } => match close_action(label, cfg!(target_os = "macos")) {
            CloseAction::Ignore => {}
            CloseAction::Hide => {
                api.prevent_close();
                crate::main_window::hide(app);
                let app = app.clone();
                tauri::async_runtime::spawn(async move { save_pending(&app).await });
            }
            CloseAction::FlushThenClose => {
                let Some(guard) = app.try_state::<FlushGuard>() else {
                    return;
                };
                if let Decision::Prevent { start_flush } = guard.decide() {
                    api.prevent_close();
                    if start_flush {
                        flush_then_close(app.clone(), label.clone());
                    }
                }
            }
        },
        _ => {}
    }
}

fn flush_then_close<R: Runtime>(app: AppHandle<R>, label: String) {
    tauri::async_runtime::spawn(async move {
        flush_frontend(&app).await;
        match app.get_webview_window(&label) {
            Some(window) => {
                if let Err(e) = window.destroy() {
                    tracing::error!("Flush guard: failed to close window: {}", e);
                } else if app
                    .webview_windows()
                    .keys()
                    .all(|l| l == crate::palette_window::LABEL)
                {
                    // The hidden palette alone would keep the app running.
                    app.exit(0);
                }
            }
            None => app.exit(0),
        }
    });
}

/// Replaces the native app-menu Quit item with a custom one.
///
/// The native item sends `terminate:`, which tao turns into an unpreventable exit, so ⌘Q
/// would bypass `RunEvent::ExitRequested`. The custom item calls `AppHandle::exit`, which
/// goes through `ExitRequested` and therefore through the flush guard. Only meaningful
/// with the macOS default menu (app submenu first, Quit last); anything else is left as is.
pub fn install_quit_menu<R: Runtime>(app: &AppHandle<R>) -> tauri::Result<()> {
    use tauri::menu::{Menu, MenuItem, MenuItemKind};

    let menu = Menu::default(app)?;
    let Some(MenuItemKind::Submenu(app_menu)) = menu.items()?.into_iter().next() else {
        tracing::warn!("Flush guard: no app submenu; keeping the native Quit item");
        return Ok(());
    };
    let items = app_menu.items()?;
    let quit_index = items.len().checked_sub(1);
    let is_native_quit = matches!(
        items.last(),
        Some(MenuItemKind::Predefined(item))
            if item.text().is_ok_and(|t| t.starts_with("Quit"))
    );
    let (Some(index), true) = (quit_index, is_native_quit) else {
        tracing::warn!("Flush guard: app menu has no trailing Quit item; keeping the menu");
        return Ok(());
    };
    app_menu.remove_at(index)?;
    let quit = MenuItem::with_id(
        app,
        QUIT_MENU_ID,
        format!("Quit {}", app.package_info().name),
        true,
        Some("CmdOrCtrl+Q"),
    )?;
    app_menu.append(&quit)?;
    app.set_menu(menu)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Arc;

    #[test]
    fn first_request_starts_flush_and_later_ones_wait() {
        let guard = FlushGuard::default();
        assert_eq!(guard.decide(), Decision::Prevent { start_flush: true });
        assert_eq!(guard.decide(), Decision::Prevent { start_flush: false });
    }

    #[tokio::test]
    async fn flush_completes_on_done_and_then_allows_reentry() {
        let guard = Arc::new(FlushGuard::default());
        assert_eq!(guard.decide(), Decision::Prevent { start_flush: true });

        let g = guard.clone();
        let outcome = guard
            .flush(
                move |id| {
                    // Frontend replies immediately (no handler registered).
                    tokio::spawn(async move { g.done(id) });
                    true
                },
                Duration::from_secs(5),
            )
            .await;
        assert_eq!(outcome, FlushOutcome::Done);
        // The exit we trigger next (and the updater's after its flush) passes straight through.
        assert_eq!(guard.decide(), Decision::Allow);
        assert_eq!(guard.decide(), Decision::Allow);
    }

    #[tokio::test]
    async fn flush_times_out_without_reply() {
        let guard = FlushGuard::default();
        let started = std::time::Instant::now();
        let outcome = guard.flush(|_| true, Duration::from_millis(50)).await;
        assert_eq!(outcome, FlushOutcome::TimedOut);
        assert!(started.elapsed() < Duration::from_secs(1));
        assert_eq!(guard.decide(), Decision::Allow);
    }

    #[tokio::test]
    async fn emit_failure_skips_the_wait() {
        let guard = FlushGuard::default();
        let started = std::time::Instant::now();
        let outcome = guard.flush(|_| false, Duration::from_secs(5)).await;
        assert_eq!(outcome, FlushOutcome::EmitFailed);
        assert!(started.elapsed() < Duration::from_secs(1));
        assert_eq!(guard.decide(), Decision::Allow);
    }

    #[test]
    fn closing_the_main_window_hides_it_on_macos() {
        assert_eq!(close_action("main", true), CloseAction::Hide);
        assert_eq!(close_action("main", false), CloseAction::FlushThenClose);
        let palette = crate::palette_window::LABEL;
        assert_eq!(close_action(palette, true), CloseAction::Ignore);
        assert_eq!(close_action(palette, false), CloseAction::Ignore);
    }

    #[tokio::test]
    async fn a_save_on_close_leaves_the_next_quit_to_flush() {
        let guard = Arc::new(FlushGuard::default());
        for _ in 0..3 {
            let g = guard.clone();
            let outcome = guard
                .save(
                    move |id| {
                        tokio::spawn(async move { g.done(id) });
                        true
                    },
                    Duration::from_secs(5),
                )
                .await;
            assert_eq!(outcome, FlushOutcome::Done);
        }
        assert_eq!(guard.decide(), Decision::Prevent { start_flush: true });
    }

    #[tokio::test]
    async fn quit_during_a_close_save_waits_for_its_own_reply() {
        let guard = Arc::new(FlushGuard::default());
        let (close_tx, close_rx) = oneshot::channel();
        let close = tokio::spawn({
            let guard = guard.clone();
            async move {
                let emit = |id| close_tx.send(id).is_ok();
                guard.save(emit, Duration::from_secs(5)).await
            }
        });
        let close_id = close_rx.await.unwrap();

        assert_eq!(guard.decide(), Decision::Prevent { start_flush: true });
        let (quit_tx, quit_rx) = oneshot::channel();
        let quit = tokio::spawn({
            let guard = guard.clone();
            async move {
                let emit = |id| quit_tx.send(id).is_ok();
                guard.flush(emit, Duration::from_secs(5)).await
            }
        });
        let quit_id = quit_rx.await.unwrap();

        // The close save's reply must not let the exit through.
        assert!(guard.done(close_id));
        assert_eq!(close.await.unwrap(), FlushOutcome::Done);
        assert_eq!(guard.decide(), Decision::Prevent { start_flush: false });
        assert!(guard.done(quit_id));
        assert_eq!(quit.await.unwrap(), FlushOutcome::Done);
        assert_eq!(guard.decide(), Decision::Allow);
    }

    #[tokio::test]
    async fn replies_without_a_pending_request_are_ignored() {
        let guard = FlushGuard::default();
        assert!(!guard.done(0), "nothing pending");
        // A stale reply must not satisfy the next flush.
        let outcome = guard.flush(|_| true, Duration::from_millis(50)).await;
        assert_eq!(outcome, FlushOutcome::TimedOut);
        assert!(!guard.done(0), "waiter is cleared after the flush");
    }
}
