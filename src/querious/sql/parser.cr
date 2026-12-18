require "./lexer"
require "./ast"

module Querious
  module SQL
    # Pure-Crystal Pratt + recursive-descent SQL parser.
    class Parser
      CLAUSE_KEYWORDS = Set{
        "FROM", "WHERE", "GROUP", "HAVING", "ORDER", "LIMIT", "OFFSET",
        "JOIN", "INNER", "LEFT", "RIGHT", "FULL", "OUTER", "CROSS", "ON",
        "UNION", "INTERSECT", "EXCEPT", "WHEN", "THEN", "ELSE", "END",
        "AND", "OR", "ASC", "DESC", "NULLS", "EMIT",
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
        else
          QueryStatement.new(parse_query)
        end
      end

      def parse_query : Query
        ctes = [] of Cte
        if consume_keyword?("WITH")
          loop do
            name = expect_ident("CTE name")
            expect_keyword("AS")
            expect(TokenKind::LParen)
            cte_query = parse_query
            expect(TokenKind::RParen)
            ctes << Cte.new(name, cte_query)
            break unless consume?(TokenKind::Comma)
          end
        end

        left_query : Query? = nil
        select_stmt = if consume?(TokenKind::LParen)
                        sub = parse_query
                        expect(TokenKind::RParen)
                        left_query = sub
                        sub.select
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
                    else
                      Query.new(parse_select)
                    end
          set_ops << SetOpBranch.new(op_kind, all, right_q)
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
        )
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
            group_by << parse_expr
            break unless consume?(TokenKind::Comma)
          end
        end

        having = consume_keyword?("HAVING") ? parse_expr : nil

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
          sub = parse_query
          expect(TokenKind::RParen)
          al = parse_optional_alias || raise ParseError.new("Subquery in FROM requires an alias", current.span)
          return SubqueryTable.new(sub, al)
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

        parts = [expect_ident("table name")]
        while consume?(TokenKind::Dot)
          parts << expect_ident("table name part")
        end

        ref = case parts.size
              when 1 then TableReference.new(parts[0])
              when 2 then TableReference.new(parts[1], schema: parts[0])
              when 3 then TableReference.new(parts[2], schema: parts[1], catalog: parts[0])
              else
                raise ParseError.new("Invalid table reference #{parts.join('.')}", current.span)
              end
        NamedTable.new(ref, parse_optional_alias)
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
          size_ns = parse_interval_literal.nanoseconds
          expect(TokenKind::RParen)
          WindowTvf.new(kind, inner_table, time_col, size_ns, nil, parse_optional_alias)
        else
          # SQL standard HOP(TABLE t, DESCRIPTOR(ts), slide, size)
          first_ns = parse_interval_literal.nanoseconds
          expect(TokenKind::Comma)
          second_ns = parse_interval_literal.nanoseconds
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
                      return nil
                    end

        relation = parse_table_factor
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

          # Postfix `IS [NOT] NULL`
          if current.keyword?("IS") && 40 >= min_prec
            advance
            negated = consume_keyword?("NOT")
            expect_keyword("NULL")
            left = SqlIsNull.new(left, negated)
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
            if current.keyword?("SELECT") || current.keyword?("WITH")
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
          if current.keyword?("SELECT") || current.keyword?("WITH")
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

        if consume?(TokenKind::Minus)
          operand = parse_expr(70)
          # Fold unary minus on numeric literals directly
          if operand.is_a?(SqlLiteral)
            v = operand.value.value
            return SqlLiteral.new(ScalarValue.from(-v)) if v.is_a?(Int64)
            return SqlLiteral.new(ScalarValue.from(-v)) if v.is_a?(Float64)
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
        elsif tok.keyword?("CAST")
          return parse_cast_expr
        elsif tok.keyword?("CASE")
          return parse_case_expr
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
          name = advance.text
          if consume?(TokenKind::LParen)
            return parse_function_call(name)
          end
          parts = [name]
          while consume?(TokenKind::Dot)
            parts << expect_ident("column name")
          end
          SqlIdent.new(parts)
        else
          raise ParseError.new("Unexpected token #{tok.text.inspect} in expression", tok.span)
        end
      end

      private def parse_function_call(name : String) : SqlFunction
        wildcard = false
        distinct = false
        args = [] of SqlExpr
        if consume?(TokenKind::Star)
          expect(TokenKind::RParen)
          wildcard = true
        else
          unless current.kind.r_paren?
            distinct = consume_keyword?("DISTINCT")
            loop do
              args << parse_expr
              break unless consume?(TokenKind::Comma)
            end
          end
          expect(TokenKind::RParen)
        end

        over = consume_keyword?("OVER") ? parse_window_spec : nil
        SqlFunction.new(name, args, wildcard: wildcard, over: over, distinct: distinct)
      end

      private def parse_window_spec : SqlWindowSpec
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
        raw_tok = expect(TokenKind::StringLiteral)
        parts = raw_tok.text.strip.split(/\s+/)

        amount, unit_str = if parts.size == 2
                             {parts[0].to_i64, parts[1]}
                           elsif parts.size == 1
                             unit_tok = expect_ident("interval unit")
                             {parts[0].to_i64, unit_tok}
                           else
                             raise ParseError.new("Invalid INTERVAL literal #{raw_tok.text.inspect}", span)
                           end

        mult = case unit_str.upcase
               when "NS", "NANOSECOND", "NANOSECONDS"   then 1_i64
               when "US", "MICROSECOND", "MICROSECONDS" then 1_000_i64
               when "MS", "MILLISECOND", "MILLISECONDS" then 1_000_000_i64
               when "S", "SEC", "SECOND", "SECONDS"     then 1_000_000_000_i64
               when "M", "MIN", "MINUTE", "MINUTES"     then 60_i64 * 1_000_000_000_i64
               when "H", "HR", "HOUR", "HOURS"          then 3_600_i64 * 1_000_000_000_i64
               when "D", "DAY", "DAYS"                  then 86_400_i64 * 1_000_000_000_i64
               else
                 raise ParseError.new("Unsupported INTERVAL unit #{unit_str.inspect}", span)
               end

        SqlInterval.new(amount * mult)
      rescue ex : ArgumentError
        raise ParseError.new("Invalid INTERVAL number: #{ex.message}", span || current.span)
      end

      private def parse_data_type : Columnar::DataType
        span = current.span
        name = expect_ident("data type").upcase
        case name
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
        when "DOUBLE", "FLOAT64", "FLOAT8"       then Columnar::DataType.float64
        when "VARCHAR", "TEXT", "STRING", "UTF8" then Columnar::DataType.utf8_view
        when "TIMESTAMP"                         then Columnar::DataType.timestamp
        else
          raise ParseError.new("Unknown SQL data type #{name.inspect}", span)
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
