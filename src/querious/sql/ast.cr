require "querious-columnar"

module Querious
  module SQL
    # ------------------------------------------------------------------
    # SQL Expressions
    # ------------------------------------------------------------------
    abstract class SqlExpr
    end

    class SqlIdent < SqlExpr
      getter parts : Array(String)
      getter quoted : Array(Bool)?

      def initialize(@parts : Array(String), @quoted : Array(Bool)? = nil)
      end

      def quoted_at?(idx : Int32) : Bool
        q = @quoted
        return false unless q && idx >= 0 && idx < q.size
        q[idx]
      end
    end

    class SqlLiteral < SqlExpr
      getter value : ScalarValue

      def initialize(@value : ScalarValue)
      end
    end

    class SqlInterval < SqlExpr
      getter months : Int32
      getter days : Int32
      getter nanoseconds : Int64

      def initialize(@nanoseconds : Int64)
        @months = 0_i32
        @days = 0_i32
      end

      def initialize(@months : Int32, @days : Int32, @nanoseconds : Int64)
      end

      def to_interval : Columnar::IntervalMonthDayNano
        Columnar::IntervalMonthDayNano.new(@months, @days, @nanoseconds)
      end

      def total_nanoseconds : Int64
        (@months.to_i64 * 30_i64 + @days.to_i64) * 86_400_000_000_000_i64 + @nanoseconds
      end
    end

    enum SqlExtendedOp : UInt8
      Mod
      Concat
      BitAnd
      BitOr
      BitXor
      ShiftLeft
      ShiftRight
      IsDistinctFrom
      IsNotDistinctFrom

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
        else                             to_s
        end
      end
    end

    class SqlExtendedBinary < SqlExpr
      getter left : SqlExpr
      getter op : SqlExtendedOp
      getter right : SqlExpr

      def initialize(@left : SqlExpr, @op : SqlExtendedOp, @right : SqlExpr)
      end
    end

    class SqlIsBool < SqlExpr
      getter expr : SqlExpr
      getter? expected : Bool
      getter? negated : Bool

      def initialize(@expr : SqlExpr, @expected : Bool, @negated : Bool = false)
      end
    end

    class SqlArrayLiteral < SqlExpr
      getter elements : Array(SqlExpr)

      def initialize(@elements : Array(SqlExpr))
      end
    end

    class SqlSubscript < SqlExpr
      getter expr : SqlExpr
      getter index : SqlExpr

      def initialize(@expr : SqlExpr, @index : SqlExpr)
      end
    end

    enum SqlGroupingSetsKind : UInt8
      GroupingSets
      Rollup
      Cube
    end

    class SqlGroupingSets < SqlExpr
      getter kind : SqlGroupingSetsKind
      getter sets : Array(Array(SqlExpr))

      def initialize(@kind : SqlGroupingSetsKind, @sets : Array(Array(SqlExpr)))
      end
    end

    enum SqlUnaryOp : UInt8
      Not
      Neg
    end

    class SqlUnary < SqlExpr
      getter op : SqlUnaryOp
      getter expr : SqlExpr

      def initialize(@op : SqlUnaryOp, @expr : SqlExpr)
      end
    end

    class SqlBinary < SqlExpr
      getter left : SqlExpr
      getter op : BinaryOp
      getter right : SqlExpr

      def initialize(@left : SqlExpr, @op : BinaryOp, @right : SqlExpr)
      end
    end

    class SqlIsNull < SqlExpr
      getter expr : SqlExpr
      getter? negated : Bool

      def initialize(@expr : SqlExpr, @negated : Bool = false)
      end
    end

    class SqlBetween < SqlExpr
      getter expr : SqlExpr
      getter low : SqlExpr
      getter high : SqlExpr
      getter? negated : Bool

      def initialize(@expr : SqlExpr, @low : SqlExpr, @high : SqlExpr, @negated : Bool = false)
      end
    end

    class SqlLike < SqlExpr
      getter expr : SqlExpr
      getter pattern : SqlExpr
      getter? case_insensitive : Bool
      getter? negated : Bool
      getter escape : Char?

      def initialize(
        @expr : SqlExpr,
        @pattern : SqlExpr,
        @case_insensitive : Bool = false,
        @negated : Bool = false,
        @escape : Char? = '\\',
      )
      end
    end

    class SqlInList < SqlExpr
      getter expr : SqlExpr
      getter list : Array(SqlExpr)
      getter? negated : Bool

      def initialize(@expr : SqlExpr, @list : Array(SqlExpr), @negated : Bool = false)
      end
    end

    class SqlInSubquery < SqlExpr
      getter expr : SqlExpr
      getter subquery : Query
      getter? negated : Bool

      def initialize(@expr : SqlExpr, @subquery : Query, @negated : Bool = false)
      end
    end

    class SqlExists < SqlExpr
      getter subquery : Query
      getter? negated : Bool

      def initialize(@subquery : Query, @negated : Bool = false)
      end
    end

    class SqlSubquery < SqlExpr
      getter query : Query

      def initialize(@query : Query)
      end
    end

    class SqlCast < SqlExpr
      getter expr : SqlExpr
      getter data_type : Columnar::DataType

      def initialize(@expr : SqlExpr, @data_type : Columnar::DataType)
      end
    end

    class SqlCase < SqlExpr
      getter branches : Array({SqlExpr, SqlExpr})
      getter else_expr : SqlExpr?

      def initialize(@branches : Array({SqlExpr, SqlExpr}), @else_expr : SqlExpr? = nil)
      end
    end

    enum WindowFrameUnits : UInt8
      Rows
      Range
    end

    enum WindowFrameBoundKind : UInt8
      UnboundedPreceding
      Preceding
      CurrentRow
      Following
      UnboundedFollowing
    end

    struct WindowFrameBound
      getter kind : WindowFrameBoundKind
      getter offset : Int64?

      def initialize(@kind : WindowFrameBoundKind, @offset : Int64? = nil)
      end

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

    struct SqlWindowFrame
      getter units : WindowFrameUnits
      getter start_bound : WindowFrameBound
      getter end_bound : WindowFrameBound

      def initialize(
        @units : WindowFrameUnits,
        @start_bound : WindowFrameBound,
        @end_bound : WindowFrameBound,
      )
      end

      def to_s(io : IO) : Nil
        io << (@units.rows? ? "ROWS" : "RANGE") << " BETWEEN " << @start_bound << " AND " << @end_bound
      end
    end

    struct SqlWindowSpec
      getter partition_by : Array(SqlExpr)
      getter order_by : Array(OrderByItem)
      getter frame : SqlWindowFrame?
      getter window_name : String?

      def initialize(
        @partition_by : Array(SqlExpr) = [] of SqlExpr,
        @order_by : Array(OrderByItem) = [] of OrderByItem,
        @frame : SqlWindowFrame? = nil,
        @window_name : String? = nil,
      )
      end
    end

    class SqlFunction < SqlExpr
      getter name : String
      getter args : Array(SqlExpr)
      getter? wildcard : Bool
      getter over : SqlWindowSpec?
      getter? distinct : Bool
      getter filter : SqlExpr?
      getter order_by : Array(OrderByItem)

      def initialize(
        @name : String,
        @args : Array(SqlExpr) = [] of SqlExpr,
        @wildcard : Bool = false,
        @over : SqlWindowSpec? = nil,
        @distinct : Bool = false,
        @filter : SqlExpr? = nil,
        @order_by : Array(OrderByItem) = [] of OrderByItem,
      )
      end
    end

    # ------------------------------------------------------------------
    # SELECT / FROM / JOIN / ORDER BY / CTE / EXPLAIN Statements
    # ------------------------------------------------------------------
    abstract class SelectItem
    end

    class WildcardItem < SelectItem
      getter qualifier : String?

      def initialize(@qualifier : String? = nil)
      end
    end

    class ExprItem < SelectItem
      getter expr : SqlExpr
      getter alias_name : String?

      def initialize(@expr : SqlExpr, @alias_name : String? = nil)
      end
    end

    abstract class TableFactor
    end

    class NamedTable < TableFactor
      getter reference : TableReference
      getter alias_name : String?
      getter column_aliases : Array(String)

      def initialize(
        @reference : TableReference,
        @alias_name : String? = nil,
        @column_aliases : Array(String) = [] of String,
      )
      end
    end

    enum WindowTvfKind : UInt8
      Tumble
      Hop
    end

    class WindowTvf < TableFactor
      getter kind : WindowTvfKind
      getter table : TableFactor
      getter time_col : String
      getter size_ns : Int64
      getter slide_ns : Int64?
      getter alias_name : String?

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

    class SubqueryTable < TableFactor
      getter query : Query
      getter alias_name : String
      getter column_aliases : Array(String)

      def initialize(
        @query : Query,
        @alias_name : String,
        @column_aliases : Array(String) = [] of String,
      )
      end
    end

    class ValuesTable < TableFactor
      getter rows : Array(Array(SqlExpr))
      getter alias_name : String?
      getter column_aliases : Array(String)

      def initialize(
        @rows : Array(Array(SqlExpr)),
        @alias_name : String? = nil,
        @column_aliases : Array(String) = [] of String,
      )
      end
    end

    class TableFunctionFactor < TableFactor
      getter name : String
      getter args : Array(SqlExpr)
      getter alias_name : String?
      getter column_aliases : Array(String)

      def initialize(
        @name : String,
        @args : Array(SqlExpr),
        @alias_name : String? = nil,
        @column_aliases : Array(String) = [] of String,
      )
      end
    end

    class UnnestTable < TableFactor
      getter expr : SqlExpr
      getter alias_name : String?

      def initialize(@expr : SqlExpr, @alias_name : String? = nil)
      end
    end

    struct JoinClause
      getter join_type : JoinType
      getter relation : TableFactor
      getter condition : SqlExpr?
      getter? cross : Bool
      getter using_columns : Array(String)
      getter? natural : Bool

      def initialize(
        @join_type : JoinType,
        @relation : TableFactor,
        @condition : SqlExpr? = nil,
        @cross : Bool = false,
        @using_columns : Array(String) = [] of String,
        @natural : Bool = false,
      )
      end
    end

    struct OrderByItem
      getter expr : SqlExpr
      getter? asc : Bool
      getter? nulls_first : Bool

      def initialize(@expr : SqlExpr, @asc : Bool = true, @nulls_first : Bool = false)
      end
    end

    struct Cte
      getter name : String
      getter query : Query
      getter columns : Array(String)

      def initialize(@name : String, @query : Query, @columns : Array(String) = [] of String)
      end
    end

    enum SetOpKind : UInt8
      Union
      Intersect
      Except
    end

    struct SetOpBranch
      getter kind : SetOpKind
      getter? all : Bool
      getter right : Query

      def initialize(@kind : SetOpKind, @all : Bool, @right : Query)
      end
    end

    class Select
      getter projection : Array(SelectItem)
      getter from : TableFactor?
      getter joins : Array(JoinClause)
      getter selection : SqlExpr?
      getter group_by : Array(SqlExpr)
      getter having : SqlExpr?
      getter? distinct : Bool

      def initialize(
        @projection : Array(SelectItem),
        @from : TableFactor? = nil,
        @joins : Array(JoinClause) = [] of JoinClause,
        @selection : SqlExpr? = nil,
        @group_by : Array(SqlExpr) = [] of SqlExpr,
        @having : SqlExpr? = nil,
        @distinct : Bool = false,
      )
      end
    end

    class Query
      getter ctes : Array(Cte)
      getter select : Select
      getter left_query : Query?
      getter set_ops : Array(SetOpBranch)
      getter order_by : Array(OrderByItem)
      getter limit : Int64?
      getter offset : Int64?
      getter emit_mode : EmitMode?
      getter? recursive : Bool
      getter values : Array(Array(SqlExpr))?

      def initialize(
        @select : Select,
        @ctes : Array(Cte) = [] of Cte,
        @order_by : Array(OrderByItem) = [] of OrderByItem,
        @limit : Int64? = nil,
        @offset : Int64? = nil,
        @emit_mode : EmitMode? = nil,
        @set_ops : Array(SetOpBranch) = [] of SetOpBranch,
        @left_query : Query? = nil,
        @recursive : Bool = false,
        @values : Array(Array(SqlExpr))? = nil,
      )
      end
    end

    abstract class Statement
    end

    class QueryStatement < Statement
      getter query : Query

      def initialize(@query : Query)
      end
    end

    class ExplainStatement < Statement
      getter statement : Statement
      getter? verbose : Bool
      getter? analyze : Bool

      def initialize(@statement : Statement, @verbose : Bool = false, @analyze : Bool = false)
      end
    end

    struct ColumnDef
      getter name : String
      getter data_type : Columnar::DataType
      getter? nullable : Bool
      getter? quoted : Bool

      def initialize(
        @name : String,
        @data_type : Columnar::DataType,
        @nullable : Bool = true,
        @quoted : Bool = false,
      )
      end
    end

    class CreateTableStatement < Statement
      getter name : TableReference
      getter columns : Array(ColumnDef)
      getter? if_not_exists : Bool
      getter? external : Bool
      getter stored_as : String?
      getter location : String?
      getter as_query : Query?
      getter options : Hash(String, String)
      getter? name_quoted : Bool

      def initialize(
        @name : TableReference,
        @columns : Array(ColumnDef) = [] of ColumnDef,
        @if_not_exists : Bool = false,
        @external : Bool = false,
        @stored_as : String? = nil,
        @location : String? = nil,
        @as_query : Query? = nil,
        @options : Hash(String, String) = {} of String => String,
        @name_quoted : Bool = false,
      )
      end
    end

    class CreateViewStatement < Statement
      getter name : TableReference
      getter query : Query
      getter? or_replace : Bool
      getter columns : Array(String)
      getter? name_quoted : Bool

      def initialize(
        @name : TableReference,
        @query : Query,
        @or_replace : Bool = false,
        @columns : Array(String) = [] of String,
        @name_quoted : Bool = false,
      )
      end
    end

    class DropTableStatement < Statement
      getter name : TableReference
      getter? if_exists : Bool
      getter? name_quoted : Bool

      def initialize(@name : TableReference, @if_exists : Bool = false, @name_quoted : Bool = false)
      end
    end

    class DropViewStatement < Statement
      getter name : TableReference
      getter? if_exists : Bool
      getter? name_quoted : Bool

      def initialize(@name : TableReference, @if_exists : Bool = false, @name_quoted : Bool = false)
      end
    end

    class InsertStatement < Statement
      getter table : TableReference
      getter columns : Array(String)
      getter values : Array(Array(SqlExpr))?
      getter query : Query?

      def initialize(
        @table : TableReference,
        @columns : Array(String) = [] of String,
        @values : Array(Array(SqlExpr))? = nil,
        @query : Query? = nil,
      )
      end
    end

    class DeleteStatement < Statement
      getter table : TableReference
      getter alias_name : String?
      getter selection : SqlExpr?

      def initialize(
        @table : TableReference,
        @alias_name : String? = nil,
        @selection : SqlExpr? = nil,
      )
      end
    end

    class CopyStatement < Statement
      getter source_query : Query?
      getter source_table : TableReference?
      getter location : String
      getter options : Hash(String, String)

      def initialize(
        @location : String,
        @source_query : Query? = nil,
        @source_table : TableReference? = nil,
        @options : Hash(String, String) = {} of String => String,
      )
      end
    end

    enum ShowKind : UInt8
      Tables
      Columns
      Functions
      All
      Setting
    end

    class ShowStatement < Statement
      getter kind : ShowKind
      getter target : TableReference?
      getter setting_name : String?

      def initialize(
        @kind : ShowKind,
        @target : TableReference? = nil,
        @setting_name : String? = nil,
      )
      end
    end

    class DescribeStatement < Statement
      getter target : TableReference

      def initialize(@target : TableReference)
      end
    end

    class SetStatement < Statement
      getter name : String
      getter value : String

      def initialize(@name : String, @value : String)
      end
    end
  end
end
