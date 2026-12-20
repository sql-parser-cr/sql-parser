require "./spec_helper"

describe "DataFusion SQL Parser Parity" do
  it "parses DDL statements (CREATE TABLE, EXTERNAL TABLE, CTAS, VIEW, DROP)" do
    s1 = Querious::SQL::Parser.parse("CREATE TABLE IF NOT EXISTS users (id BIGINT NOT NULL, name VARCHAR, score DECIMAL(10, 2), created DATE, payload BYTEA)")
    ct = s1.as(Querious::SQL::CreateTableStatement)
    ct.if_not_exists?.should be_true
    ct.name.table.should eq("users")
    ct.columns.size.should eq(5)
    ct.columns[0].nullable?.should be_false
    ct.columns[2].data_type.should eq(Querious::Columnar::DataType.decimal128(10_u8, 2_i8))
    ct.columns[3].data_type.should eq(Querious::Columnar::DataType.date32)
    ct.columns[4].data_type.should eq(Querious::Columnar::DataType.binary_view)

    s2 = Querious::SQL::Parser.parse("CREATE EXTERNAL TABLE ext_t STORED AS PARQUET LOCATION 'file:///tmp/data.parquet'")
    ext = s2.as(Querious::SQL::CreateTableStatement)
    ext.external?.should be_true
    ext.stored_as.should eq("PARQUET")
    ext.location.should eq("file:///tmp/data.parquet")

    s3 = Querious::SQL::Parser.parse("CREATE TABLE t2 AS SELECT 1 AS a")
    ctas = s3.as(Querious::SQL::CreateTableStatement)
    ctas.as_query.should_not be_nil

    s4 = Querious::SQL::Parser.parse("CREATE OR REPLACE VIEW v1 (x) AS SELECT 1")
    cv = s4.as(Querious::SQL::CreateViewStatement)
    cv.or_replace?.should be_true
    cv.columns.should eq(["x"])

    s5 = Querious::SQL::Parser.parse("DROP TABLE IF EXISTS t2")
    dt = s5.as(Querious::SQL::DropTableStatement)
    dt.if_exists?.should be_true
    dt.name.table.should eq("t2")

    s6 = Querious::SQL::Parser.parse("DROP VIEW IF EXISTS v1")
    dv = s6.as(Querious::SQL::DropViewStatement)
    dv.if_exists?.should be_true
  end

  it "parses DML and Utility statements (INSERT, COPY, SHOW, DESCRIBE, SET, VALUES)" do
    ins1 = Querious::SQL::Parser.parse("INSERT INTO t (a, b) VALUES (1, 'x'), (2, 'y')").as(Querious::SQL::InsertStatement)
    ins1.table.table.should eq("t")
    ins1.columns.should eq(["a", "b"])
    ins1.values.not_nil!.size.should eq(2)

    ins2 = Querious::SQL::Parser.parse("INSERT INTO t SELECT a, b FROM s").as(Querious::SQL::InsertStatement)
    ins2.query.should_not be_nil

    del1 = Querious::SQL::Parser.parse("DELETE FROM t WHERE id = 42").as(Querious::SQL::DeleteStatement)
    del1.table.table.should eq("t")
    del1.selection.should_not be_nil

    del2 = Querious::SQL::Parser.parse("DELETE FROM analytics.events AS e").as(Querious::SQL::DeleteStatement)
    del2.table.schema.should eq("analytics")
    del2.table.table.should eq("events")
    del2.alias_name.should eq("e")
    del2.selection.should be_nil

    cp = Querious::SQL::Parser.parse("COPY (SELECT * FROM t) TO 'mem:///out.csv' OPTIONS (format 'csv', header 'true')").as(Querious::SQL::CopyStatement)
    cp.location.should eq("mem:///out.csv")
    cp.options["format"].should eq("csv")
    cp.source_query.should_not be_nil

    Querious::SQL::Parser.parse("SHOW TABLES").as(Querious::SQL::ShowStatement).kind.should eq(Querious::SQL::ShowKind::Tables)
    sc = Querious::SQL::Parser.parse("SHOW COLUMNS FROM t").as(Querious::SQL::ShowStatement)
    sc.kind.should eq(Querious::SQL::ShowKind::Columns)
    sc.target.not_nil!.table.should eq("t")
    Querious::SQL::Parser.parse("SHOW FUNCTIONS").as(Querious::SQL::ShowStatement).kind.should eq(Querious::SQL::ShowKind::Functions)
    Querious::SQL::Parser.parse("SHOW ALL").as(Querious::SQL::ShowStatement).kind.should eq(Querious::SQL::ShowKind::All)
    ss = Querious::SQL::Parser.parse("SHOW batch_size").as(Querious::SQL::ShowStatement)
    ss.kind.should eq(Querious::SQL::ShowKind::Setting)
    ss.setting_name.should eq("batch_size")

    desc = Querious::SQL::Parser.parse("DESCRIBE t").as(Querious::SQL::DescribeStatement)
    desc.target.table.should eq("t")

    set_s = Querious::SQL::Parser.parse("SET batch_size = 1024").as(Querious::SQL::SetStatement)
    set_s.name.should eq("batch_size")
    set_s.value.should eq("1024")

    vq = Querious::SQL::Parser.parse("VALUES (1, 'a'), (2, 'b')").as(Querious::SQL::QueryStatement).query
    vq.values.not_nil!.size.should eq(2)
  end

  it "parses WITH RECURSIVE, GROUPING SETS/ROLLUP/CUBE, USING/NATURAL JOIN, operators, arrays, FILTER, ORDER BY in aggs, UDTF" do
    rec = Querious::SQL::Parser.parse("WITH RECURSIVE nums(n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM nums WHERE n < 5) SELECT n FROM nums")
    rq = rec.as(Querious::SQL::QueryStatement).query
    rq.recursive?.should be_true
    rq.ctes[0].columns.should eq(["n"])

    gs = Querious::SQL::Parser.parse("SELECT a, b, SUM(v) FROM t GROUP BY ROLLUP(a, b)")
    gs_q = gs.as(Querious::SQL::QueryStatement).query
    gs_q.select.group_by[0].as(Querious::SQL::SqlGroupingSets).kind.should eq(Querious::SQL::SqlGroupingSetsKind::Rollup)

    cube = Querious::SQL::Parser.parse("SELECT a, b, SUM(v) FROM t GROUP BY CUBE(a, b)")
    cube.as(Querious::SQL::QueryStatement).query.select.group_by[0].as(Querious::SQL::SqlGroupingSets).kind.should eq(Querious::SQL::SqlGroupingSetsKind::Cube)

    gsets = Querious::SQL::Parser.parse("SELECT a, b, SUM(v) FROM t GROUP BY GROUPING SETS ((a, b), (a), ())")
    gsets.as(Querious::SQL::QueryStatement).query.select.group_by[0].as(Querious::SQL::SqlGroupingSets).sets.size.should eq(3)

    uj = Querious::SQL::Parser.parse("SELECT * FROM a JOIN b USING (id, k) NATURAL LEFT JOIN c").as(Querious::SQL::QueryStatement).query
    uj.select.joins[0].using_columns.should eq(["id", "k"])
    uj.select.joins[1].natural?.should be_true

    ops = Querious::SQL::Parser.parse(<<-SQL).as(Querious::SQL::QueryStatement).query
      SELECT
        a % 3,
        s1 || s2,
        (a & 7) | (b ^ 1),
        a << 2,
        a >> 1,
        x IS DISTINCT FROM y,
        x IS NOT DISTINCT FROM y,
        flag IS TRUE,
        flag IS NOT FALSE,
        ARRAY[1, 2, 3][1],
        COUNT(*) FILTER (WHERE a > 0),
        ARRAY_AGG(a ORDER BY a DESC),
        SUM(DISTINCT a),
        "MixedCol"
      FROM (VALUES (1, 2)) AS v(a, b)
    SQL
    ops.select.from.should be_a(Querious::SQL::ValuesTable)
    ops.select.projection.size.should eq(14)
    filt_fn = ops.select.projection[10].as(Querious::SQL::ExprItem).expr.as(Querious::SQL::SqlFunction)
    filt_fn.filter.should_not be_nil
    ord_fn = ops.select.projection[11].as(Querious::SQL::ExprItem).expr.as(Querious::SQL::SqlFunction)
    ord_fn.order_by.size.should eq(1)
    ord_fn.order_by[0].asc?.should be_false
    mixed = ops.select.projection[13].as(Querious::SQL::ExprItem).expr.as(Querious::SQL::SqlIdent)
    mixed.quoted_at?(0).should be_true

    udtf = Querious::SQL::Parser.parse("SELECT * FROM generate_series(1, 5) AS gs(n)").as(Querious::SQL::QueryStatement).query
    tf = udtf.select.from.as(Querious::SQL::TableFunctionFactor)
    tf.name.should eq("generate_series")
    tf.args.size.should eq(2)
    tf.column_aliases.should eq(["n"])
  end

  it "parses calendar, compound, and negative INTERVAL literals and DATE/TIMESTAMP literals" do
    q = Querious::SQL::Parser.parse("SELECT DATE '2024-03-15', TIMESTAMP '2024-03-15 10:20:30', INTERVAL '1 year 2 months 3 days', INTERVAL '-2' WEEK").as(Querious::SQL::QueryStatement).query
    iv1 = q.select.projection[2].as(Querious::SQL::ExprItem).expr.as(Querious::SQL::SqlInterval)
    iv1.months.should eq(14)
    iv1.days.should eq(3)
    iv2 = q.select.projection[3].as(Querious::SQL::ExprItem).expr.as(Querious::SQL::SqlInterval)
    iv2.days.should eq(-14)
  end

  it "preserves multi-byte UTF-8 string literals/quoted idents and parses EXTRACT(... FROM ...)" do
    q = Querious::SQL::Parser.parse(%(SELECT 'héllo', 'a🌍b', "café", EXTRACT(YEAR FROM ts), EXTRACT('dow' FROM ts) FROM t)).as(Querious::SQL::QueryStatement).query
    s1 = q.select.projection[0].as(Querious::SQL::ExprItem).expr.as(Querious::SQL::SqlLiteral).value.value.as(String)
    s2 = q.select.projection[1].as(Querious::SQL::ExprItem).expr.as(Querious::SQL::SqlLiteral).value.value.as(String)
    id = q.select.projection[2].as(Querious::SQL::ExprItem).expr.as(Querious::SQL::SqlIdent).parts[0]
    s1.should eq("héllo")
    s1.bytesize.should eq(6)
    s2.should eq("a🌍b")
    s2.bytesize.should eq(6)
    id.should eq("café")

    ex1 = q.select.projection[3].as(Querious::SQL::ExprItem).expr.as(Querious::SQL::SqlFunction)
    ex1.name.upcase.should eq("EXTRACT")
    ex1.args[0].as(Querious::SQL::SqlLiteral).value.value.should eq("YEAR")
    ex2 = q.select.projection[4].as(Querious::SQL::ExprItem).expr.as(Querious::SQL::SqlFunction)
    ex2.args[0].as(Querious::SQL::SqlLiteral).value.value.should eq("dow")
  end
end
