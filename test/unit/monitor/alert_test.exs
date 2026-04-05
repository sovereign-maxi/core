defmodule Core.Monitor.AlertTest do
  use ExUnit.Case, async: true

  alias Core.Monitor.Alert

  describe "new/1" do
    test "creates alert from keyword list" do
      alert =
        Alert.new(
          name: :test_alert,
          metric_path: [:memory, :total],
          condition: :gt,
          warning_threshold: 100,
          critical_threshold: 200
        )

      assert alert.name == :test_alert
      assert alert.metric_path == [:memory, :total]
      assert alert.condition == :gt
      assert alert.warning_threshold == 100
      assert alert.critical_threshold == 200
    end

    test "has default cooldown_ms and recovery_ms" do
      alert =
        Alert.new(
          name: :test,
          metric_path: [],
          condition: :gt,
          warning_threshold: 0,
          critical_threshold: 0
        )

      assert alert.cooldown_ms == 60_000
      assert alert.recovery_ms == 30_000
    end
  end

  describe "preset/1" do
    test "memory_pressure returns valid alert" do
      alert = Alert.preset(:memory_pressure)
      assert alert.name == :memory_pressure
      assert alert.condition == :gt
      assert alert.metric_path == [:memory, :total]
    end

    test "ets_memory returns valid alert" do
      alert = Alert.preset(:ets_memory)
      assert alert.name == :ets_memory
    end

    test "process_count returns valid alert" do
      alert = Alert.preset(:process_count)
      assert alert.name == :process_count
      assert alert.metric_path == [:processes, :usage_percent]
    end

    test "run_queue returns valid alert" do
      alert = Alert.preset(:run_queue)
      assert alert.name == :run_queue
    end

    test "scheduler_saturation returns valid alert" do
      alert = Alert.preset(:scheduler_saturation)
      assert alert.name == :scheduler_saturation
    end

    test "port_exhaustion returns valid alert" do
      alert = Alert.preset(:port_exhaustion)
      assert alert.name == :port_exhaustion
    end
  end

  describe "all_presets/0" do
    test "returns 6 presets" do
      presets = Alert.all_presets()
      assert length(presets) == 6
      assert Enum.all?(presets, &match?(%Alert{}, &1))
    end
  end

  describe "evaluate/2" do
    test "returns :ok when below thresholds" do
      rule =
        Alert.new(
          name: :test,
          metric_path: [:memory, :total],
          condition: :gt,
          warning_threshold: 100,
          critical_threshold: 200
        )

      metrics = %{memory: %{total: 50}}
      assert Alert.evaluate(rule, metrics) == :ok
    end

    test "returns :warning when above warning threshold" do
      rule =
        Alert.new(
          name: :test,
          metric_path: [:memory, :total],
          condition: :gt,
          warning_threshold: 100,
          critical_threshold: 200
        )

      metrics = %{memory: %{total: 150}}
      assert Alert.evaluate(rule, metrics) == :warning
    end

    test "returns :critical when above critical threshold" do
      rule =
        Alert.new(
          name: :test,
          metric_path: [:memory, :total],
          condition: :gt,
          warning_threshold: 100,
          critical_threshold: 200
        )

      metrics = %{memory: %{total: 250}}
      assert Alert.evaluate(rule, metrics) == :critical
    end

    test "returns :ok when metric path not found" do
      rule =
        Alert.new(
          name: :test,
          metric_path: [:missing, :path],
          condition: :gt,
          warning_threshold: 100,
          critical_threshold: 200
        )

      metrics = %{memory: %{total: 50}}
      assert Alert.evaluate(rule, metrics) == :ok
    end
  end

  describe "compare/3" do
    test ":gt" do
      assert Alert.compare(10, :gt, 5)
      refute Alert.compare(5, :gt, 10)
    end

    test ":lt" do
      assert Alert.compare(5, :lt, 10)
      refute Alert.compare(10, :lt, 5)
    end

    test ":gte" do
      assert Alert.compare(10, :gte, 10)
      assert Alert.compare(11, :gte, 10)
      refute Alert.compare(9, :gte, 10)
    end

    test ":lte" do
      assert Alert.compare(10, :lte, 10)
      assert Alert.compare(9, :lte, 10)
      refute Alert.compare(11, :lte, 10)
    end

    test ":between" do
      assert Alert.compare(5, :between, {1, 10})
      assert Alert.compare(1, :between, {1, 10})
      refute Alert.compare(0, :between, {1, 10})
    end

    test ":outside" do
      assert Alert.compare(0, :outside, {1, 10})
      assert Alert.compare(11, :outside, {1, 10})
      refute Alert.compare(5, :outside, {1, 10})
    end
  end

  describe "get_metric/2" do
    test "extracts nested value" do
      metrics = %{memory: %{total: 42}}
      assert {:ok, 42} = Alert.get_metric(metrics, [:memory, :total])
    end

    test "returns :error for missing path" do
      metrics = %{memory: %{total: 42}}
      assert :error = Alert.get_metric(metrics, [:missing, :path])
    end

    test "returns :error for non-numeric value" do
      metrics = %{memory: %{name: "test"}}
      assert :error = Alert.get_metric(metrics, [:memory, :name])
    end

    test "handles single key path" do
      metrics = %{count: 10}
      assert {:ok, 10} = Alert.get_metric(metrics, [:count])
    end
  end

  describe "check_transition/4" do
    test "fires on escalation from :ok to :warning" do
      state = Alert.initial_state()

      rule =
        Alert.new(
          name: :test,
          metric_path: [],
          condition: :gt,
          warning_threshold: 0,
          critical_threshold: 0,
          cooldown_ms: 0,
          recovery_ms: 0
        )

      now = DateTime.utc_now()
      assert {:fire, new_state} = Alert.check_transition(state, :warning, rule, now)
      assert new_state.status == :warning
      assert new_state.last_fired == now
    end

    test "suppresses when status unchanged" do
      state = %{Alert.initial_state() | status: :warning, entered_at: DateTime.utc_now()}

      rule =
        Alert.new(
          name: :test,
          metric_path: [],
          condition: :gt,
          warning_threshold: 0,
          critical_threshold: 0
        )

      now = DateTime.utc_now()

      assert {:suppress, _} = Alert.check_transition(state, :warning, rule, now)
    end

    test "starts recovery when going to :ok" do
      state = %{Alert.initial_state() | status: :warning, entered_at: DateTime.utc_now()}

      rule =
        Alert.new(
          name: :test,
          metric_path: [],
          condition: :gt,
          warning_threshold: 0,
          critical_threshold: 0,
          recovery_ms: 30_000
        )

      now = DateTime.utc_now()

      assert {:suppress, new_state} = Alert.check_transition(state, :ok, rule, now)
      assert new_state.recovery_started_at == now
    end

    test "resolves after recovery_ms elapsed" do
      past = DateTime.add(DateTime.utc_now(), -60, :second)

      state = %{
        status: :warning,
        last_fired: past,
        entered_at: past,
        recovery_started_at: past
      }

      rule =
        Alert.new(
          name: :test,
          metric_path: [],
          condition: :gt,
          warning_threshold: 0,
          critical_threshold: 0,
          recovery_ms: 1_000
        )

      now = DateTime.utc_now()

      assert {:resolve, new_state} = Alert.check_transition(state, :ok, rule, now)
      assert new_state.status == :ok
    end
  end

  describe "initial_state/0" do
    test "returns expected map" do
      state = Alert.initial_state()
      assert state.status == :ok
      assert state.last_fired == nil
      assert state.entered_at == nil
      assert state.recovery_started_at == nil
    end
  end
end
