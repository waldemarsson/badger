//! iCloud Sync: tasks, reminders, notes, folders, handovers, the scratchpad and synced
//! settings, through CloudKit's private database (`shared/BadgerCloudKit`). See
//! `docs/architecture.md` (iCloud Sync).
pub mod engine;
pub mod records;
pub mod runner;
pub mod swift;
pub mod transport;

#[cfg(test)]
pub mod fake;
#[cfg(test)]
mod tests;
