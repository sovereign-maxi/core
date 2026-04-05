defmodule Core.Monitor.EventsTest do
  use ExUnit.Case, async: true

  alias Core.Monitor.Events.{AlertResolved, AlertTriggered, HealthChanged, MetricsCollected}

  describe "MetricsCollected" do
    test "creates struct with all fields" do
      now = DateTime.utc_now()

      event = %MetricsCollected{
        metrics: %{memory: %{total: 1_000_000}},
        node: :node@host,
        timestamp: now,
        version: 1
      }

      assert event.metrics == %{memory: %{total: 1_000_000}}
      assert event.node == :node@host
      assert event.timestamp == now
    end

    test "version defaults to 1" do
      assert %MetricsCollected{}.version == 1
    end

    test "fields default to nil" do
      event = %MetricsCollected{}
      assert event.metrics == nil
      assert event.node == nil
    end
  end

  describe "AlertTriggered" do
    test "creates struct with all fields" do
      event = %AlertTriggered{
        alert_name: :memory_pressure,
        severity: :warning,
        previous_severity: :ok,
        metric_path: [:memory, :total],
        current_value: 8_000_000_000,
        threshold: 7_000_000_000,
        message: "Memory pressure warning",
        timestamp: DateTime.utc_now()
      }

      assert event.alert_name == :memory_pressure
      assert event.severity == :warning
      assert event.previous_severity == :ok
      assert event.metric_path == [:memory, :total]
      assert event.current_value == 8_000_000_000
    end

    test "version defaults to 1" do
      assert %AlertTriggered{}.version == 1
    end

    test "severity can be :warning or :critical" do
      assert %AlertTriggered{severity: :warning}.severity == :warning
      assert %AlertTriggered{severity: :critical}.severity == :critical
    end
  end

  describe "AlertResolved" do
    test "creates struct with all fields" do
      event = %AlertResolved{
        alert_name: :memory_pressure,
        previous_severity: :warning,
        duration_ms: 120_000,
        message: "Memory pressure resolved",
        timestamp: DateTime.utc_now()
      }

      assert event.alert_name == :memory_pressure
      assert event.previous_severity == :warning
      assert event.duration_ms == 120_000
    end

    test "version defaults to 1" do
      assert %AlertResolved{}.version == 1
    end

    test "duration_ms can be nil" do
      assert %AlertResolved{duration_ms: nil}.duration_ms == nil
    end
  end

  describe "HealthChanged" do
    test "creates struct with all fields" do
      checks = %{
        database: %{status: :healthy, metadata: %{latency_ms: 5}},
        redis: %{status: :degraded, metadata: %{latency_ms: 200}}
      }

      event = %HealthChanged{
        previous_status: :healthy,
        new_status: :degraded,
        checks: checks,
        message: "Health degraded",
        timestamp: DateTime.utc_now()
      }

      assert event.previous_status == :healthy
      assert event.new_status == :degraded
      assert is_map(event.checks)
    end

    test "version defaults to 1" do
      assert %HealthChanged{}.version == 1
    end

    test "previous_status can be nil for initial" do
      event = %HealthChanged{previous_status: nil, new_status: :healthy}
      assert event.previous_status == nil
    end
  end

  describe "version defaults" do
    test "all monitor events default to version 1" do
      assert %MetricsCollected{}.version == 1
      assert %AlertTriggered{}.version == 1
      assert %AlertResolved{}.version == 1
      assert %HealthChanged{}.version == 1
    end
  end
end
