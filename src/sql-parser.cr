require "./sql_parser/errors"
require "./sql_parser/lexer"
require "./sql_parser/ast"
require "./sql_parser/parser"

# Standalone, zero-dependency pure-Crystal Pratt and recursive-descent SQL
# lexer, AST, and multi-dialect parser.
#
# `SqlParser` provides:
# - **Entry points:** `SqlParser.parse` for single statements and
#   `SqlParser.parse_statements` for semicolon-separated scripts, as well as
#   direct access to `Tokenizer` and `Parser`.
# - **Pluggable dialects:** `AnsiDialect`, `PostgresDialect`, and
#   `StreamingDialect` (the default) implementing `SqlDialect`.
# - **Rich SQL grammar:** Full `SELECT` queries (CTEs, `QUALIFY`, `DISTINCT ON`,
#   window functions, `FETCH`, `FOR UPDATE|SHARE`, `LATERAL`, set operations,
#   joins, and streaming `TUMBLE`/`HOP`/`SESSION` TVFs), DML (`INSERT` with
#   `ON CONFLICT`, `UPDATE`, `DELETE`, `TRUNCATE`, `RETURNING`), DDL
#   (`CREATE`/`ALTER`/`DROP` for tables, views, materialized views, schemas,
#   indexes, constraints, and `WATERMARK FOR`), transactions, and utility
#   commands (`EXPLAIN`, `COPY`, `SHOW`, `DESCRIBE`, `SET`).
# - **Precise diagnostics:** Every `ParseError` carries a `Span` with 1-based
#   line and column numbers plus 0-based UTF-8 byte offset.
#
# ```
# require "sql-parser"
#
# # Parse a single query with the default StreamingDialect
# stmt = SqlParser.parse(<<-SQL)
#   SELECT region, SUM(amount) AS total
#   FROM sales
#   WHERE payload->>'tier' = 'pro'
#   GROUP BY region
#   EMIT CHANGES
# SQL
#
# query = stmt.as(SqlParser::QueryStatement).query
# query.emit_mode # => SqlParser::EmitMode::Changes
#
# # Parse a multi-statement script with strict ANSI SQL rules
# stmts = SqlParser.parse_statements(
#   "BEGIN; DELETE FROM events WHERE id = 1; COMMIT;",
#   dialect: SqlParser::AnsiDialect.new
# )
# stmts.size # => 3
# ```
module SqlParser
end
