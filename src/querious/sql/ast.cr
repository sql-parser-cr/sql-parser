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

      def initialize(@parts : Array(String))
      end
    end

    class SqlLiteral < SqlExpr
      getter value : ScalarValue

      def initialize(@value : ScalarValue)
      end
    end

    class SqlInterval < SqlExpr
      getter nanoseconds : Int64

      def initialize(@nanoseconds : Int64)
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

      def initialize(
        @partition_by : Array(SqlExpr) = [] of SqlExpr,
        @order_by : Array(OrderByItem) = [] of OrderByItem,
        @frame : SqlWindowFrame? = nil,
      )
      end
    end

    class SqlFunction < SqlExpr
      getter name : String
      getter args : Array(SqlExpr)
      getter? wildcard : Bool
      getter over : SqlWindowSpec?
      getter? distinct : Bool

      def initialize(
        @name : String,
        @args : Array(SqlExpr) = [] of SqlExpr,
        @wildcard : Bool = false,
        @over : SqlWindowSpec? = nil,
        @distinct : Bool = false,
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

      def initialize(@reference : TableReference, @alias_name : String? = nil)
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

      def initialize(@query : Query, @alias_name : String)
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

      def initialize(
        @join_type : JoinType,
        @relation : TableFactor,
        @condition : SqlExpr? = nil,
        @cross : Bool = false,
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

      def initialize(@name : String, @query : Query)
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

      def initialize(
        @select : Select,
        @ctes : Array(Cte) = [] of Cte,
        @order_by : Array(OrderByItem) = [] of OrderByItem,
        @limit : Int64? = nil,
        @offset : Int64? = nil,
        @emit_mode : EmitMode? = nil,
        @set_ops : Array(SetOpBranch) = [] of SetOpBranch,
        @left_query : Query? = nil,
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
  end
end
