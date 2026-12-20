use anyhow::{anyhow, Context, Result};
use serde::{Deserialize, Serialize};
use sqlparser::ast::{ObjectType, Statement};
use sqlparser::dialect::{GenericDialect, PostgreSqlDialect};
use sqlparser::parser::Parser;
use std::env;
use std::fs;

#[derive(Deserialize)]
struct QueryCase {
    sql: String,
    dialect: String,
}

#[derive(Serialize)]
struct ParseResult {
    sql: String,
    dialect: String,
    ok: bool,
    stmt_kind: Option<String>,
    error: Option<String>,
}

fn statement_kind(stmt: &Statement) -> String {
    match stmt {
        Statement::Query(_) => "query".to_string(),
        Statement::CreateTable(_) => "create_table".to_string(),
        Statement::CreateView(_) => "create_view".to_string(),
        Statement::Drop { object_type, .. } => match object_type {
            ObjectType::Table => "drop_table".to_string(),
            ObjectType::View => "drop_view".to_string(),
            _ => "drop_other".to_string(),
        },
        Statement::Insert(_) => "insert".to_string(),
        Statement::Delete(_) => "delete".to_string(),
        Statement::Explain { .. } => "explain".to_string(),
        Statement::Copy { .. } => "copy".to_string(),
        Statement::ShowTables { .. }
        | Statement::ShowColumns { .. }
        | Statement::ShowFunctions { .. }
        | Statement::ShowVariable { .. } => "show".to_string(),
        Statement::ExplainTable { .. } => "describe".to_string(),
        Statement::Set(_) => "set".to_string(),
        other => format!("other:{:?}", std::mem::discriminant(other)),
    }
}

fn parse_one(sql: &str, dialect_name: &str) -> Result<String> {
    let stmts = match dialect_name {
        "postgres" => Parser::parse_sql(&PostgreSqlDialect {}, sql)?,
        "generic" => Parser::parse_sql(&GenericDialect {}, sql)?,
        other => return Err(anyhow!("unknown dialect: {}", other)),
    };
    if stmts.len() != 1 {
        return Err(anyhow!("expected 1 statement, got {}", stmts.len()));
    }
    Ok(statement_kind(&stmts[0]))
}

fn main() -> Result<()> {
    let args: Vec<String> = env::args().collect();
    if args.len() != 2 {
        return Err(anyhow!("Usage: sqlparser_interop_rs <queries.json>"));
    }
    let raw = fs::read_to_string(&args[1])
        .with_context(|| format!("reading queries JSON from {}", args[1]))?;
    let cases: Vec<QueryCase> = serde_json::from_str(&raw)?;

    let mut out = Vec::with_capacity(cases.len());
    for c in cases {
        match parse_one(&c.sql, &c.dialect) {
            Ok(kind) => out.push(ParseResult {
                sql: c.sql,
                dialect: c.dialect,
                ok: true,
                stmt_kind: Some(kind),
                error: None,
            }),
            Err(e) => out.push(ParseResult {
                sql: c.sql,
                dialect: c.dialect,
                ok: false,
                stmt_kind: None,
                error: Some(e.to_string()),
            }),
        }
    }

    println!("{}", serde_json::to_string(&out)?);
    Ok(())
}
