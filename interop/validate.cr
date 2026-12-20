require "file_utils"
require "json"
require "../src/querious-sqlparser"

# Self-contained external validation suite for querious-sqlparser:
# Validates Querious::SQL::Parser against Apache DataFusion's Rust `sqlparser`
# (`sqlparser-rs` 0.64, GenericDialect & PostgreSqlDialect) across 85 SQL
# queries (75 valid + 10 intentionally invalid), asserting 0 parse ok/fail
# mismatches and 0 top-level statement-kind mismatches.
#
# Run from shards/querious-sqlparser:
#   crystal run -Dexecution_context interop/validate.cr

RS_DIR = File.join(__DIR__, "rs")
RS_BIN = File.join(RS_DIR, "target", "release", "sqlparser_interop_rs")

def run_cmd(cmd : String, args : Array(String), chdir : String? = nil) : {Int32, String, String}
  out_io = IO::Memory.new
  err_io = IO::Memory.new
  status = Process.run(cmd, args, output: out_io, error: err_io, chdir: chdir)
  {status.exit_code, out_io.to_s, err_io.to_s}
end

def ensure_rust_helper! : String
  needs_build = !File.exists?(RS_BIN)
  unless needs_build
    bin_mtime = File.info(RS_BIN).modification_time
    [File.join(RS_DIR, "Cargo.toml"), File.join(RS_DIR, "src", "main.rs")].each do |src|
      if File.exists?(src) && File.info(src).modification_time > bin_mtime
        needs_build = true
        break
      end
    end
  end

  if needs_build
    puts "  · Building Rust validator (cargo build --release in #{RS_DIR})..."
    STDOUT.flush
    code, out_s, err_s = run_cmd("cargo", ["build", "--release", "--manifest-path", File.join(RS_DIR, "Cargo.toml")])
    raise "cargo build --release failed (exit=#{code}):\n#{err_s}\n#{out_s}" unless code == 0
  end
  RS_BIN
end

def crystal_stmt_kind(stmt : Querious::SQL::Statement) : String
  case stmt
  when Querious::SQL::QueryStatement       then "query"
  when Querious::SQL::CreateTableStatement then "create_table"
  when Querious::SQL::CreateViewStatement  then "create_view"
  when Querious::SQL::DropTableStatement   then "drop_table"
  when Querious::SQL::DropViewStatement    then "drop_view"
  when Querious::SQL::InsertStatement      then "insert"
  when Querious::SQL::DeleteStatement      then "delete"
  when Querious::SQL::ExplainStatement     then "explain"
  when Querious::SQL::CopyStatement        then "copy"
  when Querious::SQL::ShowStatement        then "show"
  when Querious::SQL::DescribeStatement    then "describe"
  when Querious::SQL::SetStatement         then "set"
  else                                          "unknown:#{stmt.class}"
  end
end

puts "========================================================================"
puts "querious-sqlparser External Interop Validation vs. Rust sqlparser 0.64"
puts "========================================================================"

t0 = Time.instant
work_dir = File.tempname("querious_sqlparser_interop")
Dir.mkdir_p(work_dir)

begin
  rust_bin = ensure_rust_helper!

  # Tuple of {sql, rust_dialect} where rust_dialect is "postgres" or "generic"
  cases = [
    # 1. Basic SELECT, literals, aliases, DISTINCT
    {"SELECT 1", "generic"},
    {"SELECT 1 + 2 * 3 - 4 / 2 AS result", "generic"},
    {"SELECT * FROM users", "generic"},
    {"SELECT u.id, u.name AS user_name FROM analytics.users u", "generic"},
    {"SELECT DISTINCT region, tier FROM customers", "generic"},
    {"SELECT DISTINCT a, b + 1 AS b1 FROM t WHERE a > 0", "generic"},
    {"SELECT 'héllo', 'a🌍b', \"MixedCol\", TRUE, FALSE, NULL FROM t", "postgres"},
    {"SELECT -a, +b, (a + b) * (c - d) % 7 FROM nums", "generic"},
    # 2. Arithmetic, comparison, boolean, string, bitwise expressions
    {"SELECT a, b FROM t WHERE a = 1 AND b != 2 AND c <> 3 AND d < 10 AND e <= 20 AND f > 0 AND g >= -5", "generic"},
    {"SELECT a || '-' || b AS combined FROM t WHERE NOT active OR score > 90.5", "postgres"},
    {"SELECT (a & 7) | (b ^ 1), a << 2, a >> 1 FROM bits", "postgres"},
    {"SELECT x IS DISTINCT FROM y, x IS NOT DISTINCT FROM y, flag IS TRUE, flag IS NOT FALSE FROM t", "postgres"},
    # 3. BETWEEN, IN, LIKE, IS NULL
    {"SELECT * FROM orders WHERE amount BETWEEN 10.0 AND 100.0 AND qty NOT BETWEEN 1 AND 3", "generic"},
    {"SELECT * FROM orders WHERE status IN ('open', 'pending', 'paid') AND id NOT IN (1, 2, 3)", "generic"},
    {"SELECT * FROM users WHERE name LIKE 'Al%' AND email NOT LIKE '%@spam.com'", "generic"},
    {"SELECT * FROM users WHERE name ILIKE 'alice%' AND bio NOT ILIKE '%bot%'", "postgres"},
    {"SELECT * FROM users WHERE code LIKE '100\\%' ESCAPE '\\'", "postgres"},
    {"SELECT * FROM events WHERE deleted_at IS NULL AND created_at IS NOT NULL", "generic"},
    # 4. CASE WHEN & CAST
    {"SELECT CASE WHEN score >= 90 THEN 'A' WHEN score >= 80 THEN 'B' ELSE 'C' END AS grade FROM exams", "generic"},
    {"SELECT CASE tier WHEN 'gold' THEN 3 WHEN 'silver' THEN 2 ELSE 0 END AS rank_val FROM customers", "generic"},
    {"SELECT CAST(id AS BIGINT), CAST(price AS DOUBLE PRECISION), CAST(name AS VARCHAR), CAST(flag AS BOOLEAN) FROM items", "postgres"},
    {"SELECT CAST(amount AS DECIMAL(10, 2)), CAST(ts AS DATE), CAST(ts AS TIMESTAMP) FROM ledger", "postgres"},
    {"SELECT amount::FLOAT8, qty::INT, name::TEXT FROM orders", "postgres"},
    # 5. JOINs (INNER, LEFT, RIGHT, FULL, CROSS, USING, NATURAL, multi-way)
    {"SELECT o.id, u.name FROM orders o INNER JOIN users u ON o.user_id = u.id", "generic"},
    {"SELECT o.id, u.name FROM orders o JOIN users u ON o.user_id = u.id", "generic"},
    {"SELECT u.id, o.id FROM users u LEFT JOIN orders o ON u.id = o.user_id", "generic"},
    {"SELECT u.id, o.id FROM users u LEFT OUTER JOIN orders o ON u.id = o.user_id", "generic"},
    {"SELECT u.id, o.id FROM users u RIGHT JOIN orders o ON u.id = o.user_id", "generic"},
    {"SELECT u.id, o.id FROM users u RIGHT OUTER JOIN orders o ON u.id = o.user_id", "generic"},
    {"SELECT a.id, b.id FROM t1 a FULL OUTER JOIN t2 b ON a.id = b.id", "generic"},
    {"SELECT a.x, b.y FROM t1 a CROSS JOIN t2 b", "generic"},
    {"SELECT * FROM a JOIN b USING (id, tenant_id) NATURAL LEFT JOIN c", "postgres"},
    {"SELECT o.id, u.name, p.paid FROM orders o INNER JOIN users u ON o.user_id = u.id LEFT JOIN payments p ON o.id = p.order_id", "generic"},
    {"SELECT sub.region, sub.total FROM (SELECT region, SUM(amount) AS total FROM sales GROUP BY region) AS sub WHERE sub.total > 100", "generic"},
    # 6. GROUP BY, HAVING, ROLLUP, CUBE, GROUPING SETS, aggregates
    {"SELECT region, COUNT(*) AS cnt, COUNT(DISTINCT user_id) AS uniq, SUM(amount) AS total, AVG(amount), MIN(amount), MAX(amount) FROM sales GROUP BY region", "generic"},
    {"SELECT region, category, SUM(amount) AS total FROM sales GROUP BY region, category HAVING SUM(amount) > 500 AND COUNT(*) >= 3", "generic"},
    {"SELECT a, b, SUM(v) FROM t GROUP BY ROLLUP(a, b)", "postgres"},
    {"SELECT a, b, SUM(v) FROM t GROUP BY CUBE(a, b)", "postgres"},
    {"SELECT a, b, SUM(v) FROM t GROUP BY GROUPING SETS ((a, b), (a), ())", "postgres"},
    {"SELECT COUNT(*) FILTER (WHERE amount > 0), ARRAY_AGG(name ORDER BY name DESC), SUM(DISTINCT qty) FROM sales", "postgres"},
    # 7. ORDER BY (ASC/DESC, NULLS FIRST/LAST) & LIMIT / OFFSET
    {"SELECT id, score FROM players ORDER BY score DESC, id ASC", "generic"},
    {"SELECT id, score FROM players ORDER BY score DESC NULLS LAST, name ASC NULLS FIRST", "postgres"},
    {"SELECT id FROM items ORDER BY id ASC LIMIT 25", "generic"},
    {"SELECT id FROM items ORDER BY id DESC LIMIT 10 OFFSET 20", "generic"},
    {"SELECT id FROM items OFFSET 5", "postgres"},
    # 8. CTEs (WITH, multiple CTEs, column list, RECURSIVE)
    {"WITH recent AS (SELECT id, user_id, amount FROM orders WHERE amount > 10) SELECT user_id, SUM(amount) FROM recent GROUP BY user_id", "generic"},
    {"WITH a AS (SELECT id, x FROM t1), b (id, y) AS (SELECT id, y FROM t2) SELECT a.id, a.x + b.y FROM a JOIN b ON a.id = b.id", "generic"},
    {"WITH RECURSIVE nums(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM nums WHERE n < 10) SELECT n FROM nums", "postgres"},
    # 9. Subqueries (EXISTS, NOT EXISTS, IN, NOT IN, scalar)
    {"SELECT id FROM users u WHERE EXISTS (SELECT 1 FROM orders o WHERE o.user_id = u.id)", "generic"},
    {"SELECT id FROM users u WHERE NOT EXISTS (SELECT 1 FROM bans b WHERE b.user_id = u.id)", "generic"},
    {"SELECT name FROM users WHERE id IN (SELECT user_id FROM orders WHERE amount > 50)", "generic"},
    {"SELECT name FROM users WHERE id NOT IN (SELECT user_id FROM refunds)", "generic"},
    {"SELECT id, (SELECT MAX(amount) FROM orders) AS max_amt FROM users WHERE score > (SELECT AVG(score) FROM users)", "generic"},
    # 10. Window functions
    {"SELECT id, region, ROW_NUMBER() OVER (PARTITION BY region ORDER BY amount DESC) AS rn FROM sales", "generic"},
    {"SELECT id, RANK() OVER (PARTITION BY dept ORDER BY salary DESC), DENSE_RANK() OVER (ORDER BY salary DESC) FROM emp", "generic"},
    {"SELECT ts, SUM(v) OVER (PARTITION BY k ORDER BY ts ROWS BETWEEN 2 PRECEDING AND 1 FOLLOWING) FROM metrics", "generic"},
    {"SELECT ts, AVG(v) OVER (ORDER BY ts RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) FROM metrics", "generic"},
    {"SELECT id, LAG(val, 1) OVER (PARTITION BY grp ORDER BY ts), LEAD(val, 1) OVER (PARTITION BY grp ORDER BY ts) FROM series", "generic"},
    # 11. Set operations (UNION, UNION ALL, INTERSECT, EXCEPT)
    {"SELECT a FROM t1 UNION SELECT a FROM t2", "generic"},
    {"SELECT a FROM t1 UNION ALL SELECT a FROM t2", "generic"},
    {"SELECT a FROM t1 INTERSECT SELECT a FROM t2", "generic"},
    {"SELECT a FROM t1 EXCEPT SELECT a FROM t2", "generic"},
    {"SELECT a FROM t1 UNION ALL SELECT a FROM t2 INTERSECT SELECT a FROM t3 EXCEPT SELECT a FROM t4 ORDER BY a LIMIT 5", "generic"},
    {"(SELECT a FROM t1 UNION SELECT a FROM t2) ORDER BY a DESC LIMIT 3", "generic"},
    # 12. Dates, intervals, EXTRACT, arrays, VALUES, UNNEST, table functions
    {"SELECT DATE '2024-03-15', TIMESTAMP '2024-03-15 10:20:30', INTERVAL '1 year 2 months 3 days', EXTRACT(YEAR FROM ts) FROM events", "postgres"},
    {"SELECT ARRAY[1, 2, 3][1] FROM t", "postgres"},
    {"VALUES (1, 'a'), (2, 'b')", "postgres"},
    {"SELECT a, tag FROM t1 CROSS JOIN UNNEST(t1.tags) AS tag", "postgres"},
    {"SELECT * FROM generate_series(1, 5) AS gs(n)", "postgres"},
    # 13. DDL: CREATE TABLE, CREATE VIEW, DROP TABLE, DROP VIEW
    {"CREATE TABLE users (id BIGINT NOT NULL, name VARCHAR, score DOUBLE PRECISION, active BOOLEAN)", "postgres"},
    {"CREATE TABLE IF NOT EXISTS metrics (ts TIMESTAMP NOT NULL, val DECIMAL(10, 2), created DATE, payload BYTEA)", "postgres"},
    {"CREATE TABLE top_sales AS SELECT region, SUM(amount) AS total FROM sales GROUP BY region", "postgres"},
    {"CREATE VIEW active_users AS SELECT id, name FROM users WHERE active = TRUE", "postgres"},
    {"CREATE OR REPLACE VIEW v_summary (region, total) AS SELECT region, SUM(amount) FROM sales GROUP BY region", "postgres"},
    {"DROP TABLE old_events", "postgres"},
    {"DROP TABLE IF EXISTS analytics.old_events", "postgres"},
    {"DROP VIEW v_summary", "postgres"},
    {"DROP VIEW IF EXISTS v_summary", "postgres"},
    # 14. DML & Utility: INSERT, DELETE, EXPLAIN
    {"INSERT INTO users (id, name) VALUES (1, 'alice'), (2, 'bob')", "postgres"},
    {"INSERT INTO archive SELECT id, name FROM users WHERE active = FALSE", "postgres"},
    {"DELETE FROM old_logs", "postgres"},
    {"DELETE FROM orders WHERE status = 'cancelled' AND created_at < DATE '2024-01-01'", "postgres"},
    {"DELETE FROM analytics.events AS e WHERE e.id = 42", "postgres"},
    {"EXPLAIN SELECT * FROM users WHERE id = 1", "postgres"},
    {"EXPLAIN ANALYZE SELECT region, SUM(amount) FROM sales GROUP BY region", "postgres"},
    # 15. 10 intentionally invalid SQL queries
    {"SELECT * FROM", "postgres"},
    {"SELECT a, FROM users", "postgres"},
    {"SELECT (1 + 2 FROM t", "postgres"},
    {"SELECT * FROM users WHERE", "postgres"},
    {"SELECT * FROM users WHERE a = 1 AND", "postgres"},
    {"SELECT CASE WHEN a > 1 THEN 'x' FROM t", "postgres"},
    {"SELECT * FROM a INNER JOIN b ON", "postgres"},
    {"DELETE users WHERE id = 1", "postgres"},
    {"CREATE TABLE ()", "postgres"},
    {"INSERT INTO t VALUES (1, 2", "postgres"},
  ]

  payload = cases.map { |(sql, dialect)| {"sql" => sql, "dialect" => dialect} }
  queries_path = File.join(work_dir, "sql_queries.json")
  File.write(queries_path, payload.to_json)

  code, out_s, err_s = run_cmd(rust_bin, [queries_path])
  raise "sqlparser_interop_rs failed (exit=#{code}): #{err_s}" unless code == 0

  rust_results = JSON.parse(out_s).as_a
  raise "Rust result count mismatch: expected #{cases.size}, got #{rust_results.size}" unless rust_results.size == cases.size

  parse_mismatches = [] of String
  kind_mismatches = [] of String
  valid_count = 0
  invalid_count = 0
  pg_dialect = Querious::SQL::PostgresDialect.new

  rust_results.each_with_index do |r, idx|
    sql = r["sql"].as_s
    rust_ok = r["ok"].as_bool
    rust_kind = r["stmt_kind"]?.try(&.as_s?)
    rust_err = r["error"]?.try(&.as_s?)

    crystal_ok = false
    crystal_kind : String? = nil
    crystal_err : String? = nil
    begin
      stmt = Querious::SQL::Parser.parse(sql, pg_dialect)
      crystal_ok = true
      crystal_kind = crystal_stmt_kind(stmt)
    rescue ex
      crystal_ok = false
      crystal_err = ex.message
    end

    if rust_ok
      valid_count += 1
    else
      invalid_count += 1
    end

    if crystal_ok != rust_ok
      parse_mismatches << "[##{idx}] #{sql.inspect}: rust_ok=#{rust_ok} (#{rust_kind || rust_err}) vs crystal_ok=#{crystal_ok} (#{crystal_kind || crystal_err})"
    elsif rust_ok && crystal_kind != rust_kind
      kind_mismatches << "[##{idx}] #{sql.inspect}: rust_kind=#{rust_kind.inspect} vs crystal_kind=#{crystal_kind.inspect}"
    end
  end

  puts "  · Evaluated #{cases.size} SQL queries (Rust valid=#{valid_count}, invalid=#{invalid_count})"
  puts "  · Parse ok/fail mismatches: #{parse_mismatches.size}; top-level statement-kind mismatches: #{kind_mismatches.size}"
  parse_mismatches.each { |m| puts "  · PARSE MISMATCH: #{m}" }
  kind_mismatches.each { |m| puts "  · KIND MISMATCH: #{m}" }

  if !parse_mismatches.empty? || !kind_mismatches.empty?
    raise "SQL parity mismatches: #{parse_mismatches.size} parse mismatch(es), #{kind_mismatches.size} statement-kind mismatch(es)"
  end

  elapsed_ms = (Time.instant - t0).total_milliseconds.round(1)
  puts "=> PASS querious-sqlparser (#{cases.size} queries: #{valid_count} valid + #{invalid_count} invalid, 0 mismatches, #{elapsed_ms}ms)"
rescue ex
  puts "=> FAIL querious-sqlparser: #{ex.class}: #{ex.message}"
  exit 1
ensure
  FileUtils.rm_rf(work_dir)
end
