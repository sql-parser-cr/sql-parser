module SqlParser
  class Error < Exception
  end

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

  class ParseError < Error
    getter span : Span

    def initialize(message : String, @span : Span)
      super("SQL parse error at #{@span}: #{message}")
    end
  end
end
