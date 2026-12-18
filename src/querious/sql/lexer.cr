require "querious-columnar"

module Querious
  module SQL
    struct Span
      getter line : Int32
      getter col : Int32
      getter offset : Int32

      def initialize(@line : Int32, @col : Int32, @offset : Int32)
      end

      def to_s(io : IO) : Nil
        io << @line << ':' << @col
      end
    end

    class ParseError < Querious::Error
      getter span : Span

      def initialize(message : String, @span : Span)
        super("SQL parse error at #{@span}: #{message}")
      end
    end

    # Pluggable SQL dialect contract (modeled after `sqlparser-rs`).
    module SqlDialect
      abstract def name : String

      def supports_double_colon_cast? : Bool
        false
      end

      def supports_streaming_keywords? : Bool
        false
      end

      def identifier_quote_char : Char
        '"'
      end
    end

    struct AnsiDialect
      include SqlDialect

      def name : String
        "ansi"
      end
    end

    struct PostgresDialect
      include SqlDialect

      def name : String
        "postgres"
      end

      def supports_double_colon_cast? : Bool
        true
      end
    end

    struct StreamingDialect
      include SqlDialect

      def name : String
        "streaming"
      end

      def supports_double_colon_cast? : Bool
        true
      end

      def supports_streaming_keywords? : Bool
        true
      end
    end

    enum TokenKind : UInt8
      Ident
      QuotedIdent
      IntLiteral
      FloatLiteral
      StringLiteral
      Plus
      Minus
      Star
      Slash
      Percent
      Concat
      Ampersand
      Pipe
      Caret
      ShiftLeft
      ShiftRight
      Eq
      Neq
      Lt
      Lte
      Gt
      Gte
      LParen
      RParen
      LBracket
      RBracket
      Comma
      Dot
      Semicolon
      DoubleColon
      Arrow
      DoubleArrow
      Eof
    end

    struct Token
      getter kind : TokenKind
      getter text : String
      getter span : Span

      def initialize(@kind : TokenKind, @text : String, @span : Span)
      end

      def keyword?(kw : String) : Bool
        @kind.ident? && @text.compare(kw, case_insensitive: true) == 0
      end

      def to_s(io : IO) : Nil
        io << @kind << '(' << @text.inspect << ')'
      end
    end

    # Pure-Crystal SQL tokenizer tracking exact `line:col` spans.
    class Tokenizer
      getter dialect : SqlDialect

      @src : String
      @pos = 0
      @line = 1
      @col = 1

      def initialize(@src : String, @dialect : SqlDialect = StreamingDialect.new)
      end

      def tokenize : Array(Token)
        tokens = [] of Token
        loop do
          skip_whitespace_and_comments
          if eof?
            tokens << Token.new(TokenKind::Eof, "", current_span)
            break
          end
          tokens << next_token
        end
        tokens
      end

      private def eof? : Bool
        @pos >= @src.bytesize
      end

      private def peek(offset : Int32 = 0) : Char?
        idx = @pos + offset
        return nil if idx >= @src.bytesize
        @src.byte_at(idx).chr
      end

      private def advance : Char
        ch = @src.byte_at(@pos).chr
        @pos += 1
        if ch == '\n'
          @line += 1
          @col = 1
        else
          @col += 1
        end
        ch
      end

      private def advance_byte : UInt8
        b = @src.byte_at(@pos)
        @pos += 1
        if b == '\n'.ord
          @line += 1
          @col = 1
        else
          @col += 1
        end
        b
      end

      private def current_span : Span
        Span.new(@line, @col, @pos)
      end

      private def skip_whitespace_and_comments : Nil
        loop do
          while !eof? && peek.not_nil!.ascii_whitespace?
            advance
          end

          # Line comment `-- ...`
          if peek == '-' && peek(1) == '-'
            advance
            advance
            while !eof? && peek != '\n'
              advance
            end
            next
          end

          # Block comment `/* ... */`
          if peek == '/' && peek(1) == '*'
            start = current_span
            advance
            advance
            closed = false
            while !eof?
              if peek == '*' && peek(1) == '/'
                advance
                advance
                closed = true
                break
              end
              advance
            end
            raise ParseError.new("Unterminated block comment", start) unless closed
            next
          end

          break
        end
      end

      private def next_token : Token
        span = current_span
        ch = peek.not_nil!

        if ch == '\''
          return read_string(span)
        elsif ch == @dialect.identifier_quote_char
          return read_quoted_ident(span, ch)
        elsif ch.ascii_number?
          return read_number(span)
        elsif ch.ascii_letter? || ch == '_'
          return read_ident(span)
        end

        advance
        case ch
        when '+' then Token.new(TokenKind::Plus, "+", span)
        when '-'
          if peek == '>'
            advance
            if peek == '>'
              advance
              Token.new(TokenKind::DoubleArrow, "->>", span)
            else
              Token.new(TokenKind::Arrow, "->", span)
            end
          else
            Token.new(TokenKind::Minus, "-", span)
          end
        when '*' then Token.new(TokenKind::Star, "*", span)
        when '/' then Token.new(TokenKind::Slash, "/", span)
        when '%' then Token.new(TokenKind::Percent, "%", span)
        when '&' then Token.new(TokenKind::Ampersand, "&", span)
        when '|'
          if peek == '|'
            advance
            Token.new(TokenKind::Concat, "||", span)
          else
            Token.new(TokenKind::Pipe, "|", span)
          end
        when '^' then Token.new(TokenKind::Caret, "^", span)
        when '(' then Token.new(TokenKind::LParen, "(", span)
        when ')' then Token.new(TokenKind::RParen, ")", span)
        when '[' then Token.new(TokenKind::LBracket, "[", span)
        when ']' then Token.new(TokenKind::RBracket, "]", span)
        when ',' then Token.new(TokenKind::Comma, ",", span)
        when '.' then Token.new(TokenKind::Dot, ".", span)
        when ';' then Token.new(TokenKind::Semicolon, ";", span)
        when '=' then Token.new(TokenKind::Eq, "=", span)
        when '!'
          if peek == '='
            advance
            Token.new(TokenKind::Neq, "!=", span)
          else
            raise ParseError.new("Unexpected character '!' (expected '!=')", span)
          end
        when '<'
          if peek == '='
            advance
            Token.new(TokenKind::Lte, "<=", span)
          elsif peek == '>'
            advance
            Token.new(TokenKind::Neq, "<>", span)
          elsif peek == '<'
            advance
            Token.new(TokenKind::ShiftLeft, "<<", span)
          else
            Token.new(TokenKind::Lt, "<", span)
          end
        when '>'
          if peek == '='
            advance
            Token.new(TokenKind::Gte, ">=", span)
          elsif peek == '>'
            advance
            Token.new(TokenKind::ShiftRight, ">>", span)
          else
            Token.new(TokenKind::Gt, ">", span)
          end
        when ':'
          if peek == ':'
            advance
            unless @dialect.supports_double_colon_cast?
              raise ParseError.new("Dialect #{@dialect.name} does not support '::' cast syntax", span)
            end
            Token.new(TokenKind::DoubleColon, "::", span)
          else
            raise ParseError.new("Unexpected character ':'", span)
          end
        else
          raise ParseError.new("Unexpected character #{ch.inspect}", span)
        end
      end

      private def read_string(span : Span) : Token
        advance # opening '
        buf = String::Builder.new
        loop do
          raise ParseError.new("Unterminated string literal", span) if eof?
          b = advance_byte
          if b == '\''.ord
            if !eof? && @src.byte_at(@pos) == '\''.ord
              advance_byte
              buf.write_byte('\''.ord.to_u8)
            else
              break
            end
          else
            buf.write_byte(b)
          end
        end
        Token.new(TokenKind::StringLiteral, buf.to_s, span)
      end

      private def read_quoted_ident(span : Span, quote : Char) : Token
        advance
        q_byte = quote.ord.to_u8
        buf = String::Builder.new
        loop do
          raise ParseError.new("Unterminated quoted identifier", span) if eof?
          b = advance_byte
          if b == q_byte
            if !eof? && @src.byte_at(@pos) == q_byte
              advance_byte
              buf.write_byte(q_byte)
            else
              break
            end
          else
            buf.write_byte(b)
          end
        end
        Token.new(TokenKind::QuotedIdent, buf.to_s, span)
      end

      private def read_number(span : Span) : Token
        start = @pos
        is_float = false

        while !eof? && peek.not_nil!.ascii_number?
          advance
        end

        if peek == '.' && (nxt = peek(1)) && nxt.ascii_number?
          is_float = true
          advance
          while !eof? && peek.not_nil!.ascii_number?
            advance
          end
        end

        if (e = peek) && (e == 'e' || e == 'E')
          is_float = true
          advance
          if (sign = peek) && (sign == '+' || sign == '-')
            advance
          end
          unless !eof? && peek.not_nil!.ascii_number?
            raise ParseError.new("Invalid float exponent", span)
          end
          while !eof? && peek.not_nil!.ascii_number?
            advance
          end
        end

        text = @src.byte_slice(start, @pos - start)
        Token.new(is_float ? TokenKind::FloatLiteral : TokenKind::IntLiteral, text, span)
      end

      private def read_ident(span : Span) : Token
        start = @pos
        while !eof?
          ch = peek.not_nil!
          break unless ch.ascii_alphanumeric? || ch == '_'
          advance
        end
        text = @src.byte_slice(start, @pos - start)
        Token.new(TokenKind::Ident, text, span)
      end
    end
  end
end
