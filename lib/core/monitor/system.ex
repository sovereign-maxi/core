defmodule Core.Monitor.System do
  @moduledoc """
  Pure functions for BEAM VM system metrics collection.

  Wraps Erlang introspection functions to collect runtime metrics.
  All functions are stateless, with one exception: `scheduler_utilization/1`
  enables the `:scheduler_wall_time` flag VM-wide (that is how OTP exposes
  the counters) and is delta-based, requiring a previous sample.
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
    # Pair by scheduler id — positional pairing silently corrupts if the
    # scheduler count changes between samples. Negative deltas (counter
    # reset when the wall-time flag was toggled off/on) clamp to zero.
    prev_by_id = Map.new(prev_sample, fn {id, active, total} -> {id, {active, total}} end)

    Enum.map(new_sample, fn {id, new_active, new_total} ->
      {id, scheduler_utilization(Map.fetch(prev_by_id, id), new_active, new_total)}
    end)
  end

  defp scheduler_utilization({:ok, {prev_active, prev_total}}, new_active, new_total) do
    delta_active = max(new_active - prev_active, 0)
    delta_total = max(new_total - prev_total, 0)

    if delta_total > 0 do
      Float.round(min(delta_active / delta_total, 1.0), 4)
    else
      0.0
    end
  end

  # Scheduler came online between samples — no baseline yet
  defp scheduler_utilization(:error, _new_active, _new_total), do: 0.0

  defp compute_weighted([]), do: 0.0

  defp compute_weighted(schedulers) do
    total = Enum.reduce(schedulers, 0.0, fn {_, u}, acc -> acc + u end)
    Float.round(total / length(schedulers), 4)
  end
end
