module SqlParser
  # Base exception class for all errors raised by `SqlParser`.
  class Error < Exception
  end

  # Source position within a SQL input string.
  #
  # `line` and `col` are 1-based; `offset` is the 0-based UTF-8 byte offset
  # from the start of the input string.
  struct Span
    # 1-based line number.
    getter line : Int32

    # 1-based column number (byte offset from the start of the current line plus 1).
    getter col : Int32

    # 0-based UTF-8 byte offset from the beginning of the source SQL string.
    getter offset : Int32

    # Creates a new `Span` for the given `line`, `col`, and byte `offset`.
    def initialize(@line : Int32, @col : Int32, @offset : Int32)
    end

    # Formats this span as `"line:col"`.
    def to_s(io : IO) : Nil
      io << @line << ':' << @col
    end
  end

  # Exception raised when lexing or parsing encounters invalid SQL syntax or a
  # construct disallowed by the active `SqlDialect`.
  #
  # ```
  # begin
  #   SqlParser.parse("SELECT 1::INT", dialect: SqlParser::AnsiDialect.new)
  # rescue ex : SqlParser::ParseError
  #   ex.span.line # => 1
  #   ex.span.col  # => 9
  # end
  # ```
  class ParseError < Error
    # Exact location in the source SQL string where the error occurred.
    getter span : Span

    # Creates a new `ParseError` with a human-readable `message` and source `span`.
    def initialize(message : String, @span : Span)
      super("SQL parse error at #{@span}: #{message}")
    end
  end
end
