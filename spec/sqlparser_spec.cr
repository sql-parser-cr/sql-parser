require "./spec_helper"

describe Querious::SQL::Parser do
  it "parses CTEs, joins, window functions, and EMIT CHANGES across dialects" do
    sql = <<-SQL
      WITH recent AS (
        SELECT id, region, payload -> 'user' ->> 'name' AS uname, amount::FLOAT8 AS amt
        FROM analytics.orders
        WHERE region IS NOT NULL AND amount BETWEEN 10 AND 100
      )
      SELECT region, SUM(amt) AS total, ROW_NUMBER() OVER (PARTITION BY region ORDER BY amt DESC) AS rn
      FROM recent
      GROUP BY region
      ORDER BY total DESC
      LIMIT 10 OFFSET 2
      EMIT CHANGES
    SQL

    stmt = Querious::SQL::Parser.parse(sql, Querious::SQL::StreamingDialect.new)
    q = stmt.as(Querious::SQL::QueryStatement).query
    q.ctes.size.should eq(1)
    q.ctes[0].name.should eq("recent")
    q.limit.should eq(10_i64)
    q.offset.should eq(2_i64)
    q.emit_mode.should eq(Querious::EmitMode::Changes)
  end

  it "parses EXPLAIN ANALYZE VERBOSE and enforces dialect rules" do
    stmt = Querious::SQL::Parser.parse("EXPLAIN ANALYZE VERBOSE SELECT 1", Querious::SQL::AnsiDialect.new)
    ex = stmt.as(Querious::SQL::ExplainStatement)
    ex.analyze?.should be_true
    ex.verbose?.should be_true

    expect_raises(Querious::SQL::ParseError) do
      Querious::SQL::Parser.parse("SELECT 1::INT", Querious::SQL::AnsiDialect.new)
    end

    pg_stmt = Querious::SQL::Parser.parse("SELECT 1::INT", Querious::SQL::PostgresDialect.new)
    pg_stmt.should be_a(Querious::SQL::QueryStatement)
  end
end
