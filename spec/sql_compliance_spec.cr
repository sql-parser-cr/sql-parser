require "./spec_helper"

describe "SQL Dialect Compliance (ANSI, PostgreSQL, Streaming)" do
  ansi = SqlParser::AnsiDialect.new
  pg = SqlParser::PostgresDialect.new
  streaming = SqlParser::StreamingDialect.new

  it "supports full ANSI SQL queries, FETCH/OFFSET, window GROUPS/EXCLUDE, QUALIFY, LATERAL, and joins" do
    q = SqlParser.parse(<<-SQL, ansi).as(SqlParser::QueryStatement).query
      SELECT
        a,
        SUM(v) OVER (PARTITION BY a ORDER BY b GROUPS BETWEEN 1 PRECEDING AND 1 FOLLOWING EXCLUDE TIES) AS grp_sum
      FROM t1
      RIGHT SEMI JOIN t2 ON t1.id = t2.id
      RIGHT ANTI JOIN t3 ON t1.id = t3.id
      LEFT JOIN LATERAL (SELECT x FROM t4 WHERE t4.id = t1.id) AS lat ON TRUE
      QUALIFY grp_sum > 10
      ORDER BY a ASC NULLS FIRST
      OFFSET 5 ROWS
      FETCH NEXT 10 ROWS WITH TIES
      FOR UPDATE
    SQL

    q.offset.should eq(5_i64)
    q.limit.should eq(10_i64)
    q.fetch_with_ties?.should be_true
    q.lock_mode.should eq(SqlParser::LockMode::Update)
    q.select.qualify.should_not be_nil
    q.select.joins[0].join_type.should eq(SqlParser::JoinType::RightSemi)
    q.select.joins[1].join_type.should eq(SqlParser::JoinType::RightAnti)
    q.select.joins[2].relation.as(SqlParser::SubqueryTable).lateral?.should be_true

    frame = q.select.projection[1].as(SqlParser::ExprItem).expr.as(SqlParser::SqlFunction).over.not_nil!.frame.not_nil!
    frame.units.should eq(SqlParser::WindowFrameUnits::Groups)
    frame.exclude.should eq(SqlParser::WindowFrameExclude::Ties)
  end

  it "supports ANSI expressions, special functions, literals, nested comments, tuples, and placeholders" do
    q = SqlParser.parse(<<-SQL, ansi).as(SqlParser::QueryStatement).query
      /* outer /* nested */ comment */
      SELECT
        .5 + 5. + 0x10,
        X'DEADBEEF',
        B'1010',
        TIME '10:20:30',
        CURRENT_DATE,
        CURRENT_TIMESTAMP,
        TRIM(BOTH 'x' FROM name),
        SUBSTRING(name FROM 2 FOR 4),
        ts AT TIME ZONE 'UTC',
        flag IS NOT UNKNOWN,
        val BETWEEN SYMMETRIC 10 AND 1,
        code SIMILAR TO '(a|b)+' ESCAPE '\\',
        x = ANY(SELECT y FROM s),
        x > ALL(SELECT y FROM s),
        (a, b) = ROW(?, ?),
        ~mask,
        pg_catalog.lower(name)
      FROM items
    SQL

    q.select.projection.size.should eq(17)
    q.select.projection[6].as(SqlParser::ExprItem).expr.should be_a(SqlParser::SqlTrim)
    q.select.projection[7].as(SqlParser::ExprItem).expr.should be_a(SqlParser::SqlSubstring)
    q.select.projection[8].as(SqlParser::ExprItem).expr.should be_a(SqlParser::SqlAtTimeZone)
    q.select.projection[9].as(SqlParser::ExprItem).expr.as(SqlParser::SqlIsUnknown).negated?.should be_true
    q.select.projection[10].as(SqlParser::ExprItem).expr.as(SqlParser::SqlBetween).symmetric?.should be_true
    q.select.projection[11].as(SqlParser::ExprItem).expr.should be_a(SqlParser::SqlSimilarTo)
    q.select.projection[12].as(SqlParser::ExprItem).expr.as(SqlParser::SqlQuantifiedComparison).quantifier.should eq(SqlParser::QuantifierKind::Any)
    q.select.projection[13].as(SqlParser::ExprItem).expr.as(SqlParser::SqlQuantifiedComparison).quantifier.should eq(SqlParser::QuantifierKind::All)
    tup_cmp = q.select.projection[14].as(SqlParser::ExprItem).expr.as(SqlParser::SqlBinary)
    tup_cmp.left.should be_a(SqlParser::SqlTuple)
    tup_cmp.right.as(SqlParser::SqlTuple).elements[0].as(SqlParser::SqlPlaceholder).value.should eq("?")
    q.select.projection[15].as(SqlParser::ExprItem).expr.as(SqlParser::SqlUnary).op.should eq(SqlParser::SqlUnaryOp::BitNot)
    q.select.projection[16].as(SqlParser::ExprItem).expr.as(SqlParser::SqlFunction).name.should eq("pg_catalog.lower")
  end

  it "supports full DDL, DML, and Transaction Control statements" do
    stmts = SqlParser.parse_statements(<<-SQL, ansi)
      BEGIN TRANSACTION;
      CREATE SCHEMA IF NOT EXISTS app;
      CREATE TEMPORARY TABLE app.users (
        id BIGINT PRIMARY KEY,
        email VARCHAR(255) NOT NULL UNIQUE,
        score INT DEFAULT 0 CHECK (score >= 0),
        CONSTRAINT uq_email UNIQUE (email)
      );
      CREATE UNIQUE INDEX IF NOT EXISTS idx_users_email ON app.users (email ASC) WHERE score > 0;
      ALTER TABLE IF EXISTS app.users
        ADD COLUMN IF NOT EXISTS active BOOLEAN DEFAULT TRUE,
        DROP COLUMN IF EXISTS legacy CASCADE,
        RENAME COLUMN score TO points;
      INSERT INTO app.users DEFAULT VALUES;
      UPDATE app.users AS u SET points = points + 1 WHERE u.id = 1;
      TRUNCATE TABLE app.users RESTART IDENTITY CASCADE;
      SAVEPOINT sp1;
      ROLLBACK TO SAVEPOINT sp1;
      RELEASE SAVEPOINT sp1;
      DROP INDEX IF EXISTS app.idx_users_email CASCADE;
      DROP TABLE IF EXISTS app.users CASCADE;
      DROP SCHEMA IF EXISTS app CASCADE;
      COMMIT;
    SQL

    stmts.size.should eq(15)
    stmts[0].as(SqlParser::TransactionStatement).kind.should eq(SqlParser::TransactionKind::Begin)
    stmts[1].as(SqlParser::CreateSchemaStatement).if_not_exists?.should be_true
    ct = stmts[2].as(SqlParser::CreateTableStatement)
    ct.temporary?.should be_true
    ct.columns[0].primary_key?.should be_true
    ct.columns[1].unique?.should be_true
    ct.columns[2].default_expr.should_not be_nil
    ct.constraints.size.should eq(1)
    idx = stmts[3].as(SqlParser::CreateIndexStatement)
    idx.unique?.should be_true
    idx.predicate.should_not be_nil
    alt = stmts[4].as(SqlParser::AlterTableStatement)
    alt.actions.size.should eq(3)
    alt.actions[0].should be_a(SqlParser::AddColumnAction)
    alt.actions[1].should be_a(SqlParser::DropColumnAction)
    alt.actions[2].should be_a(SqlParser::RenameColumnAction)
    stmts[5].as(SqlParser::InsertStatement).default_values?.should be_true
    stmts[6].as(SqlParser::UpdateStatement).assignments.size.should eq(1)
    tr = stmts[7].as(SqlParser::TruncateStatement)
    tr.restart_identity?.should be_true
    tr.cascade?.should be_true
    stmts[8].as(SqlParser::TransactionStatement).kind.should eq(SqlParser::TransactionKind::Savepoint)
    stmts[9].as(SqlParser::TransactionStatement).name.should eq("sp1")
    stmts[10].as(SqlParser::TransactionStatement).kind.should eq(SqlParser::TransactionKind::ReleaseSavepoint)
    stmts[11].as(SqlParser::DropIndexStatement).cascade?.should be_true
    stmts[12].as(SqlParser::DropTableStatement).cascade?.should be_true
    stmts[13].as(SqlParser::DropSchemaStatement).cascade?.should be_true
    stmts[14].as(SqlParser::TransactionStatement).kind.should eq(SqlParser::TransactionKind::Commit)
  end

  it "enforces dialect boundaries cleanly between ANSI and PostgreSQL" do
    expect_raises(SqlParser::ParseError) { SqlParser.parse("SELECT 1::INT", ansi) }
    expect_raises(SqlParser::ParseError) { SqlParser.parse("SELECT * FROM t WHERE a ILIKE 'x%'", ansi) }
    expect_raises(SqlParser::ParseError) { SqlParser.parse("SELECT p -> 'a' FROM t", ansi) }
    expect_raises(SqlParser::ParseError) { SqlParser.parse("SELECT a ~ '^foo' FROM t", ansi) }
    expect_raises(SqlParser::ParseError) { SqlParser.parse("SELECT DISTINCT ON (a) a, b FROM t", ansi) }
    expect_raises(SqlParser::ParseError) { SqlParser.parse("DELETE FROM t WHERE id = 1 RETURNING *", ansi) }
    expect_raises(SqlParser::ParseError) { SqlParser.parse("SELECT $$hello$$", ansi) }
  end

  it "supports PostgreSQL extensions (DISTINCT ON, ON CONFLICT, RETURNING, dollar quotes, E-strings, JSON/regex ops, types)" do
    q = SqlParser.parse(<<-SQL, pg).as(SqlParser::QueryStatement).query
      WITH c AS MATERIALIZED (
        SELECT DISTINCT ON (user_id)
          user_id,
          payload #>> '{a,b}' AS val,
          tags @> ARRAY['pro'] AS is_pro,
          email ~* '^[a-z]+@' AS valid_email,
          $$raw 'dollar' string$$ AS dq,
          $tag$nested $$ ok$tag$ AS tq,
          E'line1\\nline2\\'ok' AS es,
          $1::UUID AS uid,
          $2::JSONB AS doc
        FROM events
        WHERE name ILIKE 'click%'
      )
      SELECT * FROM c
    SQL
    q.ctes[0].materialized.should eq(true)
    q.ctes[0].query.select.distinct_on.size.should eq(1)
    proj = q.ctes[0].query.select.projection
    proj[4].as(SqlParser::ExprItem).expr.as(SqlParser::SqlLiteral).value.should eq("raw 'dollar' string")
    proj[5].as(SqlParser::ExprItem).expr.as(SqlParser::SqlLiteral).value.should eq("nested $$ ok")
    proj[6].as(SqlParser::ExprItem).expr.as(SqlParser::SqlLiteral).value.should eq("line1\nline2'ok")
    proj[7].as(SqlParser::ExprItem).expr.as(SqlParser::SqlCast).data_type.should eq(SqlParser::DataType.uuid)
    proj[8].as(SqlParser::ExprItem).expr.as(SqlParser::SqlCast).data_type.should eq(SqlParser::DataType.jsonb)

    ups = SqlParser.parse(<<-SQL, pg).as(SqlParser::InsertStatement)
      INSERT INTO users (id, name) VALUES ($1, $2)
      ON CONFLICT (id) DO UPDATE SET name = EXCLUDED.name WHERE users.active = TRUE
      RETURNING id, name
    SQL
    ups.on_conflict.not_nil!.action.should eq(SqlParser::OnConflictAction::DoUpdate)
    ups.on_conflict.not_nil!.target_columns.should eq(["id"])
    ups.on_conflict.not_nil!.assignments.size.should eq(1)
    ups.returning.size.should eq(2)

    mv = SqlParser.parse("CREATE MATERIALIZED VIEW mv_stats AS SELECT 1", pg).as(SqlParser::CreateViewStatement)
    mv.materialized?.should be_true
    dmv = SqlParser.parse("DROP MATERIALIZED VIEW IF EXISTS mv_stats CASCADE", pg).as(SqlParser::DropViewStatement)
    dmv.materialized?.should be_true
    dmv.cascade?.should be_true
  end

  it "supports Streaming SQL extensions (SESSION TVF, WATERMARK FOR, EMIT modes)" do
    ct = SqlParser.parse(<<-SQL, streaming).as(SqlParser::CreateTableStatement)
      CREATE TABLE clicks (
        user_id BIGINT,
        ts TIMESTAMP(3),
        WATERMARK FOR ts AS ts - INTERVAL '5' SECOND
      )
    SQL
    ct.watermark.should_not be_nil
    ct.watermark.not_nil!.column.should eq("ts")

    q = SqlParser.parse(<<-SQL, streaming).as(SqlParser::QueryStatement).query
      SELECT window_start, COUNT(*)
      FROM SESSION(TABLE clicks, DESCRIPTOR(ts), INTERVAL '30' SECOND)
      GROUP BY window_start
      EMIT CHANGES
    SQL
    tvf = q.select.from.as(SqlParser::WindowTvf)
    tvf.kind.should eq(SqlParser::WindowTvfKind::Session)
    tvf.size_ns.should eq(30_000_000_000_i64)
    q.emit_mode.should eq(SqlParser::EmitMode::Changes)
  end
end
