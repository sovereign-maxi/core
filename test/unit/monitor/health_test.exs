defmodule Core.Monitor.HealthTest do
  use ExUnit.Case, async: true

  alias Core.Monitor.Health

  defmodule HealthyCheck do
    @behaviour Core.Monitor.Health

    @impl true
    def name, do: :healthy_service

    @impl true
    def check, do: {:healthy, %{latency_ms: 5}}
  end

  defmodule DegradedCheck do
    @behaviour Core.Monitor.Health

    @impl true
    def name, do: :degraded_service

    @impl true
    def check, do: {:degraded, %{latency_ms: 500}}
  end

  defmodule UnhealthyCheck do
    @behaviour Core.Monitor.Health

    @impl true
    def name, do: :unhealthy_service

    @impl true
    def check, do: {:unhealthy, %{error: :connection_refused}}
  end

  defmodule CrashingCheck do
    @behaviour Core.Monitor.Health

    @impl true
    def name, do: :crashing_service

    @impl true
    def check, do: raise("boom")
  end

  describe "aggregate/1" do
    test "all healthy returns :healthy" do
      results = [
        {:service_a, {:healthy, %{}}},
        {:service_b, {:healthy, %{}}}
      ]

      result = Health.aggregate(results)
      assert result.status == :healthy
      assert result.healthy == 2
      assert result.degraded == 0
      assert result.unhealthy == 0
    end

    test "one degraded returns :degraded" do
      results = [
        {:service_a, {:healthy, %{}}},
        {:service_b, {:degraded, %{}}}
      ]

      result = Health.aggregate(results)
      assert result.status == :degraded
      assert result.healthy == 1
      assert result.degraded == 1
    end

    test "one unhealthy returns :unhealthy" do
      results = [
        {:service_a, {:healthy, %{}}},
        {:service_b, {:unhealthy, %{}}}
      ]

      result = Health.aggregate(results)
      assert result.status == :unhealthy
      assert result.unhealthy == 1
    end

    test "includes checks map" do
      results = [
        {:db, {:healthy, %{latency: 5}}},
        {:cache, {:degraded, %{latency: 200}}}
      ]

      result = Health.aggregate(results)
      assert Map.has_key?(result.checks, :db)
      assert Map.has_key?(result.checks, :cache)
      assert result.checks.db.status == :healthy
    end

    test "includes checked_at timestamp" do
      result = Health.aggregate([])
      assert %DateTime{} = result.checked_at
    end
  end

  describe "check_all/1" do
    test "runs all modules" do
      result = Health.check_all([HealthyCheck, DegradedCheck])
      assert result.status == :degraded
      assert result.healthy == 1
      assert result.degraded == 1
    end

    test "catches crashes as unhealthy" do
      result = Health.check_all([HealthyCheck, CrashingCheck])
      assert result.status == :unhealthy
      assert result.unhealthy == 1
      assert result.checks.crashing_service.status == :unhealthy
    end

    test "handles empty module list" do
      result = Health.check_all([])
      # A deploy with no checks wired must not report green
      assert result.status == :unhealthy
      assert result.healthy == 0
    end

    test "malformed check results are coerced to unhealthy, not a crash" do
      defmodule WeirdCheck do
        def name, do: :weird_service
        def check, do: {:on_fire, %{}}
      end

      defmodule NonTupleCheck do
        def name, do: :non_tuple_service
        def check, do: :healthy
      end

      result = Health.check_all([HealthyCheck, WeirdCheck, NonTupleCheck])
      assert result.status == :unhealthy
      assert result.healthy == 1
      assert result.checks.weird_service.status == :unhealthy
      assert result.checks.non_tuple_service.status == :unhealthy
    end
  end

  describe "compare_status/2" do
    test "detects change" do
      prev = %{
        status: :healthy,
        healthy: 2,
        degraded: 0,
        unhealthy: 0,
        checks: %{},
        checked_at: DateTime.utc_now()
      }

      new = %{
        status: :degraded,
        healthy: 1,
        degraded: 1,
        unhealthy: 0,
        checks: %{},
        checked_at: DateTime.utc_now()
      }

      assert {:changed, :healthy, :degraded} = Health.compare_status(prev, new)
    end

    test "returns :unchanged when same" do
      result = %{
        status: :healthy,
        healthy: 2,
        degraded: 0,
        unhealthy: 0,
        checks: %{},
        checked_at: DateTime.utc_now()
      }

      assert :unchanged = Health.compare_status(result, result)
    end

    test "handles nil previous" do
      new = %{
        status: :healthy,
        healthy: 1,
        degraded: 0,
        unhealthy: 0,
        checks: %{},
        checked_at: DateTime.utc_now()
      }

      assert {:changed, nil, :healthy} = Health.compare_status(nil, new)
    end
  end

  describe "severity/1" do
    test "returns numeric severity" do
      assert Health.severity(:healthy) == 0
      assert Health.severity(:degraded) == 1
      assert Health.severity(:unhealthy) == 2
    end
  end
end
