use super::*;
use crate::commands::{customers, issues, projects, reports, time_entries};

/// The frequent queries, as the app runs them. Extend this when adding one.
const FREQUENT: [(&str, &str); 9] = [
    ("week list", time_entries::LIST_TIME_ENTRIES_SQL),
    ("weekly report", reports::WEEKLY_REPORT_SQL),
    ("monthly report", reports::MONTHLY_REPORT_SQL),
    ("menu bar hours", crate::tray::HOURS_TODAY_SQL),
    ("issues by recent use", issues::LIST_ISSUES_BY_RECENT_SQL),
    ("issues of a project", issues::LIST_ISSUES_SQL),
    ("projects of a customer", projects::LIST_PROJECTS_SQL),
    (
        "entry count of a project",
        time_entries::COUNT_PROJECT_TIME_ENTRIES_SQL,
    ),
    (
        "project count of a customer",
        customers::COUNT_CUSTOMER_PROJECTS_SQL,
    ),
];

/// The steps of `sql`'s plan that read a whole table or index, or build a temporary index.
async fn slow_steps(pool: &sqlx::SqlitePool, sql: &str) -> Vec<String> {
    let steps: Vec<(i64, i64, i64, String)> =
        sqlx::query_as(sqlx::AssertSqlSafe(format!("EXPLAIN QUERY PLAN {sql}")))
            .fetch_all(pool)
            .await
            .unwrap();
    assert!(!steps.is_empty(), "no plan for {sql}");
    steps
        .into_iter()
        .map(|(_, _, _, detail)| detail)
        .filter(|d| d.starts_with("SCAN ") || d.contains("AUTOMATIC"))
        .collect()
}

#[tokio::test]
async fn test_frequent_queries_use_indexes() {
    let pool = crate::test_db().await;
    let mut slow = Vec::new();
    for (name, sql) in FREQUENT {
        for step in slow_steps(&pool, sql).await {
            slow.push(format!("{name}: {step}"));
        }
    }
    assert!(slow.is_empty(), "{slow:#?}");
}

/// Deleting a parent row makes SQLite look up its children by the foreign key, which scans
/// the child table when the column has no index.
#[tokio::test]
async fn test_foreign_key_lookups_use_indexes() {
    let pool = crate::test_db().await;
    let keys: Vec<(String, String)> = sqlx::query_as(
        "SELECT m.name, f.\"from\" FROM sqlite_master m, pragma_foreign_key_list(m.name) f
         WHERE m.type = 'table'",
    )
    .fetch_all(&pool)
    .await
    .unwrap();
    for (table, column) in [
        ("time_entries", "IssueId"),
        ("issues", "ProjectId"),
        ("projects", "CustomerId"),
        ("tasks", "IssueId"),
        ("tasks", "NoteId"),
    ] {
        assert!(
            keys.contains(&(table.to_string(), column.to_string())),
            "{table}.{column} is not a foreign key"
        );
    }
    let mut slow = Vec::new();
    for (table, column) in keys {
        // The lookup SQLite documents for foreign key actions (foreignkeys.html, section 3).
        let sql = format!("SELECT rowid FROM {table} WHERE {column} = ?");
        for step in slow_steps(&pool, &sql).await {
            slow.push(format!("{table}.{column}: {step}"));
        }
    }
    assert!(slow.is_empty(), "{slow:#?}");
}
