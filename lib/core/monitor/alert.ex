defmodule Core.Monitor.Alert do
  @moduledoc """
  Alert rule evaluation and state machine.

  Defines alert rules with warning/critical thresholds and evaluates
  them against collected metrics. Includes built-in presets for common
  BEAM monitoring scenarios.
  """

  @type t :: %__MODULE__{
          name: atom(),
          metric_path: [atom()],
          condition: :gt | :lt | :gte | :lte | :between | :outside,
          warning_threshold: number() | {number(), number()},
          critical_threshold: number() | {number(), number()},
          cooldown_ms: non_neg_integer(),
          recovery_ms: non_neg_integer()
        }

  defstruct [
    :name,
    :metric_path,
    :condition,
    :warning_threshold,
    :critical_threshold,
    cooldown_ms: 60_000,
    recovery_ms: 30_000
  ]

  @type alert_state :: %{
          status: :ok | :warning | :critical,
          last_fired: DateTime.t() | nil,
          entered_at: DateTime.t() | nil,
          recovery_started_at: DateTime.t() | nil
        }

  @doc """
  Creates an alert rule from keyword options.
  """
  @spec new(keyword()) :: t()
  def new(opts) do
    struct!(__MODULE__, opts)
  end

  @doc """
  Returns a built-in alert preset.

  ## Available Presets

  - `:memory_pressure` - Total memory exceeds thresholds
  - `:ets_memory` - ETS table memory exceeds thresholds
  - `:process_count` - Process count approaching limit
  - `:run_queue` - Run queue length too high
  - `:scheduler_saturation` - Scheduler utilization too high
  - `:port_exhaustion` - Port count approaching limit
  """
  @spec preset(atom()) :: t()
  def preset(:memory_pressure) do
    # Thresholds are fractions of TOTAL HOST RAM (not VM-reported
    # memory): a BEAM container is OOM-killed by the host, so the alert
    # must key off the host's ceiling.
    total = host_total_memory()

    %__MODULE__{
      name: :memory_pressure,
      metric_path: [:memory, :total],
      condition: :gt,
      warning_threshold: trunc(total * 0.8),
      critical_threshold: trunc(total * 0.9),
      cooldown_ms: 60_000,
      recovery_ms: 30_000
    }
  end

  def preset(:ets_memory) do
    %__MODULE__{
      name: :ets_memory,
      metric_path: [:memory, :ets],
      condition: :gt,
      warning_threshold: 512 * 1_048_576,
      critical_threshold: 1_024 * 1_048_576,
      cooldown_ms: 60_000,
      recovery_ms: 30_000
    }
  end

  def preset(:process_count) do
    %__MODULE__{
      name: :process_count,
      metric_path: [:processes, :usage_percent],
      condition: :gt,
      warning_threshold: 70.0,
      critical_threshold: 85.0,
      cooldown_ms: 30_000,
      recovery_ms: 15_000
    }
  end

  def preset(:run_queue) do
    %__MODULE__{
      name: :run_queue,
      metric_path: [:run_queue, :total],
      condition: :gt,
      warning_threshold: :erlang.system_info(:schedulers) * 2,
      critical_threshold: :erlang.system_info(:schedulers) * 8,
      cooldown_ms: 10_000,
      recovery_ms: 5_000
    }
  end

  def preset(:scheduler_saturation) do
    %__MODULE__{
      name: :scheduler_saturation,
      metric_path: [:scheduler, :weighted],
      condition: :gt,
      warning_threshold: 0.7,
      critical_threshold: 0.9,
      cooldown_ms: 30_000,
      recovery_ms: 15_000
    }
  end

  def preset(:port_exhaustion) do
    %__MODULE__{
      name: :port_exhaustion,
      metric_path: [:ports, :count],
      condition: :gt,
      warning_threshold: trunc(:erlang.system_info(:port_limit) * 0.7),
      critical_threshold: trunc(:erlang.system_info(:port_limit) * 0.85),
      cooldown_ms: 30_000,
      recovery_ms: 15_000
    }
  end

  @doc """
  Returns all available presets.
  """
  @spec all_presets() :: [t()]
  def all_presets do
    [
      preset(:memory_pressure),
      preset(:ets_memory),
      preset(:process_count),
      preset(:run_queue),
      preset(:scheduler_saturation),
      preset(:port_exhaustion)
    ]
  end

  @doc """
  Evaluates an alert rule against collected metrics.

  ## Returns

  - `:ok` - Metric within normal range
  - `:warning` - Warning threshold exceeded
  - `:critical` - Critical threshold exceeded
  - `:unknown` - Metric missing (broken collector, renamed key). Never
    treated as healthy — `check_transition/4` holds state on `:unknown`.
  """
  @spec evaluate(t(), map()) :: :ok | :warning | :critical | :unknown
  def evaluate(%__MODULE__{} = rule, metrics) do
    case get_metric(metrics, rule.metric_path) do
      {:ok, value} ->
        cond do
          compare(value, rule.condition, rule.critical_threshold) -> :critical
          compare(value, rule.condition, rule.warning_threshold) -> :warning
          true -> :ok
        end

      :error ->
        # Missing data is not health. Reading a broken collector as :ok
        # would resolve live alerts and mask the outage itself.
        :unknown
    end
  end

  @doc """
  Compares a value against a threshold using the given condition.
  """
  @spec compare(number(), atom(), number() | {number(), number()}) :: boolean()
  def compare(value, :gt, threshold) when is_number(threshold), do: value > threshold
  def compare(value, :lt, threshold) when is_number(threshold), do: value < threshold
  def compare(value, :gte, threshold) when is_number(threshold), do: value >= threshold
  def compare(value, :lte, threshold) when is_number(threshold), do: value <= threshold

  def compare(value, :between, {low, high}), do: value >= low and value <= high
  def compare(value, :outside, {low, high}), do: value < low or value > high

  @doc """
  Extracts a metric value from a nested map using a path of keys.
  """
  @spec get_metric(map(), [atom()]) :: {:ok, number()} | :error
  def get_metric(metrics, path) do
    Enum.reduce_while(path, metrics, &fetch_nested/2)
    |> case do
      :error -> :error
      value when is_number(value) -> {:ok, value}
      _ -> :error
    end
  end

  @doc """
  Checks state transitions for alert firing, resolution, and suppression.

  Timing uses the caller-supplied `now` (wall clock). Callers should pass
  `DateTime.utc_now/0` consistently — a backward clock jump stalls
  cooldown/recovery, a forward jump shortens them.

  ## Returns

  - `{:fire, updated_state}` - Alert should fire (new or escalated)
  - `{:resolve, updated_state}` - Alert should resolve
  - `{:suppress, updated_state}` - Alert suppressed (cooldown or recovery pending)
  """
  @spec check_transition(alert_state(), :ok | :warning | :critical | :unknown, t(), DateTime.t()) ::
          {:fire | :resolve | :suppress, alert_state()}
  def check_transition(state, new_severity, rule, now) do
    prev = state.status

    cond do
      new_severity == :unknown ->
        # No data — hold the current state (neither fire nor resolve).
        {:suppress, state}

      prev == new_severity ->
        # Same severity again. If a recovery was in progress, this is a
        # relapse: restart the window so resolution measures continuous
        # health, not time since the first good sample.
        {:suppress, %{state | recovery_started_at: nil}}

      escalation?(new_severity, prev) ->
        handle_escalation(state, new_severity, rule, now)

      new_severity == :ok ->
        handle_recovery(state, rule, now)

      severity_rank(new_severity) < severity_rank(prev) ->
        {:suppress, %{state | status: new_severity, recovery_started_at: nil}}
    end
  end

  @doc """
  Returns the initial alert state.
  """
  @spec initial_state() :: alert_state()
  def initial_state do
    %{
      status: :ok,
      last_fired: nil,
      entered_at: nil,
      recovery_started_at: nil
    }
  end

  defp fetch_nested(key, %{} = map) do
    case Map.fetch(map, key) do
      {:ok, value} -> {:cont, value}
      :error -> {:halt, :error}
    end
  end

  defp fetch_nested(_key, _non_map), do: {:halt, :error}

  defp escalation?(new_severity, prev) do
    new_severity != :ok and (prev == :ok or severity_rank(new_severity) > severity_rank(prev))
  end

  defp handle_escalation(state, new_severity, rule, now) do
    if should_fire?(state, rule, now) do
      {:fire,
       %{
         status: new_severity,
         last_fired: now,
         entered_at: now,
         recovery_started_at: nil
       }}
    else
      # Suppressed by cooldown — do NOT commit the new severity. Keeping
      # the fired status means the escalation is re-evaluated on the next
      # sample and fires once the cooldown expires; committing it here
      # would make `prev == new_severity` match and silence the
      # escalation forever.
      {:suppress, %{state | recovery_started_at: nil}}
    end
  end

  defp handle_recovery(state, rule, now) do
    case state.recovery_started_at do
      nil ->
        {:suppress, %{state | recovery_started_at: now}}

      started_at ->
        maybe_resolve(state, rule, now, started_at)
    end
  end

  defp maybe_resolve(state, rule, now, started_at) do
    elapsed = DateTime.diff(now, started_at, :millisecond)

    if elapsed >= rule.recovery_ms do
      {:resolve,
       %{
         status: :ok,
         last_fired: state.last_fired,
         entered_at: nil,
         recovery_started_at: nil
       }}
    else
      {:suppress, state}
    end
  end

  defp severity_rank(:ok), do: 0
  defp severity_rank(:warning), do: 1
  defp severity_rank(:critical), do: 2

  defp should_fire?(state, rule, now) do
    case state.last_fired do
      nil -> true
      last -> DateTime.diff(now, last, :millisecond) >= rule.cooldown_ms
    end
  end

  # Host total RAM in bytes, read from /proc/meminfo on Linux. Falls
  # back to 8 GiB when the host total can't be determined — non-Linux
  # hosts should build the rule with explicit thresholds via new/1.
  defp host_total_memory do
    with {:ok, contents} <- File.read("/proc/meminfo"),
         [_, kb] <- Regex.run(~r/MemTotal:\s+(\d+)\s+kB/, contents) do
      String.to_integer(kb) * 1024
    else
      _ -> 8 * 1_073_741_824
    end
  end
end
