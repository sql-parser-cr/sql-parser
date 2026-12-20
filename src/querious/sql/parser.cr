require "./lexer"
require "./ast"

module Querious
  module SQL
    # Pure-Crystal Pratt + recursive-descent SQL parser.
    class Parser
      CLAUSE_KEYWORDS = Set{
        "FROM", "WHERE", "GROUP", "HAVING", "ORDER", "LIMIT", "OFFSET",
        "JOIN", "INNER", "LEFT", "RIGHT", "FULL", "OUTER", "CROSS", "NATURAL",
        "ON", "USING", "UNION", "INTERSECT", "EXCEPT", "WHEN", "THEN", "ELSE",
        "END", "AND", "OR", "ASC", "DESC", "NULLS", "EMIT", "FILTER", "OVER",
        "WINDOW", "WITHIN",
      }

      RESERVED_EXPR_KEYWORDS = Set{
        "SELECT", "FROM", "WHERE", "GROUP", "HAVING", "ORDER", "LIMIT", "OFFSET",
        "JOIN", "INNER", "OUTER", "CROSS", "ON", "UNION", "INTERSECT", "EXCEPT",
        "WHEN", "THEN", "ELSE", "END", "AND", "OR", "INTO", "VALUES",
      }

      @tokens : Array(Token)
      @pos = 0
      @dialect : SqlDialect

      def self.parse(sql : String, dialect : SqlDialect = StreamingDialect.new) : Statement
        tokens = Tokenizer.new(sql, dialect).tokenize
        parser = new(tokens, dialect)
        stmt = parser.parse_statement
        parser.consume_optional_semicolon
        unless parser.eof?
          tok = parser.current
          raise ParseError.new("Unexpected trailing token #{tok.text.inspect}", tok.span)
        end
        stmt
      end

      def initialize(@tokens : Array(Token), @dialect : SqlDialect = StreamingDialect.new)
      end

      def eof? : Bool
        current.kind.eof?
      end

      def current : Token
        @tokens[@pos]
      end

      def peek(offset : Int32 = 1) : Token
        idx = @pos + offset
        idx < @tokens.size ? @tokens[idx] : @tokens.last
      end

      def consume_optional_semicolon : Nil
        advance if current.kind.semicolon?
      end

      def parse_statement : Statement
        if consume_keyword?("EXPLAIN")
          analyze = consume_keyword?("ANALYZE")
          verbose = consume_keyword?("VERBOSE")
          analyze = true if !analyze && consume_keyword?("ANALYZE")
          inner = parse_statement
          ExplainStatement.new(inner, verbose: verbose, analyze: analyze)
        elsif current.keyword?("CREATE")
          parse_create_statement
        elsif current.keyword?("DROP")
          parse_drop_statement
        elsif current.keyword?("INSERT")
          parse_insert_statement
        elsif current.keyword?("DELETE")
          parse_delete_statement
        elsif current.keyword?("COPY")
          parse_copy_statement
        elsif current.keyword?("SHOW")
          parse_show_statement
        elsif current.keyword?("DESCRIBE") || current.keyword?("DESC")
          parse_describe_statement
        elsif current.keyword?("SET")
          parse_set_statement
        else
          QueryStatement.new(parse_query)
        end
      end

      def parse_query : Query
        ctes = [] of Cte
        recursive = false
        if consume_keyword?("WITH")
          recursive = consume_keyword?("RECURSIVE")
          loop do
            name = expect_ident("CTE name")
            col_aliases = parse_optional_column_alias_list
            expect_keyword("AS")
            expect(TokenKind::LParen)
            cte_query = parse_query
            expect(TokenKind::RParen)
            ctes << Cte.new(name, cte_query, col_aliases)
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
                      elsif current.keyword?("VALUES")
                        values_rows = parse_values_clause
                        Select.new([] of SelectItem)
                      else
                        parse_select
                      end

        set_ops = [] of SetOpBranch
        while (op_kind = parse_set_op_kind?)
          all = if consume_keyword?("ALL")
                  true
                else
                  consume_keyword?("DISTINCT")
                  false
                end
          right_q = if consume?(TokenKind::LParen)
                      sub = parse_query
                      expect(TokenKind::RParen)
                      sub
                    elsif current.keyword?("VALUES")
                      Query.new(Select.new([] of SelectItem), values: parse_values_clause)
                    else
                      Query.new(parse_select)
                    end
          set_ops << SetOpBranch.new(op_kind, all, right_q)
        end

        order_by = [] of OrderByItem
        if consume_keyword?("ORDER")
          expect_keyword("BY")
          order_by = parse_order_by_list
        end

        limit : Int64? = nil
        offset : Int64? = nil

        if consume_keyword?("LIMIT")
          tok = expect(TokenKind::IntLiteral)
          limit = tok.text.to_i64
        end
        if consume_keyword?("OFFSET")
          tok = expect(TokenKind::IntLiteral)
          offset = tok.text.to_i64
        end
        # Also allow OFFSET before LIMIT (Postgres style)
        if limit.nil? && consume_keyword?("LIMIT")
          tok = expect(TokenKind::IntLiteral)
          limit = tok.text.to_i64
        end

        emit_mode : EmitMode? = nil
        if @dialect.supports_streaming_keywords? && consume_keyword?("EMIT")
          if consume_keyword?("CHANGES")
            emit_mode = EmitMode::Changes
          elsif consume_keyword?("FINAL")
            emit_mode = EmitMode::Final
          elsif consume_keyword?("ON")
            expect_keyword("WATERMARK")
            emit_mode = EmitMode::OnWatermark
          else
            raise ParseError.new("Expected CHANGES, FINAL, or ON WATERMARK after EMIT", current.span)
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
        )
      end

      private def parse_order_by_list : Array(OrderByItem)
        order_by = [] of OrderByItem
        loop do
          expr = parse_expr
          asc = true
          if consume_keyword?("ASC")
            asc = true
          elsif consume_keyword?("DESC")
            asc = false
          end
          nulls_first = !asc # SQL standard: DESC defaults to NULLS FIRST, ASC to NULLS LAST
          if consume_keyword?("NULLS")
            if consume_keyword?("FIRST")
              nulls_first = true
            elsif consume_keyword?("LAST")
              nulls_first = false
            else
              raise ParseError.new("Expected FIRST or LAST after NULLS", current.span)
            end
          end
          order_by << OrderByItem.new(expr, asc: asc, nulls_first: nulls_first)
          break unless consume?(TokenKind::Comma)
        end
        order_by
      end

      private def parse_values_clause : Array(Array(SqlExpr))
        expect_keyword("VALUES")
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
        return [] of String unless consume?(TokenKind::LParen)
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
        parts = [expect_ident("table name")]
        while consume?(TokenKind::Dot)
          parts << expect_ident("table name part")
        end
        case parts.size
        when 1 then TableReference.new(parts[0])
        when 2 then TableReference.new(parts[1], schema: parts[0])
        when 3 then TableReference.new(parts[2], schema: parts[1], catalog: parts[0])
        else
          raise ParseError.new("Invalid table reference #{parts.join('.')}", current.span)
        end
      end

      private def parse_create_statement : Statement
        expect_keyword("CREATE")
        or_replace = false
        if consume_keyword?("OR")
          expect_keyword("REPLACE")
          or_replace = true
        end

        if consume_keyword?("VIEW")
          ref = parse_table_reference
          col_aliases = parse_optional_column_alias_list
          expect_keyword("AS")
          query = parse_query
          return CreateViewStatement.new(ref, query, or_replace: or_replace, columns: col_aliases)
        end

        external = consume_keyword?("EXTERNAL")
        expect_keyword("TABLE")
        if_not_exists = false
        if consume_keyword?("IF")
          expect_keyword("NOT")
          expect_keyword("EXISTS")
          if_not_exists = true
        end

        name_quoted = current.kind.quoted_ident?
        ref = parse_table_reference
        columns = [] of ColumnDef
        if consume?(TokenKind::LParen)
          unless current.kind.r_paren?
            loop do
              col_quoted = current.kind.quoted_ident?
              col_name = expect_ident("column name")
              dt = parse_data_type
              nullable = true
              if consume_keyword?("NOT")
                expect_keyword("NULL")
                nullable = false
              elsif consume_keyword?("NULL")
                nullable = true
              end
              columns << ColumnDef.new(col_name, dt, nullable, quoted: col_quoted)
              break unless consume?(TokenKind::Comma)
            end
          end
          expect(TokenKind::RParen)
        end

        stored_as : String? = nil
        location : String? = nil
        options = {} of String => String
        as_query : Query? = nil

        if consume_keyword?("AS")
          as_query = parse_query
        else
          loop do
            if consume_keyword?("STORED")
              expect_keyword("AS")
              stored_as = expect_ident("format").upcase
            elsif consume_keyword?("LOCATION")
              location = expect(TokenKind::StringLiteral).text
            elsif consume_keyword?("OPTIONS")
              options.merge!(parse_options_clause)
            elsif consume_keyword?("WITH")
              consume_keyword?("HEADER") # optional tolerance
              if current.kind.l_paren?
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
        )
      end

      private def parse_drop_statement : Statement
        expect_keyword("DROP")
        is_view = if consume_keyword?("VIEW")
                    true
                  else
                    expect_keyword("TABLE")
                    false
                  end
        if_exists = false
        if consume_keyword?("IF")
          expect_keyword("EXISTS")
          if_exists = true
        end
        name_quoted = current.kind.quoted_ident?
        ref = parse_table_reference
        is_view ? DropViewStatement.new(ref, if_exists: if_exists, name_quoted: name_quoted) : DropTableStatement.new(ref, if_exists: if_exists, name_quoted: name_quoted)
      end

      private def parse_insert_statement : Statement
        expect_keyword("INSERT")
        expect_keyword("INTO")
        ref = parse_table_reference
        cols = [] of String
        if current.kind.l_paren? && !(peek(1).keyword?("SELECT") || peek(1).keyword?("WITH") || peek(1).keyword?("VALUES"))
          cols = parse_optional_column_alias_list
        end

        if current.keyword?("VALUES")
          rows = parse_values_clause
          InsertStatement.new(ref, columns: cols, values: rows)
        else
          query = parse_query
          InsertStatement.new(ref, columns: cols, query: query)
        end
      end

      private def parse_delete_statement : Statement
        expect_keyword("DELETE")
        expect_keyword("FROM")
        ref = parse_table_reference
        alias_name : String? = nil
        if consume_keyword?("AS")
          alias_name = expect_ident("table alias")
        elsif current.kind.ident? && !CLAUSE_KEYWORDS.includes?(current.text.upcase)
          alias_name = advance.text
        end
        selection = consume_keyword?("WHERE") ? parse_expr : nil
        DeleteStatement.new(ref, alias_name: alias_name, selection: selection)
      end

      private def parse_copy_statement : Statement
        expect_keyword("COPY")
        source_query : Query? = nil
        source_table : TableReference? = nil
        if consume?(TokenKind::LParen)
          source_query = parse_query
          expect(TokenKind::RParen)
        else
          source_table = parse_table_reference
        end
        expect_keyword("TO")
        location = expect(TokenKind::StringLiteral).text
        options = {} of String => String
        if consume_keyword?("STORED")
          expect_keyword("AS")
          options["format"] = expect_ident("format").downcase
        end
        if consume_keyword?("OPTIONS")
          options.merge!(parse_options_clause)
        elsif consume_keyword?("WITH")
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
                    advance.text
                  else
                    expect_ident("option key")
                  end
            consume?(TokenKind::Eq) # allow both `FORMAT CSV` and `FORMAT = 'csv'`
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
          advance.text
        else
          raise ParseError.new("Expected option value, got #{tok.text.inspect}", tok.span)
        end
      end

      private def parse_show_statement : Statement
        expect_keyword("SHOW")
        if consume_keyword?("TABLES")
          ShowStatement.new(ShowKind::Tables)
        elsif consume_keyword?("COLUMNS")
          expect_keyword("FROM")
          ShowStatement.new(ShowKind::Columns, target: parse_table_reference)
        elsif consume_keyword?("FUNCTIONS")
          ShowStatement.new(ShowKind::Functions)
        elsif consume_keyword?("ALL")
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
        expect_keyword("SET")
        parts = [expect_ident("setting name")]
        while consume?(TokenKind::Dot)
          parts << expect_ident("setting name part")
        end
        unless consume?(TokenKind::Eq) || consume_keyword?("TO")
          raise ParseError.new("Expected '=' or 'TO' in SET statement", current.span)
        end
        val = if consume?(TokenKind::Minus)
                "-#{parse_option_value}"
              else
                parse_option_value
              end
        SetStatement.new(parts.join('.'), val)
      end

      private def parse_set_op_kind? : SetOpKind?
        if consume_keyword?("UNION")
          SetOpKind::Union
        elsif consume_keyword?("INTERSECT")
          SetOpKind::Intersect
        elsif consume_keyword?("EXCEPT")
          SetOpKind::Except
        else
          nil
        end
      end

      private def parse_select : Select
        expect_keyword("SELECT")

        distinct = if consume_keyword?("DISTINCT")
                     true
                   else
                     consume_keyword?("ALL")
                     false
                   end

        projection = [] of SelectItem
        loop do
          projection << parse_select_item
          break unless consume?(TokenKind::Comma)
        end

        from : TableFactor? = nil
        joins = [] of JoinClause
        if consume_keyword?("FROM")
          from = parse_table_factor
          loop do
            if join = parse_optional_join
              joins << join
            elsif consume?(TokenKind::Comma)
              rhs = parse_table_factor
              joins << JoinClause.new(JoinType::Inner, rhs, nil, cross: true)
            else
              break
            end
          end
        end

        selection = consume_keyword?("WHERE") ? parse_expr : nil

        group_by = [] of SqlExpr
        if consume_keyword?("GROUP")
          expect_keyword("BY")
          loop do
            group_by << parse_group_by_item
            break unless consume?(TokenKind::Comma)
          end
        end

        having = consume_keyword?("HAVING") ? parse_expr : nil

        if consume_keyword?("WINDOW")
          named_windows = {} of String => SqlWindowSpec
          loop do
            wname = expect_ident("window name")
            expect_keyword("AS")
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

        Select.new(
          projection: projection,
          from: from,
          joins: joins,
          selection: selection,
          group_by: group_by,
          having: having,
          distinct: distinct,
        )
      end

      private def resolve_named_windows(expr : SqlExpr, windows : Hash(String, SqlWindowSpec)) : SqlExpr
        case expr
        when SqlFunction
          new_args = Array(SqlExpr).new(expr.args.size)
          expr.args.each { |a| new_args << resolve_named_windows(a, windows) }
          new_over = if ov = expr.over
                       if wn = ov.window_name
                         windows[wn.downcase]? || raise ParseError.new("Unknown WINDOW name #{wn.inspect}", current.span)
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

      private def parse_group_by_item : SqlExpr
        if current.keyword?("GROUPING") && peek(1).keyword?("SETS")
          advance # GROUPING
          advance # SETS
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
          return SqlGroupingSets.new(SqlGroupingSetsKind::GroupingSets, sets)
        elsif current.keyword?("ROLLUP") && peek(1).kind.l_paren?
          advance # ROLLUP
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
          return SqlGroupingSets.new(SqlGroupingSetsKind::Rollup, sets)
        elsif current.keyword?("CUBE") && peek(1).kind.l_paren?
          advance # CUBE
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
          return SqlGroupingSets.new(SqlGroupingSetsKind::Cube, sets)
        end

        parse_expr
      end

      private def parse_select_item : SelectItem
        if consume?(TokenKind::Star)
          return WildcardItem.new
        end

        # Check for qualified wildcard `alias.*`
        if (current.kind.ident? || current.kind.quoted_ident?) && peek(1).kind.dot? && peek(2).kind.star?
          qual = advance.text
          advance # .
          advance # *
          return WildcardItem.new(qual)
        end

        expr = parse_expr
        alias_name = parse_optional_alias
        ExprItem.new(expr, alias_name)
      end

      private def parse_table_factor : TableFactor
        if consume?(TokenKind::LParen)
          if current.keyword?("VALUES")
            rows = parse_values_clause
            expect(TokenKind::RParen)
            al = parse_optional_alias
            col_aliases = al ? parse_optional_column_alias_list : [] of String
            return ValuesTable.new(rows, al, col_aliases)
          end
          sub = parse_query
          expect(TokenKind::RParen)
          al = parse_optional_alias || raise ParseError.new("Subquery in FROM requires an alias", current.span)
          col_aliases = parse_optional_column_alias_list
          return SubqueryTable.new(sub, al, col_aliases)
        end

        # Streaming window TVF: `TUMBLE(...)` or `HOP(...)`
        if @dialect.supports_streaming_keywords? && peek(1).kind.l_paren? &&
           (current.keyword?("TUMBLE") || current.keyword?("HOP"))
          return parse_window_tvf
        end

        # Table-valued `UNNEST(expr) [AS alias]`
        if current.keyword?("UNNEST") && peek(1).kind.l_paren?
          advance # UNNEST
          expect(TokenKind::LParen)
          inner_expr = parse_expr
          expect(TokenKind::RParen)
          return UnnestTable.new(inner_expr, parse_optional_alias)
        end

        # General Table-Valued Function (UDTF): `fn_name(arg1, arg2, ...) [AS alias [(cols...)]]`
        if (current.kind.ident? || current.kind.quoted_ident?) && peek(1).kind.l_paren?
          fn_name = advance.text
          expect(TokenKind::LParen)
          args = [] of SqlExpr
          unless current.kind.r_paren?
            loop do
              args << parse_expr
              break unless consume?(TokenKind::Comma)
            end
          end
          expect(TokenKind::RParen)
          al = parse_optional_alias
          col_aliases = al ? parse_optional_column_alias_list : [] of String
          return TableFunctionFactor.new(fn_name, args, al, col_aliases)
        end

        ref = parse_table_reference
        al = parse_optional_alias
        col_aliases = al ? parse_optional_column_alias_list : [] of String
        NamedTable.new(ref, al, col_aliases)
      end

      private def parse_window_tvf : WindowTvf
        kind_tok = advance
        kind = kind_tok.keyword?("TUMBLE") ? WindowTvfKind::Tumble : WindowTvfKind::Hop
        expect(TokenKind::LParen)

        # Optional SQL-standard `TABLE` keyword
        consume_keyword?("TABLE")
        inner_table = parse_table_factor
        expect(TokenKind::Comma)

        # Optional `DESCRIPTOR(col)` wrapper or bare column identifier
        time_col = if consume_keyword?("DESCRIPTOR")
                     expect(TokenKind::LParen)
                     col_name = expect_ident("time column")
                     expect(TokenKind::RParen)
                     col_name
                   else
                     expect_ident("time column")
                   end
        expect(TokenKind::Comma)

        if kind.tumble?
          size_ns = parse_interval_literal.total_nanoseconds
          expect(TokenKind::RParen)
          WindowTvf.new(kind, inner_table, time_col, size_ns, nil, parse_optional_alias)
        else
          # SQL standard HOP(TABLE t, DESCRIPTOR(ts), slide, size)
          first_ns = parse_interval_literal.total_nanoseconds
          expect(TokenKind::Comma)
          second_ns = parse_interval_literal.total_nanoseconds
          expect(TokenKind::RParen)
          # Standard SQL TVF order is (slide, size), where slide <= size
          slide_ns, size_ns = first_ns <= second_ns ? {first_ns, second_ns} : {second_ns, first_ns}
          WindowTvf.new(kind, inner_table, time_col, size_ns, slide_ns, parse_optional_alias)
        end
      end

      private def parse_optional_join : JoinClause?
        if consume_keyword?("CROSS")
          expect_keyword("JOIN")
          relation = parse_table_factor
          return JoinClause.new(JoinType::Inner, relation, nil, cross: true)
        end

        natural = consume_keyword?("NATURAL")

        join_type = if consume_keyword?("JOIN")
                      JoinType::Inner
                    elsif consume_keyword?("INNER")
                      expect_keyword("JOIN")
                      JoinType::Inner
                    elsif consume_keyword?("LEFT")
                      if consume_keyword?("SEMI")
                        expect_keyword("JOIN")
                        JoinType::LeftSemi
                      elsif consume_keyword?("ANTI")
                        expect_keyword("JOIN")
                        JoinType::LeftAnti
                      else
                        consume_keyword?("OUTER")
                        expect_keyword("JOIN")
                        JoinType::Left
                      end
                    elsif consume_keyword?("RIGHT")
                      consume_keyword?("OUTER")
                      expect_keyword("JOIN")
                      JoinType::Right
                    elsif consume_keyword?("FULL")
                      consume_keyword?("OUTER")
                      expect_keyword("JOIN")
                      JoinType::Full
                    else
                      if natural
                        raise ParseError.new("Expected JOIN after NATURAL", current.span)
                      end
                      return nil
                    end

        relation = parse_table_factor
        if natural
          return JoinClause.new(join_type, relation, nil, cross: false, natural: true)
        end

        if consume_keyword?("USING")
          expect(TokenKind::LParen)
          using_cols = [] of String
          loop do
            using_cols << expect_ident("USING column")
            break unless consume?(TokenKind::Comma)
          end
          expect(TokenKind::RParen)
          return JoinClause.new(join_type, relation, nil, cross: false, using_columns: using_cols)
        end

        expect_keyword("ON")
        condition = parse_expr
        JoinClause.new(join_type, relation, condition, cross: false)
      end

      private def parse_optional_alias : String?
        if consume_keyword?("AS")
          return expect_ident("alias")
        end

        tok = current
        if tok.kind.quoted_ident?
          return advance.text
        elsif tok.kind.ident? && !CLAUSE_KEYWORDS.includes?(tok.text.upcase)
          return advance.text
        end
        nil
      end

      # ------------------------------------------------------------------
      # Pratt Expression Parser
      # ------------------------------------------------------------------
      def parse_expr(min_prec : Int32 = 0) : SqlExpr
        left = parse_prefix

        loop do
          # Postfix subscript `expr[index]` (1-based SQL array / map access)
          if current.kind.l_bracket? && 85 >= min_prec
            advance
            idx_expr = parse_expr
            expect(TokenKind::RBracket)
            left = SqlSubscript.new(left, idx_expr)
            next
          end

          # Postfix `::TYPE` cast (Postgres / Streaming dialect)
          if current.kind.double_colon? && 80 >= min_prec
            advance
            dt = parse_data_type
            left = SqlCast.new(left, dt)
            next
          end

          # JSON path operators `->` (`json_get`) and `->>` (`json_get_str`)
          if (current.kind.arrow? || current.kind.double_arrow?) && 75 >= min_prec
            fn = current.kind.double_arrow? ? "json_get_str" : "json_get"
            advance
            right = parse_expr(76)
            left = SqlFunction.new(fn, [left, right])
            next
          end

          # Postfix `IS [NOT] NULL | TRUE | FALSE | DISTINCT FROM <rhs>`
          if current.keyword?("IS") && 40 >= min_prec
            advance
            negated = consume_keyword?("NOT")
            if consume_keyword?("NULL")
              left = SqlIsNull.new(left, negated)
            elsif consume_keyword?("TRUE")
              left = SqlIsBool.new(left, true, negated)
            elsif consume_keyword?("FALSE")
              left = SqlIsBool.new(left, false, negated)
            elsif consume_keyword?("DISTINCT")
              expect_keyword("FROM")
              rhs = parse_expr(41)
              op = negated ? SqlExtendedOp::IsNotDistinctFrom : SqlExtendedOp::IsDistinctFrom
              left = SqlExtendedBinary.new(left, op, rhs)
            else
              raise ParseError.new("Expected NULL, TRUE, FALSE, or DISTINCT FROM after IS", current.span)
            end
            next
          end

          # Postfix `[NOT] BETWEEN low AND high`
          if (current.keyword?("BETWEEN") || (current.keyword?("NOT") && peek(1).keyword?("BETWEEN"))) && 40 >= min_prec
            negated = consume_keyword?("NOT")
            expect_keyword("BETWEEN")
            low = parse_expr(41)
            expect_keyword("AND")
            high = parse_expr(41)
            left = SqlBetween.new(left, low, high, negated)
            next
          end

          # Postfix `[NOT] LIKE / ILIKE pattern [ESCAPE esc]`
          if (current.keyword?("LIKE") || current.keyword?("ILIKE") ||
             (current.keyword?("NOT") && (peek(1).keyword?("LIKE") || peek(1).keyword?("ILIKE")))) && 40 >= min_prec
            negated = consume_keyword?("NOT")
            case_insensitive = consume_keyword?("ILIKE")
            expect_keyword("LIKE") unless case_insensitive
            pattern = parse_expr(41)
            escape : Char? = '\\'
            if consume_keyword?("ESCAPE")
              esc_tok = expect(TokenKind::StringLiteral)
              escape = esc_tok.text.empty? ? nil : esc_tok.text[0]
            end
            left = SqlLike.new(left, pattern, case_insensitive: case_insensitive, negated: negated, escape: escape)
            next
          end

          # Postfix `[NOT] IN (list | subquery)`
          if (current.keyword?("IN") || (current.keyword?("NOT") && peek(1).keyword?("IN"))) && 40 >= min_prec
            negated = consume_keyword?("NOT")
            expect_keyword("IN")
            expect(TokenKind::LParen)
            if current.keyword?("SELECT") || current.keyword?("WITH") || current.keyword?("VALUES")
              sub = parse_query
              expect(TokenKind::RParen)
              left = SqlInSubquery.new(left, sub, negated: negated)
            else
              items = [] of SqlExpr
              unless current.kind.r_paren?
                loop do
                  items << parse_expr
                  break unless consume?(TokenKind::Comma)
                end
              end
              expect(TokenKind::RParen)
              left = SqlInList.new(left, items, negated: negated)
            end
            next
          end

          if ext_info = extended_infix_op(current)
            ext_op, prec = ext_info
            break if prec < min_prec
            advance
            right = parse_expr(prec + 1)
            left = SqlExtendedBinary.new(left, ext_op, right)
            next
          end

          op_info = infix_op(current)
          break unless op_info
          op, prec = op_info
          break if prec < min_prec

          advance
          right = parse_expr(prec + 1)
          left = SqlBinary.new(left, op, right)
        end

        left
      end

      private def parse_prefix : SqlExpr
        tok = current

        if consume?(TokenKind::LParen)
          if current.keyword?("SELECT") || current.keyword?("WITH") || current.keyword?("VALUES")
            sub = parse_query
            expect(TokenKind::RParen)
            return SqlSubquery.new(sub)
          end
          expr = parse_expr
          expect(TokenKind::RParen)
          return expr
        end

        if current.keyword?("EXISTS")
          advance
          expect(TokenKind::LParen)
          sub = parse_query
          expect(TokenKind::RParen)
          return SqlExists.new(sub, negated: false)
        end

        if consume_keyword?("NOT")
          if current.keyword?("EXISTS")
            advance
            expect(TokenKind::LParen)
            sub = parse_query
            expect(TokenKind::RParen)
            return SqlExists.new(sub, negated: true)
          end
          return SqlUnary.new(SqlUnaryOp::Not, parse_expr(30))
        end

        if consume?(TokenKind::Plus)
          return parse_expr(70)
        end

        if consume?(TokenKind::Minus)
          operand = parse_expr(70)
          # Fold unary minus on numeric literals directly
          if operand.is_a?(SqlLiteral)
            v = operand.value.value
            return SqlLiteral.new(ScalarValue.from(-v)) if v.is_a?(Int64)
            return SqlLiteral.new(ScalarValue.from(-v)) if v.is_a?(Float64)
          elsif operand.is_a?(SqlInterval)
            return SqlInterval.new(-operand.months, -operand.days, -operand.nanoseconds)
          end
          return SqlUnary.new(SqlUnaryOp::Neg, operand)
        end

        if tok.keyword?("TRUE")
          advance
          return SqlLiteral.new(ScalarValue.from(true))
        elsif tok.keyword?("FALSE")
          advance
          return SqlLiteral.new(ScalarValue.from(false))
        elsif tok.keyword?("NULL")
          advance
          return SqlLiteral.new(ScalarValue.null)
        elsif tok.keyword?("INTERVAL")
          return parse_interval_literal
        elsif tok.keyword?("CAST") && peek(1).kind.l_paren?
          return parse_cast_expr
        elsif tok.keyword?("CASE")
          return parse_case_expr
        elsif tok.keyword?("ARRAY") && peek(1).kind.l_bracket?
          advance # ARRAY
          expect(TokenKind::LBracket)
          elems = [] of SqlExpr
          unless current.kind.r_bracket?
            loop do
              elems << parse_expr
              break unless consume?(TokenKind::Comma)
            end
          end
          expect(TokenKind::RBracket)
          return SqlArrayLiteral.new(elems)
        elsif tok.keyword?("DATE") && peek(1).kind.string_literal?
          advance
          str_tok = expect(TokenKind::StringLiteral)
          return SqlCast.new(SqlLiteral.new(ScalarValue.from(str_tok.text)), Columnar::DataType.date32)
        elsif tok.keyword?("TIMESTAMP") && peek(1).kind.string_literal?
          advance
          str_tok = expect(TokenKind::StringLiteral)
          return SqlCast.new(SqlLiteral.new(ScalarValue.from(str_tok.text)), Columnar::DataType.timestamp)
        end

        case tok.kind
        when .int_literal?
          advance
          SqlLiteral.new(ScalarValue.from(tok.text.to_i64))
        when .float_literal?
          advance
          SqlLiteral.new(ScalarValue.from(tok.text.to_f64))
        when .string_literal?
          advance
          SqlLiteral.new(ScalarValue.from(tok.text))
        when .ident?, .quoted_ident?
          if tok.kind.ident? && !peek(1).kind.l_paren? && RESERVED_EXPR_KEYWORDS.includes?(tok.text.upcase)
            raise ParseError.new("Unexpected keyword #{tok.text.inspect} in expression", tok.span)
          end
          if tok.kind.ident? && peek(1).kind.l_paren? && (tok.text.upcase == "ON" || tok.text.upcase == "FROM" || tok.text.upcase == "WHERE" || tok.text.upcase == "SELECT")
            raise ParseError.new("Unexpected keyword #{tok.text.inspect} in expression", tok.span)
          end
          first_tok = advance
          if consume?(TokenKind::LParen)
            return parse_function_call(first_tok.text)
          end
          parts = [first_tok.text]
          quoted = [first_tok.kind.quoted_ident?]
          while consume?(TokenKind::Dot)
            nxt = current
            unless nxt.kind.ident? || nxt.kind.quoted_ident?
              raise ParseError.new("Expected column name, got #{nxt.text.inspect}", nxt.span)
            end
            advance
            parts << nxt.text
            quoted << nxt.kind.quoted_ident?
          end
          SqlIdent.new(parts, quoted)
        else
          raise ParseError.new("Unexpected token #{tok.text.inspect} in expression", tok.span)
        end
      end

      private def parse_function_call(name : String) : SqlFunction
        # Standard SQL `EXTRACT(field FROM expr)` and `EXTRACT('field' FROM expr)`
        if name.upcase == "EXTRACT" &&
           (current.kind.ident? || current.kind.string_literal?) &&
           peek(1).keyword?("FROM")
          part_tok = advance
          advance # FROM
          source_expr = parse_expr
          expect(TokenKind::RParen)
          part_lit = SqlLiteral.new(ScalarValue.from(part_tok.text)).as(SqlExpr)
          return SqlFunction.new(name, [part_lit, source_expr])
        end

        # Standard SQL `POSITION(substr IN str)` -> `strpos(str, substr)`
        if name.upcase == "POSITION" && !current.kind.r_paren?
          saved = @pos
          first_expr = parse_expr(45)
          if consume_keyword?("IN")
            haystack = parse_expr
            expect(TokenKind::RParen)
            return SqlFunction.new("strpos", [haystack, first_expr])
          end
          @pos = saved
        end

        wildcard = false
        distinct = false
        args = [] of SqlExpr
        order_by = [] of OrderByItem
        if consume?(TokenKind::Star)
          expect(TokenKind::RParen)
          wildcard = true
        else
          unless current.kind.r_paren?
            distinct = consume_keyword?("DISTINCT")
            loop do
              args << parse_expr
              if current.keyword?("ORDER") && peek(1).keyword?("BY")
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

        if consume_keyword?("WITHIN")
          expect_keyword("GROUP")
          expect(TokenKind::LParen)
          expect_keyword("ORDER")
          expect_keyword("BY")
          wg_order = parse_order_by_list
          expect(TokenKind::RParen)
          if !wg_order.empty? && args.size == 1 &&
             (name.upcase == "PERCENTILE_DISC" || name.upcase == "PERCENTILE_CONT" || name.upcase == "PERCENTILE")
            args = [wg_order[0].expr, args[0]] of SqlExpr
          end
          order_by = wg_order
        end

        filter : SqlExpr? = nil
        if consume_keyword?("FILTER")
          expect(TokenKind::LParen)
          expect_keyword("WHERE")
          filter = parse_expr
          expect(TokenKind::RParen)
        end

        over = consume_keyword?("OVER") ? parse_window_spec : nil
        SqlFunction.new(name, args, wildcard: wildcard, over: over, distinct: distinct, filter: filter, order_by: order_by)
      end

      private def parse_window_spec : SqlWindowSpec
        if !current.kind.l_paren? && (current.kind.ident? || current.kind.quoted_ident?)
          return SqlWindowSpec.new(window_name: advance.text)
        end
        expect(TokenKind::LParen)
        part_by = [] of SqlExpr
        if consume_keyword?("PARTITION")
          expect_keyword("BY")
          loop do
            part_by << parse_expr
            break unless consume?(TokenKind::Comma)
          end
        end

        order_by = [] of OrderByItem
        if consume_keyword?("ORDER")
          expect_keyword("BY")
          loop do
            expr = parse_expr
            asc = true
            if consume_keyword?("ASC")
              asc = true
            elsif consume_keyword?("DESC")
              asc = false
            end
            nulls_first = !asc
            if consume_keyword?("NULLS")
              if consume_keyword?("FIRST")
                nulls_first = true
              elsif consume_keyword?("LAST")
                nulls_first = false
              else
                raise ParseError.new("Expected FIRST or LAST after NULLS", current.span)
              end
            end
            order_by << OrderByItem.new(expr, asc: asc, nulls_first: nulls_first)
            break unless consume?(TokenKind::Comma)
          end
        end

        frame : SqlWindowFrame? = nil
        if current.keyword?("ROWS") || current.keyword?("RANGE")
          units = consume_keyword?("ROWS") ? WindowFrameUnits::Rows : (expect_keyword("RANGE"); WindowFrameUnits::Range)
          if consume_keyword?("BETWEEN")
            start_b = parse_window_frame_bound
            expect_keyword("AND")
            end_b = parse_window_frame_bound
            frame = SqlWindowFrame.new(units, start_b, end_b)
          else
            start_b = parse_window_frame_bound
            end_b = WindowFrameBound.new(WindowFrameBoundKind::CurrentRow)
            frame = SqlWindowFrame.new(units, start_b, end_b)
          end
        end

        expect(TokenKind::RParen)
        SqlWindowSpec.new(part_by, order_by, frame: frame)
      end

      private def parse_window_frame_bound : WindowFrameBound
        if consume_keyword?("UNBOUNDED")
          if consume_keyword?("PRECEDING")
            WindowFrameBound.new(WindowFrameBoundKind::UnboundedPreceding)
          elsif consume_keyword?("FOLLOWING")
            WindowFrameBound.new(WindowFrameBoundKind::UnboundedFollowing)
          else
            raise ParseError.new("Expected PRECEDING or FOLLOWING after UNBOUNDED", current.span)
          end
        elsif consume_keyword?("CURRENT")
          expect_keyword("ROW")
          WindowFrameBound.new(WindowFrameBoundKind::CurrentRow)
        else
          tok = expect(TokenKind::IntLiteral)
          offset = tok.text.to_i64
          if consume_keyword?("PRECEDING")
            WindowFrameBound.new(WindowFrameBoundKind::Preceding, offset)
          elsif consume_keyword?("FOLLOWING")
            WindowFrameBound.new(WindowFrameBoundKind::Following, offset)
          else
            raise ParseError.new("Expected PRECEDING or FOLLOWING after frame offset", current.span)
          end
        end
      end

      private def parse_cast_expr : SqlCast
        expect_keyword("CAST")
        expect(TokenKind::LParen)
        expr = parse_expr
        expect_keyword("AS")
        dt = parse_data_type
        expect(TokenKind::RParen)
        SqlCast.new(expr, dt)
      end

      private def parse_case_expr : SqlCase
        expect_keyword("CASE")
        operand : SqlExpr? = nil
        unless current.keyword?("WHEN")
          operand = parse_expr
        end
        branches = [] of {SqlExpr, SqlExpr}
        while consume_keyword?("WHEN")
          cond = parse_expr
          if op = operand
            cond = SqlBinary.new(op, BinaryOp::Eq, cond)
          end
          expect_keyword("THEN")
          val = parse_expr
          branches << {cond, val}
        end
        raise ParseError.new("CASE expression requires at least one WHEN branch", current.span) if branches.empty?
        else_expr = consume_keyword?("ELSE") ? parse_expr : nil
        expect_keyword("END")
        SqlCase.new(branches, else_expr)
      end

      private def parse_interval_literal : SqlInterval
        span = current.span
        expect_keyword("INTERVAL")

        months = 0_i32
        days = 0_i32
        nanos = 0_i64

        if current.kind.string_literal?
          raw_text = advance.text.strip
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
          amount = num_tok.text.to_i64
          amount = -amount if neg
          unit_str = expect_ident("interval unit")
          m, d, ns = interval_component(amount, unit_str, span)
          months += m
          days += d
          nanos += ns
        end

        SqlInterval.new(months, days, nanos)
      rescue ex : ArgumentError
        raise ParseError.new("Invalid INTERVAL number: #{ex.message}", span || current.span)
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

      private def parse_data_type : Columnar::DataType
        span = current.span
        name = expect_ident("data type").upcase
        dt = case name
             when "BOOL", "BOOLEAN"                 then Columnar::DataType.boolean
             when "TINYINT", "INT8"                 then Columnar::DataType.int8
             when "SMALLINT", "INT16", "INT2"       then Columnar::DataType.int16
             when "INT", "INTEGER", "INT32", "INT4" then Columnar::DataType.int32
             when "BIGINT", "INT64"                 then Columnar::DataType.int64
             when "UINT8"                           then Columnar::DataType.uint8
             when "UINT16"                          then Columnar::DataType.uint16
             when "UINT32"                          then Columnar::DataType.uint32
             when "UINT64"                          then Columnar::DataType.uint64
             when "FLOAT", "REAL", "FLOAT32", "FLOAT4"
               Columnar::DataType.float32
             when "DOUBLE", "FLOAT64", "FLOAT8"
               consume_keyword?("PRECISION")
               Columnar::DataType.float64
             when "VARCHAR", "CHAR", "CHARACTER", "TEXT", "STRING", "UTF8"
               consume_keyword?("VARYING") if name == "CHARACTER"
               if consume?(TokenKind::LParen)
                 expect(TokenKind::IntLiteral)
                 expect(TokenKind::RParen)
               end
               Columnar::DataType.utf8_view
             when "BINARY", "BYTEA", "VARBINARY", "BYTES", "BLOB"
               if consume?(TokenKind::LParen)
                 expect(TokenKind::IntLiteral)
                 expect(TokenKind::RParen)
               end
               Columnar::DataType.binary_view
             when "DATE", "DATE32"
               Columnar::DataType.date32
             when "TIMESTAMP", "TIMESTAMPTZ"
               unit = Columnar::TimeUnit::Nanosecond
               tz : String? = (name == "TIMESTAMPTZ" ? "UTC" : nil)
               if consume?(TokenKind::LParen)
                 p_val = expect(TokenKind::IntLiteral).text.to_i32
                 unit = case p_val
                        when 0    then Columnar::TimeUnit::Second
                        when 1..3 then Columnar::TimeUnit::Millisecond
                        when 4..6 then Columnar::TimeUnit::Microsecond
                        else           Columnar::TimeUnit::Nanosecond
                        end
                 expect(TokenKind::RParen)
               end
               if consume_keyword?("WITH")
                 expect_keyword("TIME")
                 expect_keyword("ZONE")
                 tz = "UTC"
               elsif consume_keyword?("WITHOUT")
                 expect_keyword("TIME")
                 expect_keyword("ZONE")
                 tz = nil
               end
               Columnar::DataType.timestamp(unit, tz)
             when "TIMESTAMP_S"  then Columnar::DataType.timestamp(Columnar::TimeUnit::Second)
             when "TIMESTAMP_MS" then Columnar::DataType.timestamp(Columnar::TimeUnit::Millisecond)
             when "TIMESTAMP_US" then Columnar::DataType.timestamp(Columnar::TimeUnit::Microsecond)
             when "TIMESTAMP_NS" then Columnar::DataType.timestamp(Columnar::TimeUnit::Nanosecond)
             when "INTERVAL"
               Columnar::DataType.interval(Columnar::IntervalUnit::MonthDayNano)
             when "DECIMAL", "NUMERIC", "DECIMAL128"
               precision = 38
               scale = 0
               if consume?(TokenKind::LParen)
                 precision = expect(TokenKind::IntLiteral).text.to_i32
                 if consume?(TokenKind::Comma)
                   neg_scale = consume?(TokenKind::Minus)
                   scale = expect(TokenKind::IntLiteral).text.to_i32
                   scale = -scale if neg_scale
                 end
                 expect(TokenKind::RParen)
               end
               Columnar::DataType.decimal128(precision, scale)
             when "LIST", "ARRAY"
               if consume?(TokenKind::Lt)
                 elem = parse_data_type
                 expect(TokenKind::Gt)
                 Columnar::DataType.list(elem)
               elsif consume?(TokenKind::LParen)
                 elem = parse_data_type
                 expect(TokenKind::RParen)
                 Columnar::DataType.list(elem)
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
          dt = Columnar::DataType.list(dt)
        end
        dt
      end

      private def extended_infix_op(tok : Token) : {SqlExtendedOp, Int32}?
        case tok.kind
        when .percent?     then {SqlExtendedOp::Mod, 60}
        when .concat?      then {SqlExtendedOp::Concat, 50}
        when .shift_left?  then {SqlExtendedOp::ShiftLeft, 48}
        when .shift_right? then {SqlExtendedOp::ShiftRight, 48}
        when .ampersand?   then {SqlExtendedOp::BitAnd, 47}
        when .caret?       then {SqlExtendedOp::BitXor, 46}
        when .pipe?        then {SqlExtendedOp::BitOr, 45}
        else                    nil
        end
      end

      private def infix_op(tok : Token) : {BinaryOp, Int32}?
        if tok.keyword?("OR")
          return {BinaryOp::Or, 10}
        elsif tok.keyword?("AND")
          return {BinaryOp::And, 20}
        end

        case tok.kind
        when .eq?    then {BinaryOp::Eq, 40}
        when .neq?   then {BinaryOp::Neq, 40}
        when .lt?    then {BinaryOp::Lt, 40}
        when .lte?   then {BinaryOp::Lte, 40}
        when .gt?    then {BinaryOp::Gt, 40}
        when .gte?   then {BinaryOp::Gte, 40}
        when .plus?  then {BinaryOp::Add, 50}
        when .minus? then {BinaryOp::Sub, 50}
        when .star?  then {BinaryOp::Mul, 60}
        when .slash? then {BinaryOp::Div, 60}
        else              nil
        end
      end

      private def advance : Token
        tok = @tokens[@pos]
        @pos += 1 if @pos + 1 < @tokens.size
        tok
      end

      private def consume?(kind : TokenKind) : Bool
        if current.kind == kind
          advance
          true
        else
          false
        end
      end

      private def consume_keyword?(kw : String) : Bool
        if current.keyword?(kw)
          advance
          true
        else
          false
        end
      end

      private def expect(kind : TokenKind) : Token
        tok = current
        unless tok.kind == kind
          raise ParseError.new("Expected #{kind}, got #{tok.text.inspect}", tok.span)
        end
        advance
      end

      private def expect_keyword(kw : String) : Token
        tok = current
        unless tok.keyword?(kw)
          raise ParseError.new("Expected keyword #{kw}, got #{tok.text.inspect}", tok.span)
        end
        advance
      end

      private def expect_ident(what : String) : String
        tok = current
        unless tok.kind.ident? || tok.kind.quoted_ident?
          raise ParseError.new("Expected #{what}, got #{tok.text.inspect}", tok.span)
        end
        advance.text
      end
    end
  end
end
