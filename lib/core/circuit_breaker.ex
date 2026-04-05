defmodule Core.CircuitBreaker do
  @moduledoc """
  Circuit breaker for external service calls.

  Prevents cascading failures by stopping calls to failing services.
  Automatically recovers when the service becomes healthy again.

  ## Circuit States

  ```
  CLOSED ──(failures)─→ OPEN ──(timeout)─→ HALF_OPEN
     ↑                                        │
     │                                        │
     └────────────(success)───────────────────┘
                                              │
                         (failure)────────────┴──→ OPEN
  ```

  - **CLOSED**: Normal operation, calls pass through
  - **OPEN**: Service is down, calls fail immediately with `:circuit_open`
  - **HALF_OPEN**: Testing if service recovered, limited calls allowed

  ## Usage

  Start circuit breakers for each external service:

      # In your supervision tree
      children = [
        {Registry, keys: :unique, name: Core.CircuitBreaker.Registry},
        {Core.CircuitBreaker, service: :breez_api},
        {Core.CircuitBreaker, service: :binance_api, failure_threshold: 3}
      ]

  Make calls through the circuit breaker:

      case Core.CircuitBreaker.call(:breez_api, fn -> BreezAPI.send_payment(invoice) end) do
        {:ok, result} ->
          handle_success(result)

        {:error, :circuit_open} ->
          # Service is down - queue for retry or return error
          {:error, :service_unavailable}

        {:error, reason} ->
          # Call attempted but failed
          handle_failure(reason)
      end

  ## Options

  - `:failure_threshold` - Failures before opening (default: 5)
  - `:success_threshold` - Successes in half-open before closing (default: 3)
  - `:timeout_ms` - Time before attempting recovery (default: 30,000)
  """

  use GenServer

  require Logger

  @default_failure_threshold 5
  @default_success_threshold 3
  @default_timeout_ms 30_000

  defstruct [
    :service,
    state: :closed,
    failures: 0,
    successes: 0,
    last_failure_time: nil,
    last_error: nil,
    failure_threshold: @default_failure_threshold,
    success_threshold: @default_success_threshold,
    timeout_ms: @default_timeout_ms
  ]

  @type state :: :closed | :open | :half_open

  # ─────────────────────────────────────────────────────────────
  # Public API
  # ─────────────────────────────────────────────────────────────

  @doc """
  Starts a circuit breaker for a service.

  ## Options

  - `:service` - Service identifier (required)
  - `:failure_threshold` - Failures before opening (default: 5)
  - `:success_threshold` - Successes to close from half-open (default: 3)
  - `:timeout_ms` - Recovery timeout in ms (default: 30,000)
  - `:name` - Process name (default: via registry)
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    service = Keyword.fetch!(opts, :service)
    name = Keyword.get(opts, :name, via(service))
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Executes a function through the circuit breaker.

  The function should return `{:ok, result}` or `{:error, reason}`.

  ## Returns

  - `{:ok, result}` - Call succeeded
  - `{:error, :circuit_open}` - Circuit is open, call not attempted
  - `{:error, reason}` - Call failed with reason

  ## Examples

      Core.CircuitBreaker.call(:binance_api, fn ->
        case HTTPoison.get(url) do
          {:ok, %{status_code: 200} = resp} -> {:ok, resp}
          {:ok, %{status_code: code}} -> {:error, {:http_error, code}}
          {:error, reason} -> {:error, reason}
        end
      end)
  """
  @spec call(atom(), (-> {:ok, any()} | {:error, any()})) ::
          {:ok, any()} | {:error, :circuit_open | any()}
  def call(service, fun) do
    GenServer.call(via(service), {:call, fun})
  end

  @doc """
  Executes a function with a timeout.

  Same as `call/2` but with a custom timeout for the function.
  """
  @spec call(atom(), (-> {:ok, any()} | {:error, any()}), timeout()) ::
          {:ok, any()} | {:error, :circuit_open | any()}
  def call(service, fun, timeout) do
    GenServer.call(via(service), {:call, fun}, timeout)
  end

  @doc """
  Gets the current circuit state.

  ## Examples

      :closed = Core.CircuitBreaker.get_state(:binance_api)
      :open = Core.CircuitBreaker.get_state(:failing_service)
  """
  @spec get_state(atom()) :: state()
  def get_state(service) do
    GenServer.call(via(service), :get_state)
  end

  @doc """
  Gets detailed circuit breaker status.

  ## Examples

      status = Core.CircuitBreaker.status(:binance_api)
      # %{
      #   state: :closed,
      #   failures: 2,
      #   successes: 0,
      #   last_error: {:http_error, 500},
      #   last_failure_time: ~U[2026-02-11 10:00:00Z]
      # }
  """
  @spec status(atom()) :: map()
  def status(service) do
    GenServer.call(via(service), :status)
  end

  @doc """
  Manually resets the circuit to closed state.

  Use this after manually verifying a service is healthy.

  ## Examples

      :ok = Core.CircuitBreaker.reset(:binance_api)
  """
  @spec reset(atom()) :: :ok
  def reset(service) do
    GenServer.cast(via(service), :reset)
  end

  @doc """
  Manually trips the circuit to open state.

  Use this to proactively disable a service.

  ## Examples

      :ok = Core.CircuitBreaker.trip(:binance_api)
  """
  @spec trip(atom()) :: :ok
  def trip(service) do
    GenServer.cast(via(service), :trip)
  end

  @doc """
  Checks if a circuit breaker exists and is running.
  """
  @spec alive?(atom()) :: boolean()
  def alive?(service) do
    case Registry.lookup(Core.CircuitBreaker.Registry, service) do
      [{pid, _}] -> Process.alive?(pid)
      [] -> false
    end
  end

  # ─────────────────────────────────────────────────────────────
  # GenServer Implementation
  # ─────────────────────────────────────────────────────────────

  @impl true
  def init(opts) do
    service = Keyword.fetch!(opts, :service)

    state = %__MODULE__{
      service: service,
      failure_threshold: Keyword.get(opts, :failure_threshold, @default_failure_threshold),
      success_threshold: Keyword.get(opts, :success_threshold, @default_success_threshold),
      timeout_ms: Keyword.get(opts, :timeout_ms, @default_timeout_ms)
    }

    {:ok, state}
  end

  @impl true
  def handle_call({:call, fun}, _from, state) do
    case state.state do
      :open ->
        if should_attempt_reset?(state) do
          # Transition to half-open and try
          execute_in_half_open(fun, %{state | state: :half_open, successes: 0})
        else
          {:reply, {:error, :circuit_open}, state}
        end

      :half_open ->
        execute_in_half_open(fun, state)

      :closed ->
        execute_in_closed(fun, state)
    end
  end

  @impl true
  def handle_call(:get_state, _from, state) do
    {:reply, state.state, state}
  end

  @impl true
  def handle_call(:status, _from, state) do
    status = %{
      service: state.service,
      state: state.state,
      failures: state.failures,
      successes: state.successes,
      last_error: state.last_error,
      last_failure_time: format_failure_time(state.last_failure_time),
      failure_threshold: state.failure_threshold,
      success_threshold: state.success_threshold,
      timeout_ms: state.timeout_ms
    }

    {:reply, status, state}
  end

  @impl true
  def handle_cast(:reset, state) do
    Logger.info("CircuitBreaker: #{state.service} manually reset to closed")

    new_state = %{state | state: :closed, failures: 0, successes: 0}
    {:noreply, new_state}
  end

  @impl true
  def handle_cast(:trip, state) do
    Logger.warning("CircuitBreaker: #{state.service} manually tripped to open")

    new_state = %{state | state: :open, last_failure_time: System.monotonic_time(:millisecond)}
    {:noreply, new_state}
  end

  # ─────────────────────────────────────────────────────────────
  # State Transitions
  # ─────────────────────────────────────────────────────────────

  defp execute_in_closed(fun, state) do
    case safe_execute(fun) do
      {:ok, result} ->
        # Success - reset failure count
        {:reply, {:ok, result}, %{state | failures: 0}}

      {:error, reason} = error ->
        new_failures = state.failures + 1

        new_state =
          if new_failures >= state.failure_threshold do
            Logger.warning(
              "CircuitBreaker: #{state.service} opened after #{new_failures} failures: #{inspect(reason)}"
            )

            %{
              state
              | state: :open,
                failures: new_failures,
                last_failure_time: System.monotonic_time(:millisecond),
                last_error: reason
            }
          else
            %{state | failures: new_failures, last_error: reason}
          end

        {:reply, error, new_state}
    end
  end

  defp execute_in_half_open(fun, state) do
    case safe_execute(fun) do
      {:ok, result} ->
        new_successes = state.successes + 1

        new_state =
          if new_successes >= state.success_threshold do
            Logger.info("CircuitBreaker: #{state.service} closed after #{new_successes} successes")

            %{state | state: :closed, failures: 0, successes: 0}
          else
            %{state | successes: new_successes}
          end

        {:reply, {:ok, result}, new_state}

      {:error, reason} = error ->
        Logger.warning("CircuitBreaker: #{state.service} re-opened after failure in half-open")

        new_state = %{
          state
          | state: :open,
            failures: state.failures + 1,
            successes: 0,
            last_failure_time: System.monotonic_time(:millisecond),
            last_error: reason
        }

        {:reply, error, new_state}
    end
  end

  @call_timeout_ms 15_000

  defp safe_execute(fun) do
    # Wrap in a function that catches exceptions inside the task,
    # so they don't propagate as exits to the GenServer.
    wrapped = fn ->
      try do
        fun.()
      rescue
        e -> {:error, {:exception, Exception.message(e)}}
      catch
        :exit, reason -> {:error, {:exit, reason}}
      end
    end

    task = Task.async(wrapped)

    case Task.yield(task, @call_timeout_ms) || Task.shutdown(task) do
      {:ok, result} -> result
      {:exit, reason} -> {:error, {:exit, reason}}
      nil -> {:error, :call_timeout}
    end
  end

  defp should_attempt_reset?(%{last_failure_time: nil}), do: true

  defp should_attempt_reset?(state) do
    now = System.monotonic_time(:millisecond)
    now - state.last_failure_time >= state.timeout_ms
  end

  defp format_failure_time(nil), do: nil

  defp format_failure_time(monotonic_time) do
    # Convert from monotonic to wall clock (approximate)
    elapsed_ms = System.monotonic_time(:millisecond) - monotonic_time
    DateTime.add(DateTime.utc_now(), -elapsed_ms, :millisecond)
  end

  defp via(service) do
    {:via, Registry, {Core.CircuitBreaker.Registry, service}}
  end
end
