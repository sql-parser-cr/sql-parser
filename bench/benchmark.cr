require "json"
require "../src/querious-sqlparser"

module BenchHarness
  record Result,
    name : String,
    iterations : Int32,
    min_ms : Float64,
    median_ms : Float64,
    p95_ms : Float64,
    ops_per_sec : Float64,
    items_per_sec : Float64,
    unit : String

  def self.run(
    name : String,
    items_per_iter : Int64,
    unit : String,
    warmup : Int32 = 2,
    iterations : Int32 = 15,
    reps : Int32 = 1,
    &block : -> Int64
  ) : Result
    sink = 0_i64
    warmup.times do
      reps.times { sink &+= yield }
    end

    samples = Array(Float64).new(iterations)
    iterations.times do
      t0 = Time.instant
      reps.times { sink &+= yield }
      elapsed_ms = (Time.instant - t0).total_milliseconds / reps.to_f64
      samples << elapsed_ms
    end

    raise "unreachable" if sink == Int64::MIN

    sorted = samples.sort
    n = sorted.size
    min_ms = sorted.first
    median_ms = n.odd? ? sorted[n // 2] : (sorted[n // 2 - 1] + sorted[n // 2]) / 2.0
    p95_idx = Math.min(n - 1, ((0.95 * n).ceil.to_i - 1).clamp(0, n - 1))
    p95_ms = sorted[p95_idx]
    ops_per_sec = median_ms > 0.0 ? 1000.0 / median_ms : 0.0
    items_per_sec = items_per_iter.to_f64 * ops_per_sec

    Result.new(name, iterations, min_ms, median_ms, p95_ms, ops_per_sec, items_per_sec, unit)
  end

  private def self.round_ms(v : Float64) : Float64
    v < 0.1 ? v.round(6) : v.round(4)
  end

  def self.emit(shard : String, results : Array(Result), json_mode : Bool) : Nil
    if json_mode
      JSON.build(STDOUT) do |json|
        json.object do
          json.field "shard", shard
          json.field "benchmarks" do
            json.array do
              results.each do |r|
                json.object do
                  json.field "name", r.name
                  json.field "iterations", r.iterations
                  json.field "min_ms", round_ms(r.min_ms)
                  json.field "median_ms", round_ms(r.median_ms)
                  json.field "p95_ms", round_ms(r.p95_ms)
                  json.field "ops_per_sec", r.ops_per_sec.round(2)
                  json.field "items_per_sec", r.items_per_sec.round(2)
                  json.field "unit", r.unit
                end
              end
            end
          end
        end
      end
      STDOUT.puts
    else
      puts "=== #{shard} ==="
      printf "%-30s %5s %10s %10s %10s %12s %16s\n",
        "Benchmark", "Iters", "Min (ms)", "Med (ms)", "P95 (ms)", "Ops/s", "Throughput"
      puts "-" * 99
      results.each do |r|
        printf "%-30s %5d %10.4f %10.4f %10.4f %12.1f %12.1f %s\n",
          r.name, r.iterations, r.min_ms, r.median_ms, r.p95_ms, r.ops_per_sec, r.items_per_sec, r.unit
      end
    end
  end
end

json_mode = ARGV.includes?("--json")
results = [] of BenchHarness::Result
dialect = Querious::SQL::PostgresDialect.new

# 1. Realistic complex observability SQL (CTE + JOIN + GROUP BY + PERCENTILE + CASE + WINDOW + ORDER BY + LIMIT)
observability_sql = <<-SQL
  WITH filtered_spans AS (
    SELECT
      s.trace_id,
      s.service_name,
      s.operation_name,
      s.status_code,
      s.duration_ms,
      s.ts,
      d.region,
      d.tier
    FROM telemetry.spans s
    INNER JOIN catalog.deployments d
      ON s.service_name = d.service_name AND s.env = d.env
    WHERE s.ts >= 1700000000000000000
      AND s.duration_ms > 10.0
      AND s.service_name IS NOT NULL
      AND d.region IN ('us-east-1', 'us-west-2', 'eu-central-1')
  ),
  service_stats AS (
    SELECT
      region,
      service_name,
      COUNT(*) AS span_count,
      AVG(duration_ms) AS avg_latency,
      PERCENTILE(duration_ms, 0.95) AS p95_latency,
      SUM(CASE WHEN status_code >= 500 THEN 1 ELSE 0 END) AS error_count,
      CASE
        WHEN AVG(duration_ms) > 250.0 THEN 'critical'
        WHEN AVG(duration_ms) > 100.0 THEN 'degraded'
        ELSE 'healthy'
      END AS health_status
    FROM filtered_spans
    GROUP BY region, service_name
    HAVING COUNT(*) >= 100
  )
  SELECT
    region,
    service_name,
    span_count,
    avg_latency,
    p95_latency,
    error_count,
    health_status,
    ROW_NUMBER() OVER (PARTITION BY region ORDER BY p95_latency DESC) AS latency_rank,
    SUM(span_count) OVER (PARTITION BY region ORDER BY span_count DESC ROWS BETWEEN 3 PRECEDING AND CURRENT ROW) AS rolling_spans
  FROM service_stats
  ORDER BY p95_latency DESC, span_count DESC
  LIMIT 50 OFFSET 0
SQL

# 2. Wide 20-column SELECT with 10 compound WHERE predicates + IN list + LIKE
wide_select_sql = <<-SQL
  SELECT
    c01_trace_id,
    c02_span_id,
    c03_parent_id,
    c04_service_name,
    c05_operation_name,
    c06_http_method,
    c07_http_route,
    c08_http_status,
    c09_duration_ms,
    c10_cpu_time_us,
    c11_mem_alloc_bytes,
    c12_host_name,
    c13_pod_name,
    c14_namespace,
    c15_cluster_name,
    c16_cloud_region,
    c17_availability_zone,
    c18_customer_tier,
    c19_retry_count,
    c20_error_message
  FROM observability.http_requests
  WHERE c09_duration_ms >= 25.5
    AND c09_duration_ms <= 10000.0
    AND c08_http_status IN (200, 201, 400, 404, 429, 500, 502, 503)
    AND c04_service_name LIKE 'api-%'
    AND c07_http_route NOT LIKE '/internal/%'
    AND c16_cloud_region IN ('us-east-1', 'us-west-2', 'eu-west-1', 'ap-northeast-1')
    AND c18_customer_tier = 'enterprise'
    AND c19_retry_count < 5
    AND (c06_http_method = 'POST' OR c06_http_method = 'PUT')
    AND c20_error_message IS NOT NULL
  ORDER BY c09_duration_ms DESC
  LIMIT 200
SQL

# Batch reps per iteration to measure cleanly above OS timer granularity (~5-15ms per sample)
results << BenchHarness.run("parse_observability_sql", 1_i64, "queries/s", warmup: 2, iterations: 15, reps: 250) do
  stmt = Querious::SQL::Parser.parse(observability_sql, dialect)
  stmt.as(Querious::SQL::QueryStatement).query.ctes.size.to_i64
end

results << BenchHarness.run("parse_wide_select_where", 1_i64, "queries/s", warmup: 2, iterations: 15, reps: 250) do
  stmt = Querious::SQL::Parser.parse(wide_select_sql, dialect)
  stmt.as(Querious::SQL::QueryStatement).query.select.projection.size.to_i64
end

BenchHarness.emit("querious-sqlparser", results, json_mode)
