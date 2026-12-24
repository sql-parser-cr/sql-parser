module SqlParser
  # ------------------------------------------------------------------
  # Core Self-Contained SQL Primitives (Operators, Joins, Types, Refs)
  # ------------------------------------------------------------------

  # Standard SQL binary arithmetic, comparison, and logical operators used in `SqlBinary`.
  enum BinaryOp : UInt8
    # Addition (`+`).
    Add
    # Subtraction (`-`).
    Sub
    # Multiplication (`*`).
    Mul
    # Division (`/`).
    Div
    # Equality (`=`).
    Eq
    # Inequality (`!=` / `<>`).
    Neq
    # Less than (`<`).
    Lt
    # Less than or equal (`<=`).
    Lte
    # Greater than (`>`).
    Gt
    # Greater than or equal (`>=`).
    Gte
    # Logical conjunction (`AND`).
    And
    # Logical disjunction (`OR`).
    Or

    # Returns `true` for `+`, `-`, `*`, or `/`.
    def arithmetic? : Bool
      add? || sub? || mul? || div?
    end

    # Returns `true` for `=`, `!=`, `<`, `<=`, `>`, or `>=`.
    def comparison? : Bool
      eq? || neq? || lt? || lte? || gt? || gte?
    end

    # Returns `true` for `AND` or `OR`.
    def logical? : Bool
      and? || or?
    end

    # Returns the SQL operator symbol string (e.g. `"+"`, `">="`, `"AND"`).
    def symbol : String
      case self
      when .add? then "+"
      when .sub? then "-"
      when .mul? then "*"
      when .div? then "/"
      when .eq?  then "="
      when .neq? then "!="
      when .lt?  then "<"
      when .lte? then "<="
      when .gt?  then ">"
      when .gte? then ">="
      when .and? then "AND"
      when .or?  then "OR"
      else            to_s
      end
    end

    # Returns the SQL operator symbol string.
    def to_s : String
      symbol
    end

    # Appends the SQL operator symbol to `io`.
    def to_s(io : IO) : Nil
      io << symbol
    end
  end

  # Join type for a `JoinClause`.
  enum JoinType : UInt8
    # `INNER JOIN` (also used with `cross: true` for `CROSS JOIN` / comma joins).
    Inner
    # `LEFT [OUTER] JOIN`.
    Left
    # `RIGHT [OUTER] JOIN`.
    Right
    # `FULL [OUTER] JOIN`.
    Full
    # `LEFT SEMI JOIN`.
    LeftSemi
    # `LEFT ANTI JOIN`.
    LeftAnti
    # `RIGHT SEMI JOIN`.
    RightSemi
    # `RIGHT ANTI JOIN`.
    RightAnti
  end

  # Controls when a streaming query emits results (`EMIT CHANGES` / `EMIT FINAL` / `EMIT ON WATERMARK`).
  enum EmitMode : UInt8
    # Emit final results once the query completes (`EMIT FINAL`).
    Final
    # Emit window results when the event-time watermark advances (`EMIT ON WATERMARK`).
    OnWatermark
    # Emit incremental changelog updates continuously (`EMIT CHANGES`).
    Changes
  end

  # Structured identifier for a table, view, or index:
  # `table`, `schema.table`, or `catalog.schema.table`.
  #
  # ```
  # ref = SqlParser::TableReference.parse("analytics.public.orders")
  # ref.catalog # => "analytics"
  # ref.schema  # => "public"
  # ref.table   # => "orders"
  # ref.to_s    # => "analytics.public.orders"
  # ```
  struct TableReference
    # Optional catalog qualifier (e.g. `"analytics"` in `analytics.public.orders`).
    getter catalog : String?
    # Optional schema qualifier (e.g. `"public"` in `public.orders`).
    getter schema : String?
    # Unqualified table, view, or index name.
    getter table : String

    # Parses a dot-delimited `"table"`, `"schema.table"`, or `"catalog.schema.table"` string.
    #
    # Raises `ArgumentError` if `raw` has more than 3 dot-separated parts.
    def self.parse(raw : String) : TableReference
      parts = raw.split('.')
      case parts.size
      when 1 then new(parts[0])
      when 2 then new(parts[1], schema: parts[0])
      when 3 then new(parts[2], schema: parts[1], catalog: parts[0])
      else
        raise ArgumentError.new("Invalid table reference: #{raw.inspect}")
      end
    end

    # Creates a `TableReference` with the given `table` name and optional `schema` and `catalog`.
    def initialize(@table : String, @schema : String? = nil, @catalog : String? = nil)
    end

    # Returns `true` if `catalog`, `schema`, and `table` are equal.
    def ==(other : TableReference) : Bool
      @catalog == other.catalog && @schema == other.schema && @table == other.table
    end

    # Formats this reference as `[catalog.][schema.]table`.
    def to_s(io : IO) : Nil
      if c = @catalog
        io << c << '.'
      end
      if s = @schema
        io << s << '.'
      end
      io << @table
    end
  end

  # Sub-second precision unit for `TIME` and `TIMESTAMP` `DataType` values.
  enum TimeUnit : UInt8
    # Whole seconds (`TIMESTAMP(0)`).
    Second
    # Milliseconds (`TIMESTAMP(3)`).
    Millisecond
    # Microseconds (`TIMESTAMP(6)`).
    Microsecond
    # Nanoseconds (`TIMESTAMP(9)`).
    Nanosecond
  end

  # Discriminator enum identifying the logical SQL type represented by a `DataType`.
  enum DataTypeKind : UInt8
    Boolean
    Int8
    Int16
    Int32
    Int64
    UInt8
    UInt16
    UInt32
    UInt64
    Float32
    Float64
    Utf8
    Binary
    Date
    Time
    Timestamp
    Interval
    Decimal
    List
    Uuid
    Json
    Jsonb
  end

  # Self-contained SQL logical data type descriptor.
  #
  # Primitive and parameterless types return cached immutable singletons for
  # zero-allocation parsing (e.g. `DataType.int64`, `DataType.utf8`).
  # Parameterized types carry `time_unit`, `timezone`, `precision`/`scale`, or `element_type`.
  #
  # ```
  # dec = SqlParser::DataType.decimal(10, 2)
  # dec.to_s # => "DECIMAL(10, 2)"
  #
  # arr = SqlParser::DataType.list(SqlParser::DataType.int32)
  # arr.to_s # => "LIST<INT>"
  # ```
  class DataType
    # Discriminator identifying this logical type.
    getter kind : DataTypeKind
    # Optional precision unit for `Time` and `Timestamp` types.
    getter time_unit : TimeUnit?
    # Optional timezone name (e.g. `"UTC"` for `TIMESTAMPTZ` / `WITH TIME ZONE`).
    getter timezone : String?
    # Total decimal digit precision for `Decimal` types.
    getter precision : UInt8?
    # Fractional scale for `Decimal` types.
    getter scale : Int8?
    # Element type for `List` (`ARRAY` / `TYPE[]`) types.
    getter element_type : DataType?

    # Creates a `DataType` descriptor. Prefer the cached factory class methods
    # (e.g. `DataType.int64`, `DataType.decimal`, `DataType.list`) where possible.
    def initialize(
      @kind : DataTypeKind,
      @time_unit : TimeUnit? = nil,
      @timezone : String? = nil,
      @precision : UInt8? = nil,
      @scale : Int8? = nil,
      @element_type : DataType? = nil,
    )
    end

    # Cached singleton for `BOOLEAN`.
    BOOLEAN = new(DataTypeKind::Boolean)
    # Cached singleton for `TINYINT` / `INT8`.
    INT8 = new(DataTypeKind::Int8)
    # Cached singleton for `SMALLINT` / `INT16`.
    INT16 = new(DataTypeKind::Int16)
    # Cached singleton for `INT` / `INT32`.
    INT32 = new(DataTypeKind::Int32)
    # Cached singleton for `BIGINT` / `INT64`.
    INT64 = new(DataTypeKind::Int64)
    # Cached singleton for `UINT8`.
    UINT8 = new(DataTypeKind::UInt8)
    # Cached singleton for `UINT16`.
    UINT16 = new(DataTypeKind::UInt16)
    # Cached singleton for `UINT32`.
    UINT32 = new(DataTypeKind::UInt32)
    # Cached singleton for `UINT64`.
    UINT64 = new(DataTypeKind::UInt64)
    # Cached singleton for `FLOAT` / `FLOAT32`.
    FLOAT32 = new(DataTypeKind::Float32)
    # Cached singleton for `DOUBLE` / `FLOAT64`.
    FLOAT64 = new(DataTypeKind::Float64)
    # Cached singleton for `VARCHAR` / `TEXT` / `UTF8`.
    UTF8 = new(DataTypeKind::Utf8)
    # Cached singleton for `BINARY` / `BYTEA` / `BLOB`.
    BINARY = new(DataTypeKind::Binary)
    # Cached singleton for `DATE`.
    DATE = new(DataTypeKind::Date)
    # Cached singleton for `TIME` (without time zone or explicit precision).
    TIME = new(DataTypeKind::Time)
    # Cached singleton for `TIMESTAMP(9)` without time zone.
    TIMESTAMP_NS = new(DataTypeKind::Timestamp, time_unit: TimeUnit::Nanosecond, timezone: nil)
    # Cached singleton for `TIMESTAMPTZ` (`TIMESTAMP(9) WITH TIME ZONE` in UTC).
    TIMESTAMPTZ = new(DataTypeKind::Timestamp, time_unit: TimeUnit::Nanosecond, timezone: "UTC")
    # Cached singleton for `INTERVAL`.
    INTERVAL = new(DataTypeKind::Interval)
    # Cached singleton for `UUID`.
    UUID = new(DataTypeKind::Uuid)
    # Cached singleton for `JSON`.
    JSON = new(DataTypeKind::Json)
    # Cached singleton for `JSONB`.
    JSONB = new(DataTypeKind::Jsonb)

    # Returns the `BOOLEAN` `DataType` singleton.
    def self.boolean : DataType
      BOOLEAN
    end

    # Returns the `TINYINT` / `INT8` `DataType` singleton.
    def self.int8 : DataType
      INT8
    end

    # Returns the `SMALLINT` / `INT16` `DataType` singleton.
    def self.int16 : DataType
      INT16
    end

    # Returns the `INT` / `INT32` `DataType` singleton.
    def self.int32 : DataType
      INT32
    end

    # Returns the `BIGINT` / `INT64` `DataType` singleton.
    def self.int64 : DataType
      INT64
    end

    # Returns the `UINT8` `DataType` singleton.
    def self.uint8 : DataType
      UINT8
    end

    # Returns the `UINT16` `DataType` singleton.
    def self.uint16 : DataType
      UINT16
    end

    # Returns the `UINT32` `DataType` singleton.
    def self.uint32 : DataType
      UINT32
    end

    # Returns the `UINT64` `DataType` singleton.
    def self.uint64 : DataType
      UINT64
    end

    # Returns the `FLOAT` / `FLOAT32` `DataType` singleton.
    def self.float32 : DataType
      FLOAT32
    end

    # Returns the `DOUBLE` / `FLOAT64` `DataType` singleton.
    def self.float64 : DataType
      FLOAT64
    end

    # Returns the `VARCHAR` / `UTF8` `DataType` singleton.
    def self.utf8 : DataType
      UTF8
    end

    # Returns the `BINARY` / `BYTEA` `DataType` singleton.
    def self.binary : DataType
      BINARY
    end

    # Returns the `DATE` `DataType` singleton.
    def self.date : DataType
      DATE
    end

    # Returns a `TIME` `DataType` with optional sub-second `unit` and `timezone`.
    def self.time(unit : TimeUnit? = nil, timezone : String? = nil) : DataType
      return TIME if unit.nil? && timezone.nil?
      new(DataTypeKind::Time, time_unit: unit, timezone: timezone)
    end

    # Returns a `TIMESTAMP` `DataType` with the given `unit` and optional `timezone`.
    def self.timestamp(unit : TimeUnit = TimeUnit::Nanosecond, timezone : String? = nil) : DataType
      if unit.nanosecond?
        return TIMESTAMP_NS if timezone.nil?
        return TIMESTAMPTZ if timezone == "UTC"
      end
      new(DataTypeKind::Timestamp, time_unit: unit, timezone: timezone)
    end

    # Returns the `INTERVAL` `DataType` singleton.
    def self.interval : DataType
      INTERVAL
    end

    # Returns the `UUID` `DataType` singleton.
    def self.uuid : DataType
      UUID
    end

    # Returns the `JSON` `DataType` singleton.
    def self.json : DataType
      JSON
    end

    # Returns the `JSONB` `DataType` singleton.
    def self.jsonb : DataType
      JSONB
    end

    # Returns a `DECIMAL(precision, scale)` `DataType`.
    def self.decimal(precision : Int = 38, scale : Int = 0) : DataType
      new(DataTypeKind::Decimal, precision: precision.to_u8, scale: scale.to_i8)
    end

    # Returns a `LIST<element_type>` (array) `DataType`.
    def self.list(element_type : DataType) : DataType
      new(DataTypeKind::List, element_type: element_type)
    end

    # Structural equality comparing `kind` and all type parameters.
    def ==(other : DataType) : Bool
      return true if same?(other)
      @kind == other.kind &&
        @time_unit == other.time_unit &&
        @timezone == other.timezone &&
        @precision == other.precision &&
        @scale == other.scale &&
        @element_type == other.element_type
    end

    def_hash @kind, @time_unit, @timezone, @precision, @scale, @element_type

    # Formats this data type as canonical uppercase SQL type syntax.
    def to_s(io : IO) : Nil
      case @kind
      when .boolean? then io << "BOOLEAN"
      when .int8?    then io << "TINYINT"
      when .int16?   then io << "SMALLINT"
      when .int32?   then io << "INT"
      when .int64?   then io << "BIGINT"
      when .u_int8?  then io << "UINT8"
      when .u_int16? then io << "UINT16"
      when .u_int32? then io << "UINT32"
      when .u_int64? then io << "UINT64"
      when .float32? then io << "FLOAT"
      when .float64? then io << "DOUBLE"
      when .utf8?    then io << "VARCHAR"
      when .binary?  then io << "BINARY"
      when .date?    then io << "DATE"
      when .time?
        io << "TIME"
        if tz = @timezone
          io << " WITH TIME ZONE (" << tz << ')'
        end
      when .timestamp?
        io << "TIMESTAMP"
        if u = @time_unit
          case u
          when .second?      then io << "(0)"
          when .millisecond? then io << "(3)"
          when .microsecond? then io << "(6)"
          when .nanosecond?  then io << "(9)"
          end
        end
        if tz = @timezone
          io << " WITH TIME ZONE (" << tz << ')'
        end
      when .interval? then io << "INTERVAL"
      when .decimal?  then io << "DECIMAL(" << (@precision || 38_u8) << ", " << (@scale || 0_i8) << ')'
      when .list?     then io << "LIST<" << @element_type << '>'
      when .uuid?     then io << "UUID"
      when .json?     then io << "JSON"
      when .jsonb?    then io << "JSONB"
      end
    end
  end

  # Union of scalar Crystal values stored inside `SqlLiteral`.
  alias LiteralValue = Nil | Bool | Int64 | Float64 | String

  # ------------------------------------------------------------------
  # SQL Expressions
  # ------------------------------------------------------------------

  # Base AST class for all SQL expressions.
  abstract class SqlExpr
  end

  # Column or qualified object identifier expression (e.g. `col`, `t.col`, `schema.t.col`).
  class SqlIdent < SqlExpr
    # Ordered identifier segments (e.g. `["t", "col"]` for `t.col`).
    getter parts : Array(String)
    # Optional per-segment flags indicating whether each segment was quoted (`nil` if none were quoted).
    getter quoted : Array(Bool)?

    # Creates an identifier expression from `parts` and optional `quoted` flags.
    def initialize(@parts : Array(String), @quoted : Array(Bool)? = nil)
    end

    # Returns `true` if the identifier segment at index `idx` was delimited with quotes.
    def quoted_at?(idx : Int32) : Bool
      q = @quoted
      return false unless q && idx >= 0 && idx < q.size
      q[idx]
    end
  end

  # Scalar SQL literal expression (`NULL`, boolean, integer, float, or string).
  class SqlLiteral < SqlExpr
    # The underlying scalar value (`Nil` represents SQL `NULL`).
    getter value : LiteralValue

    # Cached singleton for SQL `NULL`.
    NULL = new(nil)
    # Cached singleton for SQL `TRUE`.
    TRUE = new(true)
    # Cached singleton for SQL `FALSE`.
    FALSE = new(false)
    # Cached singleton for integer `0`.
    ZERO = new(0_i64)
    # Cached singleton for integer `1`.
    ONE = new(1_i64)

    # Creates a scalar literal wrapping `value`.
    def initialize(@value : LiteralValue)
    end

    # Returns `true` if this literal represents SQL `NULL`.
    def null? : Bool
      @value.nil?
    end
  end

  # Parameter placeholder expression (`$1`, `$2`, or `?`).
  class SqlPlaceholder < SqlExpr
    # Raw placeholder text (e.g. `"$1"` or `"?"`).
    getter value : String

    # Creates a parameter placeholder with the given raw `value`.
    def initialize(@value : String)
    end
  end

  # Row or tuple constructor expression: `(a, b)` or `ROW(a, b)`.
  class SqlTuple < SqlExpr
    # Ordered element expressions in the tuple.
    getter elements : Array(SqlExpr)

    # Creates a tuple expression containing `elements`.
    def initialize(@elements : Array(SqlExpr))
    end
  end

  # SQL `INTERVAL` literal split into calendar `months`, `days`, and sub-day `nanoseconds`.
  #
  # Supports both ISO/SQL-style (`INTERVAL '5' MINUTE`, `INTERVAL '1 year 2 days 3 hours'`)
  # and unquoted (`INTERVAL 30 SECOND`) syntax.
  #
  # ```
  # iv = SqlParser::SqlInterval.new(months: 0, days: 1, nanoseconds: 3_600_000_000_000_i64)
  # iv.total_nanoseconds # => 90_000_000_000_000_i64
  # ```
  class SqlInterval < SqlExpr
    # Calendar month component (years are normalized as `years * 12`).
    getter months : Int32
    # Calendar day component (weeks are normalized as `weeks * 7`).
    getter days : Int32
    # Sub-day duration in nanoseconds (hours, minutes, seconds, ms, us, ns).
    getter nanoseconds : Int64

    # Creates an interval consisting solely of `nanoseconds`.
    def initialize(@nanoseconds : Int64)
      @months = 0_i32
      @days = 0_i32
    end

    # Creates an interval with explicit `months`, `days`, and `nanoseconds` components.
    def initialize(@months : Int32, @days : Int32, @nanoseconds : Int64)
    end

    # Approximates the total duration in nanoseconds using 30-day months and
    # 86,400-second days (`(months * 30 + days) * 86_400_000_000_000 + nanoseconds`).
    def total_nanoseconds : Int64
      (@months.to_i64 * 30_i64 + @days.to_i64) * 86_400_000_000_000_i64 + @nanoseconds
    end

    # Returns `true` if `months`, `days`, and `nanoseconds` are equal.
    def ==(other : SqlInterval) : Bool
      @months == other.months && @days == other.days && @nanoseconds == other.nanoseconds
    end
  end

  # Extended binary operators used in `SqlExtendedBinary` beyond core `BinaryOp`.
  enum SqlExtendedOp : UInt8
    # Modulo (`%`).
    Mod
    # String/array concatenation (`||`).
    Concat
    # Bitwise AND (`&`).
    BitAnd
    # Bitwise OR (`|`).
    BitOr
    # Bitwise XOR (`^`).
    BitXor
    # Bitwise shift left (`<<`).
    ShiftLeft
    # Bitwise shift right (`>>`).
    ShiftRight
    # Null-safe inequality (`IS DISTINCT FROM`).
    IsDistinctFrom
    # Null-safe equality (`IS NOT DISTINCT FROM`).
    IsNotDistinctFrom
    # Case-sensitive regex match (`~`).
    RegexMatch
    # Case-insensitive regex match (`~*`).
    RegexIMatch
    # Negated case-sensitive regex match (`!~`).
    RegexNotMatch
    # Negated case-insensitive regex match (`!~*`).
    RegexNotIMatch
    # JSON path extraction returning JSON (`#>`).
    JsonPath
    # JSON path extraction returning text (`#>>`).
    JsonPathText
    # Containment operator (`@>`).
    Contains
    # Contained-by operator (`<@`).
    ContainedBy

    # Returns the SQL operator symbol string (e.g. `"||"`, `"IS DISTINCT FROM"`, `"#>>"`).
    def symbol : String
      case self
      when .mod?                  then "%"
      when .concat?               then "||"
      when .bit_and?              then "&"
      when .bit_or?               then "|"
      when .bit_xor?              then "^"
      when .shift_left?           then "<<"
      when .shift_right?          then ">>"
      when .is_distinct_from?     then "IS DISTINCT FROM"
      when .is_not_distinct_from? then "IS NOT DISTINCT FROM"
      when .regex_match?          then "~"
      when .regex_i_match?        then "~*"
      when .regex_not_match?      then "!~"
      when .regex_not_i_match?    then "!~*"
      when .json_path?            then "#>"
      when .json_path_text?       then "#>>"
      when .contains?             then "@>"
      when .contained_by?         then "<@"
      else                             to_s
      end
    end
  end

  # Binary expression using an extended operator from `SqlExtendedOp`
  # (modulo, concatenation, bitwise, `IS [NOT] DISTINCT FROM`, regex, JSON path, or containment).
  class SqlExtendedBinary < SqlExpr
    # Left-hand operand expression.
    getter left : SqlExpr
    # Extended binary operator.
    getter op : SqlExtendedOp
    # Right-hand operand expression.
    getter right : SqlExpr

    # Creates an extended binary expression `left op right`.
    def initialize(@left : SqlExpr, @op : SqlExtendedOp, @right : SqlExpr)
    end
  end

  # Boolean truth-test predicate: `expr IS [NOT] TRUE | FALSE`.
  class SqlIsBool < SqlExpr
    # Expression being tested.
    getter expr : SqlExpr
    # Expected boolean value (`true` for `IS TRUE`, `false` for `IS FALSE`).
    getter? expected : Bool
    # Whether `NOT` was specified (`IS NOT TRUE` / `IS NOT FALSE`).
    getter? negated : Bool

    # Creates a boolean truth-test expression.
    def initialize(@expr : SqlExpr, @expected : Bool, @negated : Bool = false)
    end
  end

  # ANSI 3-valued logic predicate: `expr IS [NOT] UNKNOWN`.
  class SqlIsUnknown < SqlExpr
    # Expression being tested.
    getter expr : SqlExpr
    # Whether `NOT` was specified (`IS NOT UNKNOWN`).
    getter? negated : Bool

    # Creates an `IS [NOT] UNKNOWN` expression.
    def initialize(@expr : SqlExpr, @negated : Bool = false)
    end
  end

  # SQL `ARRAY[e1, e2, ...]` constructor expression.
  class SqlArrayLiteral < SqlExpr
    # Ordered element expressions.
    getter elements : Array(SqlExpr)

    # Creates an array literal expression containing `elements`.
    def initialize(@elements : Array(SqlExpr))
    end
  end

  # Subscript / indexing expression: `expr[index]`.
  class SqlSubscript < SqlExpr
    # Target array, map, or struct expression.
    getter expr : SqlExpr
    # Index or key expression inside `[...]`.
    getter index : SqlExpr

    # Creates a subscript expression `expr[index]`.
    def initialize(@expr : SqlExpr, @index : SqlExpr)
    end
  end

  # Kind of grouping-set operator inside a `GROUP BY` clause.
  enum SqlGroupingSetsKind : UInt8
    # `GROUPING SETS ((a, b), (a), ())`
    GroupingSets
    # `ROLLUP (a, b)`
    Rollup
    # `CUBE (a, b)`
    Cube
  end

  # Grouping set specification (`GROUPING SETS`, `ROLLUP`, or `CUBE`) in `GROUP BY`.
  class SqlGroupingSets < SqlExpr
    # Grouping operator kind.
    getter kind : SqlGroupingSetsKind
    # List of grouping sets, where each inner array holds the expressions in one set.
    getter sets : Array(Array(SqlExpr))

    # Creates a grouping sets expression of the given `kind` and `sets`.
    def initialize(@kind : SqlGroupingSetsKind, @sets : Array(Array(SqlExpr)))
    end
  end

  # Unary operator used in `SqlUnary`.
  enum SqlUnaryOp : UInt8
    # Logical negation (`NOT expr`).
    Not
    # Arithmetic negation (`-expr`).
    Neg
    # Bitwise NOT (`~expr`).
    BitNot
  end

  # Unary prefix expression (`NOT expr`, `-expr`, `~expr`).
  class SqlUnary < SqlExpr
    # Unary operator.
    getter op : SqlUnaryOp
    # Operand expression.
    getter expr : SqlExpr

    # Creates a unary expression applying `op` to `expr`.
    def initialize(@op : SqlUnaryOp, @expr : SqlExpr)
    end
  end

  # Standard binary expression (`left op right`) using a core `BinaryOp`.
  class SqlBinary < SqlExpr
    # Left-hand operand expression.
    getter left : SqlExpr
    # Core binary operator.
    getter op : BinaryOp
    # Right-hand operand expression.
    getter right : SqlExpr

    # Creates a binary expression `left op right`.
    def initialize(@left : SqlExpr, @op : BinaryOp, @right : SqlExpr)
    end
  end

  # Quantifier for `SqlQuantifiedComparison` (`ANY`/`SOME` vs `ALL`).
  enum QuantifierKind : UInt8
    # `ANY` or `SOME` (true if the comparison holds for at least one element).
    Any
    # `ALL` (true if the comparison holds for every element).
    All
  end

  # Quantified comparison: `expr op ANY|SOME|ALL (expr_or_subquery)`.
  class SqlQuantifiedComparison < SqlExpr
    # Left-hand expression being compared.
    getter left : SqlExpr
    # Comparison operator (`=`, `!=`, `<`, `<=`, `>`, `>=`).
    getter op : BinaryOp
    # Quantifier (`QuantifierKind::Any` or `QuantifierKind::All`).
    getter quantifier : QuantifierKind
    # Right-hand expression (commonly a `SqlSubquery` or array expression).
    getter right : SqlExpr

    # Creates a quantified comparison expression.
    def initialize(@left : SqlExpr, @op : BinaryOp, @quantifier : QuantifierKind, @right : SqlExpr)
    end
  end

  # Nullity predicate: `expr IS [NOT] NULL`.
  class SqlIsNull < SqlExpr
    # Expression being tested for nullity.
    getter expr : SqlExpr
    # Whether `NOT` was specified (`IS NOT NULL`).
    getter? negated : Bool

    # Creates an `IS [NOT] NULL` expression.
    def initialize(@expr : SqlExpr, @negated : Bool = false)
    end
  end

  # Range predicate: `expr [NOT] BETWEEN [SYMMETRIC] low AND high`.
  class SqlBetween < SqlExpr
    # Expression being range-checked.
    getter expr : SqlExpr
    # Lower bound expression.
    getter low : SqlExpr
    # Upper bound expression.
    getter high : SqlExpr
    # Whether `NOT BETWEEN` was specified.
    getter? negated : Bool
    # Whether `BETWEEN SYMMETRIC` was specified.
    getter? symmetric : Bool

    # Creates a `BETWEEN` range predicate expression.
    def initialize(
      @expr : SqlExpr,
      @low : SqlExpr,
      @high : SqlExpr,
      @negated : Bool = false,
      @symmetric : Bool = false,
    )
    end
  end

  # Pattern matching predicate: `expr [NOT] LIKE | ILIKE pattern [ESCAPE esc]`.
  class SqlLike < SqlExpr
    # Subject string expression.
    getter expr : SqlExpr
    # Pattern expression.
    getter pattern : SqlExpr
    # Whether `ILIKE` (case-insensitive matching) was used.
    getter? case_insensitive : Bool
    # Whether `NOT` was specified.
    getter? negated : Bool
    # Optional escape character (defaults to `'\\'`, or `nil` when `ESCAPE ''` is given).
    getter escape : Char?

    # Creates a `LIKE` / `ILIKE` predicate expression.
    def initialize(
      @expr : SqlExpr,
      @pattern : SqlExpr,
      @case_insensitive : Bool = false,
      @negated : Bool = false,
      @escape : Char? = '\\',
    )
    end
  end

  # ANSI / PostgreSQL regular-expression pattern predicate:
  # `expr [NOT] SIMILAR TO pattern [ESCAPE esc]`.
  class SqlSimilarTo < SqlExpr
    # Subject string expression.
    getter expr : SqlExpr
    # SQL regex pattern expression.
    getter pattern : SqlExpr
    # Whether `NOT SIMILAR TO` was specified.
    getter? negated : Bool
    # Optional escape character (defaults to `'\\'`).
    getter escape : Char?

    # Creates a `SIMILAR TO` predicate expression.
    def initialize(
      @expr : SqlExpr,
      @pattern : SqlExpr,
      @negated : Bool = false,
      @escape : Char? = '\\',
    )
    end
  end

  # Time zone conversion expression: `expr AT TIME ZONE time_zone`.
  class SqlAtTimeZone < SqlExpr
    # Timestamp or time expression being converted.
    getter expr : SqlExpr
    # Target time zone expression (typically a string literal such as `'UTC'`).
    getter time_zone : SqlExpr

    # Creates an `AT TIME ZONE` expression.
    def initialize(@expr : SqlExpr, @time_zone : SqlExpr)
    end
  end

  # Side specifier for ANSI `TRIM` (`SqlTrim`).
  enum TrimWhere : UInt8
    # Trim from both ends (`BOTH`).
    Both
    # Trim from the start (`LEADING`).
    Leading
    # Trim from the end (`TRAILING`).
    Trailing
  end

  # ANSI `TRIM([LEADING|TRAILING|BOTH] [chars] FROM expr)` expression.
  class SqlTrim < SqlExpr
    # Target string expression to trim.
    getter expr : SqlExpr
    # Optional trim side (`Leading`, `Trailing`, or `Both`).
    getter trim_where : TrimWhere?
    # Optional characters-to-trim expression (defaults to whitespace when `nil`).
    getter trim_what : SqlExpr?

    # Creates a `TRIM` expression.
    def initialize(@expr : SqlExpr, @trim_where : TrimWhere? = nil, @trim_what : SqlExpr? = nil)
    end
  end

  # ANSI `SUBSTRING(expr [FROM start] [FOR length])` (or comma-separated) expression.
  class SqlSubstring < SqlExpr
    # Source string expression.
    getter expr : SqlExpr
    # Optional 1-based starting position (`FROM start`).
    getter from_expr : SqlExpr?
    # Optional length (`FOR length`).
    getter for_expr : SqlExpr?

    # Creates a `SUBSTRING` expression.
    def initialize(@expr : SqlExpr, @from_expr : SqlExpr? = nil, @for_expr : SqlExpr? = nil)
    end
  end

  # Membership list predicate: `expr [NOT] IN (e1, e2, ...)`.
  class SqlInList < SqlExpr
    # Left-hand expression being tested.
    getter expr : SqlExpr
    # Candidate list of expressions.
    getter list : Array(SqlExpr)
    # Whether `NOT IN` was specified.
    getter? negated : Bool

    # Creates an `IN (list)` predicate expression.
    def initialize(@expr : SqlExpr, @list : Array(SqlExpr), @negated : Bool = false)
    end
  end

  # Subquery membership predicate: `expr [NOT] IN (SELECT ...)`.
  class SqlInSubquery < SqlExpr
    # Left-hand expression being tested.
    getter expr : SqlExpr
    # Subquery producing the candidate set.
    getter subquery : Query
    # Whether `NOT IN` was specified.
    getter? negated : Bool

    # Creates an `IN (subquery)` predicate expression.
    def initialize(@expr : SqlExpr, @subquery : Query, @negated : Bool = false)
    end
  end

  # Existential subquery predicate: `[NOT] EXISTS (SELECT ...)`.
  class SqlExists < SqlExpr
    # Subquery tested for non-emptiness.
    getter subquery : Query
    # Whether `NOT EXISTS` was specified.
    getter? negated : Bool

    # Creates an `[NOT] EXISTS (subquery)` expression.
    def initialize(@subquery : Query, @negated : Bool = false)
    end
  end

  # Scalar subquery expression: `(SELECT ...)`.
  class SqlSubquery < SqlExpr
    # Wrapped subquery AST.
    getter query : Query

    # Creates a scalar subquery expression.
    def initialize(@query : Query)
    end
  end

  # Type cast expression: `CAST(expr AS data_type)`, `expr::data_type`, or typed
  # literals such as `DATE '2025-01-01'`.
  class SqlCast < SqlExpr
    # Expression being cast.
    getter expr : SqlExpr
    # Target SQL `DataType`.
    getter data_type : DataType

    # Creates a cast expression converting `expr` to `data_type`.
    def initialize(@expr : SqlExpr, @data_type : DataType)
    end
  end

  # Conditional `CASE WHEN cond THEN val ... [ELSE else_expr] END` expression.
  #
  # Simple `CASE operand WHEN value THEN result` forms are normalized by `Parser`
  # into searched branches with `operand = value` conditions.
  class SqlCase < SqlExpr
    # Ordered `{condition, result}` pairs for each `WHEN ... THEN ...` branch.
    getter branches : Array({SqlExpr, SqlExpr})
    # Optional fallback expression from `ELSE`.
    getter else_expr : SqlExpr?

    # Creates a `CASE` expression with `branches` and optional `else_expr`.
    def initialize(@branches : Array({SqlExpr, SqlExpr}), @else_expr : SqlExpr? = nil)
    end
  end

  # Unit mode for a window frame (`ROWS`, `RANGE`, or `GROUPS`).
  enum WindowFrameUnits : UInt8
    # Physical row offsets (`ROWS`).
    Rows
    # Logical value offsets (`RANGE`).
    Range
    # Peer-group offsets (`GROUPS`).
    Groups
  end

  # Optional `EXCLUDE` clause of a `SqlWindowFrame`.
  enum WindowFrameExclude : UInt8
    # `EXCLUDE CURRENT ROW`
    CurrentRow
    # `EXCLUDE GROUP`
    Group
    # `EXCLUDE TIES`
    Ties
    # `EXCLUDE NO OTHERS`
    NoOthers
  end

  # Boundary kind for a `WindowFrameBound`.
  enum WindowFrameBoundKind : UInt8
    # `UNBOUNDED PRECEDING`
    UnboundedPreceding
    # `<offset> PRECEDING`
    Preceding
    # `CURRENT ROW`
    CurrentRow
    # `<offset> FOLLOWING`
    Following
    # `UNBOUNDED FOLLOWING`
    UnboundedFollowing
  end

  # Start or end boundary of a `SqlWindowFrame`.
  struct WindowFrameBound
    # Boundary kind.
    getter kind : WindowFrameBoundKind
    # Non-negative integer offset when `kind` is `Preceding` or `Following`.
    getter offset : Int64?

    # Creates a window frame bound with the given `kind` and optional `offset`.
    def initialize(@kind : WindowFrameBoundKind, @offset : Int64? = nil)
    end

    # Formats this bound in SQL syntax (e.g. `"2 PRECEDING"`, `"CURRENT ROW"`).
    def to_s(io : IO) : Nil
      case @kind
      when .unbounded_preceding? then io << "UNBOUNDED PRECEDING"
      when .preceding?           then io << @offset << " PRECEDING"
      when .current_row?         then io << "CURRENT ROW"
      when .following?           then io << @offset << " FOLLOWING"
      when .unbounded_following? then io << "UNBOUNDED FOLLOWING"
      end
    end
  end

  # Window frame specification inside `OVER (...)`:
  # `ROWS|RANGE|GROUPS BETWEEN start_bound AND end_bound [EXCLUDE ...]`.
  struct SqlWindowFrame
    # Frame unit (`Rows`, `Range`, or `Groups`).
    getter units : WindowFrameUnits
    # Starting boundary of the frame.
    getter start_bound : WindowFrameBound
    # Ending boundary of the frame (defaults to `CURRENT ROW` for single-bound frames).
    getter end_bound : WindowFrameBound
    # Optional frame exclusion mode (`EXCLUDE CURRENT ROW|GROUP|TIES|NO OTHERS`).
    getter exclude : WindowFrameExclude?

    # Creates a window frame specification.
    def initialize(
      @units : WindowFrameUnits,
      @start_bound : WindowFrameBound,
      @end_bound : WindowFrameBound,
      @exclude : WindowFrameExclude? = nil,
    )
    end

    # Formats this window frame in canonical SQL syntax.
    def to_s(io : IO) : Nil
      u = case @units
          when .rows?   then "ROWS"
          when .range?  then "RANGE"
          when .groups? then "GROUPS"
          end
      io << u << " BETWEEN " << @start_bound << " AND " << @end_bound
      if ex = @exclude
        io << " EXCLUDE "
        case ex
        when .current_row? then io << "CURRENT ROW"
        when .group?       then io << "GROUP"
        when .ties?        then io << "TIES"
        when .no_others?   then io << "NO OTHERS"
        end
      end
    end
  end

  # Shared empty expression array reused for absent optional clauses.
  EMPTY_EXPRS = [] of SqlExpr
  # Shared empty string array reused for absent optional clauses.
  EMPTY_STRINGS = [] of String
  # Shared empty `OrderByItem` array reused for absent `ORDER BY` clauses.
  EMPTY_ORDER_BY = [] of OrderByItem
  # Shared empty `SelectItem` array reused for absent projection/returning clauses.
  EMPTY_SELECT_ITEM = [] of SelectItem
  # Shared empty `JoinClause` array reused when a `SELECT` has no joins.
  EMPTY_JOINS = [] of JoinClause
  # Shared empty `Cte` array reused when a `Query` has no `WITH` clause.
  EMPTY_CTES = [] of Cte
  # Shared empty `SetOpBranch` array reused when a `Query` has no set operations.
  EMPTY_SET_OPS = [] of SetOpBranch
  # Shared empty `ColumnDef` array reused for schema-less `CREATE TABLE` statements.
  EMPTY_COLUMNS = [] of ColumnDef
  # Shared empty `TableConstraint` array reused when a table has no table constraints.
  EMPTY_CONSTRAINTS = [] of TableConstraint
  # Shared empty options hash reused when no `OPTIONS` / `WITH` pairs are present.
  EMPTY_OPTIONS = {} of String => String

  # Window specification for an `OVER (...)` or `OVER window_name` clause.
  struct SqlWindowSpec
    # `PARTITION BY` expressions.
    getter partition_by : Array(SqlExpr)
    # `ORDER BY` sort keys inside the window.
    getter order_by : Array(OrderByItem)
    # Optional `ROWS`/`RANGE`/`GROUPS` frame specification.
    getter frame : SqlWindowFrame?
    # Referenced named window (resolved against the `SELECT`'s `WINDOW` clause during parsing).
    getter window_name : String?

    # Creates a window specification.
    def initialize(
      @partition_by : Array(SqlExpr) = EMPTY_EXPRS,
      @order_by : Array(OrderByItem) = EMPTY_ORDER_BY,
      @frame : SqlWindowFrame? = nil,
      @window_name : String? = nil,
    )
    end
  end

  # Scalar, aggregate, or window function invocation expression.
  #
  # Supports wildcard calls (`COUNT(*)`), `DISTINCT` aggregates, in-argument
  # `ORDER BY`, ordered-set `WITHIN GROUP (ORDER BY ...)`, conditional
  # `FILTER (WHERE ...)`, and window `OVER (...)` clauses.
  #
  # ```
  # stmt = SqlParser.parse(
  #   "SELECT SUM(v) FILTER (WHERE v > 0) OVER (PARTITION BY k ORDER BY ts) FROM metrics"
  # )
  # item = stmt.as(SqlParser::QueryStatement).query.select.projection[0].as(SqlParser::ExprItem)
  # fn = item.expr.as(SqlParser::SqlFunction)
  # fn.name                            # => "SUM"
  # fn.filter.nil?                     # => false
  # fn.over.not_nil!.partition_by.size # => 1
  # ```
  class SqlFunction < SqlExpr
    # Function name (may be schema-qualified, e.g. `"pg_catalog.lower"`).
    getter name : String
    # Positional argument expressions.
    getter args : Array(SqlExpr)
    # Whether `*` was passed as the argument (e.g. `COUNT(*)`).
    getter? wildcard : Bool
    # Optional window specification from `OVER (...)` or a resolved named `WINDOW`.
    getter over : SqlWindowSpec?
    # Whether `DISTINCT` was specified before the arguments (e.g. `COUNT(DISTINCT id)`).
    getter? distinct : Bool
    # Optional `FILTER (WHERE predicate)` expression.
    getter filter : SqlExpr?
    # Optional `ORDER BY` items from inside the call or `WITHIN GROUP (ORDER BY ...)`.
    getter order_by : Array(OrderByItem)

    # Creates a function call expression.
    def initialize(
      @name : String,
      @args : Array(SqlExpr) = EMPTY_EXPRS,
      @wildcard : Bool = false,
      @over : SqlWindowSpec? = nil,
      @distinct : Bool = false,
      @filter : SqlExpr? = nil,
      @order_by : Array(OrderByItem) = EMPTY_ORDER_BY,
    )
    end
  end

  # ------------------------------------------------------------------
  # SELECT / FROM / JOIN / ORDER BY / CTE / Statements
  # ------------------------------------------------------------------

  # Base stack-allocated value type for items in a `SELECT` projection or `RETURNING` list.
  #
  # Concrete subtypes are `WildcardItem` and `ExprItem`.
  abstract struct SelectItem
    # Initializes a `SelectItem` value.
    def initialize
    end
  end

  # Wildcard projection item: `*` or `qualifier.*`.
  struct WildcardItem < SelectItem
    # Optional table or alias qualifier (e.g. `"t"` in `t.*`).
    getter qualifier : String?

    # Creates a wildcard projection item with an optional `qualifier`.
    def initialize(@qualifier : String? = nil)
    end
  end

  # Expression projection item: `expr [[AS] alias_name]`.
  struct ExprItem < SelectItem
    # Projected SQL expression.
    getter expr : SqlExpr
    # Optional column output alias.
    getter alias_name : String?

    # Creates a projected expression item with an optional `alias_name`.
    def initialize(@expr : SqlExpr, @alias_name : String? = nil)
    end
  end

  # Base AST class for table sources appearing in `FROM`, `JOIN`, `UPDATE ... FROM`,
  # and `DELETE ... USING` clauses.
  abstract class TableFactor
  end

  # Named table or view reference in a `FROM` / `JOIN` clause:
  # `table [[AS] alias [(col1, col2, ...)]]`.
  class NamedTable < TableFactor
    # Structured table identifier (`table`, `schema.table`, or `catalog.schema.table`).
    getter reference : TableReference
    # Optional table alias.
    getter alias_name : String?
    # Optional derived column alias list.
    getter column_aliases : Array(String)

    # Creates a named table factor.
    def initialize(
      @reference : TableReference,
      @alias_name : String? = nil,
      @column_aliases : Array(String) = EMPTY_STRINGS,
    )
    end
  end

  # Streaming window table-valued function kind for `WindowTvf`.
  enum WindowTvfKind : UInt8
    # Fixed-size tumbling window (`TUMBLE(TABLE t, DESCRIPTOR(ts), size)`).
    Tumble
    # Sliding/hopping window (`HOP(TABLE t, DESCRIPTOR(ts), slide, size)`).
    Hop
    # Gap-based session window (`SESSION(TABLE t, DESCRIPTOR(ts), gap)`).
    Session
  end

  # Streaming window table-valued function (`TUMBLE`, `HOP`, or `SESSION`).
  #
  # ```
  # stmt = SqlParser.parse(<<-SQL, SqlParser::StreamingDialect.new)
  #   SELECT window_start, COUNT(*)
  #   FROM HOP(TABLE events, DESCRIPTOR(ts), INTERVAL '1' MINUTE, INTERVAL '5' MINUTE)
  #   GROUP BY window_start
  # SQL
  # tvf = stmt.as(SqlParser::QueryStatement).query.select.from.as(SqlParser::WindowTvf)
  # tvf.kind     # => SqlParser::WindowTvfKind::Hop
  # tvf.time_col # => "ts"
  # tvf.size_ns  # => 300_000_000_000_i64
  # tvf.slide_ns # => 60_000_000_000_i64
  # ```
  class WindowTvf < TableFactor
    # Window function kind (`Tumble`, `Hop`, or `Session`).
    getter kind : WindowTvfKind
    # Underlying input table factor.
    getter table : TableFactor
    # Name of the event-time column passed to `DESCRIPTOR(col)` or bare column argument.
    getter time_col : String
    # Window size (or session gap) in nanoseconds.
    getter size_ns : Int64
    # Hop slide interval in nanoseconds (`nil` for `Tumble` and `Session`).
    getter slide_ns : Int64?
    # Optional alias for the window TVF relation.
    getter alias_name : String?

    # Creates a streaming window TVF table factor.
    def initialize(
      @kind : WindowTvfKind,
      @table : TableFactor,
      @time_col : String,
      @size_ns : Int64,
      @slide_ns : Int64? = nil,
      @alias_name : String? = nil,
    )
    end
  end

  # Derived table subquery in a `FROM` / `JOIN` clause:
  # `[LATERAL] (query) [AS] alias [(col1, col2, ...)]`.
  class SubqueryTable < TableFactor
    # Inner subquery AST.
    getter query : Query
    # Required alias for the derived table.
    getter alias_name : String
    # Optional derived column alias list.
    getter column_aliases : Array(String)
    # Whether the subquery was prefixed with `LATERAL`.
    getter? lateral : Bool

    # Creates a derived table subquery factor.
    def initialize(
      @query : Query,
      @alias_name : String,
      @column_aliases : Array(String) = EMPTY_STRINGS,
      @lateral : Bool = false,
    )
    end
  end

  # Inline `(VALUES (...), (...)) [[AS] alias [(col1, ...)]]` table factor.
  class ValuesTable < TableFactor
    # Rows of value expressions.
    getter rows : Array(Array(SqlExpr))
    # Optional table alias.
    getter alias_name : String?
    # Optional column alias list.
    getter column_aliases : Array(String)

    # Creates an inline `VALUES` table factor.
    def initialize(
      @rows : Array(Array(SqlExpr)),
      @alias_name : String? = nil,
      @column_aliases : Array(String) = EMPTY_STRINGS,
    )
    end
  end

  # General table-valued function call in a `FROM` / `JOIN` clause:
  # `[LATERAL] name(args...) [[AS] alias [(col1, ...)]]`.
  class TableFunctionFactor < TableFactor
    # Table function name.
    getter name : String
    # Positional argument expressions.
    getter args : Array(SqlExpr)
    # Optional table alias.
    getter alias_name : String?
    # Optional column alias list.
    getter column_aliases : Array(String)
    # Whether the table function was prefixed with `LATERAL`.
    getter? lateral : Bool

    # Creates a table-valued function factor.
    def initialize(
      @name : String,
      @args : Array(SqlExpr),
      @alias_name : String? = nil,
      @column_aliases : Array(String) = EMPTY_STRINGS,
      @lateral : Bool = false,
    )
    end
  end

  # `UNNEST(expr) [[AS] alias]` table factor expanding an array into rows.
  class UnnestTable < TableFactor
    # Array expression to unnest.
    getter expr : SqlExpr
    # Optional alias for the unnested relation/column.
    getter alias_name : String?

    # Creates an `UNNEST` table factor.
    def initialize(@expr : SqlExpr, @alias_name : String? = nil)
    end
  end

  # Single `JOIN` clause attached to a `Select`.
  struct JoinClause
    # Join type (`Inner`, `Left`, `Right`, `Full`, `LeftSemi`, `LeftAnti`, `RightSemi`, `RightAnti`).
    getter join_type : JoinType
    # Right-hand table factor being joined.
    getter relation : TableFactor
    # Optional `ON` join predicate (`nil` for `CROSS`, `NATURAL`, or `USING` joins).
    getter condition : SqlExpr?
    # Whether this is a `CROSS JOIN` or comma-separated join.
    getter? cross : Bool
    # Column names from `USING (col1, col2, ...)` (empty when `USING` is not used).
    getter using_columns : Array(String)
    # Whether `NATURAL` was specified.
    getter? natural : Bool

    # Creates a `JoinClause`.
    def initialize(
      @join_type : JoinType,
      @relation : TableFactor,
      @condition : SqlExpr? = nil,
      @cross : Bool = false,
      @using_columns : Array(String) = EMPTY_STRINGS,
      @natural : Bool = false,
    )
    end
  end

  # Single sort key inside an `ORDER BY` or `CREATE INDEX` column list.
  struct OrderByItem
    # Expression to sort by.
    getter expr : SqlExpr
    # `true` for ascending (`ASC`, default), `false` for descending (`DESC`).
    getter? asc : Bool
    # `true` for `NULLS FIRST`, `false` for `NULLS LAST`.
    # When omitted in SQL, follows the SQL standard: `DESC` defaults to `NULLS FIRST` and `ASC` to `NULLS LAST`.
    getter? nulls_first : Bool

    # Creates an `OrderByItem`.
    def initialize(@expr : SqlExpr, @asc : Bool = true, @nulls_first : Bool = false)
    end
  end

  # Common Table Expression (`WITH [RECURSIVE] name [(cols)] AS [[NOT] MATERIALIZED] (query)`).
  struct Cte
    # CTE name.
    getter name : String
    # Inner CTE query AST.
    getter query : Query
    # Optional explicit column alias list.
    getter columns : Array(String)
    # Materialization hint: `true` (`AS MATERIALIZED`), `false` (`AS NOT MATERIALIZED`), or `nil` (unspecified).
    getter materialized : Bool?

    # Creates a `Cte`.
    def initialize(
      @name : String,
      @query : Query,
      @columns : Array(String) = EMPTY_STRINGS,
      @materialized : Bool? = nil,
    )
    end
  end

  # Set operation kind connecting queries in a `SetOpBranch`.
  enum SetOpKind : UInt8
    # `UNION [ALL | DISTINCT]`
    Union
    # `INTERSECT [ALL | DISTINCT]`
    Intersect
    # `EXCEPT [ALL | DISTINCT]`
    Except
  end

  # Right-hand branch of a SQL set operation (`UNION`, `INTERSECT`, or `EXCEPT`).
  struct SetOpBranch
    # Set operation kind (`Union`, `Intersect`, or `Except`).
    getter kind : SetOpKind
    # `true` for `ALL`, `false` for `DISTINCT` (default).
    getter? all : Bool
    # Right-hand query AST.
    getter right : Query

    # Creates a `SetOpBranch`.
    def initialize(@kind : SetOpKind, @all : Bool, @right : Query)
    end
  end

  # Row-level locking clause mode for `SELECT ... FOR UPDATE | FOR SHARE`.
  enum LockMode : UInt8
    # `FOR UPDATE`
    Update
    # `FOR SHARE`
    Share
  end

  # Stack-allocated `SELECT` clause stored inline inside `Query`.
  struct Select
    # Projected items (`WildcardItem` and `ExprItem`).
    getter projection : Array(SelectItem)
    # Primary `FROM` table factor, if present.
    getter from : TableFactor?
    # Ordered `JOIN` clauses following `FROM`.
    getter joins : Array(JoinClause)
    # Optional `WHERE` filter predicate.
    getter selection : SqlExpr?
    # `GROUP BY` expressions (including `SqlGroupingSets` for `ROLLUP`/`CUBE`/`GROUPING SETS`).
    getter group_by : Array(SqlExpr)
    # Optional `HAVING` filter predicate.
    getter having : SqlExpr?
    # Whether `SELECT DISTINCT` (or `SELECT DISTINCT ON (...)`) was specified.
    getter? distinct : Bool
    # Expressions from PostgreSQL `SELECT DISTINCT ON (expr, ...)` (empty otherwise).
    getter distinct_on : Array(SqlExpr)
    # Optional `QUALIFY` post-window filter predicate.
    getter qualify : SqlExpr?

    # Creates a `Select` block.
    def initialize(
      @projection : Array(SelectItem),
      @from : TableFactor? = nil,
      @joins : Array(JoinClause) = EMPTY_JOINS,
      @selection : SqlExpr? = nil,
      @group_by : Array(SqlExpr) = EMPTY_EXPRS,
      @having : SqlExpr? = nil,
      @distinct : Bool = false,
      @distinct_on : Array(SqlExpr) = EMPTY_EXPRS,
      @qualify : SqlExpr? = nil,
    )
    end
  end

  # Complete SQL query AST combining optional CTEs, a core `Select` (or parenthesized
  # `left_query` / standalone `VALUES`), set operations, `ORDER BY`, `LIMIT`/`OFFSET`
  # or `FETCH FIRST|NEXT`, row locking (`FOR UPDATE|SHARE`), and streaming `EMIT` mode.
  #
  # ```
  # stmt = SqlParser.parse(<<-SQL)
  #   WITH top_sales AS (SELECT region, amount FROM sales)
  #   SELECT region, SUM(amount) AS total
  #   FROM top_sales
  #   GROUP BY region
  #   ORDER BY total DESC
  #   LIMIT 5
  # SQL
  # query = stmt.as(SqlParser::QueryStatement).query
  # query.ctes.map(&.name) # => ["top_sales"]
  # query.limit            # => 5_i64
  # ```
  class Query
    # Common Table Expressions from the leading `WITH [RECURSIVE]` clause.
    getter ctes : Array(Cte)
    # Core `SELECT` block (empty projection when `values` is set).
    getter select : Select
    # Parenthesized left-hand query when the query begins with `(SELECT ...)`.
    getter left_query : Query?
    # Chained set operation branches (`UNION`, `INTERSECT`, `EXCEPT`).
    getter set_ops : Array(SetOpBranch)
    # Query-level `ORDER BY` sort items.
    getter order_by : Array(OrderByItem)
    # Maximum row count from `LIMIT n` or `FETCH FIRST|NEXT n ROW|ROWS`.
    getter limit : Int64?
    # Row offset from `OFFSET n [ROW|ROWS]`.
    getter offset : Int64?
    # Optional streaming emission mode (`EMIT CHANGES` / `FINAL` / `ON WATERMARK`).
    getter emit_mode : EmitMode?
    # Whether `WITH RECURSIVE` was specified.
    getter? recursive : Bool
    # Standalone `VALUES (...), (...)` rows when the query body is a `VALUES` clause.
    getter values : Array(Array(SqlExpr))?
    # Whether `FETCH ... WITH TIES` was specified (as opposed to `ONLY`).
    getter? fetch_with_ties : Bool
    # Optional row-locking clause (`FOR UPDATE` or `FOR SHARE`).
    getter lock_mode : LockMode?

    # Creates a `Query` AST node.
    def initialize(
      @select : Select,
      @ctes : Array(Cte) = EMPTY_CTES,
      @order_by : Array(OrderByItem) = EMPTY_ORDER_BY,
      @limit : Int64? = nil,
      @offset : Int64? = nil,
      @emit_mode : EmitMode? = nil,
      @set_ops : Array(SetOpBranch) = EMPTY_SET_OPS,
      @left_query : Query? = nil,
      @recursive : Bool = false,
      @values : Array(Array(SqlExpr))? = nil,
      @fetch_with_ties : Bool = false,
      @lock_mode : LockMode? = nil,
    )
    end
  end

  # Base AST class for all top-level SQL statements returned by `SqlParser.parse`
  # and `SqlParser.parse_statements`.
  #
  # ```
  # case stmt = SqlParser.parse("DROP TABLE IF EXISTS old_logs CASCADE")
  # when SqlParser::DropTableStatement
  #   stmt.name.to_s # => "old_logs"
  #   stmt.cascade?  # => true
  # end
  # ```
  abstract class Statement
  end

  # Top-level query statement wrapping a `Query` (`SELECT`, `WITH ... SELECT`, or `VALUES`).
  class QueryStatement < Statement
    # Parsed query AST.
    getter query : Query

    # Creates a `QueryStatement` wrapping `query`.
    def initialize(@query : Query)
    end
  end

  # `EXPLAIN [ANALYZE] [VERBOSE] <statement>` statement.
  class ExplainStatement < Statement
    # Inner SQL statement being explained.
    getter statement : Statement
    # Whether `VERBOSE` was specified.
    getter? verbose : Bool
    # Whether `ANALYZE` was specified.
    getter? analyze : Bool

    # Creates an `ExplainStatement`.
    def initialize(@statement : Statement, @verbose : Bool = false, @analyze : Bool = false)
    end
  end

  # Column definition inside `CREATE TABLE` or `ALTER TABLE ADD COLUMN`.
  struct ColumnDef
    # Column name.
    getter name : String
    # Column SQL `DataType`.
    getter data_type : DataType
    # Whether the column permits `NULL` (`false` if `NOT NULL` or `PRIMARY KEY` was specified).
    getter? nullable : Bool
    # Whether the column name was quoted.
    getter? quoted : Bool
    # Optional `DEFAULT expr` expression.
    getter default_expr : SqlExpr?
    # Whether inline `PRIMARY KEY` was specified.
    getter? primary_key : Bool
    # Whether inline `UNIQUE` was specified.
    getter? unique : Bool

    # Creates a `ColumnDef`.
    def initialize(
      @name : String,
      @data_type : DataType,
      @nullable : Bool = true,
      @quoted : Bool = false,
      @default_expr : SqlExpr? = nil,
      @primary_key : Bool = false,
      @unique : Bool = false,
    )
    end
  end

  # Kind of table-level constraint in a `CREATE TABLE` statement.
  enum TableConstraintKind : UInt8
    # `PRIMARY KEY (cols...)`
    PrimaryKey
    # `UNIQUE (cols...)`
    Unique
    # `FOREIGN KEY (cols...) REFERENCES table [(cols...)]`
    ForeignKey
    # `CHECK (expr)`
    Check
  end

  # Table-level constraint (`[CONSTRAINT name] PRIMARY KEY | UNIQUE | FOREIGN KEY | CHECK`).
  struct TableConstraint
    # Constraint kind.
    getter kind : TableConstraintKind
    # Optional explicit constraint name from `CONSTRAINT name`.
    getter name : String?
    # Constrained column names (for `PrimaryKey`, `Unique`, and `ForeignKey`).
    getter columns : Array(String)
    # Boolean check expression (for `Check`).
    getter expr : SqlExpr?
    # Referenced target table (for `ForeignKey`).
    getter foreign_table : TableReference?
    # Referenced target columns (for `ForeignKey`).
    getter foreign_columns : Array(String)

    # Creates a `TableConstraint`.
    def initialize(
      @kind : TableConstraintKind,
      @name : String? = nil,
      @columns : Array(String) = EMPTY_STRINGS,
      @expr : SqlExpr? = nil,
      @foreign_table : TableReference? = nil,
      @foreign_columns : Array(String) = EMPTY_STRINGS,
    )
    end
  end

  # Streaming SQL `WATERMARK FOR column AS expr` specification inside `CREATE TABLE`.
  struct WatermarkDef
    # Event-time column name.
    getter column : String
    # Watermark generation expression (e.g. `ts - INTERVAL '5' SECOND`).
    getter expr : SqlExpr

    # Creates a `WatermarkDef`.
    def initialize(@column : String, @expr : SqlExpr)
    end
  end

  # `CREATE [TEMPORARY] [EXTERNAL] TABLE [IF NOT EXISTS] name ...` statement.
  #
  # Supports column definitions, table constraints, streaming `WATERMARK FOR`,
  # `AS query` (CTAS), and external table clauses (`STORED AS`, `LOCATION`, `OPTIONS`/`WITH`).
  class CreateTableStatement < Statement
    # Target table reference.
    getter name : TableReference
    # Column definitions (empty for pure `CREATE TABLE t AS SELECT ...`).
    getter columns : Array(ColumnDef)
    # Whether `IF NOT EXISTS` was specified.
    getter? if_not_exists : Bool
    # Whether `EXTERNAL` was specified.
    getter? external : Bool
    # Whether `TEMP` / `TEMPORARY` was specified.
    getter? temporary : Bool
    # Optional file format from `STORED AS format` (uppercased, e.g. `"PARQUET"`).
    getter stored_as : String?
    # Optional URI/path from `LOCATION '...'`.
    getter location : String?
    # Optional `AS query` for `CREATE TABLE ... AS SELECT`.
    getter as_query : Query?
    # Key-value pairs from `OPTIONS (...)` or `WITH (...)` (lowercased keys).
    getter options : Hash(String, String)
    # Whether the table identifier was quoted.
    getter? name_quoted : Bool
    # Table-level constraints (`PRIMARY KEY`, `UNIQUE`, `FOREIGN KEY`, `CHECK`).
    getter constraints : Array(TableConstraint)
    # Optional streaming `WATERMARK FOR col AS expr` definition.
    getter watermark : WatermarkDef?

    # Creates a `CreateTableStatement`.
    def initialize(
      @name : TableReference,
      @columns : Array(ColumnDef) = EMPTY_COLUMNS,
      @if_not_exists : Bool = false,
      @external : Bool = false,
      @stored_as : String? = nil,
      @location : String? = nil,
      @as_query : Query? = nil,
      @options : Hash(String, String) = EMPTY_OPTIONS,
      @name_quoted : Bool = false,
      @temporary : Bool = false,
      @constraints : Array(TableConstraint) = EMPTY_CONSTRAINTS,
      @watermark : WatermarkDef? = nil,
    )
    end
  end

  # `CREATE [OR REPLACE] [MATERIALIZED] VIEW name [(cols...)] AS query` statement.
  class CreateViewStatement < Statement
    # Target view reference.
    getter name : TableReference
    # Underlying view definition query.
    getter query : Query
    # Whether `OR REPLACE` was specified.
    getter? or_replace : Bool
    # Optional explicit view column names.
    getter columns : Array(String)
    # Whether the view identifier was quoted.
    getter? name_quoted : Bool
    # Whether `MATERIALIZED` was specified.
    getter? materialized : Bool

    # Creates a `CreateViewStatement`.
    def initialize(
      @name : TableReference,
      @query : Query,
      @or_replace : Bool = false,
      @columns : Array(String) = EMPTY_STRINGS,
      @name_quoted : Bool = false,
      @materialized : Bool = false,
    )
    end
  end

  # `DROP TABLE [IF EXISTS] name [CASCADE | RESTRICT]` statement.
  class DropTableStatement < Statement
    # Target table reference.
    getter name : TableReference
    # Whether `IF EXISTS` was specified.
    getter? if_exists : Bool
    # Whether the table identifier was quoted.
    getter? name_quoted : Bool
    # Whether `CASCADE` was specified (`false` for `RESTRICT` or default).
    getter? cascade : Bool

    # Creates a `DropTableStatement`.
    def initialize(
      @name : TableReference,
      @if_exists : Bool = false,
      @name_quoted : Bool = false,
      @cascade : Bool = false,
    )
    end
  end

  # `DROP [MATERIALIZED] VIEW [IF EXISTS] name [CASCADE | RESTRICT]` statement.
  class DropViewStatement < Statement
    # Target view reference.
    getter name : TableReference
    # Whether `IF EXISTS` was specified.
    getter? if_exists : Bool
    # Whether the view identifier was quoted.
    getter? name_quoted : Bool
    # Whether `MATERIALIZED` was specified.
    getter? materialized : Bool
    # Whether `CASCADE` was specified (`false` for `RESTRICT` or default).
    getter? cascade : Bool

    # Creates a `DropViewStatement`.
    def initialize(
      @name : TableReference,
      @if_exists : Bool = false,
      @name_quoted : Bool = false,
      @materialized : Bool = false,
      @cascade : Bool = false,
    )
    end
  end

  # `CREATE [UNIQUE] INDEX [IF NOT EXISTS] name ON table (cols...) [WHERE predicate]` statement.
  class CreateIndexStatement < Statement
    # Index name.
    getter name : String
    # Indexed table reference.
    getter table : TableReference
    # Indexed key expressions and sort directions.
    getter columns : Array(OrderByItem)
    # Whether `UNIQUE` was specified.
    getter? unique : Bool
    # Whether `IF NOT EXISTS` was specified.
    getter? if_not_exists : Bool
    # Optional partial index `WHERE` predicate.
    getter predicate : SqlExpr?

    # Creates a `CreateIndexStatement`.
    def initialize(
      @name : String,
      @table : TableReference,
      @columns : Array(OrderByItem),
      @unique : Bool = false,
      @if_not_exists : Bool = false,
      @predicate : SqlExpr? = nil,
    )
    end
  end

  # `DROP INDEX [IF EXISTS] name [CASCADE | RESTRICT]` statement.
  class DropIndexStatement < Statement
    # Target index reference (optionally schema-qualified).
    getter name : TableReference
    # Whether `IF EXISTS` was specified.
    getter? if_exists : Bool
    # Whether `CASCADE` was specified.
    getter? cascade : Bool

    # Creates a `DropIndexStatement`.
    def initialize(@name : TableReference, @if_exists : Bool = false, @cascade : Bool = false)
    end
  end

  # `CREATE SCHEMA [IF NOT EXISTS] name` statement.
  class CreateSchemaStatement < Statement
    # Schema name.
    getter name : String
    # Whether `IF NOT EXISTS` was specified.
    getter? if_not_exists : Bool

    # Creates a `CreateSchemaStatement`.
    def initialize(@name : String, @if_not_exists : Bool = false)
    end
  end

  # `DROP SCHEMA [IF EXISTS] name [CASCADE | RESTRICT]` statement.
  class DropSchemaStatement < Statement
    # Schema name.
    getter name : String
    # Whether `IF EXISTS` was specified.
    getter? if_exists : Bool
    # Whether `CASCADE` was specified.
    getter? cascade : Bool

    # Creates a `DropSchemaStatement`.
    def initialize(@name : String, @if_exists : Bool = false, @cascade : Bool = false)
    end
  end

  # Base stack-allocated value type for actions in an `AlterTableStatement`.
  #
  # Concrete subtypes are `AddColumnAction`, `DropColumnAction`,
  # `RenameTableAction`, and `RenameColumnAction`.
  abstract struct AlterTableAction
    # Initializes an `AlterTableAction` value.
    def initialize
    end
  end

  # `ADD [COLUMN] [IF NOT EXISTS] column_def` action inside `ALTER TABLE`.
  struct AddColumnAction < AlterTableAction
    # Column definition to add.
    getter column : ColumnDef
    # Whether `IF NOT EXISTS` was specified.
    getter? if_not_exists : Bool

    # Creates an `AddColumnAction`.
    def initialize(@column : ColumnDef, @if_not_exists : Bool = false)
    end
  end

  # `DROP [COLUMN] [IF EXISTS] name [CASCADE | RESTRICT]` action inside `ALTER TABLE`.
  struct DropColumnAction < AlterTableAction
    # Name of the column to drop.
    getter name : String
    # Whether `IF EXISTS` was specified.
    getter? if_exists : Bool
    # Whether `CASCADE` was specified.
    getter? cascade : Bool

    # Creates a `DropColumnAction`.
    def initialize(@name : String, @if_exists : Bool = false, @cascade : Bool = false)
    end
  end

  # `RENAME TO new_name` action inside `ALTER TABLE`.
  struct RenameTableAction < AlterTableAction
    # New table reference.
    getter new_name : TableReference

    # Creates a `RenameTableAction`.
    def initialize(@new_name : TableReference)
    end
  end

  # `RENAME [COLUMN] old_name TO new_name` action inside `ALTER TABLE`.
  struct RenameColumnAction < AlterTableAction
    # Existing column name.
    getter old_name : String
    # Replacement column name.
    getter new_name : String

    # Creates a `RenameColumnAction`.
    def initialize(@old_name : String, @new_name : String)
    end
  end

  # `ALTER TABLE [IF EXISTS] table action [, action ...]` statement.
  class AlterTableStatement < Statement
    # Target table reference.
    getter table : TableReference
    # Whether `IF EXISTS` was specified.
    getter? if_exists : Bool
    # Ordered list of alteration actions.
    getter actions : Array(AlterTableAction)

    # Creates an `AlterTableStatement`.
    def initialize(@table : TableReference, @actions : Array(AlterTableAction), @if_exists : Bool = false)
    end
  end

  # Column assignment (`column = value`) used in `UpdateStatement` and `OnConflictClause`.
  struct Assignment
    # Target column name.
    getter column : String
    # Assigned value expression.
    getter value : SqlExpr

    # Creates an `Assignment`.
    def initialize(@column : String, @value : SqlExpr)
    end
  end

  # Action taken by an `OnConflictClause` when a uniqueness conflict occurs.
  enum OnConflictAction : UInt8
    # `DO NOTHING`
    DoNothing
    # `DO UPDATE SET ... [WHERE ...]`
    DoUpdate
  end

  # PostgreSQL-style `ON CONFLICT [(target_columns)] DO NOTHING | DO UPDATE SET ... [WHERE ...]`
  # clause attached to an `InsertStatement`.
  struct OnConflictClause
    # Conflict target column names (empty if omitted).
    getter target_columns : Array(String)
    # Conflict resolution action (`DoNothing` or `DoUpdate`).
    getter action : OnConflictAction
    # `SET` assignments when `action` is `DoUpdate`.
    getter assignments : Array(Assignment)
    # Optional `WHERE` predicate filtering rows updated on conflict.
    getter selection : SqlExpr?

    # Creates an `OnConflictClause`.
    def initialize(
      @action : OnConflictAction,
      @target_columns : Array(String) = EMPTY_STRINGS,
      @assignments : Array(Assignment) = [] of Assignment,
      @selection : SqlExpr? = nil,
    )
    end
  end

  # `INSERT INTO table [(cols...)] VALUES ... | query | DEFAULT VALUES [ON CONFLICT ...] [RETURNING ...]`
  # statement.
  class InsertStatement < Statement
    # Target table reference.
    getter table : TableReference
    # Optional explicit target column list.
    getter columns : Array(String)
    # Inline `VALUES (...), (...)` rows when inserting literal tuples.
    getter values : Array(Array(SqlExpr))?
    # Source query when inserting from `SELECT` / `WITH`.
    getter query : Query?
    # Whether `DEFAULT VALUES` was specified.
    getter? default_values : Bool
    # Optional `ON CONFLICT` upsert clause.
    getter on_conflict : OnConflictClause?
    # Optional `RETURNING` projection items (when supported by the dialect).
    getter returning : Array(SelectItem)

    # Creates an `InsertStatement`.
    def initialize(
      @table : TableReference,
      @columns : Array(String) = EMPTY_STRINGS,
      @values : Array(Array(SqlExpr))? = nil,
      @query : Query? = nil,
      @default_values : Bool = false,
      @on_conflict : OnConflictClause? = nil,
      @returning : Array(SelectItem) = EMPTY_SELECT_ITEM,
    )
    end
  end

  # `UPDATE table [[AS] alias] SET col = expr, ... [FROM factor] [WHERE predicate] [RETURNING ...]`
  # statement.
  class UpdateStatement < Statement
    # Target table reference.
    getter table : TableReference
    # Optional alias for the target table.
    getter alias_name : String?
    # Non-empty list of column assignments from `SET`.
    getter assignments : Array(Assignment)
    # Optional `FROM` table factor for joined updates.
    getter from : TableFactor?
    # Optional `WHERE` filter predicate.
    getter selection : SqlExpr?
    # Optional `RETURNING` projection items (when supported by the dialect).
    getter returning : Array(SelectItem)

    # Creates an `UpdateStatement`.
    def initialize(
      @table : TableReference,
      @assignments : Array(Assignment),
      @alias_name : String? = nil,
      @from : TableFactor? = nil,
      @selection : SqlExpr? = nil,
      @returning : Array(SelectItem) = EMPTY_SELECT_ITEM,
    )
    end
  end

  # `DELETE FROM table [[AS] alias] [USING factor] [WHERE predicate] [RETURNING ...]` statement.
  class DeleteStatement < Statement
    # Target table reference.
    getter table : TableReference
    # Optional alias for the target table.
    getter alias_name : String?
    # Optional `USING` table factor for joined deletes.
    getter using : TableFactor?
    # Optional `WHERE` filter predicate.
    getter selection : SqlExpr?
    # Optional `RETURNING` projection items (when supported by the dialect).
    getter returning : Array(SelectItem)

    # Creates a `DeleteStatement`.
    def initialize(
      @table : TableReference,
      @alias_name : String? = nil,
      @selection : SqlExpr? = nil,
      @using : TableFactor? = nil,
      @returning : Array(SelectItem) = EMPTY_SELECT_ITEM,
    )
    end
  end

  # `TRUNCATE [TABLE] t1 [, t2 ...] [RESTART | CONTINUE IDENTITY] [CASCADE | RESTRICT]` statement.
  class TruncateStatement < Statement
    # One or more target table references.
    getter tables : Array(TableReference)
    # Whether `CASCADE` was specified (`false` for `RESTRICT` or default).
    getter? cascade : Bool
    # Whether `RESTART IDENTITY` was specified (`false` for `CONTINUE IDENTITY` or default).
    getter? restart_identity : Bool

    # Creates a `TruncateStatement`.
    def initialize(
      @tables : Array(TableReference),
      @cascade : Bool = false,
      @restart_identity : Bool = false,
    )
    end
  end

  # Transaction control operation kind for `TransactionStatement`.
  enum TransactionKind : UInt8
    # `BEGIN [TRANSACTION|WORK]` or `START TRANSACTION`.
    Begin
    # `COMMIT [TRANSACTION|WORK]`.
    Commit
    # `ROLLBACK [TRANSACTION|WORK] [TO [SAVEPOINT] name]`.
    Rollback
    # `SAVEPOINT name`.
    Savepoint
    # `RELEASE [SAVEPOINT] name`.
    ReleaseSavepoint
  end

  # Transaction control statement (`BEGIN`, `START TRANSACTION`, `COMMIT`,
  # `ROLLBACK`, `SAVEPOINT`, `RELEASE SAVEPOINT`).
  class TransactionStatement < Statement
    # Transaction operation kind.
    getter kind : TransactionKind
    # Savepoint name for `Savepoint`, `ReleaseSavepoint`, and `ROLLBACK TO [SAVEPOINT] name`.
    getter name : String?

    # Creates a `TransactionStatement`.
    def initialize(@kind : TransactionKind, @name : String? = nil)
    end
  end

  # `COPY table | (query) TO 'location' [STORED AS fmt] [OPTIONS | WITH (...)]` statement.
  class CopyStatement < Statement
    # Source query when copying `(SELECT ...)`.
    getter source_query : Query?
    # Source table reference when copying a table directly.
    getter source_table : TableReference?
    # Destination path or URI string.
    getter location : String
    # Export options (lowercased keys; `STORED AS fmt` populates `"format"`).
    getter options : Hash(String, String)

    # Creates a `CopyStatement`.
    def initialize(
      @location : String,
      @source_query : Query? = nil,
      @source_table : TableReference? = nil,
      @options : Hash(String, String) = EMPTY_OPTIONS,
    )
    end
  end

  # Target category for a `ShowStatement`.
  enum ShowKind : UInt8
    # `SHOW TABLES`
    Tables
    # `SHOW COLUMNS FROM table`
    Columns
    # `SHOW FUNCTIONS`
    Functions
    # `SHOW ALL`
    All
    # `SHOW setting.name`
    Setting
  end

  # `SHOW TABLES | COLUMNS FROM table | FUNCTIONS | ALL | setting_name` statement.
  class ShowStatement < Statement
    # Category of `SHOW` command.
    getter kind : ShowKind
    # Target table for `SHOW COLUMNS FROM table`.
    getter target : TableReference?
    # Dot-joined setting name for `SHOW setting_name`.
    getter setting_name : String?

    # Creates a `ShowStatement`.
    def initialize(
      @kind : ShowKind,
      @target : TableReference? = nil,
      @setting_name : String? = nil,
    )
    end
  end

  # `DESCRIBE table` / `DESC table` statement.
  class DescribeStatement < Statement
    # Target table or view reference.
    getter target : TableReference

    # Creates a `DescribeStatement`.
    def initialize(@target : TableReference)
    end
  end

  # `SET setting_name = value` / `SET setting_name TO value` statement.
  class SetStatement < Statement
    # Dot-joined configuration setting name.
    getter name : String
    # Raw string representation of the assigned setting value.
    getter value : String

    # Creates a `SetStatement`.
    def initialize(@name : String, @value : String)
    end
  end
end
