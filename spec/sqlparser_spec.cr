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

  it "parses SELECT DISTINCT, COUNT(DISTINCT ...), LIKE/ILIKE, IN/NOT IN, EXISTS, and scalar subqueries" do
    q1 = Querious::SQL::Parser.parse("SELECT DISTINCT a, COUNT(DISTINCT b) AS cd FROM t WHERE name ILIKE 'foo%' AND code NOT LIKE '%bar' AND id IN (1, 2, 3) AND tag NOT IN ('x', 'y')").as(Querious::SQL::QueryStatement).query
    q1.select.distinct?.should be_true
    fn = q1.select.projection[1].as(Querious::SQL::ExprItem).expr.as(Querious::SQL::SqlFunction)
    fn.distinct?.should be_true

    q2 = Querious::SQL::Parser.parse("SELECT (SELECT MAX(x) FROM s) AS mx FROM t WHERE id IN (SELECT id FROM s) AND EXISTS (SELECT 1 FROM s WHERE s.id = t.id) AND NOT EXISTS (SELECT 1 FROM z)").as(Querious::SQL::QueryStatement).query
    q2.select.projection[0].as(Querious::SQL::ExprItem).expr.should be_a(Querious::SQL::SqlSubquery)
    q2.select.selection.should be_a(Querious::SQL::SqlBinary)
  end

  it "parses UNION, UNION ALL, INTERSECT, EXCEPT, CROSS JOIN, UNNEST, and window frame bounds" do
    q = Querious::SQL::Parser.parse("SELECT a FROM t1 UNION ALL SELECT a FROM t2 INTERSECT SELECT a FROM t3 EXCEPT SELECT a FROM t4 ORDER BY a LIMIT 5").as(Querious::SQL::QueryStatement).query
    q.set_ops.size.should eq(3)
    q.set_ops[0].kind.should eq(Querious::SQL::SetOpKind::Union)
    q.set_ops[0].all?.should be_true
    q.set_ops[1].kind.should eq(Querious::SQL::SetOpKind::Intersect)
    q.set_ops[1].all?.should be_false
    q.set_ops[2].kind.should eq(Querious::SQL::SetOpKind::Except)
    q.limit.should eq(5_i64)

    q_cross = Querious::SQL::Parser.parse("SELECT a, tag FROM t1 CROSS JOIN UNNEST(t1.tags) AS tag").as(Querious::SQL::QueryStatement).query
    q_cross.select.joins.size.should eq(1)
    q_cross.select.joins[0].cross?.should be_true
    q_cross.select.joins[0].relation.should be_a(Querious::SQL::UnnestTable)

    q_win = Querious::SQL::Parser.parse("SELECT SUM(v) OVER (PARTITION BY k ORDER BY ts ROWS BETWEEN 2 PRECEDING AND 1 FOLLOWING), AVG(v) OVER (ORDER BY ts RANGE BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) FROM metrics").as(Querious::SQL::QueryStatement).query
    f1 = q_win.select.projection[0].as(Querious::SQL::ExprItem).expr.as(Querious::SQL::SqlFunction).over.not_nil!.frame.not_nil!
    f1.units.should eq(Querious::SQL::WindowFrameUnits::Rows)
    f1.start_bound.kind.should eq(Querious::SQL::WindowFrameBoundKind::Preceding)
    f1.start_bound.offset.should eq(2_i64)
    f1.end_bound.kind.should eq(Querious::SQL::WindowFrameBoundKind::Following)
    f1.end_bound.offset.should eq(1_i64)

    f2 = q_win.select.projection[1].as(Querious::SQL::ExprItem).expr.as(Querious::SQL::SqlFunction).over.not_nil!.frame.not_nil!
    f2.units.should eq(Querious::SQL::WindowFrameUnits::Range)
    f2.start_bound.kind.should eq(Querious::SQL::WindowFrameBoundKind::UnboundedPreceding)
    f2.end_bound.kind.should eq(Querious::SQL::WindowFrameBoundKind::CurrentRow)
  end

  it "parses simple CASE operand WHEN value THEN result ELSE default END expressions" do
    q = Querious::SQL::Parser.parse("SELECT CASE tier WHEN 'gold' THEN 3 WHEN 'silver' THEN 2 ELSE 0 END AS r FROM customers").as(Querious::SQL::QueryStatement).query
    c = q.select.projection[0].as(Querious::SQL::ExprItem).expr.as(Querious::SQL::SqlCase)
    c.branches.size.should eq(2)
    c.branches[0][0].should be_a(Querious::SQL::SqlBinary)
    c.branches[0][0].as(Querious::SQL::SqlBinary).op.should eq(Querious::BinaryOp::Eq)
    c.else_expr.should_not be_nil
  end
end
