require "./errors"

module SqlParser
  # Pluggable SQL dialect contract (modeled after `sqlparser-rs`).
  #
  # Dialects control which lexical extensions, operators, clauses, and
  # identifier quoting rules are accepted by `Tokenizer` and `Parser`.
  # Built-in implementations include `AnsiDialect`, `PostgresDialect`, and
  # `StreamingDialect`.
  #
  # Custom dialects can include `SqlDialect` and override any feature flags:
  #
  # ```
  # struct MySqlLikeDialect
  #   include SqlParser::SqlDialect
  #
  #   def name : String
  #     "mysql-like"
  #   end
  #
  #   def identifier_quote_char : Char
  #     '`'
  #   end
  # end
  #
  # stmt = SqlParser.parse("SELECT `id` FROM `users`", dialect: MySqlLikeDialect.new)
  # ```
  module SqlDialect
    # Returns the canonical lowercase name of this dialect (used in error messages).
    abstract def name : String

    # Whether PostgreSQL-style `expr::TYPE` cast syntax is allowed.
    def supports_double_colon_cast? : Bool
      false
    end

    # Whether streaming SQL constructs (`EMIT CHANGES`/`FINAL`/`ON WATERMARK`,
    # `TUMBLE`/`HOP`/`SESSION` window TVFs, and `WATERMARK FOR ... AS ...`) are enabled.
    def supports_streaming_keywords? : Bool
      false
    end

    # Whether PostgreSQL dollar-quoted strings (`$$...$$`, `$tag$...$tag$`) are allowed.
    def supports_dollar_quotes? : Bool
      false
    end

    # Whether C-style escape string literals (`E'line1\nline2'`) are allowed.
    def supports_escape_strings? : Bool
      false
    end

    # Whether case-insensitive pattern matching (`ILIKE` / `NOT ILIKE`) is allowed.
    def supports_ilike? : Bool
      false
    end

    # Whether PostgreSQL JSON/containment operators (`->`, `->>`, `#>`, `#>>`,
    # `@>`, `<@`) are allowed.
    def supports_json_operators? : Bool
      false
    end

    # Whether PostgreSQL regular expression operators (`~`, `~*`, `!~`, `!~*`)
    # are allowed.
    def supports_regex_operators? : Bool
      false
    end

    # Whether `SELECT DISTINCT ON (expr, ...)` is allowed.
    def supports_distinct_on? : Bool
      false
    end

    # Whether DML `RETURNING` clauses (`INSERT`/`UPDATE`/`DELETE ... RETURNING`)
    # are allowed.
    def supports_returning? : Bool
      false
    end

    # Character used to delimit quoted identifiers (defaults to `'"'`).
    def identifier_quote_char : Char
      '"'
    end
  end

  # Strict ANSI SQL dialect.
  #
  # Uses double-quoted identifiers (`"..."`) and disables PostgreSQL and
  # streaming extensions (`::` casts, `ILIKE`, dollar-quoted and `E'...'`
  # strings, JSON/regex operators, `DISTINCT ON`, `RETURNING`, `EMIT`, and
  # streaming window TVFs).
  #
  # ```
  # stmt = SqlParser.parse("SELECT id FROM users", dialect: SqlParser::AnsiDialect.new)
  # ```
  struct AnsiDialect
    include SqlDialect

    # Creates a new `AnsiDialect` instance.
    def initialize
    end

    # Returns `"ansi"`.
    def name : String
      "ansi"
    end
  end

  # PostgreSQL-compatible SQL dialect.
  #
  # Enables `::` casts, dollar-quoted (`$$...$$`) and `E'...'` escape strings,
  # `ILIKE`, JSON operators (`->`, `->>`, `#>`, `#>>`, `@>`, `<@`), regex
  # operators (`~`, `~*`, `!~`, `!~*`), `DISTINCT ON`, and DML `RETURNING`,
  # while keeping streaming keywords disabled.
  #
  # ```
  # stmt = SqlParser.parse("SELECT payload->>'id'::INT FROM events", dialect: SqlParser::PostgresDialect.new)
  # ```
  struct PostgresDialect
    include SqlDialect

    # Creates a new `PostgresDialect` instance.
    def initialize
    end

    # Returns `"postgres"`.
    def name : String
      "postgres"
    end

    # Returns `true`; enables `expr::TYPE` casts.
    def supports_double_colon_cast? : Bool
      true
    end

    # Returns `true`; enables `$$...$$` and `$tag$...$tag$` string literals.
    def supports_dollar_quotes? : Bool
      true
    end

    # Returns `true`; enables `E'...'` C-style escape string literals.
    def supports_escape_strings? : Bool
      true
    end

    # Returns `true`; enables `ILIKE` / `NOT ILIKE`.
    def supports_ilike? : Bool
      true
    end

    # Returns `true`; enables `->`, `->>`, `#>`, `#>>`, `@>`, and `<@`.
    def supports_json_operators? : Bool
      true
    end

    # Returns `true`; enables `~`, `~*`, `!~`, and `!~*`.
    def supports_regex_operators? : Bool
      true
    end

    # Returns `true`; enables `SELECT DISTINCT ON (...)`.
    def supports_distinct_on? : Bool
      true
    end

    # Returns `true`; enables `RETURNING` clauses on DML statements.
    def supports_returning? : Bool
      true
    end
  end

  # Default SQL dialect supporting ANSI SQL, PostgreSQL extensions, and
  # streaming SQL constructs.
  #
  # In addition to everything in `PostgresDialect`, enables `EMIT CHANGES` /
  # `EMIT FINAL` / `EMIT ON WATERMARK`, streaming window TVFs (`TUMBLE`, `HOP`,
  # `SESSION`), and `WATERMARK FOR col AS expr` in `CREATE TABLE`.
  #
  # ```
  # stmt = SqlParser.parse("SELECT * FROM clicks EMIT CHANGES", dialect: SqlParser::StreamingDialect.new)
  # ```
  struct StreamingDialect
    include SqlDialect

    # Creates a new `StreamingDialect` instance.
    def initialize
    end

    # Returns `"streaming"`.
    def name : String
      "streaming"
    end

    # Returns `true`; enables `expr::TYPE` casts.
    def supports_double_colon_cast? : Bool
      true
    end

    # Returns `true`; enables `EMIT`, `TUMBLE`/`HOP`/`SESSION` TVFs, and `WATERMARK FOR`.
    def supports_streaming_keywords? : Bool
      true
    end

    # Returns `true`; enables `$$...$$` and `$tag$...$tag$` string literals.
    def supports_dollar_quotes? : Bool
      true
    end

    # Returns `true`; enables `E'...'` C-style escape string literals.
    def supports_escape_strings? : Bool
      true
    end

    # Returns `true`; enables `ILIKE` / `NOT ILIKE`.
    def supports_ilike? : Bool
      true
    end

    # Returns `true`; enables `->`, `->>`, `#>`, `#>>`, `@>`, and `<@`.
    def supports_json_operators? : Bool
      true
    end

    # Returns `true`; enables `~`, `~*`, `!~`, and `!~*`.
    def supports_regex_operators? : Bool
      true
    end

    # Returns `true`; enables `SELECT DISTINCT ON (...)`.
    def supports_distinct_on? : Bool
      true
    end

    # Returns `true`; enables `RETURNING` clauses on DML statements.
    def supports_returning? : Bool
      true
    end
  end

  # Lexical token kind produced by `Tokenizer`.
  enum TokenKind : UInt8
    # Unquoted identifier or SQL keyword.
    Ident
    # Delimited/quoted identifier (e.g. `"my_col"`).
    QuotedIdent
    # Integer literal (decimal or `0x` hexadecimal).
    IntLiteral
    # Floating-point literal (e.g. `3.14`, `.5`, `1e-3`).
    FloatLiteral
    # String literal (`'...'`, `E'...'`, or `$$...$$`).
    StringLiteral
    # Hexadecimal string literal (`X'DEADBEEF'`).
    HexStringLiteral
    # Bit string literal (`B'1010'`).
    BitStringLiteral
    # Positional or anonymous parameter placeholder (`$1`, `?`).
    Placeholder
    # `+`
    Plus
    # `-`
    Minus
    # `*`
    Star
    # `/`
    Slash
    # `%`
    Percent
    # `||`
    Concat
    # `&`
    Ampersand
    # `|`
    Pipe
    # `^`
    Caret
    # `~` (bitwise NOT or regex match)
    Tilde
    # `~*` (case-insensitive regex match)
    TildeStar
    # `!~` (negated regex match)
    NotTilde
    # `!~*` (negated case-insensitive regex match)
    NotTildeStar
    # `<<`
    ShiftLeft
    # `>>`
    ShiftRight
    # `=`
    Eq
    # `!=` or `<>`
    Neq
    # `<`
    Lt
    # `<=`
    Lte
    # `>`
    Gt
    # `>=`
    Gte
    # `(`
    LParen
    # `)`
    RParen
    # `[`
    LBracket
    # `]`
    RBracket
    # `,`
    Comma
    # `.`
    Dot
    # `;`
    Semicolon
    # `::`
    DoubleColon
    # `->`
    Arrow
    # `->>`
    DoubleArrow
    # `#>`
    HashArrow
    # `#>>`
    HashDoubleArrow
    # `@>`
    AtGt
    # `<@`
    LtAt
    # End-of-input sentinel token.
    Eof
  end

  # Pre-classified SQL keywords for O(1) integer comparisons with zero string allocation.
  enum Keyword : UInt16
    None
    Add
    All
    Alter
    Analyze
    And
    Anti
    Any
    Array
    As
    Asc
    At
    Begin
    Between
    Both
    By
    Cascade
    Case
    Cast
    Changes
    Check
    Column
    Columns
    Commit
    Conflict
    Constraint
    Continue
    Copy
    Create
    Cross
    Cube
    Current
    CurrentDate
    CurrentTime
    CurrentTimestamp
    CurrentUser
    Date
    Default
    Delete
    Desc
    Describe
    Descriptor
    Distinct
    Do
    Drop
    Else
    Emit
    End
    Escape
    Except
    Exclude
    Exists
    Explain
    External
    Extract
    False
    Fetch
    Filter
    Final
    First
    Following
    For
    Foreign
    From
    Full
    Functions
    Group
    Grouping
    Groups
    Having
    Header
    Hop
    Identity
    If
    Ilike
    In
    Index
    Inner
    Insert
    Intersect
    Interval
    Into
    Is
    Isolation
    Join
    Key
    Last
    Lateral
    Leading
    Left
    Level
    Like
    Limit
    Location
    Materialized
    Natural
    Next
    No
    Not
    Nothing
    Null
    Nulls
    Offset
    On
    Only
    Options
    Or
    Order
    Others
    Outer
    Over
    Partition
    Position
    Preceding
    Precision
    Primary
    Qualify
    Range
    Recursive
    References
    Release
    Rename
    Replace
    Restart
    Restrict
    Returning
    Right
    Rollback
    Rollup
    Row
    Rows
    Savepoint
    Schema
    Select
    Semi
    Session
    SessionUser
    Set
    Sets
    Share
    Show
    Similar
    Some
    Start
    Stored
    Substring
    Symmetric
    Table
    Tables
    Temp
    Temporary
    Then
    Ties
    Time
    Timestamp
    To
    Trailing
    Transaction
    Trim
    True
    Truncate
    Tumble
    Unbounded
    Union
    Unique
    Unknown
    Unnest
    Update
    Using
    Values
    Varying
    Verbose
    View
    Watermark
    When
    Where
    Window
    With
    Within
    Without
    Work
    Zone

    # Returns `true` if this keyword introduces a SQL clause or operator that
    # cannot be consumed as an implicit (unaliased `AS`-omitted) alias.
    def clause_keyword? : Bool
      case self
      when .from?, .where?, .group?, .having?, .order?, .limit?, .offset?,
           .fetch?, .for?, .qualify?, .returning?, .join?, .inner?, .left?,
           .right?, .full?, .outer?, .cross?, .natural?, .on?, .using?,
           .union?, .intersect?, .except?, .when?, .then?, .else?, .end?,
           .and?, .or?, .asc?, .desc?, .nulls?, .emit?, .filter?, .over?,
           .window?, .within?, .set?
        true
      else
        false
      end
    end

    # Returns `true` if this keyword is reserved in expression prefix position
    # and cannot be parsed as a bare identifier.
    def reserved_expr_keyword? : Bool
      case self
      when .select?, .from?, .where?, .group?, .having?, .order?, .limit?,
           .offset?, .fetch?, .qualify?, .returning?, .join?, .inner?,
           .outer?, .cross?, .on?, .union?, .intersect?, .except?, .when?,
           .then?, .else?, .end?, .and?, .or?, .into?, .values?
        true
      else
        false
      end
    end

    # Zero-allocation ASCII case-insensitive keyword classifier operating directly on raw bytes.
    @[AlwaysInline]
    private def self.eq_ascii?(ptr : Pointer(UInt8), str : String) : Bool
      s_ptr = str.to_unsafe
      i = 0
      n = str.bytesize
      while i < n
        b = ptr[i]
        b = (b - 32_u8) if b >= 'a'.ord.to_u8 && b <= 'z'.ord.to_u8
        return false if b != s_ptr[i]
        i += 1
      end
      true
    end

    # Classifies an ASCII byte slice of length `len` into a `Keyword` without
    # allocating, returning `Keyword::None` for non-keyword identifiers.
    def self.lookup(ptr : Pointer(UInt8), len : Int32) : Keyword
      return Keyword::None if len < 2 || len > 17
      # Fast uppercase of first byte
      first = ptr[0]
      first = (first - 32_u8) if first >= 97_u8 && first <= 122_u8

      case len
      when 2
        case first
        when 'A'.ord
          return Keyword::As if eq_ascii?(ptr, "AS")
          return Keyword::At if eq_ascii?(ptr, "AT")
        when 'B'.ord
          return Keyword::By if eq_ascii?(ptr, "BY")
        when 'D'.ord
          return Keyword::Do if eq_ascii?(ptr, "DO")
        when 'I'.ord
          return Keyword::In if eq_ascii?(ptr, "IN")
          return Keyword::Is if eq_ascii?(ptr, "IS")
          return Keyword::If if eq_ascii?(ptr, "IF")
        when 'N'.ord
          return Keyword::No if eq_ascii?(ptr, "NO")
        when 'O'.ord
          return Keyword::Or if eq_ascii?(ptr, "OR")
          return Keyword::On if eq_ascii?(ptr, "ON")
        when 'T'.ord
          return Keyword::To if eq_ascii?(ptr, "TO")
        end
      when 3
        case first
        when 'A'.ord
          return Keyword::And if eq_ascii?(ptr, "AND")
          return Keyword::All if eq_ascii?(ptr, "ALL")
          return Keyword::Asc if eq_ascii?(ptr, "ASC")
          return Keyword::Any if eq_ascii?(ptr, "ANY")
          return Keyword::Add if eq_ascii?(ptr, "ADD")
        when 'E'.ord
          return Keyword::End if eq_ascii?(ptr, "END")
        when 'F'.ord
          return Keyword::For if eq_ascii?(ptr, "FOR")
        when 'H'.ord
          return Keyword::Hop if eq_ascii?(ptr, "HOP")
        when 'K'.ord
          return Keyword::Key if eq_ascii?(ptr, "KEY")
        when 'N'.ord
          return Keyword::Not if eq_ascii?(ptr, "NOT")
        when 'R'.ord
          return Keyword::Row if eq_ascii?(ptr, "ROW")
        when 'S'.ord
          return Keyword::Set if eq_ascii?(ptr, "SET")
        end
      when 4
        case first
        when 'A'.ord
          return Keyword::Anti if eq_ascii?(ptr, "ANTI")
        when 'B'.ord
          return Keyword::Both if eq_ascii?(ptr, "BOTH")
        when 'C'.ord
          return Keyword::Case if eq_ascii?(ptr, "CASE")
          return Keyword::Cast if eq_ascii?(ptr, "CAST")
          return Keyword::Copy if eq_ascii?(ptr, "COPY")
          return Keyword::Cube if eq_ascii?(ptr, "CUBE")
        when 'D'.ord
          return Keyword::Desc if eq_ascii?(ptr, "DESC")
          return Keyword::Drop if eq_ascii?(ptr, "DROP")
          return Keyword::Date if eq_ascii?(ptr, "DATE")
        when 'E'.ord
          return Keyword::Else if eq_ascii?(ptr, "ELSE")
          return Keyword::Emit if eq_ascii?(ptr, "EMIT")
        when 'F'.ord
          return Keyword::From if eq_ascii?(ptr, "FROM")
          return Keyword::Full if eq_ascii?(ptr, "FULL")
        when 'I'.ord
          return Keyword::Into if eq_ascii?(ptr, "INTO")
        when 'J'.ord
          return Keyword::Join if eq_ascii?(ptr, "JOIN")
        when 'L'.ord
          return Keyword::Left if eq_ascii?(ptr, "LEFT")
          return Keyword::Like if eq_ascii?(ptr, "LIKE")
          return Keyword::Last if eq_ascii?(ptr, "LAST")
        when 'N'.ord
          return Keyword::Null if eq_ascii?(ptr, "NULL")
          return Keyword::Next if eq_ascii?(ptr, "NEXT")
        when 'O'.ord
          return Keyword::Over if eq_ascii?(ptr, "OVER")
          return Keyword::Only if eq_ascii?(ptr, "ONLY")
        when 'R'.ord
          return Keyword::Rows if eq_ascii?(ptr, "ROWS")
        when 'S'.ord
          return Keyword::Show if eq_ascii?(ptr, "SHOW")
          return Keyword::Semi if eq_ascii?(ptr, "SEMI")
          return Keyword::Sets if eq_ascii?(ptr, "SETS")
          return Keyword::Some if eq_ascii?(ptr, "SOME")
        when 'T'.ord
          return Keyword::Then if eq_ascii?(ptr, "THEN")
          return Keyword::True if eq_ascii?(ptr, "TRUE")
          return Keyword::Time if eq_ascii?(ptr, "TIME")
          return Keyword::Trim if eq_ascii?(ptr, "TRIM")
          return Keyword::Temp if eq_ascii?(ptr, "TEMP")
          return Keyword::Ties if eq_ascii?(ptr, "TIES")
        when 'V'.ord
          return Keyword::View if eq_ascii?(ptr, "VIEW")
        when 'W'.ord
          return Keyword::When if eq_ascii?(ptr, "WHEN")
          return Keyword::With if eq_ascii?(ptr, "WITH")
          return Keyword::Work if eq_ascii?(ptr, "WORK")
        when 'Z'.ord
          return Keyword::Zone if eq_ascii?(ptr, "ZONE")
        end
      when 5
        case first
        when 'A'.ord
          return Keyword::Array if eq_ascii?(ptr, "ARRAY")
          return Keyword::Alter if eq_ascii?(ptr, "ALTER")
        when 'B'.ord
          return Keyword::Begin if eq_ascii?(ptr, "BEGIN")
        when 'C'.ord
          return Keyword::Cross if eq_ascii?(ptr, "CROSS")
          return Keyword::Check if eq_ascii?(ptr, "CHECK")
        when 'F'.ord
          return Keyword::False if eq_ascii?(ptr, "FALSE")
          return Keyword::First if eq_ascii?(ptr, "FIRST")
          return Keyword::Final if eq_ascii?(ptr, "FINAL")
          return Keyword::Fetch if eq_ascii?(ptr, "FETCH")
        when 'G'.ord
          return Keyword::Group if eq_ascii?(ptr, "GROUP")
        when 'I'.ord
          return Keyword::Inner if eq_ascii?(ptr, "INNER")
          return Keyword::Ilike if eq_ascii?(ptr, "ILIKE")
          return Keyword::Index if eq_ascii?(ptr, "INDEX")
        when 'L'.ord
          return Keyword::Limit if eq_ascii?(ptr, "LIMIT")
          return Keyword::Level if eq_ascii?(ptr, "LEVEL")
        when 'N'.ord
          return Keyword::Nulls if eq_ascii?(ptr, "NULLS")
        when 'O'.ord
          return Keyword::Order if eq_ascii?(ptr, "ORDER")
          return Keyword::Outer if eq_ascii?(ptr, "OUTER")
        when 'R'.ord
          return Keyword::Right if eq_ascii?(ptr, "RIGHT")
          return Keyword::Range if eq_ascii?(ptr, "RANGE")
        when 'S'.ord
          return Keyword::Share if eq_ascii?(ptr, "SHARE")
          return Keyword::Start if eq_ascii?(ptr, "START")
        when 'T'.ord
          return Keyword::Table if eq_ascii?(ptr, "TABLE")
        when 'U'.ord
          return Keyword::Union if eq_ascii?(ptr, "UNION")
          return Keyword::Using if eq_ascii?(ptr, "USING")
        when 'W'.ord
          return Keyword::Where if eq_ascii?(ptr, "WHERE")
        end
      when 6
        case first
        when 'C'.ord
          return Keyword::Create if eq_ascii?(ptr, "CREATE")
          return Keyword::Column if eq_ascii?(ptr, "COLUMN")
          return Keyword::Commit if eq_ascii?(ptr, "COMMIT")
        when 'D'.ord
          return Keyword::Delete if eq_ascii?(ptr, "DELETE")
        when 'E'.ord
          return Keyword::Exists if eq_ascii?(ptr, "EXISTS")
          return Keyword::Except if eq_ascii?(ptr, "EXCEPT")
          return Keyword::Escape if eq_ascii?(ptr, "ESCAPE")
        when 'F'.ord
          return Keyword::Filter if eq_ascii?(ptr, "FILTER")
        when 'G'.ord
          return Keyword::Groups if eq_ascii?(ptr, "GROUPS")
        when 'H'.ord
          return Keyword::Having if eq_ascii?(ptr, "HAVING")
          return Keyword::Header if eq_ascii?(ptr, "HEADER")
        when 'I'.ord
          return Keyword::Insert if eq_ascii?(ptr, "INSERT")
        when 'O'.ord
          return Keyword::Offset if eq_ascii?(ptr, "OFFSET")
          return Keyword::Others if eq_ascii?(ptr, "OTHERS")
        when 'R'.ord
          return Keyword::Rollup if eq_ascii?(ptr, "ROLLUP")
          return Keyword::Rename if eq_ascii?(ptr, "RENAME")
        when 'S'.ord
          return Keyword::Select if eq_ascii?(ptr, "SELECT")
          return Keyword::Stored if eq_ascii?(ptr, "STORED")
          return Keyword::Schema if eq_ascii?(ptr, "SCHEMA")
        when 'T'.ord
          return Keyword::Tables if eq_ascii?(ptr, "TABLES")
          return Keyword::Tumble if eq_ascii?(ptr, "TUMBLE")
        when 'U'.ord
          return Keyword::Unnest if eq_ascii?(ptr, "UNNEST")
          return Keyword::Update if eq_ascii?(ptr, "UPDATE")
          return Keyword::Unique if eq_ascii?(ptr, "UNIQUE")
        when 'V'.ord
          return Keyword::Values if eq_ascii?(ptr, "VALUES")
        when 'W'.ord
          return Keyword::Window if eq_ascii?(ptr, "WINDOW")
          return Keyword::Within if eq_ascii?(ptr, "WITHIN")
        end
      when 7
        case first
        when 'A'.ord
          return Keyword::Analyze if eq_ascii?(ptr, "ANALYZE")
        when 'B'.ord
          return Keyword::Between if eq_ascii?(ptr, "BETWEEN")
        when 'C'.ord
          return Keyword::Current if eq_ascii?(ptr, "CURRENT")
          return Keyword::Columns if eq_ascii?(ptr, "COLUMNS")
          return Keyword::Changes if eq_ascii?(ptr, "CHANGES")
          return Keyword::Cascade if eq_ascii?(ptr, "CASCADE")
        when 'D'.ord
          return Keyword::Default if eq_ascii?(ptr, "DEFAULT")
        when 'E'.ord
          return Keyword::Explain if eq_ascii?(ptr, "EXPLAIN")
          return Keyword::Extract if eq_ascii?(ptr, "EXTRACT")
          return Keyword::Exclude if eq_ascii?(ptr, "EXCLUDE")
        when 'F'.ord
          return Keyword::Foreign if eq_ascii?(ptr, "FOREIGN")
        when 'L'.ord
          return Keyword::Lateral if eq_ascii?(ptr, "LATERAL")
          return Keyword::Leading if eq_ascii?(ptr, "LEADING")
        when 'N'.ord
          return Keyword::Natural if eq_ascii?(ptr, "NATURAL")
          return Keyword::Nothing if eq_ascii?(ptr, "NOTHING")
        when 'O'.ord
          return Keyword::Options if eq_ascii?(ptr, "OPTIONS")
        when 'P'.ord
          return Keyword::Primary if eq_ascii?(ptr, "PRIMARY")
        when 'Q'.ord
          return Keyword::Qualify if eq_ascii?(ptr, "QUALIFY")
        when 'R'.ord
          return Keyword::Replace if eq_ascii?(ptr, "REPLACE")
          return Keyword::Release if eq_ascii?(ptr, "RELEASE")
          return Keyword::Restart if eq_ascii?(ptr, "RESTART")
        when 'S'.ord
          return Keyword::Session if eq_ascii?(ptr, "SESSION")
          return Keyword::Similar if eq_ascii?(ptr, "SIMILAR")
        when 'U'.ord
          return Keyword::Unknown if eq_ascii?(ptr, "UNKNOWN")
        when 'V'.ord
          return Keyword::Verbose if eq_ascii?(ptr, "VERBOSE")
          return Keyword::Varying if eq_ascii?(ptr, "VARYING")
        when 'W'.ord
          return Keyword::Without if eq_ascii?(ptr, "WITHOUT")
        end
      when 8
        case first
        when 'C'.ord
          return Keyword::Conflict if eq_ascii?(ptr, "CONFLICT")
          return Keyword::Continue if eq_ascii?(ptr, "CONTINUE")
        when 'D'.ord
          return Keyword::Distinct if eq_ascii?(ptr, "DISTINCT")
          return Keyword::Describe if eq_ascii?(ptr, "DESCRIBE")
        when 'E'.ord
          return Keyword::External if eq_ascii?(ptr, "EXTERNAL")
        when 'G'.ord
          return Keyword::Grouping if eq_ascii?(ptr, "GROUPING")
        when 'I'.ord
          return Keyword::Interval if eq_ascii?(ptr, "INTERVAL")
          return Keyword::Identity if eq_ascii?(ptr, "IDENTITY")
        when 'L'.ord
          return Keyword::Location if eq_ascii?(ptr, "LOCATION")
        when 'P'.ord
          return Keyword::Position if eq_ascii?(ptr, "POSITION")
        when 'R'.ord
          return Keyword::Rollback if eq_ascii?(ptr, "ROLLBACK")
          return Keyword::Restrict if eq_ascii?(ptr, "RESTRICT")
        when 'T'.ord
          return Keyword::Truncate if eq_ascii?(ptr, "TRUNCATE")
          return Keyword::Trailing if eq_ascii?(ptr, "TRAILING")
        end
      when 9
        case first
        when 'F'.ord
          return Keyword::Following if eq_ascii?(ptr, "FOLLOWING")
          return Keyword::Functions if eq_ascii?(ptr, "FUNCTIONS")
        when 'I'.ord
          return Keyword::Intersect if eq_ascii?(ptr, "INTERSECT")
          return Keyword::Isolation if eq_ascii?(ptr, "ISOLATION")
        when 'P'.ord
          return Keyword::Partition if eq_ascii?(ptr, "PARTITION")
          return Keyword::Preceding if eq_ascii?(ptr, "PRECEDING")
          return Keyword::Precision if eq_ascii?(ptr, "PRECISION")
        when 'R'.ord
          return Keyword::Recursive if eq_ascii?(ptr, "RECURSIVE")
          return Keyword::Returning if eq_ascii?(ptr, "RETURNING")
        when 'S'.ord
          return Keyword::Savepoint if eq_ascii?(ptr, "SAVEPOINT")
          return Keyword::Substring if eq_ascii?(ptr, "SUBSTRING")
          return Keyword::Symmetric if eq_ascii?(ptr, "SYMMETRIC")
        when 'T'.ord
          return Keyword::Timestamp if eq_ascii?(ptr, "TIMESTAMP")
          return Keyword::Temporary if eq_ascii?(ptr, "TEMPORARY")
        when 'U'.ord
          return Keyword::Unbounded if eq_ascii?(ptr, "UNBOUNDED")
        when 'W'.ord
          return Keyword::Watermark if eq_ascii?(ptr, "WATERMARK")
        end
      when 10
        case first
        when 'C'.ord
          return Keyword::Constraint if eq_ascii?(ptr, "CONSTRAINT")
        when 'D'.ord
          return Keyword::Descriptor if eq_ascii?(ptr, "DESCRIPTOR")
        when 'R'.ord
          return Keyword::References if eq_ascii?(ptr, "REFERENCES")
        end
      when 11
        case first
        when 'T'.ord
          return Keyword::Transaction if eq_ascii?(ptr, "TRANSACTION")
        end
      when 12
        case first
        when 'C'.ord
          return Keyword::CurrentDate if eq_ascii?(ptr, "CURRENT_DATE")
          return Keyword::CurrentTime if eq_ascii?(ptr, "CURRENT_TIME")
          return Keyword::CurrentUser if eq_ascii?(ptr, "CURRENT_USER")
        when 'M'.ord
          return Keyword::Materialized if eq_ascii?(ptr, "MATERIALIZED")
        when 'S'.ord
          return Keyword::SessionUser if eq_ascii?(ptr, "SESSION_USER")
        end
      when 17
        return Keyword::CurrentTimestamp if first == 'C'.ord && eq_ascii?(ptr, "CURRENT_TIMESTAMP")
      end

      Keyword::None
    end
  end

  # Compact value-type token storing a zero-copy slice into the source SQL string,
  # a pre-classified `Keyword` enum for O(1) keyword checks, and an exact `Span`.
  struct Token
    # Lexical category of this token.
    getter kind : TokenKind
    # Pre-classified SQL keyword (or `Keyword::None` for non-keywords / quoted identifiers).
    getter keyword : Keyword
    # Exact 1-based line, column, and byte offset where this token starts.
    getter span : Span
    # 0-based byte offset into the source SQL string.
    getter offset : Int32
    # Byte length of this token in the source SQL string.
    getter length : Int32

    @src : String
    @materialized : String?

    # Creates a zero-copy token referencing `@src[@offset, @length]`.
    def initialize(
      @kind : TokenKind,
      @src : String,
      @offset : Int32,
      @length : Int32,
      @span : Span,
      @keyword : Keyword = Keyword::None,
      @materialized : String? = nil,
    )
    end

    # Convenience initializer creating a token from an already-materialized `text` string.
    def initialize(@kind : TokenKind, text : String, @span : Span, @keyword : Keyword = Keyword::None)
      @src = text
      @offset = 0
      @length = text.bytesize
      @materialized = text
    end

    # Returns `true` if this token owns a materialized string (for example,
    # an unescaped string literal or quoted identifier containing doubled quotes).
    def materialized? : Bool
      !@materialized.nil?
    end

    # Returns the string text of this token (unescaped for string literals and
    # quoted identifiers).
    def text : String
      if m = @materialized
        m
      elsif @length == 0
        ""
      else
        @src.byte_slice(@offset, @length)
      end
    end

    # Returns `true` if this token is an unquoted identifier matching `kw`.
    @[AlwaysInline]
    def keyword?(kw : Keyword) : Bool
      @kind.ident? && @keyword == kw
    end

    # Returns `true` if this token is an unquoted identifier matching `kw`
    # (ASCII case-insensitive).
    def keyword?(kw : String) : Bool
      return false unless @kind.ident?
      return false unless @length == kw.bytesize
      ptr = @src.to_unsafe + @offset
      kptr = kw.to_unsafe
      i = 0
      while i < @length
        a = ptr[i]
        b = kptr[i]
        a = (a - 32_u8) if a >= 97_u8 && a <= 122_u8
        b = (b - 32_u8) if b >= 97_u8 && b <= 122_u8
        return false if a != b
        i += 1
      end
      true
    end

    # Returns `true` if the token's raw bytes match the uppercase ASCII string
    # `upper` case-insensitively without allocating.
    @[AlwaysInline]
    def text_equals_ascii_ci?(upper : String) : Bool
      return false unless @length == upper.bytesize
      ptr = @src.to_unsafe + @offset
      uptr = upper.to_unsafe
      i = 0
      while i < @length
        a = ptr[i]
        a = (a - 32_u8) if a >= 97_u8 && a <= 122_u8
        return false if a != uptr[i]
        i += 1
      end
      true
    end

    # Zero-allocation Int64 parsing directly from source bytes.
    def to_i64 : Int64
      if m = @materialized
        return m.to_i64
      end
      ptr = @src.to_unsafe + @offset
      n = @length
      if n > 2 && ptr[0] == '0'.ord && (ptr[1] == 'x'.ord || ptr[1] == 'X'.ord)
        return text[2..].to_i64(16)
      end
      acc = 0_i64
      i = 0
      while i < n
        d = (ptr[i] - 48_u8).to_i64
        acc = acc * 10_i64 + d
        i += 1
      end
      acc
    end

    # Parses the token text as a `Float64`.
    def to_f64 : Float64
      text.to_f64
    end

    # Formats this token as `Kind("text")`.
    def to_s(io : IO) : Nil
      io << @kind << '(' << text.inspect << ')'
    end
  end

  # Ultra-compact 16-byte token used internally by `Parser.parse` for minimal
  # memory footprint, L1 cache locality, and reduced GC pressure.
  #
  # Exact `line:col` spans are computed on-demand via `SqlParser.span_at` only
  # when a `ParseError` is raised.
  struct LexToken
    # Lexical category of this token.
    getter kind : TokenKind
    # Pre-classified SQL keyword (or `Keyword::None`).
    getter keyword : Keyword
    # 0-based byte offset into the source SQL string.
    getter offset : Int32
    # Byte length of this token in the source SQL string.
    getter length : Int32
    # Index into the unescaped-string side pool, or `-1` when sliced directly from source.
    getter unescaped_idx : Int32

    # Creates a compact `LexToken`.
    def initialize(
      @kind : TokenKind,
      @offset : Int32,
      @length : Int32,
      @keyword : Keyword = Keyword::None,
      @unescaped_idx : Int32 = -1,
    )
    end

    # Returns `true` if this token is an unquoted identifier matching `kw`.
    @[AlwaysInline]
    def keyword?(kw : Keyword) : Bool
      @kind.ident? && @keyword == kw
    end
  end

  # Computes a 1-based `line:col` `Span` for the given byte `offset` in `src`.
  #
  # Used on demand when raising a `ParseError` from compact `LexToken` streams.
  def self.span_at(src : String, offset : Int32) : Span
    ptr = src.to_unsafe
    limit = Math.min(offset, src.bytesize)
    line = 1
    line_start = 0
    i = 0
    while i < limit
      if ptr[i] == 10_u8
        line += 1
        line_start = i + 1
      end
      i += 1
    end
    Span.new(line, limit - line_start + 1, limit)
  end

  # Stack-allocated, high-throughput SQL tokenizer operating directly on raw UTF-8 bytes
  # and tracking exact `line:col` spans without per-character boxing.
  #
  # Supports single-line (`-- ...`) and nested block (`/* ... /* ... */ ... */`)
  # comments, decimal/hex/scientific numeric literals, single-quoted, `E'...'`
  # escape, dollar-quoted (`$$...$$`, `$tag$...$tag$`), hex (`X'...'`), and bit
  # (`B'...'`) strings, dialect-configured quoted identifiers, positional
  # placeholders (`$1`, `?`), and ANSI/PostgreSQL operators.
  #
  # ```
  # tokenizer = SqlParser::Tokenizer.new(
  #   "SELECT id, payload->>'tier' FROM users WHERE id = $1",
  #   dialect: SqlParser::PostgresDialect.new
  # )
  # tokens = tokenizer.tokenize
  # tokens.first.keyword?(SqlParser::Keyword::Select) # => true
  # tokens.last.kind                                  # => SqlParser::TokenKind::Eof
  # ```
  struct Tokenizer
    # Active SQL dialect governing lexical rules (e.g. `::`, dollar quotes, `E'...'`, identifier quotes).
    getter dialect : SqlDialect

    @src : String
    @ptr : Pointer(UInt8)
    @len : Int32
    @pos : Int32
    @line : Int32
    @line_start : Int32

    # Creates a new `Tokenizer` for the given SQL string `src` and `dialect`.
    def initialize(@src : String, @dialect : SqlDialect = StreamingDialect.new)
      @ptr = @src.to_unsafe
      @len = @src.bytesize
      @pos = 0
      @line = 1
      @line_start = 0
    end

    # Tokenizes the entire input SQL string into an array of `Token` values
    # terminated by a `TokenKind::Eof` sentinel.
    #
    # Raises `ParseError` on unterminated strings, comments, or identifiers,
    # invalid numeric literals, or syntax disallowed by `dialect`.
    #
    # ```
    # tokens = SqlParser::Tokenizer.new("SELECT 1 + 2").tokenize
    # tokens.map(&.text) # => ["SELECT", "1", "+", "2", ""]
    # ```
    def tokenize : Array(Token)
      tokens = Array(Token).new(Math.max(16, @len // 5))
      loop do
        skip_whitespace_and_comments
        if @pos >= @len
          tokens << Token.new(TokenKind::Eof, @src, @pos, 0, current_span)
          break
        end
        tokens << next_token
      end
      tokens
    end

    # High-throughput compact tokenization returning 16-byte pointer-free `LexToken`s
    # and an optional unescaped-string side table (`nil` when no token required unescaping).
    #
    # The returned tuple can be passed directly to `Parser.new`.
    def tokenize_compact : {Array(LexToken), Array(String)?}
      tokens = Array(LexToken).new(Math.max(16, @len // 5))
      unescaped : Array(String)? = nil
      loop do
        skip_whitespace_and_comments
        if @pos >= @len
          tokens << LexToken.new(TokenKind::Eof, @pos, 0)
          break
        end
        tok = next_token
        if tok.materialized?
          pool = unescaped ||= [] of String
          idx = pool.size
          pool << tok.text
          tokens << LexToken.new(tok.kind, tok.offset, tok.length, tok.keyword, idx)
        else
          tokens << LexToken.new(tok.kind, tok.offset, tok.length, tok.keyword)
        end
      end
      {tokens, unescaped}
    end

    @[AlwaysInline]
    private def current_span : Span
      Span.new(@line, @pos - @line_start + 1, @pos)
    end

    @[AlwaysInline]
    private def ascii_ident_start?(b : UInt8) : Bool
      (b >= 65_u8 && b <= 90_u8) || (b >= 97_u8 && b <= 122_u8) || b == 95_u8
    end

    @[AlwaysInline]
    private def ascii_ident_cont?(b : UInt8) : Bool
      (b >= 65_u8 && b <= 90_u8) || (b >= 97_u8 && b <= 122_u8) || (b >= 48_u8 && b <= 57_u8) || b == 95_u8
    end

    @[AlwaysInline]
    private def ascii_digit?(b : UInt8) : Bool
      b >= 48_u8 && b <= 57_u8
    end

    @[AlwaysInline]
    private def ascii_hex_digit?(b : UInt8) : Bool
      (b >= 48_u8 && b <= 57_u8) || (b >= 65_u8 && b <= 70_u8) || (b >= 97_u8 && b <= 102_u8)
    end

    private def skip_whitespace_and_comments : Nil
      ptr = @ptr
      len = @len
      loop do
        while @pos < len
          b = ptr[@pos]
          if b == 32_u8 || b == 9_u8 || b == 13_u8 || b == 11_u8 || b == 12_u8
            @pos += 1
          elsif b == 10_u8
            @pos += 1
            @line += 1
            @line_start = @pos
          else
            break
          end
        end

        break if @pos >= len

        b = ptr[@pos]
        # Line comment `-- ...`
        if b == 45_u8 && @pos + 1 < len && ptr[@pos + 1] == 45_u8 # "--"
          @pos += 2
          while @pos < len && ptr[@pos] != 10_u8
            @pos += 1
          end
          next
        end

        # Nested block comment `/* ... */` (ANSI SQL & PostgreSQL standard)
        if b == 47_u8 && @pos + 1 < len && ptr[@pos + 1] == 42_u8 # "/*"
          start = current_span
          @pos += 2
          depth = 1
          while @pos < len && depth > 0
            cur = ptr[@pos]
            if cur == 47_u8 && @pos + 1 < len && ptr[@pos + 1] == 42_u8
              depth += 1
              @pos += 2
            elsif cur == 42_u8 && @pos + 1 < len && ptr[@pos + 1] == 47_u8
              depth -= 1
              @pos += 2
            elsif cur == 10_u8
              @pos += 1
              @line += 1
              @line_start = @pos
            else
              @pos += 1
            end
          end
          raise ParseError.new("Unterminated block comment", start) if depth > 0
          next
        end

        break
      end
    end

    private def next_token : Token
      span = current_span
      ptr = @ptr
      len = @len
      b = ptr[@pos]

      # Fast-path identifiers & typed string prefixes (E'...', X'...', B'...')
      if ascii_ident_start?(b)
        if @pos + 1 < len && ptr[@pos + 1] == 39_u8 # '\''
          if (b == 'E'.ord || b == 'e'.ord) && @dialect.supports_escape_strings?
            return read_escape_string(span)
          elsif b == 'X'.ord || b == 'x'.ord
            return read_prefixed_string(span, TokenKind::HexStringLiteral)
          elsif b == 'B'.ord || b == 'b'.ord
            return read_prefixed_string(span, TokenKind::BitStringLiteral)
          end
        end
        return read_ident(span)
      end

      # Fast-path numeric literals
      if ascii_digit?(b)
        return read_number(span)
      end

      # Single-quoted string literal
      if b == 39_u8 # '\''
        return read_string(span)
      end

      # Quoted identifier (dialect-configured, default `"`)
      if b == @dialect.identifier_quote_char.ord.to_u8
        return read_quoted_ident(span, b)
      end

      # Leading-dot float literal `.5`
      if b == 46_u8 && @pos + 1 < len && ascii_digit?(ptr[@pos + 1])
        return read_leading_dot_float(span)
      end

      # Positional placeholder `$1` or PostgreSQL dollar-quoted string `$$...$$` / `$tag$...$tag$`
      if b == 36_u8 # '$'
        return read_dollar_token(span)
      end

      start = @pos
      @pos += 1
      case b
      when 43_u8 then Token.new(TokenKind::Plus, @src, start, 1, span) # '+'
      when 45_u8                                                       # '-'
        if @pos < len && ptr[@pos] == 62_u8                            # '>'
          @pos += 1
          if @pos < len && ptr[@pos] == 62_u8
            @pos += 1
            Token.new(TokenKind::DoubleArrow, @src, start, 3, span)
          else
            Token.new(TokenKind::Arrow, @src, start, 2, span)
          end
        else
          Token.new(TokenKind::Minus, @src, start, 1, span)
        end
      when 42_u8 then Token.new(TokenKind::Star, @src, start, 1, span)      # '*'
      when 47_u8 then Token.new(TokenKind::Slash, @src, start, 1, span)     # '/'
      when 37_u8 then Token.new(TokenKind::Percent, @src, start, 1, span)   # '%'
      when 38_u8 then Token.new(TokenKind::Ampersand, @src, start, 1, span) # '&'
      when 124_u8                                                           # '|'
        if @pos < len && ptr[@pos] == 124_u8
          @pos += 1
          Token.new(TokenKind::Concat, @src, start, 2, span)
        else
          Token.new(TokenKind::Pipe, @src, start, 1, span)
        end
      when 94_u8 then Token.new(TokenKind::Caret, @src, start, 1, span) # '^'
      when 126_u8                                                       # '~'
        if @pos < len && ptr[@pos] == 42_u8                             # '*'
          @pos += 1
          Token.new(TokenKind::TildeStar, @src, start, 2, span)
        else
          Token.new(TokenKind::Tilde, @src, start, 1, span)
        end
      when 40_u8 then Token.new(TokenKind::LParen, @src, start, 1, span)      # '('
      when 41_u8 then Token.new(TokenKind::RParen, @src, start, 1, span)      # ')'
      when 91_u8 then Token.new(TokenKind::LBracket, @src, start, 1, span)    # '['
      when 93_u8 then Token.new(TokenKind::RBracket, @src, start, 1, span)    # ']'
      when 44_u8 then Token.new(TokenKind::Comma, @src, start, 1, span)       # ','
      when 46_u8 then Token.new(TokenKind::Dot, @src, start, 1, span)         # '.'
      when 59_u8 then Token.new(TokenKind::Semicolon, @src, start, 1, span)   # ';'
      when 61_u8 then Token.new(TokenKind::Eq, @src, start, 1, span)          # '='
      when 63_u8 then Token.new(TokenKind::Placeholder, @src, start, 1, span) # '?'
      when 33_u8                                                              # '!'
        if @pos < len && ptr[@pos] == 61_u8                                   # '='
          @pos += 1
          Token.new(TokenKind::Neq, @src, start, 2, span)
        elsif @pos < len && ptr[@pos] == 126_u8 # '~'
          @pos += 1
          if @pos < len && ptr[@pos] == 42_u8 # '*'
            @pos += 1
            Token.new(TokenKind::NotTildeStar, @src, start, 3, span)
          else
            Token.new(TokenKind::NotTilde, @src, start, 2, span)
          end
        else
          raise ParseError.new("Unexpected character '!' (expected '!=' or '!~')", span)
        end
      when 60_u8                            # '<'
        if @pos < len && ptr[@pos] == 61_u8 # '='
          @pos += 1
          Token.new(TokenKind::Lte, @src, start, 2, span)
        elsif @pos < len && ptr[@pos] == 62_u8 # '>'
          @pos += 1
          Token.new(TokenKind::Neq, @src, start, 2, span)
        elsif @pos < len && ptr[@pos] == 60_u8 # '<'
          @pos += 1
          Token.new(TokenKind::ShiftLeft, @src, start, 2, span)
        elsif @pos < len && ptr[@pos] == 64_u8 # '@'
          @pos += 1
          Token.new(TokenKind::LtAt, @src, start, 2, span)
        else
          Token.new(TokenKind::Lt, @src, start, 1, span)
        end
      when 62_u8                            # '>'
        if @pos < len && ptr[@pos] == 61_u8 # '='
          @pos += 1
          Token.new(TokenKind::Gte, @src, start, 2, span)
        elsif @pos < len && ptr[@pos] == 62_u8 # '>'
          @pos += 1
          Token.new(TokenKind::ShiftRight, @src, start, 2, span)
        else
          Token.new(TokenKind::Gt, @src, start, 1, span)
        end
      when 58_u8                            # ':'
        if @pos < len && ptr[@pos] == 58_u8 # ':'
          @pos += 1
          unless @dialect.supports_double_colon_cast?
            raise ParseError.new("Dialect #{@dialect.name} does not support '::' cast syntax", span)
          end
          Token.new(TokenKind::DoubleColon, @src, start, 2, span)
        else
          raise ParseError.new("Unexpected character ':'", span)
        end
      when 35_u8                            # '#'
        if @pos < len && ptr[@pos] == 62_u8 # '>'
          @pos += 1
          if @pos < len && ptr[@pos] == 62_u8
            @pos += 1
            Token.new(TokenKind::HashDoubleArrow, @src, start, 3, span)
          else
            Token.new(TokenKind::HashArrow, @src, start, 2, span)
          end
        else
          raise ParseError.new("Unexpected character '#'", span)
        end
      when 64_u8                            # '@'
        if @pos < len && ptr[@pos] == 62_u8 # '>'
          @pos += 1
          Token.new(TokenKind::AtGt, @src, start, 2, span)
        else
          raise ParseError.new("Unexpected character '@'", span)
        end
      else
        raise ParseError.new("Unexpected character #{b.chr.inspect}", span)
      end
    end

    private def read_dollar_token(span : Span) : Token
      ptr = @ptr
      len = @len
      start = @pos
      @pos += 1 # skip '$'

      # Numbered parameter `$1`, `$2`, ...
      if @pos < len && ascii_digit?(ptr[@pos])
        while @pos < len && ascii_digit?(ptr[@pos])
          @pos += 1
        end
        return Token.new(TokenKind::Placeholder, @src, start, @pos - start, span)
      end

      # Dollar-quoted string `$$...$$` or `$tag$...$tag$` (PostgreSQL / Streaming)
      if @dialect.supports_dollar_quotes?
        tag_start = @pos
        while @pos < len && (ascii_ident_cont?(ptr[@pos]))
          @pos += 1
        end
        if @pos < len && ptr[@pos] == 36_u8 # closing '$' of opening tag
          @pos += 1
          tag_len = @pos - start # includes both '$'
          body_start = @pos
          while @pos < len
            if ptr[@pos] == 36_u8 && @pos + tag_len <= len
              matched = true
              k = 0
              while k < tag_len
                if ptr[@pos + k] != ptr[start + k]
                  matched = false
                  break
                end
                k += 1
              end
              if matched
                body_len = @pos - body_start
                @pos += tag_len
                return Token.new(TokenKind::StringLiteral, @src, body_start, body_len, span)
              end
            end
            if ptr[@pos] == 10_u8
              @pos += 1
              @line += 1
              @line_start = @pos
            else
              @pos += 1
            end
          end
          raise ParseError.new("Unterminated dollar-quoted string literal", span)
        end
        @pos = tag_start
      end

      raise ParseError.new("Unexpected character '$'", span)
    end

    private def read_string(span : Span) : Token
      ptr = @ptr
      len = @len
      @pos += 1 # opening '\''
      body_start = @pos

      # Fast path: scan directly without allocating String::Builder if no '' escapes exist
      while @pos < len
        b = ptr[@pos]
        if b == 39_u8 # '\''
          if @pos + 1 < len && ptr[@pos + 1] == 39_u8
            # Escaped quote found: switch to String::Builder slow path
            return read_string_escaped(span, body_start)
          else
            body_len = @pos - body_start
            @pos += 1
            return Token.new(TokenKind::StringLiteral, @src, body_start, body_len, span)
          end
        elsif b == 10_u8
          @pos += 1
          @line += 1
          @line_start = @pos
        else
          @pos += 1
        end
      end

      raise ParseError.new("Unterminated string literal", span)
    end

    private def read_string_escaped(span : Span, body_start : Int32) : Token
      ptr = @ptr
      len = @len
      buf = String::Builder.new(@pos - body_start + 16)
      buf.write(Slice.new(ptr + body_start, @pos - body_start))
      # @pos is currently at the first '\'' of ''
      @pos += 2
      buf.write_byte(39_u8)

      while @pos < len
        b = ptr[@pos]
        if b == 39_u8
          if @pos + 1 < len && ptr[@pos + 1] == 39_u8
            @pos += 2
            buf.write_byte(39_u8)
          else
            @pos += 1
            return Token.new(TokenKind::StringLiteral, buf.to_s, span)
          end
        elsif b == 10_u8
          @pos += 1
          @line += 1
          @line_start = @pos
          buf.write_byte(10_u8)
        else
          @pos += 1
          buf.write_byte(b)
        end
      end

      raise ParseError.new("Unterminated string literal", span)
    end

    private def read_escape_string(span : Span) : Token
      ptr = @ptr
      len = @len
      @pos += 2 # skip E'
      buf = String::Builder.new
      while @pos < len
        b = ptr[@pos]
        if b == 92_u8 # '\\'
          @pos += 1
          raise ParseError.new("Unterminated escape string literal", span) if @pos >= len
          esc = ptr[@pos]
          @pos += 1
          case esc
          when 'n'.ord  then buf.write_byte(10_u8)
          when 'r'.ord  then buf.write_byte(13_u8)
          when 't'.ord  then buf.write_byte(9_u8)
          when 'b'.ord  then buf.write_byte(8_u8)
          when 'f'.ord  then buf.write_byte(12_u8)
          when '\\'.ord then buf.write_byte(92_u8)
          when '\''.ord then buf.write_byte(39_u8)
          else               buf.write_byte(esc)
          end
        elsif b == 39_u8
          if @pos + 1 < len && ptr[@pos + 1] == 39_u8
            @pos += 2
            buf.write_byte(39_u8)
          else
            @pos += 1
            return Token.new(TokenKind::StringLiteral, buf.to_s, span)
          end
        elsif b == 10_u8
          @pos += 1
          @line += 1
          @line_start = @pos
          buf.write_byte(10_u8)
        else
          @pos += 1
          buf.write_byte(b)
        end
      end
      raise ParseError.new("Unterminated escape string literal", span)
    end

    private def read_prefixed_string(span : Span, kind : TokenKind) : Token
      ptr = @ptr
      len = @len
      @pos += 2 # skip X' or B'
      body_start = @pos
      while @pos < len
        b = ptr[@pos]
        if b == 39_u8
          body_len = @pos - body_start
          @pos += 1
          return Token.new(kind, @src, body_start, body_len, span)
        elsif b == 10_u8
          @pos += 1
          @line += 1
          @line_start = @pos
        else
          @pos += 1
        end
      end
      raise ParseError.new("Unterminated #{kind} literal", span)
    end

    private def read_quoted_ident(span : Span, q_byte : UInt8) : Token
      ptr = @ptr
      len = @len
      @pos += 1 # opening quote
      body_start = @pos

      # Fast path: no doubled escape quotes
      while @pos < len
        b = ptr[@pos]
        if b == q_byte
          if @pos + 1 < len && ptr[@pos + 1] == q_byte
            return read_quoted_ident_escaped(span, body_start, q_byte)
          else
            body_len = @pos - body_start
            @pos += 1
            return Token.new(TokenKind::QuotedIdent, @src, body_start, body_len, span)
          end
        elsif b == 10_u8
          @pos += 1
          @line += 1
          @line_start = @pos
        else
          @pos += 1
        end
      end

      raise ParseError.new("Unterminated quoted identifier", span)
    end

    private def read_quoted_ident_escaped(span : Span, body_start : Int32, q_byte : UInt8) : Token
      ptr = @ptr
      len = @len
      buf = String::Builder.new(@pos - body_start + 16)
      buf.write(Slice.new(ptr + body_start, @pos - body_start))
      @pos += 2
      buf.write_byte(q_byte)

      while @pos < len
        b = ptr[@pos]
        if b == q_byte
          if @pos + 1 < len && ptr[@pos + 1] == q_byte
            @pos += 2
            buf.write_byte(q_byte)
          else
            @pos += 1
            return Token.new(TokenKind::QuotedIdent, buf.to_s, span)
          end
        elsif b == 10_u8
          @pos += 1
          @line += 1
          @line_start = @pos
          buf.write_byte(10_u8)
        else
          @pos += 1
          buf.write_byte(b)
        end
      end

      raise ParseError.new("Unterminated quoted identifier", span)
    end

    private def read_number(span : Span) : Token
      ptr = @ptr
      len = @len
      start = @pos
      is_float = false

      # Hex literal `0x...` / `0X...`
      if ptr[@pos] == 48_u8 && @pos + 1 < len && (ptr[@pos + 1] == 'x'.ord || ptr[@pos + 1] == 'X'.ord)
        @pos += 2
        hex_start = @pos
        while @pos < len && ascii_hex_digit?(ptr[@pos])
          @pos += 1
        end
        raise ParseError.new("Invalid hex literal", span) if @pos == hex_start
        return Token.new(TokenKind::IntLiteral, @src, start, @pos - start, span)
      end

      while @pos < len && ascii_digit?(ptr[@pos])
        @pos += 1
      end

      if @pos < len && ptr[@pos] == 46_u8 # '.'
        # Distinguish `1.5` / `1.` from `1..2` (range)
        if @pos + 1 >= len || ptr[@pos + 1] != 46_u8
          if @pos + 1 < len && ascii_digit?(ptr[@pos + 1])
            is_float = true
            @pos += 1
            while @pos < len && ascii_digit?(ptr[@pos])
              @pos += 1
            end
          elsif @pos + 1 >= len || !ascii_ident_start?(ptr[@pos + 1])
            is_float = true
            @pos += 1
          end
        end
      end

      if @pos < len && (ptr[@pos] == 'e'.ord || ptr[@pos] == 'E'.ord)
        is_float = true
        @pos += 1
        if @pos < len && (ptr[@pos] == 43_u8 || ptr[@pos] == 45_u8)
          @pos += 1
        end
        unless @pos < len && ascii_digit?(ptr[@pos])
          raise ParseError.new("Invalid float exponent", span)
        end
        while @pos < len && ascii_digit?(ptr[@pos])
          @pos += 1
        end
      end

      Token.new(is_float ? TokenKind::FloatLiteral : TokenKind::IntLiteral, @src, start, @pos - start, span)
    end

    private def read_leading_dot_float(span : Span) : Token
      ptr = @ptr
      len = @len
      start = @pos
      @pos += 1 # '.'
      while @pos < len && ascii_digit?(ptr[@pos])
        @pos += 1
      end
      if @pos < len && (ptr[@pos] == 'e'.ord || ptr[@pos] == 'E'.ord)
        @pos += 1
        if @pos < len && (ptr[@pos] == 43_u8 || ptr[@pos] == 45_u8)
          @pos += 1
        end
        unless @pos < len && ascii_digit?(ptr[@pos])
          raise ParseError.new("Invalid float exponent", span)
        end
        while @pos < len && ascii_digit?(ptr[@pos])
          @pos += 1
        end
      end
      Token.new(TokenKind::FloatLiteral, @src, start, @pos - start, span)
    end

    private def read_ident(span : Span) : Token
      ptr = @ptr
      len = @len
      start = @pos
      @pos += 1
      while @pos < len && ascii_ident_cont?(ptr[@pos])
        @pos += 1
      end
      tok_len = @pos - start
      kw = Keyword.lookup(ptr + start, tok_len)
      Token.new(TokenKind::Ident, @src, start, tok_len, span, kw)
    end
  end
end
