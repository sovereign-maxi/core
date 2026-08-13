defmodule Core.Monitor.Health do
  @moduledoc """
  Health check behaviour and aggregation.

  Defines a behaviour for health checks and provides pure functions
  to aggregate results and detect status changes.

  ## Implementing a Health Check

      defmodule MyApp.DatabaseHealth do
        @behaviour Core.Monitor.Health

        @impl true
        def name, do: :database

        @impl true
        def check do
          case MyApp.Repo.query("SELECT 1") do
            {:ok, _} -> {:healthy, %{latency_ms: 5}}
            {:error, reason} -> {:unhealthy, %{error: reason}}
          end
        end
      end
  """

  @type health_status :: :healthy | :degraded | :unhealthy

  @type health_result :: {health_status(), map()}

  @type aggregate_result :: %{
          status: health_status(),
          healthy: non_neg_integer(),
          degraded: non_neg_integer(),
          unhealthy: non_neg_integer(),
          checks: map(),
          checked_at: DateTime.t()
        }

  @doc """
  Returns the health check name.
  """
  @callback name() :: atom()

  @doc """
  Performs the health check.

  Returns a tuple of status and metadata map with check-specific details.
  """
  @callback check() :: health_result()

  @doc """
  Aggregates a list of health results into a summary.

  The overall status is the worst status among all checks. An empty
  check set aggregates to `:unhealthy` — a deploy with no checks wired
  must not report green.
  """
  @spec aggregate([{atom(), health_result()}]) :: aggregate_result()
  def aggregate([]) do
    %{
      status: :unhealthy,
      healthy: 0,
      degraded: 0,
      unhealthy: 0,
      checks: %{},
      checked_at: DateTime.utc_now()
    }
  end

  def aggregate(results) do
    {healthy, degraded, unhealthy, checks} =
      Enum.reduce(results, {0, 0, 0, %{}}, fn {name, {status, metadata}}, {h, d, u, checks_map} ->
        checks_map = Map.put(checks_map, name, %{status: status, metadata: metadata})

        case status do
          :healthy -> {h + 1, d, u, checks_map}
          :degraded -> {h, d + 1, u, checks_map}
          :unhealthy -> {h, d, u + 1, checks_map}
        end
      end)

    overall =
      cond do
        unhealthy > 0 -> :unhealthy
        degraded > 0 -> :degraded
        true -> :healthy
      end

    %{
      status: overall,
      healthy: healthy,
      degraded: degraded,
      unhealthy: unhealthy,
      checks: checks,
      checked_at: DateTime.utc_now()
    }
  end

  @doc """
  Runs all health check modules and aggregates results.

  Catches any crashes in individual checks and reports them as `:unhealthy`.
  A check returning a malformed result (unknown status, wrong shape) is
  likewise coerced to `:unhealthy` — one misbehaving check must not take
  down the whole report.
  """
  @spec check_all([module()]) :: aggregate_result()
  def check_all(modules) do
    results =
      Enum.map(modules, fn mod ->
        name = safe_check_name(mod)

        try do
          {name, normalize_result(mod.check())}
        rescue
          e -> {name, {:unhealthy, %{error: Exception.message(e)}}}
        catch
          kind, reason -> {name, {:unhealthy, %{error: {kind, reason}}}}
        end
      end)

    aggregate(results)
  end

  # name/0 can itself raise — fall back to the module as the key.
  defp safe_check_name(mod) do
    mod.name()
  rescue
    _ -> mod
  catch
    _, _ -> mod
  end

  defp normalize_result({status, metadata})
       when status in [:healthy, :degraded, :unhealthy] and is_map(metadata),
       do: {status, metadata}

  defp normalize_result(other),
    do: {:unhealthy, %{error: {:malformed_result, other}}}

  @doc """
  Compares two aggregate results to detect status changes.

  ## Returns

  - `{:changed, from_status, to_status}` - Status changed
  - `:unchanged` - Status is the same
  """
  @spec compare_status(aggregate_result() | nil, aggregate_result()) ::
          {:changed, health_status() | nil, health_status()} | :unchanged
  def compare_status(nil, new), do: {:changed, nil, new.status}

  def compare_status(prev, new) do
    if prev.status == new.status do
      :unchanged
    else
      {:changed, prev.status, new.status}
    end
  end

  @doc """
  Returns numeric severity for a status (higher = worse).
  """
  @spec severity(health_status()) :: 0 | 1 | 2
  def severity(:healthy), do: 0
  def severity(:degraded), do: 1
  def severity(:unhealthy), do: 2
end
