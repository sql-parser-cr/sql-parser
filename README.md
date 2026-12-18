# querious-sqlparser

Standalone pure-Crystal Pratt and recursive-descent SQL lexer, AST, and multi-dialect parser for Querious—playing the same role as Rust's `sqlparser-rs` in the Apache DataFusion ecosystem.

## Features

- **Pluggable SQL dialects:** Ships with `AnsiDialect`, `PostgresDialect`, and `StreamingDialect` behind the `SqlDialect` interface for dialect-specific quoting, operators, and keywords.
- **Rich SQL grammar:** Parses `SELECT` (CTEs, joins, subqueries, `GROUP BY`, `HAVING`, `QUALIFY`, `WINDOW` / `OVER`, `UNION`/`INTERSECT`/`EXCEPT`, `ORDER BY`, `LIMIT`/`OFFSET`), DML (`INSERT`, `UPDATE`, `DELETE`), DDL (`CREATE TABLE` / `EXTERNAL TABLE` / `VIEW`), `COPY`, and `EXPLAIN [ANALYZE | VERBOSE]`.
- **Streaming & semi-structured extensions:** Native AST support for `EMIT CHANGES`, streaming window table-valued functions (`TUMBLE`, `HOP`), `INTERVAL` literals, array/struct subscripts, and PostgreSQL/JSON `->` / `->>` operators.
- **Precise source spans:** Tracks line, column, and byte offset (`Span`) on every `Token` and raises structured `ParseError`s on invalid syntax.
- **Minimal dependencies:** Depends only on `querious-columnar` for shared `DataType`, `ScalarValue`, and `TableReference` primitives.

## Installation

Add this to your application's `shard.yml`:

```yaml
dependencies:
  querious-sqlparser:
    github: querious-cr/sqlparser
    branch: main
```

No external native libraries are required.

## Quick Example

```crystal
require "querious-sqlparser"

sql = <<-SQL
  SELECT region, SUM(amount) AS total
  FROM sales
  WHERE payload->>'tier' = 'pro'
  GROUP BY region
  EMIT CHANGES
SQL

stmt = Querious::SQL::Parser.parse(sql, dialect: Querious::SQL::StreamingDialect.new)
puts stmt.class # => Querious::SQL::SelectStatement
```

## Testing & Benchmarking

```bash
crystal spec
crystal spec -Dexecution_context
crystal run --release -Dexecution_context bench/benchmark.cr
```
