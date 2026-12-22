# sql-parser

Standalone, zero-dependency pure-Crystal Pratt and recursive-descent SQL lexer, AST, and multi-dialect parser—the Crystal counterpart to Rust's `sqlparser-rs`.

## Features

- **Zero dependencies:** Pure Crystal standard library only, with self-contained AST, `DataType`, `TableReference`, `BinaryOp`, `JoinType`, and `EmitMode` definitions under `SqlParser`.
- **Pluggable SQL dialects:** Ships with `AnsiDialect`, `PostgresDialect`, and `StreamingDialect` behind the `SqlDialect` interface for dialect-specific quoting, operators, and keywords.
- **Rich SQL grammar:** Parses `SELECT` (CTEs / `WITH RECURSIVE`, joins including `USING`/`NATURAL`/`LEFT SEMI`/`LEFT ANTI`/`CROSS`, subqueries, `VALUES`, `UNNEST`, table functions, `GROUP BY` with `ROLLUP`/`CUBE`/`GROUPING SETS`, `HAVING`, `WINDOW` / `OVER` with frame bounds, `FILTER`, `WITHIN GROUP`, `UNION`/`INTERSECT`/`EXCEPT`, `ORDER BY` with `NULLS FIRST`/`LAST`, `LIMIT`/`OFFSET`), DML (`INSERT`, `DELETE`), DDL (`CREATE TABLE` / `EXTERNAL TABLE` / `VIEW`, `DROP TABLE` / `VIEW`), `COPY`, `SHOW`, `DESCRIBE`, `SET`, and `EXPLAIN [ANALYZE | VERBOSE]`.
- **Streaming & semi-structured extensions:** Native AST support for `EMIT CHANGES` / `EMIT FINAL` / `EMIT ON WATERMARK`, streaming window table-valued functions (`TUMBLE`, `HOP`), `INTERVAL` literals, array/struct subscripts, and PostgreSQL/JSON `->` / `->>` operators.
- **Precise source spans:** Tracks line, column, and byte offset (`Span`) on every `Token` and raises structured `SqlParser::ParseError`s on invalid syntax.

## Installation

Add this to your application's `shard.yml`:

```yaml
dependencies:
  sql-parser:
    github: sql-parser-cr/sql-parser
    branch: main
```

No external shards or native libraries are required.

## Quick Example

```crystal
require "sql-parser"

sql = <<-SQL
  SELECT region, SUM(amount) AS total
  FROM sales
  WHERE payload->>'tier' = 'pro'
  GROUP BY region
  EMIT CHANGES
SQL

stmt = SqlParser::Parser.parse(sql, dialect: SqlParser::StreamingDialect.new)
puts stmt.class # => SqlParser::QueryStatement
```

## Testing & Benchmarking

```bash
crystal spec
crystal spec -Dexecution_context
crystal run --release -Dexecution_context bench/benchmark.cr
```
