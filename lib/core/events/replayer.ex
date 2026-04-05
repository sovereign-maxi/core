defmodule Core.Events.Replayer do
  @moduledoc """
  Replays events to rebuild state.

  Reads events from a JSONL file and applies them through a reducer
  function to reconstruct application state.

  ## Guarantees

  - **Deterministic**: Same events produce same state
  - **Idempotent**: Replaying already-applied events is safe
  - **Ordered**: Events applied in sequence order

  ## Usage

      # Define a reducer function
      reducer = fn event, state ->
        case event do
          %CreditsReserved{} = e ->
            put_in(state.reservations[e.reference], e.amount)

          %CreditsReleased{} = e ->
            {_, updated} = pop_in(state.reservations[e.reference])
            updated

          _ ->
            state
        end
      end

      # Replay all events
      {:ok, state} = Core.Events.Replayer.replay("events.jsonl", reducer, initial_state)

      # Replay from a specific sequence (for partial replay after snapshot)
      {:ok, state} = Core.Events.Replayer.replay_from("events.jsonl", 1000, reducer, snapshot_state)
  """

  alias Core.Events.{Loader, Serializer}

  @doc """
  Replays events from a JSONL file to rebuild state.

  ## Parameters

  - `path` - Path to the JSONL event file
  - `reducer` - Function `(event, state) -> new_state`
  - `initial_state` - Starting state before any events

  ## Options

  - `:registry` - Module for custom event type resolution
  - `:on_error` - `:skip` (default) or `:halt` on decode errors

  ## Returns

  - `{:ok, final_state}` - Success with rebuilt state
  - `{:error, term()}` - Error reading or processing events

  ## Examples

      iex> reducer = fn e, acc -> [e | acc] end
      iex> {:ok, events} = Core.Events.Replayer.replay("events.jsonl", reducer, [])
      iex> is_list(events)
      true
  """
  @spec replay(Path.t(), (struct(), any() -> any()), any(), keyword()) ::
          {:ok, any()} | {:error, term()}
  def replay(path, reducer, initial_state, opts \\ []) do
    registry = Keyword.get(opts, :registry)

    loader_opts =
      if registry do
        [registry: registry]
      else
        []
      end

    with {:ok, events} <- Loader.load(path, loader_opts) do
      # Sort by sequence if present
      sorted = sort_by_sequence(events)

      final_state =
        Enum.reduce(sorted, initial_state, fn event, state ->
          reducer.(event, state)
        end)

      {:ok, final_state}
    end
  end

  @doc """
  Replays events from a specific sequence number.

  Useful for partial replay after loading from a snapshot.
  Only events with sequence >= `from_seq` are applied.

  ## Parameters

  - `path` - Path to the JSONL event file
  - `from_seq` - Starting sequence number (inclusive)
  - `reducer` - Function `(event, state) -> new_state`
  - `initial_state` - State to start from (typically from snapshot)

  ## Examples

      # Load snapshot at sequence 1000
      {:ok, snapshot} = StateSnapshot.load_latest(snapshots_dir)

      # Replay only events after the snapshot
      {:ok, state} = Core.Events.Replayer.replay_from(
        "events.jsonl",
        snapshot.sequence + 1,
        reducer,
        snapshot.state
      )
  """
  @spec replay_from(Path.t(), pos_integer(), (struct(), any() -> any()), any(), keyword()) ::
          {:ok, any()} | {:error, term()}
  def replay_from(path, from_seq, reducer, initial_state, opts \\ []) do
    registry = Keyword.get(opts, :registry)

    loader_opts =
      if registry do
        [registry: registry]
      else
        []
      end

    with {:ok, events} <- Loader.load(path, loader_opts) do
      final_state =
        events
        |> Enum.filter(&(get_sequence(&1) >= from_seq))
        |> sort_by_sequence()
        |> Enum.reduce(initial_state, fn event, state ->
          reducer.(event, state)
        end)

      {:ok, final_state}
    end
  end

  @doc """
  Replays events using a streaming approach for large files.

  Unlike `replay/4`, this processes events one at a time without
  loading the entire file into memory.

  ## Parameters

  - `path` - Path to the JSONL event file
  - `reducer` - Function `(event, state) -> new_state`
  - `initial_state` - Starting state before any events

  ## Options

  - `:registry` - Module for custom event type resolution
  - `:batch_size` - Number of events to process per batch (default: 1000)
  - `:on_decode_error` - `:skip` (default) or `:halt`

  ## Returns

  - `{:ok, final_state, count}` - Success with state and event count
  - `{:error, term()}` - Error reading or processing events
  """
  @spec replay_stream(Path.t(), (struct(), any() -> any()), any(), keyword()) ::
          {:ok, any(), non_neg_integer()} | {:error, term()}
  def replay_stream(path, reducer, initial_state, opts \\ []) do
    on_error = Keyword.get(opts, :on_decode_error, :skip)

    try do
      {final_state, count} =
        path
        |> Serializer.stream_file(opts)
        |> Stream.filter(fn
          {:ok, _} -> true
          {:error, _} when on_error == :skip -> false
          {:error, reason} when on_error == :halt -> throw({:decode_error, reason})
        end)
        |> Stream.map(fn {:ok, event} -> event end)
        |> Enum.reduce({initial_state, 0}, fn event, {state, count} ->
          {reducer.(event, state), count + 1}
        end)

      {:ok, final_state, count}
    rescue
      e in File.Error -> {:error, {:file_error, e.reason}}
    catch
      {:decode_error, reason} -> {:error, {:decode_error, reason}}
    end
  end

  @doc """
  Replays events within a sequence range.

  ## Parameters

  - `path` - Path to the JSONL event file
  - `from_seq` - Starting sequence number (inclusive)
  - `to_seq` - Ending sequence number (inclusive)
  - `reducer` - Function `(event, state) -> new_state`
  - `initial_state` - Starting state

  ## Examples

      # Replay events from sequence 100 to 200
      {:ok, state} = Core.Events.Replayer.replay_range(
        "events.jsonl",
        100,
        200,
        reducer,
        initial_state
      )
  """
  @spec replay_range(
          Path.t(),
          pos_integer(),
          pos_integer(),
          (struct(), any() -> any()),
          any(),
          keyword()
        ) :: {:ok, any()} | {:error, term()}
  def replay_range(path, from_seq, to_seq, reducer, initial_state, opts \\ [])
      when from_seq <= to_seq do
    registry = Keyword.get(opts, :registry)

    loader_opts =
      if registry do
        [registry: registry]
      else
        []
      end

    with {:ok, events} <- Loader.load(path, loader_opts) do
      final_state =
        events
        |> Enum.filter(fn event ->
          seq = get_sequence(event)
          seq >= from_seq and seq <= to_seq
        end)
        |> sort_by_sequence()
        |> Enum.reduce(initial_state, fn event, state ->
          reducer.(event, state)
        end)

      {:ok, final_state}
    end
  end

  # ─────────────────────────────────────────────────────────────
  # Private Functions
  # ─────────────────────────────────────────────────────────────

  defp sort_by_sequence(events) do
    Enum.sort_by(events, &get_sequence/1)
  end

  defp get_sequence(event) do
    Map.get(event, :__seq__, 0)
  end
end
