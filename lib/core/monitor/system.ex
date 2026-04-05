defmodule Core.Monitor.System do
  @moduledoc """
  Pure functions for BEAM VM system metrics collection.

  Wraps Erlang introspection functions to collect runtime metrics.
  All functions are stateless — `scheduler_utilization/1` is delta-based
  and requires a previous sample to compute utilization.

  ## Usage

      # Collect all metrics at once
      metrics = Core.Monitor.System.collect_all()

      # Or collect individual categories
      mem = Core.Monitor.System.memory()
      procs = Core.Monitor.System.processes()
  """

  @doc """
  Collects all system metrics into a single map.

  Includes memory, processes, IO, ports, and run queue data.
  Scheduler utilization requires a previous sample so is not
  included here — use `scheduler_utilization/1` separately.
  """
  @spec collect_all() :: map()
  def collect_all do
    %{
      memory: memory(),
      processes: processes(),
      io: io(),
      ports: ports(),
      run_queue: run_queue(),
      collected_at: DateTime.utc_now()
    }
  end

  @doc """
  Returns memory usage broken down by category (in bytes).

  ## Keys

  - `:total` - Total memory allocated
  - `:processes` - Memory used by processes
  - `:atoms` - Memory used by atoms
  - `:binary` - Memory used by binaries
  - `:ets` - Memory used by ETS tables
  - `:code` - Memory used by loaded code
  - `:system` - Memory used by the runtime system
  """
  @spec memory() :: map()
  def memory do
    mem = :erlang.memory()

    %{
      total: Keyword.get(mem, :total, 0),
      processes: Keyword.get(mem, :processes, 0),
      atoms: Keyword.get(mem, :atom, 0),
      binary: Keyword.get(mem, :binary, 0),
      ets: Keyword.get(mem, :ets, 0),
      code: Keyword.get(mem, :code, 0),
      system: Keyword.get(mem, :system, 0)
    }
  end

  @doc """
  Computes scheduler utilization from a previous sample.

  On first call, pass `nil` to get an initial sample. On subsequent
  calls, pass the previous sample to get utilization percentages.

  ## Returns

  `{scheduler_metrics, new_sample}` where scheduler_metrics is a map
  with `:weighted` average and per-scheduler `:schedulers` list,
  or `nil` on first call (sample only).
  """
  @spec scheduler_utilization(term() | nil) :: {map() | nil, term()}
  def scheduler_utilization(prev_sample) do
    # Ensure scheduler wall time is enabled
    :erlang.system_flag(:scheduler_wall_time, true)
    new_sample = :erlang.statistics(:scheduler_wall_time_all)

    if prev_sample do
      schedulers = compute_scheduler_utilizations(prev_sample, new_sample)
      weighted = compute_weighted(schedulers)
      {%{weighted: weighted, schedulers: schedulers}, new_sample}
    else
      {nil, new_sample}
    end
  end

  @doc """
  Returns run queue lengths.

  ## Keys

  - `:total` - Total run queue length across all schedulers
  - `:per_scheduler` - List of per-scheduler run queue lengths
  """
  @spec run_queue() :: map()
  def run_queue do
    total = :erlang.statistics(:total_run_queue_lengths_all)

    per_scheduler =
      try do
        :erlang.statistics(:run_queue_lengths_all)
      rescue
        _ -> []
      end

    %{
      total: total,
      per_scheduler: per_scheduler
    }
  end

  @doc """
  Returns process count information.

  ## Keys

  - `:count` - Current number of processes
  - `:limit` - Maximum allowed processes
  - `:usage_percent` - Percentage of limit in use
  """
  @spec processes() :: map()
  def processes do
    count = :erlang.system_info(:process_count)
    limit = :erlang.system_info(:process_limit)
    usage = Float.round(count / limit * 100, 2)

    %{
      count: count,
      limit: limit,
      usage_percent: usage
    }
  end

  @doc """
  Returns IO statistics.

  ## Keys

  - `:input_bytes` - Total bytes received
  - `:output_bytes` - Total bytes sent
  """
  @spec io() :: map()
  def io do
    {{:input, input}, {:output, output}} = :erlang.statistics(:io)

    %{
      input_bytes: input,
      output_bytes: output
    }
  end

  @doc """
  Returns port count information.

  ## Keys

  - `:count` - Current number of open ports
  - `:limit` - Maximum allowed ports
  """
  @spec ports() :: map()
  def ports do
    count = :erlang.system_info(:port_count)
    limit = :erlang.system_info(:port_limit)

    %{
      count: count,
      limit: limit
    }
  end

  defp compute_scheduler_utilizations(prev_sample, new_sample) do
    Enum.zip(prev_sample, new_sample)
    |> Enum.map(fn {{id, prev_active, prev_total}, {_id, new_active, new_total}} ->
      delta_active = new_active - prev_active
      delta_total = new_total - prev_total
      utilization = if delta_total > 0, do: delta_active / delta_total, else: 0.0
      {id, Float.round(utilization, 4)}
    end)
  end

  defp compute_weighted([]), do: 0.0

  defp compute_weighted(schedulers) do
    total = Enum.reduce(schedulers, 0.0, fn {_, u}, acc -> acc + u end)
    Float.round(total / length(schedulers), 4)
  end
end
