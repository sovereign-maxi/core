defmodule Core.StateRecovery do
  @moduledoc """
  Recovers state from snapshot + event replay.

  Combines `Core.StateSnapshot` and `Core.Events.Replayer` to provide
  efficient state recovery on application startup.

  ## Recovery Strategy

  1. Load the most recent snapshot (if any)
  2. Replay events from snapshot sequence onwards
  3. Return recovered state and current sequence

  ## Usage

      # Define a reducer for applying events to state
      reducer = fn event, state ->
        MyApp.Reducer.apply(event, state)
      end

      # Recover state on startup
      {:ok, state, sequence} = Core.StateRecovery.recover(
        "data/events.jsonl",
        "data/snapshots",
        reducer,
        %MyApp.State{}
      )

      # Start processing from recovered state
      MyApp.start(state, sequence)

  ## Snapshot Schedule

  After recovery, consider creating periodic snapshots:

      if rem(current_sequence, 10_000) == 0 do
        snapshot = Core.StateSnapshot.create(state, current_sequence)
        Core.StateSnapshot.save(snapshot, snapshots_dir)
        Core.StateSnapshot.cleanup(snapshots_dir, 5)  # Keep last 5
      end
  """

  alias Core.{Events.Consistency, Events.Replayer, StateSnapshot}

  @doc """
  Recovers state from most recent snapshot + event replay.

  ## Parameters

  - `events_path` - Path to the JSONL event file
  - `snapshots_dir` - Directory containing snapshots
  - `reducer` - Function `(event, state) -> new_state`
  - `default_state` - Initial state if no events exist

  ## Options

  - `:verify_snapshot` - Verify snapshot checksum (default: true)
  - `:registry` - Custom event type registry module

  ## Returns

  - `{:ok, state, sequence}` - Recovered state and current sequence
  - `{:error, term()}` - Recovery failed

  ## Examples

      {:ok, state, seq} = Core.StateRecovery.recover(
        "events.jsonl",
        "snapshots/",
        &MyApp.reduce/2,
        %{}
      )
  """
  @spec recover(Path.t(), Path.t(), (struct(), any() -> any()), any(), keyword()) ::
          {:ok, any(), non_neg_integer()} | {:error, term()}
  def recover(events_path, snapshots_dir, reducer, default_state, opts \\ []) do
    verify = Keyword.get(opts, :verify_snapshot, true)

    case load_snapshot(snapshots_dir, verify) do
      {:ok, snapshot} ->
        # Replay from snapshot sequence onwards
        replay_opts = Keyword.take(opts, [:registry])

        case Replayer.replay_from(
               events_path,
               snapshot.sequence + 1,
               reducer,
               snapshot.state,
               replay_opts
             ) do
          {:ok, state} ->
            sequence = current_sequence(events_path)
            {:ok, state, sequence}

          {:error, reason} ->
            {:error, {:replay_failed, reason}}
        end

      {:error, :no_snapshot} ->
        # Full replay from beginning
        recover_full(events_path, reducer, default_state, opts)

      {:error, reason} ->
        {:error, {:snapshot_load_failed, reason}}
    end
  end

  @doc """
  Recovers state with full event replay (no snapshot).

  Use when snapshots are unavailable or corrupted.

  ## Examples

      {:ok, state, seq} = Core.StateRecovery.recover_full(
        "events.jsonl",
        &MyApp.reduce/2,
        %{}
      )
  """
  @spec recover_full(Path.t(), (struct(), any() -> any()), any(), keyword()) ::
          {:ok, any(), non_neg_integer()} | {:error, term()}
  def recover_full(events_path, reducer, default_state, opts \\ []) do
    replay_opts = Keyword.take(opts, [:registry])

    case File.exists?(events_path) do
      true ->
        case Replayer.replay(events_path, reducer, default_state, replay_opts) do
          {:ok, state} ->
            sequence = current_sequence(events_path)
            {:ok, state, sequence}

          {:error, reason} ->
            {:error, {:replay_failed, reason}}
        end

      false ->
        # No events file - start fresh
        {:ok, default_state, 0}
    end
  end

  @doc """
  Recovers state using streaming replay for large event files.

  Processes events one at a time without loading all into memory.

  ## Examples

      {:ok, state, seq, count} = Core.StateRecovery.recover_streaming(
        "events.jsonl",
        "snapshots/",
        &MyApp.reduce/2,
        %{}
      )
  """
  @spec recover_streaming(Path.t(), Path.t(), (struct(), any() -> any()), any(), keyword()) ::
          {:ok, any(), non_neg_integer(), non_neg_integer()} | {:error, term()}
  def recover_streaming(events_path, snapshots_dir, reducer, default_state, opts \\ []) do
    verify = Keyword.get(opts, :verify_snapshot, true)

    case load_snapshot(snapshots_dir, verify) do
      {:ok, snapshot} ->
        # Stream replay from snapshot
        stream_from_snapshot(events_path, snapshot, reducer, opts)

      {:error, :no_snapshot} ->
        # Full streaming replay
        case Replayer.replay_stream(events_path, reducer, default_state, opts) do
          {:ok, state, count} ->
            {:ok, state, count, count}

          {:error, reason} ->
            {:error, {:replay_failed, reason}}
        end

      {:error, reason} ->
        {:error, {:snapshot_load_failed, reason}}
    end
  end

  @doc """
  Verifies recovery would succeed without actually recovering.

  Checks:
  - Event file exists and is readable
  - Snapshot (if present) is valid
  - Event types are known

  ## Examples

      :ok = Core.StateRecovery.verify_recoverable("events.jsonl", "snapshots/")

      {:error, {:unknown_type, "OldEvent"}} = Core.StateRecovery.verify_recoverable(...)
  """
  @spec verify_recoverable(Path.t(), Path.t(), keyword()) :: :ok | {:error, term()}
  def verify_recoverable(events_path, snapshots_dir, opts \\ []) do
    with :ok <- verify_events_file(events_path),
         :ok <- verify_snapshot_dir(snapshots_dir) do
      verify_event_types(events_path, opts)
    end
  end

  @doc """
  Gets recovery status information.

  Returns details about what would be recovered.

  ## Examples

      status = Core.StateRecovery.status("events.jsonl", "snapshots/")
      # %{
      #   event_count: 5000,
      #   snapshot_sequence: 4000,
      #   events_to_replay: 1000,
      #   snapshots: [%{sequence: 4000, ...}, %{sequence: 3000, ...}]
      # }
  """
  @spec status(Path.t(), Path.t()) :: map()
  def status(events_path, snapshots_dir) do
    event_count = Consistency.count_events(events_path)
    snapshots = StateSnapshot.list(snapshots_dir)
    latest_snapshot = List.first(snapshots)

    snapshot_sequence =
      if latest_snapshot do
        latest_snapshot.sequence
      else
        0
      end

    %{
      event_count: event_count,
      snapshot_sequence: snapshot_sequence,
      events_to_replay: max(0, event_count - snapshot_sequence),
      snapshot_count: length(snapshots),
      snapshots: snapshots
    }
  end

  # ─────────────────────────────────────────────────────────────
  # Private Functions
  # ─────────────────────────────────────────────────────────────

  defp load_snapshot(snapshots_dir, verify) do
    case StateSnapshot.load_latest(snapshots_dir) do
      {:ok, snapshot} when verify ->
        if StateSnapshot.verify(snapshot) do
          {:ok, snapshot}
        else
          {:error, :checksum_mismatch}
        end

      {:ok, snapshot} ->
        {:ok, snapshot}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp stream_from_snapshot(events_path, snapshot, reducer, opts) do
    # Create a wrapper reducer that only applies events after snapshot sequence
    from_seq = snapshot.sequence + 1

    wrapper_reducer = fn event, {state, count, applied} ->
      seq = Map.get(event, :__seq__, 0)

      if seq >= from_seq do
        {reducer.(event, state), count + 1, applied + 1}
      else
        {state, count + 1, applied}
      end
    end

    case Replayer.replay_stream(events_path, wrapper_reducer, {snapshot.state, 0, 0}, opts) do
      {:ok, {state, total, applied}, _} ->
        {:ok, state, snapshot.sequence + applied, total}

      {:error, reason} ->
        {:error, {:replay_failed, reason}}
    end
  end

  defp current_sequence(events_path) do
    Consistency.count_events(events_path)
  end

  defp verify_events_file(path) do
    if File.exists?(path) do
      case File.stat(path) do
        {:ok, %{access: access}} when access in [:read, :read_write] ->
          :ok

        {:ok, _} ->
          {:error, :events_file_not_readable}

        {:error, reason} ->
          {:error, {:events_file_error, reason}}
      end
    else
      # No events file is OK - fresh start
      :ok
    end
  end

  defp verify_snapshot_dir(dir) do
    case File.stat(dir) do
      {:ok, %{type: :directory}} ->
        :ok

      {:ok, _} ->
        {:error, :snapshots_path_not_directory}

      {:error, :enoent} ->
        # No snapshots dir is OK
        :ok

      {:error, reason} ->
        {:error, {:snapshots_dir_error, reason}}
    end
  end

  defp verify_event_types(path, opts) do
    if File.exists?(path) do
      Consistency.verify_types(path, opts)
    else
      :ok
    end
  end
end
