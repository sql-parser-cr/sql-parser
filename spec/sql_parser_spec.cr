require "./spec_helper"

describe SqlParser::Parser do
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

    stmt = SqlParser::Parser.parse(sql, SqlParser::StreamingDialect.new)
    q = stmt.as(SqlParser::QueryStatement).query
    q.ctes.size.should eq(1)
    q.ctes[0].name.should eq("recent")
    q.limit.should eq(10_i64)
    q.offset.should eq(2_i64)
    q.emit_mode.should eq(SqlParser::EmitMode::Changes)
  end

  it "parses EXPLAIN ANALYZE VERBOSE and enforces dialect rules" do
    stmt = SqlParser::Parser.parse("EXPLAIN ANALYZE VERBOSE SELECT 1", SqlParser::AnsiDialect.new)
    ex = stmt.as(SqlParser::ExplainStatement)
    ex.analyze?.should be_true
    ex.verbose?.should be_true

    err = expect_raises(SqlParser::ParseError) do
      SqlParser::Parser.parse("SELECT 1::INT", SqlParser::AnsiDialect.new)
    end
    err.should be_a(SqlParser::Error)
    err.span.line.should eq(1)

    pg_stmt = SqlParser::Parser.parse("SELECT 1::INT", SqlParser::PostgresDialect.new)
    pg_stmt.should be_a(SqlParser::QueryStatement)
  end

  it "parses SELECT DISTINCT, COUNT(DISTINCT ...), LIKE/ILIKE, IN/NOT IN, EXISTS, and scalar subqueries" do
    q1 = SqlParser::Parser.parse("SELECT DISTINCT a, COUNT(DISTINCT b) AS cd FROM t WHERE name ILIKE 'foo%' AND code NOT LIKE '%bar' AND id IN (1, 2, 3) AND tag NOT IN ('x', 'y')").as(SqlParser::QueryStatement).query
    q1.select.distinct?.should be_true
    fn = q1.select.projection[1].as(SqlParser::ExprItem).expr.as(SqlParser::SqlFunction)
    fn.distinct?.should be_true

    q2 = SqlParser::Parser.parse("SELECT (SELECT MAX(x) FROM s) AS mx FROM t WHERE id IN (SELECT id FROM s) AND EXISTS (SELECT 1 FROM s WHERE s.id = t.id) AND NOT EXISTS (SELECT 1 FROM z)").as(SqlParser::QueryStatement).query
    q2.select.projection[0].as(SqlParser::ExprItem).expr.should be_a(SqlParser::SqlSubquery)
    q2.select.selection.should be_a(SqlParser::SqlBinary)
  end

  it "parses UNION, UNION ALL, INTERSECT, EXCEPT, CROSS JOIN, UNNEST, and window frame bounds" do
    q = SqlParser::Parser.parse("SELECT a FROM t1 UNION ALL SELECT a FROM t2 INTERSECT SELECT a FROM t3 EXCEPT SELECT a FROM t4 ORDER BY a LIMIT 5").as(SqlParser::QueryStatement).query
    q.set_ops.size.should eq(3)
    q.set_ops[0].kind.should eq(SqlParser::SetOpKind::Union)
    q.set_ops[0].all?.should be_true
    q.set_ops[1].kind.should eq(SqlParser::SetOpKind::Intersect)
    q.set_ops[1].all?.should be_false
    q.set_ops[2].kind.should eq(SqlParser::SetOpKind::Except)
    q.limit.should eq(5_i64)

    q_cross = SqlParser::Parser.parse("SELECT a, tag FROM t1 CROSS JOIN UNNEST(t1.tags) AS tag").as(SqlParser::QueryStatement).query
    q_cross.select.joins.size.should eq(1)
    q_cross.select.joins[0].cross?.should be_true
    q_cross.select.joins[0].relation.should be_a(SqlParser::UnnestTable)

    q_win = SqlParser::Parser.parse("SELECT SUM(v) OVER (PARTITION BY k ORDER BY ts ROWS BETWEEN 2 PRECEDING AND 1 FOLLOWING), AVG(v) OVER (ORDER BY ts RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) FROM metrics").as(SqlParser::QueryStatement).query
    f1 = q_win.select.projection[0].as(SqlParser::ExprItem).expr.as(SqlParser::SqlFunction).over.not_nil!.frame.not_nil!
    f1.units.should eq(SqlParser::WindowFrameUnits::Rows)
    f1.start_bound.kind.should eq(SqlParser::WindowFrameBoundKind::Preceding)
    f1.start_bound.offset.should eq(2_i64)
    f1.end_bound.kind.should eq(SqlParser::WindowFrameBoundKind::Following)
    f1.end_bound.offset.should eq(1_i64)

    f2 = q_win.select.projection[1].as(SqlParser::ExprItem).expr.as(SqlParser::SqlFunction).over.not_nil!.frame.not_nil!
    f2.units.should eq(SqlParser::WindowFrameUnits::Range)
    f2.start_bound.kind.should eq(SqlParser::WindowFrameBoundKind::UnboundedPreceding)
    f2.end_bound.kind.should eq(SqlParser::WindowFrameBoundKind::CurrentRow)
  end

  it "parses simple CASE operand WHEN value THEN result ELSE default END expressions" do
    q = SqlParser::Parser.parse("SELECT CASE tier WHEN 'gold' THEN 3 WHEN 'silver' THEN 2 ELSE 0 END AS r FROM customers").as(SqlParser::QueryStatement).query
    c = q.select.projection[0].as(SqlParser::ExprItem).expr.as(SqlParser::SqlCase)
    c.branches.size.should eq(2)
    c.branches[0][0].should be_a(SqlParser::SqlBinary)
    c.branches[0][0].as(SqlParser::SqlBinary).op.should eq(SqlParser::BinaryOp::Eq)
    c.else_expr.should_not be_nil
  end

  it "supports top-level SqlParser.parse, streaming window TVFs, and complex DataTypes" do
    stmt = SqlParser.parse(<<-SQL)
      SELECT window_start, COUNT(*)
      FROM TUMBLE(TABLE events, DESCRIPTOR(ts), INTERVAL '5' MINUTE)
      GROUP BY window_start
      EMIT ON WATERMARK
    SQL
    q = stmt.as(SqlParser::QueryStatement).query
    tvf = q.select.from.as(SqlParser::WindowTvf)
    tvf.kind.should eq(SqlParser::WindowTvfKind::Tumble)
    tvf.time_col.should eq("ts")
    tvf.size_ns.should eq(300_000_000_000_i64)
    q.emit_mode.should eq(SqlParser::EmitMode::OnWatermark)

    ddl = SqlParser.parse("CREATE TABLE t (a INT[], b LIST<VARCHAR>, c TIMESTAMPTZ, d TIMESTAMP(3) WITHOUT TIME ZONE)").as(SqlParser::CreateTableStatement)
    ddl.columns[0].data_type.should eq(SqlParser::DataType.list(SqlParser::DataType.int32))
    ddl.columns[1].data_type.should eq(SqlParser::DataType.list(SqlParser::DataType.utf8))
    ddl.columns[2].data_type.should eq(SqlParser::DataType.timestamp(SqlParser::TimeUnit::Nanosecond, "UTC"))
    ddl.columns[3].data_type.should eq(SqlParser::DataType.timestamp(SqlParser::TimeUnit::Millisecond, nil))
  end

  it "parses TableReference strings and formats BinaryOp symbols" do
    ref = SqlParser::TableReference.parse("cat.sch.tbl")
    ref.catalog.should eq("cat")
    ref.schema.should eq("sch")
    ref.table.should eq("tbl")
    ref.to_s.should eq("cat.sch.tbl")

    SqlParser::BinaryOp::Add.arithmetic?.should be_true
    SqlParser::BinaryOp::Eq.comparison?.should be_true
    SqlParser::BinaryOp::And.logical?.should be_true
    SqlParser::BinaryOp::Gte.to_s.should eq(">=")

    SqlParser::DataType.uint8.to_s.should eq("UINT8")
    SqlParser::DataType.uint64.to_s.should eq("UINT64")
    SqlParser::DataType.decimal(10, 2).to_s.should eq("DECIMAL(10, 2)")
    SqlParser::DataType.list(SqlParser::DataType.int32).to_s.should eq("LIST<INT>")
  end
end
