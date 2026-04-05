defmodule Core.Idempotency.Store do
  @moduledoc """
  Tracks processed idempotency keys to prevent duplicate processing.

  Uses ETS for fast, concurrent lookups with TTL-based expiration.

  ## Usage

  Apps should start this as part of their supervision tree:

      children = [
        {Core.Idempotency.Store, name: :my_idempotency_store, ttl_ms: :timer.hours(24)}
      ]

  Then use it to check/mark operations:

      case Core.Idempotency.Store.check_and_mark(:my_idempotency_store, key, result) do
        :ok ->
          # First time - process the event
          do_process(event)

        {:already_processed, previous_result} ->
          # Duplicate - return cached result or ignore
          previous_result
      end

  ## Options

  - `:name` - Required. The name to register the store under.
  - `:ttl_ms` - Time-to-live for keys in milliseconds. Default: 24 hours.
  - `:cleanup_interval_ms` - How often to run cleanup. Default: 60 seconds.
  """

  use GenServer

  @default_ttl_ms 24 * 60 * 60 * 1000
  @default_cleanup_interval_ms 60_000

  defstruct [:table, :ttl_ms, :cleanup_interval_ms]

  # ─────────────────────────────────────────────────────────────
  # Client API
  # ─────────────────────────────────────────────────────────────

  @doc """
  Starts the idempotency store.

  ## Options

  - `:name` - Required. The name to register under.
  - `:ttl_ms` - Key TTL in milliseconds (default: 24 hours)
  - `:cleanup_interval_ms` - Cleanup interval (default: 60 seconds)
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    name = Keyword.fetch!(opts, :name)
    GenServer.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Checks if a key was already processed. If not, marks it as processed.

  ## Returns

  - `:ok` - Key is new, now marked as processed
  - `{:already_processed, result}` - Key was already processed, returns stored result

  ## Examples

      iex> Core.Idempotency.Store.check_and_mark(:store, "deposit:abc123", :processed)
      :ok

      iex> Core.Idempotency.Store.check_and_mark(:store, "deposit:abc123", :processed)
      {:already_processed, :processed}
  """
  @spec check_and_mark(GenServer.server(), String.t(), term()) ::
          :ok | {:already_processed, term()}
  def check_and_mark(store, key, result \\ nil) do
    GenServer.call(store, {:check_and_mark, key, result})
  end

  @doc """
  Checks if a key has been processed without marking it.

  ## Examples

      iex> Core.Idempotency.Store.processed?(:store, "deposit:abc123")
      true
  """
  @spec processed?(GenServer.server(), String.t()) :: boolean()
  def processed?(store, key) do
    GenServer.call(store, {:processed?, key})
  end

  @doc """
  Gets the stored result for a processed key.

  ## Returns

  - `{:ok, result}` - Key was processed, returns stored result
  - `:not_found` - Key not found or expired

  ## Examples

      iex> Core.Idempotency.Store.get(:store, "deposit:abc123")
      {:ok, :processed}
  """
  @spec get(GenServer.server(), String.t()) :: {:ok, term()} | :not_found
  def get(store, key) do
    GenServer.call(store, {:get, key})
  end

  @doc """
  Manually removes a key from the store.

  Useful for testing or when you need to allow reprocessing.
  """
  @spec remove(GenServer.server(), String.t()) :: :ok
  def remove(store, key) do
    GenServer.call(store, {:remove, key})
  end

  @doc """
  Returns the number of keys currently stored.
  """
  @spec count(GenServer.server()) :: non_neg_integer()
  def count(store) do
    GenServer.call(store, :count)
  end

  @doc """
  Clears all keys from the store.

  Useful for testing.
  """
  @spec clear(GenServer.server()) :: :ok
  def clear(store) do
    GenServer.call(store, :clear)
  end

  # ─────────────────────────────────────────────────────────────
  # Server Callbacks
  # ─────────────────────────────────────────────────────────────

  @impl true
  def init(opts) do
    ttl_ms = Keyword.get(opts, :ttl_ms, @default_ttl_ms)
    cleanup_interval = Keyword.get(opts, :cleanup_interval_ms, @default_cleanup_interval_ms)

    table = :ets.new(__MODULE__, [:set, :protected, read_concurrency: true])

    state = %__MODULE__{
      table: table,
      ttl_ms: ttl_ms,
      cleanup_interval_ms: cleanup_interval
    }

    schedule_cleanup(cleanup_interval)

    {:ok, state}
  end

  @impl true
  def handle_call({:check_and_mark, key, result}, _from, state) do
    now = System.monotonic_time(:millisecond)
    expires_at = now + state.ttl_ms

    case :ets.lookup(state.table, key) do
      [{^key, prev_result, exp}] when exp > now ->
        {:reply, {:already_processed, prev_result}, state}

      _ ->
        # Either not found or expired - insert/update
        :ets.insert(state.table, {key, result, expires_at})
        {:reply, :ok, state}
    end
  end

  @impl true
  def handle_call({:processed?, key}, _from, state) do
    now = System.monotonic_time(:millisecond)

    result =
      case :ets.lookup(state.table, key) do
        [{^key, _result, exp}] when exp > now -> true
        _ -> false
      end

    {:reply, result, state}
  end

  @impl true
  def handle_call({:get, key}, _from, state) do
    now = System.monotonic_time(:millisecond)

    result =
      case :ets.lookup(state.table, key) do
        [{^key, result, exp}] when exp > now -> {:ok, result}
        _ -> :not_found
      end

    {:reply, result, state}
  end

  @impl true
  def handle_call({:remove, key}, _from, state) do
    :ets.delete(state.table, key)
    {:reply, :ok, state}
  end

  @impl true
  def handle_call(:count, _from, state) do
    {:reply, :ets.info(state.table, :size), state}
  end

  @impl true
  def handle_call(:clear, _from, state) do
    :ets.delete_all_objects(state.table)
    {:reply, :ok, state}
  end

  @impl true
  def handle_info(:cleanup, state) do
    now = System.monotonic_time(:millisecond)

    # Delete expired entries
    :ets.select_delete(state.table, [
      {{:_, :_, :"$1"}, [{:<, :"$1", now}], [true]}
    ])

    schedule_cleanup(state.cleanup_interval_ms)

    {:noreply, state}
  end

  defp schedule_cleanup(interval_ms) do
    Process.send_after(self(), :cleanup, interval_ms)
  end
end
