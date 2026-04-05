defmodule Core.Monitor.SystemTest do
  use ExUnit.Case, async: true

  alias Core.Monitor.System, as: MonitorSystem

  describe "collect_all/0" do
    test "returns map with expected keys" do
      metrics = MonitorSystem.collect_all()
      assert is_map(metrics)
      assert Map.has_key?(metrics, :memory)
      assert Map.has_key?(metrics, :processes)
      assert Map.has_key?(metrics, :io)
      assert Map.has_key?(metrics, :ports)
      assert Map.has_key?(metrics, :run_queue)
      assert Map.has_key?(metrics, :collected_at)
    end

    test "collected_at is a DateTime" do
      metrics = MonitorSystem.collect_all()
      assert %DateTime{} = metrics.collected_at
    end
  end

  describe "memory/0" do
    test "returns map with expected keys" do
      mem = MonitorSystem.memory()
      assert is_map(mem)
      assert Map.has_key?(mem, :total)
      assert Map.has_key?(mem, :processes)
      assert Map.has_key?(mem, :atoms)
      assert Map.has_key?(mem, :binary)
      assert Map.has_key?(mem, :ets)
      assert Map.has_key?(mem, :code)
      assert Map.has_key?(mem, :system)
    end

    test "all values are non-negative integers" do
      mem = MonitorSystem.memory()

      Enum.each([:total, :processes, :atoms, :binary, :ets, :code, :system], fn key ->
        assert is_integer(mem[key]), "#{key} should be integer"
        assert mem[key] >= 0, "#{key} should be non-negative"
      end)
    end

    test "total is positive" do
      assert MonitorSystem.memory().total > 0
    end
  end

  describe "scheduler_utilization/1" do
    test "first call returns nil metrics with sample" do
      {metrics, sample} = MonitorSystem.scheduler_utilization(nil)
      assert metrics == nil
      assert sample != nil
    end

    test "second call returns utilization metrics" do
      {_nil_metrics, sample1} = MonitorSystem.scheduler_utilization(nil)
      # Small delay to get meaningful delta
      Process.sleep(10)
      {metrics, _sample2} = MonitorSystem.scheduler_utilization(sample1)

      assert is_map(metrics)
      assert Map.has_key?(metrics, :weighted)
      assert Map.has_key?(metrics, :schedulers)
      assert is_number(metrics.weighted)
    end
  end

  describe "run_queue/0" do
    test "returns map with total and per_scheduler" do
      rq = MonitorSystem.run_queue()
      assert is_map(rq)
      assert Map.has_key?(rq, :total)
      assert Map.has_key?(rq, :per_scheduler)
      assert is_integer(rq.total)
      assert rq.total >= 0
      assert is_list(rq.per_scheduler)
    end
  end

  describe "processes/0" do
    test "returns map with count, limit, usage_percent" do
      procs = MonitorSystem.processes()
      assert is_map(procs)
      assert Map.has_key?(procs, :count)
      assert Map.has_key?(procs, :limit)
      assert Map.has_key?(procs, :usage_percent)
    end

    test "count is positive" do
      procs = MonitorSystem.processes()
      assert procs.count > 0
    end

    test "limit is greater than count" do
      procs = MonitorSystem.processes()
      assert procs.limit > procs.count
    end

    test "usage_percent is between 0 and 100" do
      procs = MonitorSystem.processes()
      assert procs.usage_percent > 0
      assert procs.usage_percent < 100
    end
  end

  describe "io/0" do
    test "returns map with input and output bytes" do
      io = MonitorSystem.io()
      assert is_map(io)
      assert Map.has_key?(io, :input_bytes)
      assert Map.has_key?(io, :output_bytes)
      assert is_integer(io.input_bytes)
      assert is_integer(io.output_bytes)
    end
  end

  describe "ports/0" do
    test "returns map with count and limit" do
      ports = MonitorSystem.ports()
      assert is_map(ports)
      assert Map.has_key?(ports, :count)
      assert Map.has_key?(ports, :limit)
      assert is_integer(ports.count)
      assert is_integer(ports.limit)
      assert ports.limit > 0
    end
  end
end
