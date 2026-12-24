# sql-parser

Standalone, zero-dependency pure-Crystal Pratt and recursive-descent SQL lexer, AST, and multi-dialect parser—the Crystal counterpart to Rust's `sqlparser-rs`.

## Features

- **Zero dependencies:** Pure Crystal standard library only, with self-contained AST, `DataType`, `TableReference`, `BinaryOp`, `SqlExtendedOp`, `JoinType`, and `EmitMode` types under `SqlParser`.
- **Pluggable SQL dialects:** Ships with `AnsiDialect`, `PostgresDialect`, and `StreamingDialect` (default) implementing the `SqlDialect` contract for dialect-specific quoting, literals, operators, and keywords.
- **Queries (`SELECT` & `VALUES`):**
  - CTEs (`WITH`, `WITH RECURSIVE`, `AS [NOT] MATERIALIZED`), set operations (`UNION`, `INTERSECT`, `EXCEPT` with `ALL`/`DISTINCT`), and standalone `VALUES`.
  - `DISTINCT` and PostgreSQL `DISTINCT ON (...)`, `QUALIFY`, `GROUP BY` with `ROLLUP`, `CUBE`, and `GROUPING SETS`, `HAVING`, named `WINDOW` clauses, and `OVER (...)` with `ROWS`/`RANGE`/`GROUPS` frames and `EXCLUDE`.
  - Aggregate modifiers (`DISTINCT`, `ORDER BY`, `WITHIN GROUP (ORDER BY ...)`, `FILTER (WHERE ...)`).
  - Joins and table factors: `INNER`, `LEFT`/`RIGHT`/`FULL [OUTER]`, `CROSS`, `NATURAL`, `USING`, `LEFT SEMI`/`LEFT ANTI`, `RIGHT SEMI`/`RIGHT ANTI`, `LATERAL` subqueries and table functions, `VALUES`, `UNNEST`, and streaming `TUMBLE` / `HOP` / `SESSION` window TVFs.
  - Ordering, pagination, and locking: `ORDER BY ... [ASC|DESC] [NULLS FIRST|LAST]`, `LIMIT`/`OFFSET`, ANSI `FETCH FIRST|NEXT [n] ROW|ROWS ONLY|WITH TIES`, and `FOR UPDATE` / `FOR SHARE`.
  - Rich expressions & literals: `IS [NOT] DISTINCT FROM`, `IS [NOT] TRUE|FALSE|UNKNOWN`, `BETWEEN [SYMMETRIC]`, `LIKE`/`ILIKE`, `SIMILAR TO`, `AT TIME ZONE`, `TRIM`, `SUBSTRING`, `EXTRACT`, `POSITION`, quantified comparisons (`ANY`/`SOME`/`ALL`), scalar/`IN`/`EXISTS` subqueries, tuples/`ROW(...)`, `ARRAY[...]` & subscripts, `CAST` & `::`, `INTERVAL`, JSON operators (`->`, `->>`, `#>`, `#>>`, `@>`, `<@`), regex operators (`~`, `~*`, `!~`, `!~*`), placeholders (`$1`, `?`), dollar-quoted (`$$...$$`, `$tag$...$tag$`) and `E'...'` escape strings, hex (`X'...'`, `0x...`) & bit (`B'...'`) literals, and nested block comments (`/* ... /* ... */ ... */`).
- **DML:** `INSERT` (`VALUES`, query, `DEFAULT VALUES`, `ON CONFLICT (...) DO NOTHING | DO UPDATE SET ...`), `UPDATE` (with `FROM`), `DELETE` (with `USING`), `TRUNCATE` (`RESTART|CONTINUE IDENTITY`, `CASCADE|RESTRICT`), and `RETURNING`.
- **DDL:** `CREATE`, `ALTER`, and `DROP` for `TABLE`, `TEMPORARY TABLE`, `EXTERNAL TABLE` (`STORED AS`, `LOCATION`, `OPTIONS`/`WITH`), `VIEW`, `MATERIALIZED VIEW`, `SCHEMA`, and `INDEX` (`UNIQUE`, partial `WHERE`), column & table constraints (`PRIMARY KEY`, `UNIQUE`, `FOREIGN KEY`, `CHECK`, `DEFAULT`, `NOT NULL`), and streaming `WATERMARK FOR col AS expr`.
- **Transactions:** `BEGIN [TRANSACTION|WORK]`, `START TRANSACTION`, `COMMIT`, `ROLLBACK [TO [SAVEPOINT] name]`, `SAVEPOINT`, and `RELEASE [SAVEPOINT]`.
- **Utility & streaming extensions:** `EXPLAIN [ANALYZE] [VERBOSE]`, `COPY ... TO`, `SHOW` (`TABLES`, `COLUMNS FROM`, `FUNCTIONS`, `ALL`, settings), `DESCRIBE`/`DESC`, `SET`, and `EMIT CHANGES` / `EMIT FINAL` / `EMIT ON WATERMARK`.
- **Precise error reporting:** Tracks 1-based line, column, and byte offset (`Span`) and raises structured `SqlParser::ParseError` exceptions on invalid syntax or dialect violations.

## Installation

Add this to your application's `shard.yml`:

```yaml
dependencies:
  sql-parser:
    github: sql-parser-cr/sql-parser
    version: ~> 1.0.0
```

Then run `shards install`. No external shards or native libraries are required.

## Quick Start

### Single Statement (`SqlParser.parse`)

```crystal
require "sql-parser"

sql = <<-SQL
  SELECT region, SUM(amount) AS total
  FROM sales
  WHERE payload->>'tier' = 'pro'
  GROUP BY region
  EMIT CHANGES
SQL

stmt = SqlParser.parse(sql, dialect: SqlParser::StreamingDialect.new)
query = stmt.as(SqlParser::QueryStatement).query

puts query.select.projection.size # => 2
puts query.emit_mode              # => EmitMode::Changes
```

### Multi-Statement Scripts (`SqlParser.parse_statements`)

```crystal
require "sql-parser"

script = <<-SQL
  BEGIN TRANSACTION;
  CREATE TABLE users (
    id BIGINT PRIMARY KEY,
    email VARCHAR(255) NOT NULL UNIQUE
  );
  INSERT INTO users (id, email)
  VALUES ($1, $2)
  ON CONFLICT (email) DO NOTHING
  RETURNING id;
  COMMIT;
SQL

stmts = SqlParser.parse_statements(script, dialect: SqlParser::PostgresDialect.new)
puts stmts.map(&.class)
# => [SqlParser::TransactionStatement, SqlParser::CreateTableStatement,
#     SqlParser::InsertStatement, SqlParser::TransactionStatement]
```

### Direct `Tokenizer` and `Parser` Access

Use `SqlParser::Tokenizer` to inspect tokens with spans, or `SqlParser::Parser` to parse individual queries or standalone expressions directly:

```crystal
require "sql-parser"

# Tokenize SQL into zero-copy Token structs with Span locations
tokens = SqlParser::Tokenizer.new("SELECT 1 + 2", SqlParser::AnsiDialect.new).tokenize
puts tokens.map(&.kind)
# => [TokenKind::Ident, TokenKind::IntLiteral, TokenKind::Plus, TokenKind::IntLiteral, TokenKind::Eof]

# Parse a standalone SQL expression using Parser#parse_expr
expr_tokens = SqlParser::Tokenizer.new("price * qty > 100 AND active IS NOT NULL").tokenize
parser = SqlParser::Parser.new(expr_tokens)
expr = parser.parse_expr
puts expr.class # => SqlParser::SqlBinary
```

## Dialects

Every entry point accepts a `SqlParser::SqlDialect` (defaulting to `SqlParser::StreamingDialect.new`). You can also define a custom dialect by including `SqlParser::SqlDialect`.

| Feature | `AnsiDialect` | `PostgresDialect` | `StreamingDialect` |
| :--- | :---: | :---: | :---: |
| Standard ANSI SQL (queries, DML, DDL, transactions) | Yes | Yes | Yes |
| `::` cast syntax (`expr::INT`) | No | Yes | Yes |
| Dollar-quoted (`$$...$$`) & `E'...'` escape strings | No | Yes | Yes |
| `ILIKE` / `NOT ILIKE` | No | Yes | Yes |
| JSON operators (`->`, `->>`, `#>`, `#>>`, `@>`, `<@`) | No | Yes | Yes |
| Regex operators (`~`, `~*`, `!~`, `!~*`) | No | Yes | Yes |
| `SELECT DISTINCT ON (...)` | No | Yes | Yes |
| DML `RETURNING` clause | No | Yes | Yes |
| `EMIT CHANGES` / `FINAL` / `ON WATERMARK` | No | No | Yes |
| `TUMBLE` / `HOP` / `SESSION` TVFs & `WATERMARK FOR` | No | No | Yes |

## AST Examples

### Streaming Window TVF & Watermark DDL

```crystal
require "sql-parser"

ddl = SqlParser.parse(<<-SQL, SqlParser::StreamingDialect.new).as(SqlParser::CreateTableStatement)
  CREATE TABLE clicks (
    user_id BIGINT,
    ts TIMESTAMP(3),
    WATERMARK FOR ts AS ts - INTERVAL '5' SECOND
  )
SQL

puts ddl.watermark.not_nil!.column # => "ts"

q = SqlParser.parse(<<-SQL, SqlParser::StreamingDialect.new).as(SqlParser::QueryStatement).query
  SELECT window_start, COUNT(*)
  FROM TUMBLE(TABLE clicks, DESCRIPTOR(ts), INTERVAL '1' MINUTE)
  GROUP BY window_start
  EMIT ON WATERMARK
SQL

tvf = q.select.from.as(SqlParser::WindowTvf)
puts tvf.kind    # => WindowTvfKind::Tumble
puts tvf.size_ns # => 60000000000
```

### DML Upsert & `ALTER TABLE`

```crystal
require "sql-parser"

upsert = SqlParser.parse(<<-SQL, SqlParser::PostgresDialect.new).as(SqlParser::InsertStatement)
  INSERT INTO accounts (id, balance)
  VALUES (1, 500)
  ON CONFLICT (id) DO UPDATE SET balance = EXCLUDED.balance
  RETURNING id, balance
SQL

puts upsert.on_conflict.not_nil!.action # => OnConflictAction::DoUpdate
puts upsert.returning.size              # => 2

alter = SqlParser.parse(<<-SQL, SqlParser::AnsiDialect.new).as(SqlParser::AlterTableStatement)
  ALTER TABLE accounts
    ADD COLUMN IF NOT EXISTS active BOOLEAN DEFAULT TRUE,
    RENAME COLUMN balance TO amount
SQL

puts alter.actions.size # => 2
```

## Error Handling

Lexical, syntax, and dialect errors raise `SqlParser::ParseError` (a subclass of `SqlParser::Error`), exposing the exact 1-based line, column, and byte offset via `#span`:

```crystal
require "sql-parser"

begin
  SqlParser.parse("SELECT 1::INT", dialect: SqlParser::AnsiDialect.new)
rescue ex : SqlParser::ParseError
  puts ex.message     # => "SQL parse error at 1:9: Dialect ansi does not support '::' cast syntax"
  puts ex.span.line   # => 1
  puts ex.span.col    # => 9
  puts ex.span.offset # => 8
end
```

## Documentation, Testing & Benchmarking

```bash
# Run test suite
crystal spec
crystal spec -Dexecution_context

# Generate API documentation
crystal docs

# Run parser benchmarks
crystal run --release -Dexecution_context bench/benchmark.cr
```
