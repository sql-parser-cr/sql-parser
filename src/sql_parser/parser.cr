require "./lexer"
require "./ast"

module SqlParser
  # Parses a single SQL statement into an AST `Statement`.
  #
  # Accepts an optional trailing semicolon and raises `ParseError` if any
  # unexpected trailing tokens remain or if syntax violates `dialect`.
  # Defaults to `StreamingDialect`.
  #
  # ```
  # stmt = SqlParser.parse("SELECT id, name FROM users WHERE active = TRUE")
  # query = stmt.as(SqlParser::QueryStatement).query
  # query.select.projection.size # => 2
  #
  # # Enforce strict ANSI SQL rules
  # ansi_stmt = SqlParser.parse(
  #   "SELECT CAST(id AS BIGINT) FROM users",
  #   dialect: SqlParser::AnsiDialect.new
  # )
  # ```
  def self.parse(sql : String, dialect : SqlDialect = StreamingDialect.new) : Statement
    Parser.parse(sql, dialect)
  end

  # Parses one or more semicolon-separated SQL statements into an `Array(Statement)`.
  #
  # Empty statements (consecutive or leading/trailing semicolons) are skipped.
  # Raises `ParseError` if two statements are not separated by `;` or if any
  # statement contains invalid syntax for `dialect`.
  #
  # ```
  # stmts = SqlParser.parse_statements(<<-SQL, dialect: SqlParser::PostgresDialect.new)
  #   BEGIN;
  #   UPDATE accounts SET balance = balance - 10 WHERE id = 1 RETURNING balance;
  #   COMMIT;
  # SQL
  # stmts.size # => 3
  # ```
  def self.parse_statements(sql : String, dialect : SqlDialect = StreamingDialect.new) : Array(Statement)
    Parser.parse_statements(sql, dialect)
  end

  # Stack-allocated, zero-overhead Pratt + recursive-descent SQL parser
  # operating directly over pointer-free 16-byte `LexToken`s.
  #
  # Most callers use the high-level `SqlParser.parse` or `SqlParser.parse_statements`
  # helpers. Instantiate `Parser` directly when parsing standalone fragments
  # (via `#parse_query` or `#parse_expr`) or when reusing tokens from `Tokenizer`.
  #
  # ```
  # tokens = SqlParser::Tokenizer.new("a + b * 2").tokenize
  # parser = SqlParser::Parser.new(tokens)
  # expr = parser.parse_expr
  # expr.as(SqlParser::SqlBinary).op # => SqlParser::BinaryOp::Add
  # ```
  struct Parser
    @src : String
    @tokens : Array(LexToken)
    @ptr : Pointer(LexToken)
    @unescaped : Array(String)?
    @last_idx : Int32
    @pos : Int32
    @dialect : SqlDialect

    # Tokenizes and parses a single SQL statement with an optional trailing semicolon.
    #
    # Raises `ParseError` on syntax errors, dialect violations, or trailing tokens.
    def self.parse(sql : String, dialect : SqlDialect = StreamingDialect.new) : Statement
      tokens, unescaped = Tokenizer.new(sql, dialect).tokenize_compact
      parser = new(sql, tokens, unescaped, dialect)
      stmt = parser.parse_statement
      parser.consume_optional_semicolon
      unless parser.eof?
        tok = parser.current
        raise ParseError.new("Unexpected trailing token #{parser.tok_text(tok).inspect}", parser.tok_span(tok))
      end
      stmt
    end

    # Tokenizes and parses zero or more semicolon-separated SQL statements.
    #
    # Raises `ParseError` on syntax errors, dialect violations, or missing `;` separators.
    def self.parse_statements(sql : String, dialect : SqlDialect = StreamingDialect.new) : Array(Statement)
      tokens, unescaped = Tokenizer.new(sql, dialect).tokenize_compact
      parser = new(sql, tokens, unescaped, dialect)
      stmts = [] of Statement
      loop do
        while parser.current.kind.semicolon?
          parser.consume_optional_semicolon
        end
        break if parser.eof?
        stmts << parser.parse_statement
        unless parser.eof? || parser.current.kind.semicolon?
          tok = parser.current
          raise ParseError.new("Expected ';' between statements, got #{parser.tok_text(tok).inspect}", parser.tok_span(tok))
        end
        parser.consume_optional_semicolon
      end
      stmts
    end

    # Creates a parser directly from the compact token stream returned by `Tokenizer#tokenize_compact`.
    def initialize(@src : String, @tokens : Array(LexToken), @unescaped : Array(String)?, @dialect : SqlDialect = StreamingDialect.new)
      @ptr = @tokens.to_unsafe
      @last_idx = @tokens.size - 1
      @pos = 0
    end

    # Creates a parser from a standard `Array(Token)` returned by `Tokenizer#tokenize`.
    def initialize(tokens : Array(Token), @dialect : SqlDialect = StreamingDialect.new)
      @src = ""
      pool = Array(String).new(tokens.size)
      compact = Array(LexToken).new(tokens.size)
      tokens.each_with_index do |t, idx|
        pool << t.text
        compact << LexToken.new(t.kind, t.offset, t.length, t.keyword, idx)
      end
      @tokens = compact
      @ptr = @tokens.to_unsafe
      @unescaped = pool
      @last_idx = @tokens.size - 1
      @pos = 0
    end

    # Returns `true` if the parser cursor is at the `TokenKind::Eof` sentinel.
    @[AlwaysInline]
    def eof? : Bool
      @ptr[@pos].kind.eof?
    end

    # Returns the `LexToken` at the current cursor position without advancing.
    @[AlwaysInline]
    def current : LexToken
      @ptr[@pos]
    end

    # Looks ahead `offset` tokens from the current position, clamping to the
    # trailing `Eof` token if `offset` extends past the end of the stream.
    @[AlwaysInline]
    def peek(offset : Int32 = 1) : LexToken
      idx = @pos + offset
      idx <= @last_idx ? @ptr[idx] : @ptr[@last_idx]
    end

    # Advances past the current token if it is a semicolon (`;`).
    @[AlwaysInline]
    def consume_optional_semicolon : Nil
      advance if @ptr[@pos].kind.semicolon?
    end

    # Materializes the text of `tok`, reading from the unescaped side pool or
    # slicing the source SQL string.
    @[AlwaysInline]
    def tok_text(tok : LexToken) : String
      if tok.unescaped_idx >= 0
        @unescaped.not_nil![tok.unescaped_idx]
      elsif tok.length == 0
        ""
      else
        @src.byte_slice(tok.offset, tok.length)
      end
    end

    # Computes the 1-based `line:col` `Span` for `tok` in the source SQL string.
    def tok_span(tok : LexToken) : Span
      SqlParser.span_at(@src, tok.offset)
    end

    # Parses an integer literal `LexToken` (decimal or `0x` hex) into an `Int64`.
    def tok_to_i64(tok : LexToken) : Int64
      if tok.unescaped_idx >= 0
        return @unescaped.not_nil![tok.unescaped_idx].to_i64
      end
      ptr = @src.to_unsafe + tok.offset
      n = tok.length
      if n > 2 && ptr[0] == 48_u8 && (ptr[1] == 120_u8 || ptr[1] == 88_u8)
        return @src.byte_slice(tok.offset + 2, n - 2).to_i64(16)
      end
      acc = 0_i64
      i = 0
      while i < n
        acc = acc * 10_i64 + (ptr[i] - 48_u8).to_i64
        i += 1
      end
      acc
    end

    # Parses a float literal `LexToken` into a `Float64`.
    @[AlwaysInline]
    def tok_to_f64(tok : LexToken) : Float64
      tok_text(tok).to_f64
    end

    # Returns `true` if `tok`'s text matches the uppercase ASCII string `upper`
    # case-insensitively without allocating.
    @[AlwaysInline]
    def tok_text_equals_ascii_ci?(tok : LexToken, upper : String) : Bool
      if tok.unescaped_idx >= 0
        return @unescaped.not_nil![tok.unescaped_idx].compare(upper, case_insensitive: true) == 0
      end
      return false unless tok.length == upper.bytesize
      ptr = @src.to_unsafe + tok.offset
      uptr = upper.to_unsafe
      i = 0
      while i < tok.length
        a = ptr[i]
        a = (a - 32_u8) if a >= 97_u8 && a <= 122_u8
        return false if a != uptr[i]
        i += 1
      end
      true
    end

    # Parses a single top-level SQL `Statement` starting at the current token.
    #
    # Dispatches `EXPLAIN`, DDL (`CREATE`, `DROP`, `ALTER`), DML (`INSERT`,
    # `UPDATE`, `DELETE`, `TRUNCATE`), transaction control (`BEGIN`, `START`,
    # `COMMIT`, `ROLLBACK`, `SAVEPOINT`, `RELEASE`), utility commands (`COPY`,
    # `SHOW`, `DESCRIBE`/`DESC`, `SET`), and falls back to `QueryStatement`
    # for `SELECT`, `WITH`, `VALUES`, and parenthesized queries.
    #
    # ```
    # tokens = SqlParser::Tokenizer.new("CREATE SCHEMA IF NOT EXISTS analytics").tokenize
    # stmt = SqlParser::Parser.new(tokens).parse_statement
    # stmt.as(SqlParser::CreateSchemaStatement).name # => "analytics"
    # ```
    def parse_statement : Statement
      tok = current
      if tok.kind.ident?
        case tok.keyword
        when .explain?
          advance
          analyze = consume_keyword?(Keyword::Analyze)
          verbose = consume_keyword?(Keyword::Verbose)
          analyze = true if !analyze && consume_keyword?(Keyword::Analyze)
          inner = parse_statement
          return ExplainStatement.new(inner, verbose: verbose, analyze: analyze)
        when .create?
          return parse_create_statement
        when .drop?
          return parse_drop_statement
        when .alter?
          return parse_alter_statement
        when .insert?
          return parse_insert_statement
        when .update?
          return parse_update_statement
        when .delete?
          return parse_delete_statement
        when .truncate?
          return parse_truncate_statement
        when .begin?, .start?, .commit?, .rollback?, .savepoint?, .release?
          return parse_transaction_statement
        when .copy?
          return parse_copy_statement
        when .show?
          return parse_show_statement
        when .describe?, .desc?
          return parse_describe_statement
        when .set?
          return parse_set_statement
        end
      end
      QueryStatement.new(parse_query)
    end

    # Parses a complete SQL `Query` (`[WITH ...] SELECT | VALUES | (query)`,
    # chained set operations, `ORDER BY`, `LIMIT`/`OFFSET` or `FETCH FIRST|NEXT`,
    # `FOR UPDATE|SHARE`, and optional streaming `EMIT` mode).
    #
    # ```
    # tokens = SqlParser::Tokenizer.new(
    #   "SELECT id FROM events ORDER BY id DESC FETCH FIRST 10 ROWS ONLY"
    # ).tokenize
    # query = SqlParser::Parser.new(tokens).parse_query
    # query.limit            # => 10_i64
    # query.fetch_with_ties? # => false
    # ```
    def parse_query : Query
      ctes = EMPTY_CTES
      recursive = false
      if consume_keyword?(Keyword::With)
        recursive = consume_keyword?(Keyword::Recursive)
        ctes = [] of Cte
        loop do
          name = expect_ident("CTE name")
          col_aliases = parse_optional_column_alias_list
          expect_keyword(Keyword::As)
          materialized : Bool? = nil
          if consume_keyword?(Keyword::Materialized)
            materialized = true
          elsif current.keyword?(Keyword::Not) && peek(1).keyword?(Keyword::Materialized)
            advance
            advance
            materialized = false
          end
          expect(TokenKind::LParen)
          cte_query = parse_query
          expect(TokenKind::RParen)
          ctes << Cte.new(name, cte_query, col_aliases, materialized: materialized)
          break unless consume?(TokenKind::Comma)
        end
      end

      left_query : Query? = nil
      values_rows : Array(Array(SqlExpr))? = nil
      select_stmt = if consume?(TokenKind::LParen)
                      sub = parse_query
                      expect(TokenKind::RParen)
                      left_query = sub
                      sub.select
                    elsif current.keyword?(Keyword::Values)
                      values_rows = parse_values_clause
                      Select.new(EMPTY_SELECT_ITEM)
                    else
                      parse_select
                    end

      set_ops = EMPTY_SET_OPS
      while (op_kind = parse_set_op_kind?)
        set_ops = [] of SetOpBranch if set_ops.same?(EMPTY_SET_OPS)
        all = if consume_keyword?(Keyword::All)
                true
              else
                consume_keyword?(Keyword::Distinct)
                false
              end
        right_q = if consume?(TokenKind::LParen)
                    sub = parse_query
                    expect(TokenKind::RParen)
                    sub
                  elsif current.keyword?(Keyword::Values)
                    Query.new(Select.new(EMPTY_SELECT_ITEM), values: parse_values_clause)
                  else
                    Query.new(parse_select)
                  end
        set_ops << SetOpBranch.new(op_kind, all, right_q)
      end

      order_by = EMPTY_ORDER_BY
      if consume_keyword?(Keyword::Order)
        expect_keyword(Keyword::By)
        order_by = parse_order_by_list
      end

      limit : Int64? = nil
      offset : Int64? = nil
      fetch_with_ties = false

      if consume_keyword?(Keyword::Limit)
        if consume_keyword?(Keyword::All)
          limit = nil
        else
          tok = expect(TokenKind::IntLiteral)
          limit = tok_to_i64(tok)
        end
      end
      if consume_keyword?(Keyword::Offset)
        tok = expect(TokenKind::IntLiteral)
        offset = tok_to_i64(tok)
        consume_keyword?(Keyword::Row) || consume_keyword?(Keyword::Rows)
      end
      # Also allow OFFSET before LIMIT (Postgres style)
      if limit.nil? && consume_keyword?(Keyword::Limit)
        if consume_keyword?(Keyword::All)
          limit = nil
        else
          tok = expect(TokenKind::IntLiteral)
          limit = tok_to_i64(tok)
        end
      end
      # ANSI SQL `FETCH FIRST | NEXT [n] ROW | ROWS ONLY | WITH TIES`
      if limit.nil? && consume_keyword?(Keyword::Fetch)
        unless consume_keyword?(Keyword::First) || consume_keyword?(Keyword::Next)
          raise ParseError.new("Expected FIRST or NEXT after FETCH", tok_span(current))
        end
        if current.kind.int_literal?
          limit = tok_to_i64(advance)
        else
          limit = 1_i64
        end
        unless consume_keyword?(Keyword::Row) || consume_keyword?(Keyword::Rows)
          raise ParseError.new("Expected ROW or ROWS in FETCH clause", tok_span(current))
        end
        if consume_keyword?(Keyword::Only)
          fetch_with_ties = false
        elsif consume_keyword?(Keyword::With)
          expect_keyword(Keyword::Ties)
          fetch_with_ties = true
        else
          raise ParseError.new("Expected ONLY or WITH TIES in FETCH clause", tok_span(current))
        end
      end

      lock_mode : LockMode? = nil
      if consume_keyword?(Keyword::For)
        if consume_keyword?(Keyword::Update)
          lock_mode = LockMode::Update
        elsif consume_keyword?(Keyword::Share)
          lock_mode = LockMode::Share
        else
          raise ParseError.new("Expected UPDATE or SHARE after FOR", tok_span(current))
        end
      end

      emit_mode : EmitMode? = nil
      if @dialect.supports_streaming_keywords? && consume_keyword?(Keyword::Emit)
        if consume_keyword?(Keyword::Changes)
          emit_mode = EmitMode::Changes
        elsif consume_keyword?(Keyword::Final)
          emit_mode = EmitMode::Final
        elsif consume_keyword?(Keyword::On)
          expect_keyword(Keyword::Watermark)
          emit_mode = EmitMode::OnWatermark
        else
          raise ParseError.new("Expected CHANGES, FINAL, or ON WATERMARK after EMIT", tok_span(current))
        end
      end

      Query.new(
        select_stmt,
        ctes: ctes,
        order_by: order_by,
        limit: limit,
        offset: offset,
        emit_mode: emit_mode,
        set_ops: set_ops,
        left_query: left_query,
        recursive: recursive,
        values: values_rows,
        fetch_with_ties: fetch_with_ties,
        lock_mode: lock_mode,
      )
    end

    private def parse_order_by_list : Array(OrderByItem)
      order_by = [] of OrderByItem
      loop do
        expr = parse_expr
        asc = true
        if consume_keyword?(Keyword::Asc)
          asc = true
        elsif consume_keyword?(Keyword::Desc)
          asc = false
        end
        nulls_first = !asc # SQL standard: DESC defaults to NULLS FIRST, ASC to NULLS LAST
        if consume_keyword?(Keyword::Nulls)
          if consume_keyword?(Keyword::First)
            nulls_first = true
          elsif consume_keyword?(Keyword::Last)
            nulls_first = false
          else
            raise ParseError.new("Expected FIRST or LAST after NULLS", tok_span(current))
          end
        end
        order_by << OrderByItem.new(expr, asc: asc, nulls_first: nulls_first)
        break unless consume?(TokenKind::Comma)
      end
      order_by
    end

    private def parse_values_clause : Array(Array(SqlExpr))
      expect_keyword(Keyword::Values)
      rows = [] of Array(SqlExpr)
      loop do
        expect(TokenKind::LParen)
        row = [] of SqlExpr
        unless current.kind.r_paren?
          loop do
            row << parse_expr
            break unless consume?(TokenKind::Comma)
          end
        end
        expect(TokenKind::RParen)
        rows << row
        break unless consume?(TokenKind::Comma)
      end
      rows
    end

    private def parse_optional_column_alias_list : Array(String)
      return EMPTY_STRINGS unless consume?(TokenKind::LParen)
      cols = [] of String
      unless current.kind.r_paren?
        loop do
          cols << expect_ident("column alias")
          break unless consume?(TokenKind::Comma)
        end
      end
      expect(TokenKind::RParen)
      cols
    end

    private def parse_table_reference : TableReference
      p1 = expect_ident("table name")
      return TableReference.new(p1) unless consume?(TokenKind::Dot)
      p2 = expect_ident("table name part")
      return TableReference.new(p2, schema: p1) unless consume?(TokenKind::Dot)
      p3 = expect_ident("table name part")
      if current.kind.dot?
        raise ParseError.new("Invalid table reference #{p1}.#{p2}.#{p3}...", tok_span(current))
      end
      TableReference.new(p3, schema: p2, catalog: p1)
    end

    private def parse_optional_returning : Array(SelectItem)
      return EMPTY_SELECT_ITEM unless current.keyword?(Keyword::Returning)
      unless @dialect.supports_returning?
        raise ParseError.new("Dialect #{@dialect.name} does not support RETURNING clause", tok_span(current))
      end
      advance # RETURNING
      items = [] of SelectItem
      loop do
        items << parse_select_item
        break unless consume?(TokenKind::Comma)
      end
      items
    end

    private def parse_column_def : ColumnDef
      col_quoted = current.kind.quoted_ident?
      col_name = expect_ident("column name")
      dt = parse_data_type
      nullable = true
      default_expr : SqlExpr? = nil
      primary_key = false
      unique = false

      loop do
        if consume_keyword?(Keyword::Not)
          expect_keyword(Keyword::Null)
          nullable = false
        elsif consume_keyword?(Keyword::Null)
          nullable = true
        elsif consume_keyword?(Keyword::Default)
          default_expr = parse_expr
        elsif consume_keyword?(Keyword::Primary)
          expect_keyword(Keyword::Key)
          primary_key = true
          nullable = false
        elsif consume_keyword?(Keyword::Unique)
          unique = true
        elsif consume_keyword?(Keyword::Check)
          expect(TokenKind::LParen)
          parse_expr
          expect(TokenKind::RParen)
        elsif consume_keyword?(Keyword::References)
          parse_table_reference
          parse_optional_column_alias_list if current.kind.l_paren?
        else
          break
        end
      end

      ColumnDef.new(
        col_name,
        dt,
        nullable,
        quoted: col_quoted,
        default_expr: default_expr,
        primary_key: primary_key,
        unique: unique,
      )
    end

    private def parse_table_constraint : TableConstraint
      cname : String? = nil
      if consume_keyword?(Keyword::Constraint)
        cname = expect_ident("constraint name")
      end

      if consume_keyword?(Keyword::Primary)
        expect_keyword(Keyword::Key)
        cols = parse_optional_column_alias_list
        TableConstraint.new(TableConstraintKind::PrimaryKey, name: cname, columns: cols)
      elsif consume_keyword?(Keyword::Unique)
        cols = parse_optional_column_alias_list
        TableConstraint.new(TableConstraintKind::Unique, name: cname, columns: cols)
      elsif consume_keyword?(Keyword::Foreign)
        expect_keyword(Keyword::Key)
        cols = parse_optional_column_alias_list
        expect_keyword(Keyword::References)
        ftable = parse_table_reference
        fcols = parse_optional_column_alias_list
        TableConstraint.new(TableConstraintKind::ForeignKey, name: cname, columns: cols, foreign_table: ftable, foreign_columns: fcols)
      elsif consume_keyword?(Keyword::Check)
        expect(TokenKind::LParen)
        expr = parse_expr
        expect(TokenKind::RParen)
        TableConstraint.new(TableConstraintKind::Check, name: cname, expr: expr)
      else
        raise ParseError.new("Expected PRIMARY KEY, UNIQUE, FOREIGN KEY, or CHECK constraint", tok_span(current))
      end
    end

    private def parse_create_statement : Statement
      expect_keyword(Keyword::Create)
      or_replace = false
      if consume_keyword?(Keyword::Or)
        expect_keyword(Keyword::Replace)
        or_replace = true
      end

      # CREATE SCHEMA [IF NOT EXISTS] name
      if consume_keyword?(Keyword::Schema)
        if_not_exists = false
        if consume_keyword?(Keyword::If)
          expect_keyword(Keyword::Not)
          expect_keyword(Keyword::Exists)
          if_not_exists = true
        end
        return CreateSchemaStatement.new(expect_ident("schema name"), if_not_exists: if_not_exists)
      end

      # CREATE [UNIQUE] INDEX [IF NOT EXISTS] name ON table (cols...) [WHERE ...]
      unique_index = consume_keyword?(Keyword::Unique)
      if consume_keyword?(Keyword::Index)
        if_not_exists = false
        if consume_keyword?(Keyword::If)
          expect_keyword(Keyword::Not)
          expect_keyword(Keyword::Exists)
          if_not_exists = true
        end
        idx_name = expect_ident("index name")
        expect_keyword(Keyword::On)
        tbl = parse_table_reference
        expect(TokenKind::LParen)
        cols = parse_order_by_list
        expect(TokenKind::RParen)
        pred = consume_keyword?(Keyword::Where) ? parse_expr : nil
        return CreateIndexStatement.new(idx_name, tbl, cols, unique: unique_index, if_not_exists: if_not_exists, predicate: pred)
      end
      raise ParseError.new("Expected INDEX after CREATE UNIQUE", tok_span(current)) if unique_index

      # CREATE [OR REPLACE] [MATERIALIZED] VIEW
      materialized = consume_keyword?(Keyword::Materialized)
      if consume_keyword?(Keyword::View)
        name_quoted = current.kind.quoted_ident?
        ref = parse_table_reference
        col_aliases = parse_optional_column_alias_list
        expect_keyword(Keyword::As)
        query = parse_query
        return CreateViewStatement.new(ref, query, or_replace: or_replace, columns: col_aliases, name_quoted: name_quoted, materialized: materialized)
      end
      raise ParseError.new("Expected VIEW after CREATE MATERIALIZED", tok_span(current)) if materialized

      temporary = consume_keyword?(Keyword::Temp) || consume_keyword?(Keyword::Temporary)
      external = consume_keyword?(Keyword::External)
      expect_keyword(Keyword::Table)
      if_not_exists = false
      if consume_keyword?(Keyword::If)
        expect_keyword(Keyword::Not)
        expect_keyword(Keyword::Exists)
        if_not_exists = true
      end

      name_quoted = current.kind.quoted_ident?
      ref = parse_table_reference
      columns = EMPTY_COLUMNS
      constraints = EMPTY_CONSTRAINTS
      watermark : WatermarkDef? = nil

      if consume?(TokenKind::LParen)
        unless current.kind.r_paren?
          columns = [] of ColumnDef
          loop do
            if current.keyword?(Keyword::Constraint) || current.keyword?(Keyword::Primary) ||
               current.keyword?(Keyword::Unique) || current.keyword?(Keyword::Foreign) ||
               current.keyword?(Keyword::Check)
              constraints = [] of TableConstraint if constraints.same?(EMPTY_CONSTRAINTS)
              constraints << parse_table_constraint
            elsif @dialect.supports_streaming_keywords? && consume_keyword?(Keyword::Watermark)
              expect_keyword(Keyword::For)
              wm_col = expect_ident("watermark column")
              expect_keyword(Keyword::As)
              wm_expr = parse_expr
              watermark = WatermarkDef.new(wm_col, wm_expr)
            else
              columns << parse_column_def
            end
            break unless consume?(TokenKind::Comma)
          end
        end
        expect(TokenKind::RParen)
      end

      stored_as : String? = nil
      location : String? = nil
      options = EMPTY_OPTIONS
      as_query : Query? = nil

      if consume_keyword?(Keyword::As)
        as_query = parse_query
      else
        loop do
          if consume_keyword?(Keyword::Stored)
            expect_keyword(Keyword::As)
            stored_as = expect_ident("format").upcase
          elsif consume_keyword?(Keyword::Location)
            location = tok_text(expect(TokenKind::StringLiteral))
          elsif consume_keyword?(Keyword::Options)
            options = {} of String => String if options.same?(EMPTY_OPTIONS)
            options.merge!(parse_options_clause)
          elsif consume_keyword?(Keyword::With)
            consume_keyword?(Keyword::Header)
            if current.kind.l_paren?
              options = {} of String => String if options.same?(EMPTY_OPTIONS)
              options.merge!(parse_options_clause)
            end
          else
            break
          end
        end
      end

      CreateTableStatement.new(
        ref,
        columns: columns,
        if_not_exists: if_not_exists,
        external: external,
        stored_as: stored_as,
        location: location,
        as_query: as_query,
        options: options,
        name_quoted: name_quoted,
        temporary: temporary,
        constraints: constraints,
        watermark: watermark,
      )
    end

    private def parse_drop_statement : Statement
      expect_keyword(Keyword::Drop)

      if consume_keyword?(Keyword::Schema)
        if_exists = parse_if_exists?
        name = expect_ident("schema name")
        cascade = parse_drop_behavior?
        return DropSchemaStatement.new(name, if_exists: if_exists, cascade: cascade)
      end

      if consume_keyword?(Keyword::Index)
        if_exists = parse_if_exists?
        ref = parse_table_reference
        cascade = parse_drop_behavior?
        return DropIndexStatement.new(ref, if_exists: if_exists, cascade: cascade)
      end

      materialized = consume_keyword?(Keyword::Materialized)
      is_view = if consume_keyword?(Keyword::View)
                  true
                else
                  raise ParseError.new("Expected VIEW after DROP MATERIALIZED", tok_span(current)) if materialized
                  expect_keyword(Keyword::Table)
                  false
                end
      if_exists = parse_if_exists?
      name_quoted = current.kind.quoted_ident?
      ref = parse_table_reference
      cascade = parse_drop_behavior?
      if is_view
        DropViewStatement.new(ref, if_exists: if_exists, name_quoted: name_quoted, materialized: materialized, cascade: cascade)
      else
        DropTableStatement.new(ref, if_exists: if_exists, name_quoted: name_quoted, cascade: cascade)
      end
    end

    private def parse_if_exists? : Bool
      return false unless consume_keyword?(Keyword::If)
      expect_keyword(Keyword::Exists)
      true
    end

    private def parse_drop_behavior? : Bool
      if consume_keyword?(Keyword::Cascade)
        true
      else
        consume_keyword?(Keyword::Restrict)
        false
      end
    end

    private def parse_alter_statement : Statement
      expect_keyword(Keyword::Alter)
      expect_keyword(Keyword::Table)
      if_exists = parse_if_exists?
      table = parse_table_reference
      actions = [] of AlterTableAction
      loop do
        if consume_keyword?(Keyword::Add)
          consume_keyword?(Keyword::Column)
          col_ine = false
          if consume_keyword?(Keyword::If)
            expect_keyword(Keyword::Not)
            expect_keyword(Keyword::Exists)
            col_ine = true
          end
          actions << AddColumnAction.new(parse_column_def, if_not_exists: col_ine)
        elsif consume_keyword?(Keyword::Drop)
          consume_keyword?(Keyword::Column)
          col_ie = parse_if_exists?
          col_name = expect_ident("column name")
          cascade = parse_drop_behavior?
          actions << DropColumnAction.new(col_name, if_exists: col_ie, cascade: cascade)
        elsif consume_keyword?(Keyword::Rename)
          if consume_keyword?(Keyword::To)
            actions << RenameTableAction.new(parse_table_reference)
          else
            consume_keyword?(Keyword::Column)
            old_name = expect_ident("old column name")
            expect_keyword(Keyword::To)
            new_name = expect_ident("new column name")
            actions << RenameColumnAction.new(old_name, new_name)
          end
        else
          raise ParseError.new("Expected ADD, DROP, or RENAME action in ALTER TABLE", tok_span(current))
        end
        break unless consume?(TokenKind::Comma)
      end
      AlterTableStatement.new(table, actions, if_exists: if_exists)
    end

    private def parse_insert_statement : Statement
      expect_keyword(Keyword::Insert)
      expect_keyword(Keyword::Into)
      ref = parse_table_reference
      cols = EMPTY_STRINGS
      if current.kind.l_paren? && !(peek(1).keyword?(Keyword::Select) || peek(1).keyword?(Keyword::With) || peek(1).keyword?(Keyword::Values))
        cols = parse_optional_column_alias_list
      end

      values : Array(Array(SqlExpr))? = nil
      query : Query? = nil
      default_values = false

      if consume_keyword?(Keyword::Default)
        expect_keyword(Keyword::Values)
        default_values = true
      elsif current.keyword?(Keyword::Values)
        values = parse_values_clause
      else
        query = parse_query
      end

      on_conflict : OnConflictClause? = nil
      if consume_keyword?(Keyword::On)
        expect_keyword(Keyword::Conflict)
        target_cols = parse_optional_column_alias_list
        expect_keyword(Keyword::Do)
        if consume_keyword?(Keyword::Nothing)
          on_conflict = OnConflictClause.new(OnConflictAction::DoNothing, target_columns: target_cols)
        elsif consume_keyword?(Keyword::Update)
          expect_keyword(Keyword::Set)
          assignments = parse_assignments
          sel = consume_keyword?(Keyword::Where) ? parse_expr : nil
          on_conflict = OnConflictClause.new(OnConflictAction::DoUpdate, target_columns: target_cols, assignments: assignments, selection: sel)
        else
          raise ParseError.new("Expected NOTHING or UPDATE after ON CONFLICT DO", tok_span(current))
        end
      end

      returning = parse_optional_returning
      InsertStatement.new(
        ref,
        columns: cols,
        values: values,
        query: query,
        default_values: default_values,
        on_conflict: on_conflict,
        returning: returning,
      )
    end

    private def parse_assignments : Array(Assignment)
      assignments = [] of Assignment
      loop do
        col = expect_ident("column name")
        expect(TokenKind::Eq)
        val = parse_expr
        assignments << Assignment.new(col, val)
        break unless consume?(TokenKind::Comma)
      end
      assignments
    end

    private def parse_update_statement : Statement
      expect_keyword(Keyword::Update)
      ref = parse_table_reference
      alias_name : String? = nil
      if consume_keyword?(Keyword::As)
        alias_name = expect_ident("table alias")
      elsif current.kind.ident? && !current.keyword.clause_keyword?
        alias_name = tok_text(advance)
      end
      expect_keyword(Keyword::Set)
      assignments = parse_assignments
      from = consume_keyword?(Keyword::From) ? parse_table_factor : nil
      selection = consume_keyword?(Keyword::Where) ? parse_expr : nil
      returning = parse_optional_returning
      UpdateStatement.new(ref, assignments, alias_name: alias_name, from: from, selection: selection, returning: returning)
    end

    private def parse_delete_statement : Statement
      expect_keyword(Keyword::Delete)
      expect_keyword(Keyword::From)
      ref = parse_table_reference
      alias_name : String? = nil
      if consume_keyword?(Keyword::As)
        alias_name = expect_ident("table alias")
      elsif current.kind.ident? && !current.keyword.clause_keyword?
        alias_name = tok_text(advance)
      end
      using = consume_keyword?(Keyword::Using) ? parse_table_factor : nil
      selection = consume_keyword?(Keyword::Where) ? parse_expr : nil
      returning = parse_optional_returning
      DeleteStatement.new(ref, alias_name: alias_name, selection: selection, using: using, returning: returning)
    end

    private def parse_truncate_statement : Statement
      expect_keyword(Keyword::Truncate)
      consume_keyword?(Keyword::Table)
      tables = [parse_table_reference]
      while consume?(TokenKind::Comma)
        tables << parse_table_reference
      end
      restart_identity = false
      if consume_keyword?(Keyword::Restart)
        expect_keyword(Keyword::Identity)
        restart_identity = true
      elsif consume_keyword?(Keyword::Continue)
        expect_keyword(Keyword::Identity)
      end
      cascade = parse_drop_behavior?
      TruncateStatement.new(tables, cascade: cascade, restart_identity: restart_identity)
    end

    private def parse_transaction_statement : Statement
      if consume_keyword?(Keyword::Begin)
        consume_keyword?(Keyword::Transaction) || consume_keyword?(Keyword::Work)
        TransactionStatement.new(TransactionKind::Begin)
      elsif consume_keyword?(Keyword::Start)
        expect_keyword(Keyword::Transaction)
        TransactionStatement.new(TransactionKind::Begin)
      elsif consume_keyword?(Keyword::Commit)
        consume_keyword?(Keyword::Transaction) || consume_keyword?(Keyword::Work)
        TransactionStatement.new(TransactionKind::Commit)
      elsif consume_keyword?(Keyword::Rollback)
        consume_keyword?(Keyword::Transaction) || consume_keyword?(Keyword::Work)
        sp : String? = nil
        if consume_keyword?(Keyword::To)
          consume_keyword?(Keyword::Savepoint)
          sp = expect_ident("savepoint name")
        end
        TransactionStatement.new(TransactionKind::Rollback, name: sp)
      elsif consume_keyword?(Keyword::Savepoint)
        TransactionStatement.new(TransactionKind::Savepoint, name: expect_ident("savepoint name"))
      else
        expect_keyword(Keyword::Release)
        consume_keyword?(Keyword::Savepoint)
        TransactionStatement.new(TransactionKind::ReleaseSavepoint, name: expect_ident("savepoint name"))
      end
    end

    private def parse_copy_statement : Statement
      expect_keyword(Keyword::Copy)
      source_query : Query? = nil
      source_table : TableReference? = nil
      if consume?(TokenKind::LParen)
        source_query = parse_query
        expect(TokenKind::RParen)
      else
        source_table = parse_table_reference
      end
      expect_keyword(Keyword::To)
      location = tok_text(expect(TokenKind::StringLiteral))
      options = EMPTY_OPTIONS
      if consume_keyword?(Keyword::Stored)
        expect_keyword(Keyword::As)
        options = {} of String => String if options.same?(EMPTY_OPTIONS)
        options["format"] = expect_ident("format").downcase
      end
      if consume_keyword?(Keyword::Options) || consume_keyword?(Keyword::With)
        options = {} of String => String if options.same?(EMPTY_OPTIONS)
        options.merge!(parse_options_clause)
      end
      CopyStatement.new(location, source_query: source_query, source_table: source_table, options: options)
    end

    private def parse_options_clause : Hash(String, String)
      opts = {} of String => String
      expect(TokenKind::LParen)
      unless current.kind.r_paren?
        loop do
          key = if current.kind.string_literal?
                  tok_text(advance)
                else
                  expect_ident("option key")
                end
          consume?(TokenKind::Eq)
          val = parse_option_value
          opts[key.downcase] = val
          break unless consume?(TokenKind::Comma)
        end
      end
      expect(TokenKind::RParen)
      opts
    end

    private def parse_option_value : String
      tok = current
      case tok.kind
      when .string_literal?, .int_literal?, .float_literal?, .ident?, .quoted_ident?
        tok_text(advance)
      else
        raise ParseError.new("Expected option value, got #{tok_text(tok).inspect}", tok_span(tok))
      end
    end

    private def parse_show_statement : Statement
      expect_keyword(Keyword::Show)
      if consume_keyword?(Keyword::Tables)
        ShowStatement.new(ShowKind::Tables)
      elsif consume_keyword?(Keyword::Columns)
        expect_keyword(Keyword::From)
        ShowStatement.new(ShowKind::Columns, target: parse_table_reference)
      elsif consume_keyword?(Keyword::Functions)
        ShowStatement.new(ShowKind::Functions)
      elsif consume_keyword?(Keyword::All)
        ShowStatement.new(ShowKind::All)
      else
        parts = [expect_ident("setting name")]
        while consume?(TokenKind::Dot)
          parts << expect_ident("setting name part")
        end
        ShowStatement.new(ShowKind::Setting, setting_name: parts.join('.'))
      end
    end

    private def parse_describe_statement : Statement
      advance # DESCRIBE or DESC
      DescribeStatement.new(parse_table_reference)
    end

    private def parse_set_statement : Statement
      expect_keyword(Keyword::Set)
      parts = [expect_ident("setting name")]
      while consume?(TokenKind::Dot)
        parts << expect_ident("setting name part")
      end
      unless consume?(TokenKind::Eq) || consume_keyword?(Keyword::To)
        raise ParseError.new("Expected '=' or 'TO' in SET statement", tok_span(current))
      end
      val = if consume?(TokenKind::Minus)
              "-#{parse_option_value}"
            else
              parse_option_value
            end
      SetStatement.new(parts.join('.'), val)
    end

    private def parse_set_op_kind? : SetOpKind?
      tok = current
      return nil unless tok.kind.ident?
      case tok.keyword
      when .union?
        advance
        SetOpKind::Union
      when .intersect?
        advance
        SetOpKind::Intersect
      when .except?
        advance
        SetOpKind::Except
      else
        nil
      end
    end

    private def parse_select : Select
      expect_keyword(Keyword::Select)

      distinct = false
      distinct_on = EMPTY_EXPRS
      if consume_keyword?(Keyword::Distinct)
        distinct = true
        if current.keyword?(Keyword::On)
          unless @dialect.supports_distinct_on?
            raise ParseError.new("Dialect #{@dialect.name} does not support DISTINCT ON", tok_span(current))
          end
          advance # ON
          expect(TokenKind::LParen)
          distinct_on = [] of SqlExpr
          loop do
            distinct_on << parse_expr
            break unless consume?(TokenKind::Comma)
          end
          expect(TokenKind::RParen)
        end
      else
        consume_keyword?(Keyword::All)
      end

      projection = Array(SelectItem).new(8)
      loop do
        projection << parse_select_item
        break unless consume?(TokenKind::Comma)
      end

      from : TableFactor? = nil
      joins = EMPTY_JOINS
      if consume_keyword?(Keyword::From)
        from = parse_table_factor
        loop do
          if join = parse_optional_join
            joins = [] of JoinClause if joins.same?(EMPTY_JOINS)
            joins << join
          elsif consume?(TokenKind::Comma)
            joins = [] of JoinClause if joins.same?(EMPTY_JOINS)
            rhs = parse_table_factor
            joins << JoinClause.new(JoinType::Inner, rhs, nil, cross: true)
          else
            break
          end
        end
      end

      selection = consume_keyword?(Keyword::Where) ? parse_expr : nil

      group_by = EMPTY_EXPRS
      if consume_keyword?(Keyword::Group)
        expect_keyword(Keyword::By)
        group_by = [] of SqlExpr
        loop do
          group_by << parse_group_by_item
          break unless consume?(TokenKind::Comma)
        end
      end

      having = consume_keyword?(Keyword::Having) ? parse_expr : nil

      if consume_keyword?(Keyword::Window)
        named_windows = {} of String => SqlWindowSpec
        loop do
          wname = expect_ident("window name")
          expect_keyword(Keyword::As)
          named_windows[wname.downcase] = parse_window_spec
          break unless consume?(TokenKind::Comma)
        end
        projection = projection.map do |item|
          if item.is_a?(ExprItem)
            ExprItem.new(resolve_named_windows(item.expr, named_windows), item.alias_name).as(SelectItem)
          else
            item
          end
        end
      end

      qualify = consume_keyword?(Keyword::Qualify) ? parse_expr : nil

      Select.new(
        projection: projection,
        from: from,
        joins: joins,
        selection: selection,
        group_by: group_by,
        having: having,
        distinct: distinct,
        distinct_on: distinct_on,
        qualify: qualify,
      )
    end

    private def resolve_named_windows(expr : SqlExpr, windows : Hash(String, SqlWindowSpec)) : SqlExpr
      case expr
      when SqlFunction
        new_args = if expr.args.empty?
                     EMPTY_EXPRS
                   else
                     arr = Array(SqlExpr).new(expr.args.size)
                     expr.args.each { |a| arr << resolve_named_windows(a, windows) }
                     arr
                   end
        new_over = if ov = expr.over
                     if wn = ov.window_name
                       windows[wn.downcase]? || raise ParseError.new("Unknown WINDOW name #{wn.inspect}", tok_span(current))
                     else
                       ov
                     end
                   else
                     nil
                   end
        SqlFunction.new(expr.name, new_args, wildcard: expr.wildcard?, over: new_over, distinct: expr.distinct?, filter: expr.filter, order_by: expr.order_by)
      when SqlBinary
        SqlBinary.new(resolve_named_windows(expr.left, windows), expr.op, resolve_named_windows(expr.right, windows))
      when SqlExtendedBinary
        SqlExtendedBinary.new(resolve_named_windows(expr.left, windows), expr.op, resolve_named_windows(expr.right, windows))
      when SqlUnary
        SqlUnary.new(expr.op, resolve_named_windows(expr.expr, windows))
      when SqlCast
        SqlCast.new(resolve_named_windows(expr.expr, windows), expr.data_type)
      when SqlIsNull
        SqlIsNull.new(resolve_named_windows(expr.expr, windows), expr.negated?)
      when SqlIsBool
        SqlIsBool.new(resolve_named_windows(expr.expr, windows), expr.expected?, expr.negated?)
      when SqlCase
        new_branches = Array({SqlExpr, SqlExpr}).new(expr.branches.size)
        expr.branches.each do |c, v|
          new_branches << {resolve_named_windows(c, windows), resolve_named_windows(v, windows)}
        end
        new_else = expr.else_expr.try { |e| resolve_named_windows(e, windows) }
        SqlCase.new(new_branches, new_else)
      else
        expr
      end
    end

    private def parse_grouping_set_list : Array(Array(SqlExpr))
      expect(TokenKind::LParen)
      sets = [] of Array(SqlExpr)
      unless current.kind.r_paren?
        loop do
          if consume?(TokenKind::LParen)
            items = [] of SqlExpr
            unless current.kind.r_paren?
              loop do
                items << parse_expr
                break unless consume?(TokenKind::Comma)
              end
            end
            expect(TokenKind::RParen)
            sets << items
          else
            sets << [parse_expr]
          end
          break unless consume?(TokenKind::Comma)
        end
      end
      expect(TokenKind::RParen)
      sets
    end

    private def parse_group_by_item : SqlExpr
      if current.keyword?(Keyword::Grouping) && peek(1).keyword?(Keyword::Sets)
        advance # GROUPING
        advance # SETS
        return SqlGroupingSets.new(SqlGroupingSetsKind::GroupingSets, parse_grouping_set_list)
      elsif current.keyword?(Keyword::Rollup) && peek(1).kind.l_paren?
        advance # ROLLUP
        return SqlGroupingSets.new(SqlGroupingSetsKind::Rollup, parse_grouping_set_list)
      elsif current.keyword?(Keyword::Cube) && peek(1).kind.l_paren?
        advance # CUBE
        return SqlGroupingSets.new(SqlGroupingSetsKind::Cube, parse_grouping_set_list)
      end

      parse_expr
    end

    private def parse_select_item : SelectItem
      if consume?(TokenKind::Star)
        return WildcardItem.new
      end

      # Qualified wildcard `alias.*`
      if (current.kind.ident? || current.kind.quoted_ident?) && peek(1).kind.dot? && peek(2).kind.star?
        qual = tok_text(advance)
        advance # .
        advance # *
        return WildcardItem.new(qual)
      end

      expr = parse_expr
      alias_name = parse_optional_alias
      ExprItem.new(expr, alias_name)
    end

    private def parse_table_factor : TableFactor
      lateral = consume_keyword?(Keyword::Lateral)

      if consume?(TokenKind::LParen)
        if current.keyword?(Keyword::Values)
          rows = parse_values_clause
          expect(TokenKind::RParen)
          al = parse_optional_alias
          col_aliases = al ? parse_optional_column_alias_list : EMPTY_STRINGS
          return ValuesTable.new(rows, al, col_aliases)
        end
        sub = parse_query
        expect(TokenKind::RParen)
        al = parse_optional_alias || raise ParseError.new("Subquery in FROM requires an alias", tok_span(current))
        col_aliases = parse_optional_column_alias_list
        return SubqueryTable.new(sub, al, col_aliases, lateral: lateral)
      end

      # Streaming window TVF: `TUMBLE(...)`, `HOP(...)`, or `SESSION(...)`
      if @dialect.supports_streaming_keywords? && peek(1).kind.l_paren? &&
         (current.keyword?(Keyword::Tumble) || current.keyword?(Keyword::Hop) || current.keyword?(Keyword::Session))
        return parse_window_tvf
      end

      # Table-valued `UNNEST(expr) [AS alias]`
      if current.keyword?(Keyword::Unnest) && peek(1).kind.l_paren?
        advance # UNNEST
        expect(TokenKind::LParen)
        inner_expr = parse_expr
        expect(TokenKind::RParen)
        return UnnestTable.new(inner_expr, parse_optional_alias)
      end

      # General Table-Valued Function (UDTF): `fn_name(arg1, arg2, ...) [AS alias [(cols...)]]`
      if (current.kind.ident? || current.kind.quoted_ident?) && peek(1).kind.l_paren?
        fn_name = tok_text(advance)
        expect(TokenKind::LParen)
        args = EMPTY_EXPRS
        unless current.kind.r_paren?
          args = [] of SqlExpr
          loop do
            args << parse_expr
            break unless consume?(TokenKind::Comma)
          end
        end
        expect(TokenKind::RParen)
        al = parse_optional_alias
        col_aliases = al ? parse_optional_column_alias_list : EMPTY_STRINGS
        return TableFunctionFactor.new(fn_name, args, al, col_aliases, lateral: lateral)
      end

      raise ParseError.new("LATERAL requires a subquery or table function", tok_span(current)) if lateral

      ref = parse_table_reference
      al = parse_optional_alias
      col_aliases = al ? parse_optional_column_alias_list : EMPTY_STRINGS
      NamedTable.new(ref, al, col_aliases)
    end

    private def parse_window_tvf : WindowTvf
      kind_tok = advance
      kind = case kind_tok.keyword
             when .tumble?  then WindowTvfKind::Tumble
             when .hop?     then WindowTvfKind::Hop
             when .session? then WindowTvfKind::Session
             else                raise ParseError.new("Unknown window TVF #{tok_text(kind_tok).inspect}", tok_span(kind_tok))
             end
      expect(TokenKind::LParen)

      # Optional SQL-standard `TABLE` keyword
      consume_keyword?(Keyword::Table)
      inner_table = parse_table_factor
      expect(TokenKind::Comma)

      # Optional `DESCRIPTOR(col)` wrapper or bare column identifier
      time_col = if consume_keyword?(Keyword::Descriptor)
                   expect(TokenKind::LParen)
                   col_name = expect_ident("time column")
                   expect(TokenKind::RParen)
                   col_name
                 else
                   expect_ident("time column")
                 end
      expect(TokenKind::Comma)

      if kind.tumble? || kind.session?
        size_ns = parse_interval_literal.total_nanoseconds
        expect(TokenKind::RParen)
        WindowTvf.new(kind, inner_table, time_col, size_ns, nil, parse_optional_alias)
      else
        # SQL standard HOP(TABLE t, DESCRIPTOR(ts), slide, size)
        first_ns = parse_interval_literal.total_nanoseconds
        expect(TokenKind::Comma)
        second_ns = parse_interval_literal.total_nanoseconds
        expect(TokenKind::RParen)
        slide_ns, size_ns = first_ns <= second_ns ? {first_ns, second_ns} : {second_ns, first_ns}
        WindowTvf.new(kind, inner_table, time_col, size_ns, slide_ns, parse_optional_alias)
      end
    end

    private def parse_optional_join : JoinClause?
      if consume_keyword?(Keyword::Cross)
        expect_keyword(Keyword::Join)
        relation = parse_table_factor
        return JoinClause.new(JoinType::Inner, relation, nil, cross: true)
      end

      natural = consume_keyword?(Keyword::Natural)

      join_type = if consume_keyword?(Keyword::Join)
                    JoinType::Inner
                  elsif consume_keyword?(Keyword::Inner)
                    expect_keyword(Keyword::Join)
                    JoinType::Inner
                  elsif consume_keyword?(Keyword::Left)
                    if consume_keyword?(Keyword::Semi)
                      expect_keyword(Keyword::Join)
                      JoinType::LeftSemi
                    elsif consume_keyword?(Keyword::Anti)
                      expect_keyword(Keyword::Join)
                      JoinType::LeftAnti
                    else
                      consume_keyword?(Keyword::Outer)
                      expect_keyword(Keyword::Join)
                      JoinType::Left
                    end
                  elsif consume_keyword?(Keyword::Right)
                    if consume_keyword?(Keyword::Semi)
                      expect_keyword(Keyword::Join)
                      JoinType::RightSemi
                    elsif consume_keyword?(Keyword::Anti)
                      expect_keyword(Keyword::Join)
                      JoinType::RightAnti
                    else
                      consume_keyword?(Keyword::Outer)
                      expect_keyword(Keyword::Join)
                      JoinType::Right
                    end
                  elsif consume_keyword?(Keyword::Full)
                    consume_keyword?(Keyword::Outer)
                    expect_keyword(Keyword::Join)
                    JoinType::Full
                  else
                    if natural
                      raise ParseError.new("Expected JOIN after NATURAL", tok_span(current))
                    end
                    return nil
                  end

      relation = parse_table_factor
      if natural
        return JoinClause.new(join_type, relation, nil, cross: false, natural: true)
      end

      if consume_keyword?(Keyword::Using)
        expect(TokenKind::LParen)
        using_cols = [] of String
        loop do
          using_cols << expect_ident("USING column")
          break unless consume?(TokenKind::Comma)
        end
        expect(TokenKind::RParen)
        return JoinClause.new(join_type, relation, nil, cross: false, using_columns: using_cols)
      end

      expect_keyword(Keyword::On)
      condition = parse_expr
      JoinClause.new(join_type, relation, condition, cross: false)
    end

    private def parse_optional_alias : String?
      if consume_keyword?(Keyword::As)
        return expect_ident("alias")
      end

      tok = current
      if tok.kind.quoted_ident?
        return tok_text(advance)
      elsif tok.kind.ident? && !tok.keyword.clause_keyword?
        return tok_text(advance)
      end
      nil
    end

    # ------------------------------------------------------------------
    # Pratt Expression Parser
    # ------------------------------------------------------------------

    # Parses a SQL expression using Pratt precedence climbing starting at
    # minimum binding power `min_prec`.
    #
    # Operator precedence levels (lowest to highest):
    # - `10`: `OR`
    # - `20`: `AND`
    # - `30`: prefix `NOT`
    # - `40`: comparisons (`=`, `!=`, `<`, `<=`, `>`, `>=`), quantified comparisons
    #   (`ANY`/`SOME`/`ALL`), `IS [NOT] NULL|TRUE|FALSE|UNKNOWN|DISTINCT FROM`,
    #   `BETWEEN`, `LIKE`/`ILIKE`, `SIMILAR TO`, `IN`, regex (`~`, `~*`, `!~`, `!~*`),
    #   containment (`@>`, `<@`)
    # - `45`..`48`: bitwise `|`, `^`, `&`, `<<`, `>>`
    # - `50`: `+`, `-`, `||`
    # - `60`: `*`, `/`, `%`
    # - `70`: unary `+`, `-`, `~`
    # - `75`: JSON extraction (`->`, `->>`, `#>`, `#>>`)
    # - `78`: `AT TIME ZONE`
    # - `80`: PostgreSQL `::` cast
    # - `85`: subscript `[index]`
    #
    # ```
    # tokens = SqlParser::Tokenizer.new("amount > 100 AND status IN ('open', 'pending')").tokenize
    # expr = SqlParser::Parser.new(tokens).parse_expr
    # expr.as(SqlParser::SqlBinary).op # => SqlParser::BinaryOp::And
    # ```
    def parse_expr(min_prec : Int32 = 0) : SqlExpr
      left = parse_prefix

      loop do
        tok = current
        kind = tok.kind

        # Fast-path non-ident operators first (most common in expressions)
        case kind
        when .l_bracket?
          break if 85 < min_prec
          advance
          idx_expr = parse_expr
          expect(TokenKind::RBracket)
          left = SqlSubscript.new(left, idx_expr)
          next
        when .double_colon?
          break if 80 < min_prec
          advance
          dt = parse_data_type
          left = SqlCast.new(left, dt)
          next
        when .arrow?, .double_arrow?
          break if 75 < min_prec
          unless @dialect.supports_json_operators?
            raise ParseError.new("Dialect #{@dialect.name} does not support JSON operator #{tok_text(tok).inspect}", tok_span(tok))
          end
          fn = kind.double_arrow? ? "json_get_str" : "json_get"
          advance
          right = parse_expr(76)
          left = SqlFunction.new(fn, [left, right])
          next
        when .hash_arrow?, .hash_double_arrow?
          break if 75 < min_prec
          unless @dialect.supports_json_operators?
            raise ParseError.new("Dialect #{@dialect.name} does not support JSON operator #{tok_text(tok).inspect}", tok_span(tok))
          end
          op = kind.hash_double_arrow? ? SqlExtendedOp::JsonPathText : SqlExtendedOp::JsonPath
          advance
          right = parse_expr(76)
          left = SqlExtendedBinary.new(left, op, right)
          next
        when .star?, .slash?, .percent?
          break if 60 < min_prec
          advance
          right = parse_expr(61)
          left = if kind.percent?
                   SqlExtendedBinary.new(left, SqlExtendedOp::Mod, right)
                 else
                   SqlBinary.new(left, kind.star? ? BinaryOp::Mul : BinaryOp::Div, right)
                 end
          next
        when .plus?, .minus?, .concat?
          break if 50 < min_prec
          advance
          right = parse_expr(51)
          left = if kind.concat?
                   SqlExtendedBinary.new(left, SqlExtendedOp::Concat, right)
                 else
                   SqlBinary.new(left, kind.plus? ? BinaryOp::Add : BinaryOp::Sub, right)
                 end
          next
        when .shift_left?, .shift_right?
          break if 48 < min_prec
          advance
          right = parse_expr(49)
          left = SqlExtendedBinary.new(left, kind.shift_left? ? SqlExtendedOp::ShiftLeft : SqlExtendedOp::ShiftRight, right)
          next
        when .ampersand?
          break if 47 < min_prec
          advance
          right = parse_expr(48)
          left = SqlExtendedBinary.new(left, SqlExtendedOp::BitAnd, right)
          next
        when .caret?
          break if 46 < min_prec
          advance
          right = parse_expr(47)
          left = SqlExtendedBinary.new(left, SqlExtendedOp::BitXor, right)
          next
        when .pipe?
          break if 45 < min_prec
          advance
          right = parse_expr(46)
          left = SqlExtendedBinary.new(left, SqlExtendedOp::BitOr, right)
          next
        when .eq?, .neq?, .lt?, .lte?, .gt?, .gte?
          break if 40 < min_prec
          op = case kind
               when .eq?  then BinaryOp::Eq
               when .neq? then BinaryOp::Neq
               when .lt?  then BinaryOp::Lt
               when .lte? then BinaryOp::Lte
               when .gt?  then BinaryOp::Gt
               else            BinaryOp::Gte
               end
          advance
          # Quantified comparison: `x = ANY(...)`, `x > ALL(...)`, `x = SOME(...)`
          if current.keyword?(Keyword::Any) || current.keyword?(Keyword::Some) || current.keyword?(Keyword::All)
            q_kind = current.keyword?(Keyword::All) ? QuantifierKind::All : QuantifierKind::Any
            advance
            expect(TokenKind::LParen)
            rhs = if current.keyword?(Keyword::Select) || current.keyword?(Keyword::With) || current.keyword?(Keyword::Values)
                    SqlSubquery.new(parse_query).as(SqlExpr)
                  else
                    parse_expr
                  end
            expect(TokenKind::RParen)
            left = SqlQuantifiedComparison.new(left, op, q_kind, rhs)
          else
            right = parse_expr(41)
            left = SqlBinary.new(left, op, right)
          end
          next
        when .tilde?, .tilde_star?, .not_tilde?, .not_tilde_star?
          break if 40 < min_prec
          unless @dialect.supports_regex_operators?
            raise ParseError.new("Dialect #{@dialect.name} does not support regex operator #{tok_text(tok).inspect}", tok_span(tok))
          end
          op = case kind
               when .tilde?      then SqlExtendedOp::RegexMatch
               when .tilde_star? then SqlExtendedOp::RegexIMatch
               when .not_tilde?  then SqlExtendedOp::RegexNotMatch
               else                   SqlExtendedOp::RegexNotIMatch
               end
          advance
          right = parse_expr(41)
          left = SqlExtendedBinary.new(left, op, right)
          next
        when .at_gt?, .lt_at?
          break if 40 < min_prec
          unless @dialect.supports_json_operators?
            raise ParseError.new("Dialect #{@dialect.name} does not support operator #{tok_text(tok).inspect}", tok_span(tok))
          end
          op = kind.at_gt? ? SqlExtendedOp::Contains : SqlExtendedOp::ContainedBy
          advance
          right = parse_expr(41)
          left = SqlExtendedBinary.new(left, op, right)
          next
        when .ident?
          kw = tok.keyword
          case kw
          when .and?
            break if 20 < min_prec
            advance
            right = parse_expr(21)
            left = SqlBinary.new(left, BinaryOp::And, right)
            next
          when .or?
            break if 10 < min_prec
            advance
            right = parse_expr(11)
            left = SqlBinary.new(left, BinaryOp::Or, right)
            next
          when .at?
            break if 78 < min_prec
            break unless peek(1).keyword?(Keyword::Time) && peek(2).keyword?(Keyword::Zone)
            advance # AT
            advance # TIME
            advance # ZONE
            tz_expr = parse_expr(79)
            left = SqlAtTimeZone.new(left, tz_expr)
            next
          when .is?
            break if 40 < min_prec
            advance
            negated = consume_keyword?(Keyword::Not)
            if consume_keyword?(Keyword::Null)
              left = SqlIsNull.new(left, negated)
            elsif consume_keyword?(Keyword::True)
              left = SqlIsBool.new(left, true, negated)
            elsif consume_keyword?(Keyword::False)
              left = SqlIsBool.new(left, false, negated)
            elsif consume_keyword?(Keyword::Unknown)
              left = SqlIsUnknown.new(left, negated)
            elsif consume_keyword?(Keyword::Distinct)
              expect_keyword(Keyword::From)
              rhs = parse_expr(41)
              op = negated ? SqlExtendedOp::IsNotDistinctFrom : SqlExtendedOp::IsDistinctFrom
              left = SqlExtendedBinary.new(left, op, rhs)
            else
              raise ParseError.new("Expected NULL, TRUE, FALSE, UNKNOWN, or DISTINCT FROM after IS", tok_span(current))
            end
            next
          when .between?
            break if 40 < min_prec
            left = parse_between_tail(left, negated: false)
            next
          when .like?, .ilike?
            break if 40 < min_prec
            left = parse_like_tail(left, negated: false)
            next
          when .similar?
            break if 40 < min_prec
            left = parse_similar_to_tail(left, negated: false)
            next
          when .in?
            break if 40 < min_prec
            left = parse_in_tail(left, negated: false)
            next
          when .not?
            break if 40 < min_prec
            nxt = peek(1)
            if nxt.kind.ident?
              case nxt.keyword
              when .between?
                advance # NOT
                left = parse_between_tail(left, negated: true)
                next
              when .like?, .ilike?
                advance # NOT
                left = parse_like_tail(left, negated: true)
                next
              when .similar?
                advance # NOT
                left = parse_similar_to_tail(left, negated: true)
                next
              when .in?
                advance # NOT
                left = parse_in_tail(left, negated: true)
                next
              end
            end
            break
          else
            break
          end
        else
          break
        end
      end

      left
    end

    private def parse_between_tail(left : SqlExpr, negated : Bool) : SqlExpr
      expect_keyword(Keyword::Between)
      symmetric = consume_keyword?(Keyword::Symmetric)
      low = parse_expr(41)
      expect_keyword(Keyword::And)
      high = parse_expr(41)
      SqlBetween.new(left, low, high, negated: negated, symmetric: symmetric)
    end

    private def parse_like_tail(left : SqlExpr, negated : Bool) : SqlExpr
      case_insensitive = false
      if current.keyword?(Keyword::Ilike)
        unless @dialect.supports_ilike?
          raise ParseError.new("Dialect #{@dialect.name} does not support ILIKE", tok_span(current))
        end
        advance
        case_insensitive = true
      else
        expect_keyword(Keyword::Like)
      end
      pattern = parse_expr(41)
      escape : Char? = '\\'
      if consume_keyword?(Keyword::Escape)
        esc_tok = expect(TokenKind::StringLiteral)
        escape = tok_text(esc_tok).empty? ? nil : tok_text(esc_tok)[0]
      end
      SqlLike.new(left, pattern, case_insensitive: case_insensitive, negated: negated, escape: escape)
    end

    private def parse_similar_to_tail(left : SqlExpr, negated : Bool) : SqlExpr
      expect_keyword(Keyword::Similar)
      expect_keyword(Keyword::To)
      pattern = parse_expr(41)
      escape : Char? = '\\'
      if consume_keyword?(Keyword::Escape)
        esc_tok = expect(TokenKind::StringLiteral)
        escape = tok_text(esc_tok).empty? ? nil : tok_text(esc_tok)[0]
      end
      SqlSimilarTo.new(left, pattern, negated: negated, escape: escape)
    end

    private def parse_in_tail(left : SqlExpr, negated : Bool) : SqlExpr
      expect_keyword(Keyword::In)
      expect(TokenKind::LParen)
      if current.keyword?(Keyword::Select) || current.keyword?(Keyword::With) || current.keyword?(Keyword::Values)
        sub = parse_query
        expect(TokenKind::RParen)
        SqlInSubquery.new(left, sub, negated: negated)
      else
        items = [] of SqlExpr
        unless current.kind.r_paren?
          loop do
            items << parse_expr
            break unless consume?(TokenKind::Comma)
          end
        end
        expect(TokenKind::RParen)
        SqlInList.new(left, items, negated: negated)
      end
    end

    private def parse_prefix : SqlExpr
      tok = current
      kind = tok.kind

      case kind
      when .int_literal?
        advance
        val = tok_to_i64(tok)
        return SqlLiteral::ZERO if val == 0_i64
        return SqlLiteral::ONE if val == 1_i64
        return SqlLiteral.new(val)
      when .float_literal?
        advance
        return SqlLiteral.new(tok_to_f64(tok))
      when .string_literal?, .hex_string_literal?, .bit_string_literal?
        advance
        return SqlLiteral.new(tok_text(tok))
      when .placeholder?
        advance
        return SqlPlaceholder.new(tok_text(tok))
      when .l_paren?
        advance
        if current.keyword?(Keyword::Select) || current.keyword?(Keyword::With) || current.keyword?(Keyword::Values)
          sub = parse_query
          expect(TokenKind::RParen)
          return SqlSubquery.new(sub)
        end
        first_expr = parse_expr
        if consume?(TokenKind::Comma)
          elems = [first_expr]
          loop do
            elems << parse_expr
            break unless consume?(TokenKind::Comma)
          end
          expect(TokenKind::RParen)
          return SqlTuple.new(elems)
        end
        expect(TokenKind::RParen)
        return first_expr
      when .plus?
        advance
        return parse_expr(70)
      when .minus?
        advance
        operand = parse_expr(70)
        if operand.is_a?(SqlLiteral)
          v = operand.value
          return SqlLiteral.new(-v) if v.is_a?(Int64)
          return SqlLiteral.new(-v) if v.is_a?(Float64)
        elsif operand.is_a?(SqlInterval)
          return SqlInterval.new(-operand.months, -operand.days, -operand.nanoseconds)
        end
        return SqlUnary.new(SqlUnaryOp::Neg, operand)
      when .tilde?
        advance
        return SqlUnary.new(SqlUnaryOp::BitNot, parse_expr(70))
      when .ident?
        case tok.keyword
        when .true?
          advance
          return SqlLiteral::TRUE
        when .false?
          advance
          return SqlLiteral::FALSE
        when .null?
          advance
          return SqlLiteral::NULL
        when .exists?
          advance
          expect(TokenKind::LParen)
          sub = parse_query
          expect(TokenKind::RParen)
          return SqlExists.new(sub, negated: false)
        when .not?
          advance
          if current.keyword?(Keyword::Exists)
            advance
            expect(TokenKind::LParen)
            sub = parse_query
            expect(TokenKind::RParen)
            return SqlExists.new(sub, negated: true)
          end
          return SqlUnary.new(SqlUnaryOp::Not, parse_expr(30))
        when .interval?
          return parse_interval_literal
        when .cast?
          return parse_cast_expr if peek(1).kind.l_paren?
        when .case?
          return parse_case_expr
        when .array?
          if peek(1).kind.l_bracket?
            advance # ARRAY
            expect(TokenKind::LBracket)
            elems = EMPTY_EXPRS
            unless current.kind.r_bracket?
              elems = [] of SqlExpr
              loop do
                elems << parse_expr
                break unless consume?(TokenKind::Comma)
              end
            end
            expect(TokenKind::RBracket)
            return SqlArrayLiteral.new(elems)
          end
        when .row?
          if peek(1).kind.l_paren?
            advance # ROW
            expect(TokenKind::LParen)
            elems = EMPTY_EXPRS
            unless current.kind.r_paren?
              elems = [] of SqlExpr
              loop do
                elems << parse_expr
                break unless consume?(TokenKind::Comma)
              end
            end
            expect(TokenKind::RParen)
            return SqlTuple.new(elems)
          end
        when .trim?
          return parse_trim_expr if peek(1).kind.l_paren?
        when .substring?
          return parse_substring_expr if peek(1).kind.l_paren?
        when .date?
          if peek(1).kind.string_literal?
            advance
            str_tok = expect(TokenKind::StringLiteral)
            return SqlCast.new(SqlLiteral.new(tok_text(str_tok)), DataType.date)
          end
        when .time?
          if peek(1).kind.string_literal?
            advance
            str_tok = expect(TokenKind::StringLiteral)
            return SqlCast.new(SqlLiteral.new(tok_text(str_tok)), DataType.time)
          end
        when .timestamp?
          if peek(1).kind.string_literal?
            advance
            str_tok = expect(TokenKind::StringLiteral)
            return SqlCast.new(SqlLiteral.new(tok_text(str_tok)), DataType.timestamp)
          end
        when .current_date?, .current_time?, .current_timestamp?, .current_user?, .session_user?
          fn_name = tok_text(advance)
          if consume?(TokenKind::LParen)
            args = EMPTY_EXPRS
            unless current.kind.r_paren?
              args = [parse_expr]
            end
            expect(TokenKind::RParen)
            return SqlFunction.new(fn_name, args)
          end
          return SqlFunction.new(fn_name, EMPTY_EXPRS)
        end

        # Reject reserved keywords in expression position
        kw = tok.keyword
        if !peek(1).kind.l_paren? && kw.reserved_expr_keyword?
          raise ParseError.new("Unexpected keyword #{tok_text(tok).inspect} in expression", tok_span(tok))
        end
        if peek(1).kind.l_paren? && (kw.on? || kw.from? || kw.where? || kw.select?)
          raise ParseError.new("Unexpected keyword #{tok_text(tok).inspect} in expression", tok_span(tok))
        end

        return parse_ident_or_function
      when .quoted_ident?
        return parse_ident_or_function
      else
        raise ParseError.new("Unexpected token #{tok_text(tok).inspect} in expression", tok_span(tok))
      end
    end

    private def parse_ident_or_function : SqlExpr
      first_tok = advance
      first_text = tok_text(first_tok)

      if consume?(TokenKind::LParen)
        return parse_function_call(first_text, first_tok)
      end

      # Fast path: single-part identifier (no `.`)
      unless consume?(TokenKind::Dot)
        parts = Array(String).new(1, first_text)
        single_quoted = first_tok.kind.quoted_ident? ? Array(Bool).new(1, true) : nil
        return SqlIdent.new(parts, single_quoted)
      end

      # Multi-part identifier or schema-qualified function call (`schema.fn(...)`)
      parts = [first_text]
      any_quoted = first_tok.kind.quoted_ident?
      quoted : Array(Bool)? = any_quoted ? [true] : nil

      loop do
        nxt = current
        unless nxt.kind.ident? || nxt.kind.quoted_ident?
          raise ParseError.new("Expected column name, got #{tok_text(nxt).inspect}", tok_span(nxt))
        end
        advance
        if nxt.kind.quoted_ident? && quoted.nil?
          quoted = Array(Bool).new(parts.size, false)
        end
        parts << tok_text(nxt)
        quoted << nxt.kind.quoted_ident? if quoted

        if consume?(TokenKind::LParen)
          return parse_function_call(parts.join('.'), nxt)
        end
        break unless consume?(TokenKind::Dot)
      end

      SqlIdent.new(parts, quoted)
    end

    private def parse_trim_expr : SqlExpr
      expect_keyword(Keyword::Trim)
      expect(TokenKind::LParen)

      trim_where : TrimWhere? = nil
      if consume_keyword?(Keyword::Leading)
        trim_where = TrimWhere::Leading
      elsif consume_keyword?(Keyword::Trailing)
        trim_where = TrimWhere::Trailing
      elsif consume_keyword?(Keyword::Both)
        trim_where = TrimWhere::Both
      end

      if trim_where
        if consume_keyword?(Keyword::From)
          target = parse_expr
          expect(TokenKind::RParen)
          return SqlTrim.new(target, trim_where: trim_where)
        end
        chars = parse_expr
        expect_keyword(Keyword::From)
        target = parse_expr
        expect(TokenKind::RParen)
        return SqlTrim.new(target, trim_where: trim_where, trim_what: chars)
      end

      first = parse_expr
      if consume_keyword?(Keyword::From)
        target = parse_expr
        expect(TokenKind::RParen)
        return SqlTrim.new(target, trim_where: TrimWhere::Both, trim_what: first)
      elsif consume?(TokenKind::Comma)
        chars = parse_expr
        expect(TokenKind::RParen)
        return SqlTrim.new(first, trim_where: TrimWhere::Both, trim_what: chars)
      end
      expect(TokenKind::RParen)
      SqlTrim.new(first)
    end

    private def parse_substring_expr : SqlExpr
      expect_keyword(Keyword::Substring)
      expect(TokenKind::LParen)
      expr = parse_expr
      from_expr : SqlExpr? = nil
      for_expr : SqlExpr? = nil
      if consume_keyword?(Keyword::From)
        from_expr = parse_expr
        if consume_keyword?(Keyword::For)
          for_expr = parse_expr
        end
      elsif consume_keyword?(Keyword::For)
        for_expr = parse_expr
      elsif consume?(TokenKind::Comma)
        from_expr = parse_expr
        if consume?(TokenKind::Comma)
          for_expr = parse_expr
        end
      end
      expect(TokenKind::RParen)
      SqlSubstring.new(expr, from_expr: from_expr, for_expr: for_expr)
    end

    private def parse_function_call(name : String, name_tok : LexToken) : SqlFunction
      # Standard SQL `EXTRACT(field FROM expr)` and `EXTRACT('field' FROM expr)`
      if name_tok.keyword?(Keyword::Extract) &&
         (current.kind.ident? || current.kind.string_literal?) &&
         peek(1).keyword?(Keyword::From)
        part_tok = advance
        advance # FROM
        source_expr = parse_expr
        expect(TokenKind::RParen)
        part_lit = SqlLiteral.new(tok_text(part_tok)).as(SqlExpr)
        return SqlFunction.new(name, [part_lit, source_expr])
      end

      # Standard SQL `POSITION(substr IN str)` -> `strpos(str, substr)`
      if name_tok.keyword?(Keyword::Position) && !current.kind.r_paren?
        saved = @pos
        first_expr = parse_expr(45)
        if consume_keyword?(Keyword::In)
          haystack = parse_expr
          expect(TokenKind::RParen)
          return SqlFunction.new("strpos", [haystack, first_expr])
        end
        @pos = saved
      end

      wildcard = false
      distinct = false
      args = EMPTY_EXPRS
      order_by = EMPTY_ORDER_BY
      if consume?(TokenKind::Star)
        expect(TokenKind::RParen)
        wildcard = true
      else
        unless current.kind.r_paren?
          distinct = consume_keyword?(Keyword::Distinct)
          args = [] of SqlExpr
          loop do
            args << parse_expr
            if current.keyword?(Keyword::Order) && peek(1).keyword?(Keyword::By)
              advance # ORDER
              advance # BY
              order_by = parse_order_by_list
              break
            end
            break unless consume?(TokenKind::Comma)
          end
        end
        expect(TokenKind::RParen)
      end

      if consume_keyword?(Keyword::Within)
        expect_keyword(Keyword::Group)
        expect(TokenKind::LParen)
        expect_keyword(Keyword::Order)
        expect_keyword(Keyword::By)
        wg_order = parse_order_by_list
        expect(TokenKind::RParen)
        if !wg_order.empty? && args.size == 1 &&
           (tok_text_equals_ascii_ci?(name_tok, "PERCENTILE_DISC") ||
           tok_text_equals_ascii_ci?(name_tok, "PERCENTILE_CONT") ||
           tok_text_equals_ascii_ci?(name_tok, "PERCENTILE"))
          args = [wg_order[0].expr, args[0]] of SqlExpr
        end
        order_by = wg_order
      end

      filter : SqlExpr? = nil
      if consume_keyword?(Keyword::Filter)
        expect(TokenKind::LParen)
        expect_keyword(Keyword::Where)
        filter = parse_expr
        expect(TokenKind::RParen)
      end

      over = consume_keyword?(Keyword::Over) ? parse_window_spec : nil
      SqlFunction.new(name, args, wildcard: wildcard, over: over, distinct: distinct, filter: filter, order_by: order_by)
    end

    private def parse_window_spec : SqlWindowSpec
      if !current.kind.l_paren? && (current.kind.ident? || current.kind.quoted_ident?)
        return SqlWindowSpec.new(window_name: tok_text(advance))
      end
      expect(TokenKind::LParen)
      part_by = EMPTY_EXPRS
      if consume_keyword?(Keyword::Partition)
        expect_keyword(Keyword::By)
        part_by = [] of SqlExpr
        loop do
          part_by << parse_expr
          break unless consume?(TokenKind::Comma)
        end
      end

      order_by = EMPTY_ORDER_BY
      if consume_keyword?(Keyword::Order)
        expect_keyword(Keyword::By)
        order_by = parse_order_by_list
      end

      frame : SqlWindowFrame? = nil
      if current.keyword?(Keyword::Rows) || current.keyword?(Keyword::Range) || current.keyword?(Keyword::Groups)
        units = if consume_keyword?(Keyword::Rows)
                  WindowFrameUnits::Rows
                elsif consume_keyword?(Keyword::Range)
                  WindowFrameUnits::Range
                else
                  expect_keyword(Keyword::Groups)
                  WindowFrameUnits::Groups
                end
        if consume_keyword?(Keyword::Between)
          start_b = parse_window_frame_bound
          expect_keyword(Keyword::And)
          end_b = parse_window_frame_bound
        else
          start_b = parse_window_frame_bound
          end_b = WindowFrameBound.new(WindowFrameBoundKind::CurrentRow)
        end
        exclude : WindowFrameExclude? = nil
        if consume_keyword?(Keyword::Exclude)
          if consume_keyword?(Keyword::Current)
            expect_keyword(Keyword::Row)
            exclude = WindowFrameExclude::CurrentRow
          elsif consume_keyword?(Keyword::Group)
            exclude = WindowFrameExclude::Group
          elsif consume_keyword?(Keyword::Ties)
            exclude = WindowFrameExclude::Ties
          elsif consume_keyword?(Keyword::No)
            expect_keyword(Keyword::Others)
            exclude = WindowFrameExclude::NoOthers
          else
            raise ParseError.new("Expected CURRENT ROW, GROUP, TIES, or NO OTHERS after EXCLUDE", tok_span(current))
          end
        end
        frame = SqlWindowFrame.new(units, start_b, end_b, exclude: exclude)
      end

      expect(TokenKind::RParen)
      SqlWindowSpec.new(part_by, order_by, frame: frame)
    end

    private def parse_window_frame_bound : WindowFrameBound
      if consume_keyword?(Keyword::Unbounded)
        if consume_keyword?(Keyword::Preceding)
          WindowFrameBound.new(WindowFrameBoundKind::UnboundedPreceding)
        elsif consume_keyword?(Keyword::Following)
          WindowFrameBound.new(WindowFrameBoundKind::UnboundedFollowing)
        else
          raise ParseError.new("Expected PRECEDING or FOLLOWING after UNBOUNDED", tok_span(current))
        end
      elsif consume_keyword?(Keyword::Current)
        expect_keyword(Keyword::Row)
        WindowFrameBound.new(WindowFrameBoundKind::CurrentRow)
      else
        tok = expect(TokenKind::IntLiteral)
        offset = tok_to_i64(tok)
        if consume_keyword?(Keyword::Preceding)
          WindowFrameBound.new(WindowFrameBoundKind::Preceding, offset)
        elsif consume_keyword?(Keyword::Following)
          WindowFrameBound.new(WindowFrameBoundKind::Following, offset)
        else
          raise ParseError.new("Expected PRECEDING or FOLLOWING after frame offset", tok_span(current))
        end
      end
    end

    private def parse_cast_expr : SqlCast
      expect_keyword(Keyword::Cast)
      expect(TokenKind::LParen)
      expr = parse_expr
      expect_keyword(Keyword::As)
      dt = parse_data_type
      expect(TokenKind::RParen)
      SqlCast.new(expr, dt)
    end

    private def parse_case_expr : SqlCase
      expect_keyword(Keyword::Case)
      operand : SqlExpr? = nil
      unless current.keyword?(Keyword::When)
        operand = parse_expr
      end
      branches = [] of {SqlExpr, SqlExpr}
      while consume_keyword?(Keyword::When)
        cond = parse_expr
        if op = operand
          cond = SqlBinary.new(op, BinaryOp::Eq, cond)
        end
        expect_keyword(Keyword::Then)
        val = parse_expr
        branches << {cond, val}
      end
      raise ParseError.new("CASE expression requires at least one WHEN branch", tok_span(current)) if branches.empty?
      else_expr = consume_keyword?(Keyword::Else) ? parse_expr : nil
      expect_keyword(Keyword::End)
      SqlCase.new(branches, else_expr)
    end

    private def parse_interval_literal : SqlInterval
      span = tok_span(current)
      expect_keyword(Keyword::Interval)

      months = 0_i32
      days = 0_i32
      nanos = 0_i64

      if current.kind.string_literal?
        raw_text = tok_text(advance).strip
        parts = raw_text.split(/\s+/)
        if parts.size == 1
          amount = parts[0].to_i64
          unit_str = expect_ident("interval unit")
          m, d, ns = interval_component(amount, unit_str, span)
          months += m
          days += d
          nanos += ns
        elsif parts.size >= 2 && parts.size.even?
          i = 0
          while i < parts.size
            amount = parts[i].to_i64
            unit_str = parts[i + 1]
            m, d, ns = interval_component(amount, unit_str, span)
            months += m
            days += d
            nanos += ns
            i += 2
          end
        else
          raise ParseError.new("Invalid INTERVAL literal #{raw_text.inspect}", span)
        end
      else
        neg = consume?(TokenKind::Minus)
        num_tok = expect(TokenKind::IntLiteral)
        amount = tok_to_i64(num_tok)
        amount = -amount if neg
        unit_str = expect_ident("interval unit")
        m, d, ns = interval_component(amount, unit_str, span)
        months += m
        days += d
        nanos += ns
      end

      SqlInterval.new(months, days, nanos)
    rescue ex : ArgumentError
      raise ParseError.new("Invalid INTERVAL number: #{ex.message}", span || tok_span(current))
    end

    private def interval_component(amount : Int64, unit_str : String, span : Span) : {Int32, Int32, Int64}
      case unit_str.upcase
      when "Y", "YR", "YRS", "YEAR", "YEARS"
        {(amount * 12_i64).to_i32, 0_i32, 0_i64}
      when "MON", "MONS", "MONTH", "MONTHS"
        {amount.to_i32, 0_i32, 0_i64}
      when "W", "WK", "WKS", "WEEK", "WEEKS"
        {0_i32, (amount * 7_i64).to_i32, 0_i64}
      when "D", "DAY", "DAYS"
        {0_i32, amount.to_i32, 0_i64}
      when "H", "HR", "HRS", "HOUR", "HOURS"
        {0_i32, 0_i32, amount * 3_600_000_000_000_i64}
      when "M", "MIN", "MINS", "MINUTE", "MINUTES"
        {0_i32, 0_i32, amount * 60_000_000_000_i64}
      when "S", "SEC", "SECS", "SECOND", "SECONDS"
        {0_i32, 0_i32, amount * 1_000_000_000_i64}
      when "MS", "MSEC", "MILLISECOND", "MILLISECONDS"
        {0_i32, 0_i32, amount * 1_000_000_i64}
      when "US", "USEC", "MICROSECOND", "MICROSECONDS"
        {0_i32, 0_i32, amount * 1_000_i64}
      when "NS", "NSEC", "NANOSECOND", "NANOSECONDS"
        {0_i32, 0_i32, amount}
      else
        raise ParseError.new("Unsupported INTERVAL unit #{unit_str.inspect}", span)
      end
    end

    private def parse_data_type : DataType
      span = tok_span(current)
      name = expect_ident("data type").upcase
      dt = case name
           when "BOOL", "BOOLEAN"                           then DataType.boolean
           when "TINYINT", "INT8"                           then DataType.int8
           when "SMALLINT", "INT16", "INT2", "SMALLSERIAL"  then DataType.int16
           when "INT", "INTEGER", "INT32", "INT4", "SERIAL" then DataType.int32
           when "BIGINT", "INT64", "BIGSERIAL"              then DataType.int64
           when "UINT8"                                     then DataType.uint8
           when "UINT16"                                    then DataType.uint16
           when "UINT32"                                    then DataType.uint32
           when "UINT64"                                    then DataType.uint64
           when "FLOAT", "REAL", "FLOAT32", "FLOAT4"        then DataType.float32
           when "DOUBLE", "FLOAT64", "FLOAT8"
             consume_keyword?(Keyword::Precision)
             DataType.float64
           when "VARCHAR", "CHAR", "CHARACTER", "TEXT", "STRING", "UTF8"
             consume_keyword?(Keyword::Varying) if name == "CHARACTER"
             if consume?(TokenKind::LParen)
               expect(TokenKind::IntLiteral)
               expect(TokenKind::RParen)
             end
             DataType.utf8
           when "BINARY", "BYTEA", "VARBINARY", "BYTES", "BLOB"
             if consume?(TokenKind::LParen)
               expect(TokenKind::IntLiteral)
               expect(TokenKind::RParen)
             end
             DataType.binary
           when "DATE", "DATE32"
             DataType.date
           when "TIME", "TIMETZ"
             unit : TimeUnit? = nil
             tz : String? = (name == "TIMETZ" ? "UTC" : nil)
             if consume?(TokenKind::LParen)
               p_val = tok_to_i64(expect(TokenKind::IntLiteral)).to_i32
               unit = case p_val
                      when 0    then TimeUnit::Second
                      when 1..3 then TimeUnit::Millisecond
                      when 4..6 then TimeUnit::Microsecond
                      else           TimeUnit::Nanosecond
                      end
               expect(TokenKind::RParen)
             end
             if consume_keyword?(Keyword::With)
               expect_keyword(Keyword::Time)
               expect_keyword(Keyword::Zone)
               tz = "UTC"
             elsif consume_keyword?(Keyword::Without)
               expect_keyword(Keyword::Time)
               expect_keyword(Keyword::Zone)
               tz = nil
             end
             DataType.time(unit, tz)
           when "TIMESTAMP", "TIMESTAMPTZ"
             unit = TimeUnit::Nanosecond
             tz = (name == "TIMESTAMPTZ" ? "UTC" : nil)
             if consume?(TokenKind::LParen)
               p_val = tok_to_i64(expect(TokenKind::IntLiteral)).to_i32
               unit = case p_val
                      when 0    then TimeUnit::Second
                      when 1..3 then TimeUnit::Millisecond
                      when 4..6 then TimeUnit::Microsecond
                      else           TimeUnit::Nanosecond
                      end
               expect(TokenKind::RParen)
             end
             if consume_keyword?(Keyword::With)
               expect_keyword(Keyword::Time)
               expect_keyword(Keyword::Zone)
               tz = "UTC"
             elsif consume_keyword?(Keyword::Without)
               expect_keyword(Keyword::Time)
               expect_keyword(Keyword::Zone)
               tz = nil
             end
             DataType.timestamp(unit, tz)
           when "TIMESTAMP_S"  then DataType.timestamp(TimeUnit::Second)
           when "TIMESTAMP_MS" then DataType.timestamp(TimeUnit::Millisecond)
           when "TIMESTAMP_US" then DataType.timestamp(TimeUnit::Microsecond)
           when "TIMESTAMP_NS" then DataType.timestamp(TimeUnit::Nanosecond)
           when "INTERVAL"     then DataType.interval
           when "UUID"         then DataType.uuid
           when "JSON"         then DataType.json
           when "JSONB"        then DataType.jsonb
           when "DECIMAL", "NUMERIC", "DECIMAL128"
             precision = 38
             scale = 0
             if consume?(TokenKind::LParen)
               precision = tok_to_i64(expect(TokenKind::IntLiteral)).to_i32
               if consume?(TokenKind::Comma)
                 neg_scale = consume?(TokenKind::Minus)
                 scale = tok_to_i64(expect(TokenKind::IntLiteral)).to_i32
                 scale = -scale if neg_scale
               end
               expect(TokenKind::RParen)
             end
             DataType.decimal(precision, scale)
           when "LIST", "ARRAY"
             if consume?(TokenKind::Lt)
               elem = parse_data_type
               expect(TokenKind::Gt)
               DataType.list(elem)
             elsif consume?(TokenKind::LParen)
               elem = parse_data_type
               expect(TokenKind::RParen)
               DataType.list(elem)
             else
               raise ParseError.new("Expected element type for #{name}", span)
             end
           else
             raise ParseError.new("Unknown SQL data type #{name.inspect}", span)
           end

      # Support postfix `[]` array type syntax (e.g. `INT[]`, `VARCHAR[]`)
      while current.kind.l_bracket? && peek(1).kind.r_bracket?
        advance
        advance
        dt = DataType.list(dt)
      end
      dt
    end

    @[AlwaysInline]
    private def advance : LexToken
      tok = @ptr[@pos]
      @pos += 1 if @pos < @last_idx
      tok
    end

    @[AlwaysInline]
    private def consume?(kind : TokenKind) : Bool
      if @ptr[@pos].kind == kind
        @pos += 1 if @pos < @last_idx
        true
      else
        false
      end
    end

    @[AlwaysInline]
    private def consume_keyword?(kw : Keyword) : Bool
      tok = @ptr[@pos]
      if tok.kind.ident? && tok.keyword == kw
        @pos += 1 if @pos < @last_idx
        true
      else
        false
      end
    end

    private def expect(kind : TokenKind) : LexToken
      tok = @ptr[@pos]
      unless tok.kind == kind
        raise ParseError.new("Expected #{kind}, got #{tok_text(tok).inspect}", tok_span(tok))
      end
      @pos += 1 if @pos < @last_idx
      tok
    end

    private def expect_keyword(kw : Keyword) : LexToken
      tok = @ptr[@pos]
      unless tok.kind.ident? && tok.keyword == kw
        raise ParseError.new("Expected keyword #{kw.to_s.upcase}, got #{tok_text(tok).inspect}", tok_span(tok))
      end
      @pos += 1 if @pos < @last_idx
      tok
    end

    private def expect_ident(what : String) : String
      tok = @ptr[@pos]
      unless tok.kind.ident? || tok.kind.quoted_ident?
        raise ParseError.new("Expected #{what}, got #{tok_text(tok).inspect}", tok_span(tok))
      end
      @pos += 1 if @pos < @last_idx
      tok_text(tok)
    end
  end
end
