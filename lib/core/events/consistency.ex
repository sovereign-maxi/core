defmodule Core.Events.Consistency do
  @moduledoc """
  Validates event log consistency.

  Provides functions to verify the integrity of event logs:
  - Sequence number continuity (no gaps)
  - Timestamp monotonicity (events in time order)
  - Type validity (all events decode to known types)

  ## Usage

      # Verify no gaps in sequence numbers
      :ok = Core.Events.Consistency.verify_sequence("events.jsonl")

      # Check timestamp ordering (soft check - returns warnings)
      case Core.Events.Consistency.verify_timestamps("events.jsonl") do
        :ok -> IO.puts("All timestamps in order")
        {:warning, issues} -> IO.inspect(issues, label: "Out-of-order events")
      end

      # Verify all event types are known
      :ok = Core.Events.Consistency.verify_types("events.jsonl")
  """

  alias Core.Events.Serializer

  @doc """
  Verifies no gaps in sequence numbers.

  Sequence numbers should be consecutive starting from 1.
  Returns an error with the position where a gap was detected.

  ## Examples

      iex> Core.Events.Consistency.verify_sequence("events.jsonl")
      :ok

      iex> Core.Events.Consistency.verify_sequence("corrupted.jsonl")
      {:error, {:gap_at, 42}}
  """
  @spec verify_sequence(Path.t(), keyword()) ::
          :ok
          | {:error, {:gap_at, pos_integer()}}
          | {:error, {:missing_start, keyword()}}
  def verify_sequence(path, opts \\ []) do
    with {:ok, events} <- Serializer.decode_file(path, opts) do
      sequences =
        events
        |> Enum.map(&get_sequence/1)
        |> Enum.reject(&(&1 == 0))
        |> Enum.sort()

      start_from = Keyword.get(opts, :expect_start_at)

      case sequences do
        [] ->
          :ok

        [first | _] = seqs ->
          check_sequence_start(seqs, first, start_from)
      end
    end
  end

  @doc """
  Verifies timestamps are monotonically increasing.

  This is a soft check - timestamps being out of order doesn't
  necessarily indicate corruption, but may warrant investigation.

  Returns `:ok` if all timestamps are in order, or `{:warning, list}`
  with details of any out-of-order events.

  ## Examples

      iex> Core.Events.Consistency.verify_timestamps("events.jsonl")
      :ok

      iex> Core.Events.Consistency.verify_timestamps("unordered.jsonl")
      {:warning, [{5, ~U[2026-02-11 10:00:00Z]}, {8, ~U[2026-02-11 09:59:00Z]}]}
  """
  @spec verify_timestamps(Path.t(), keyword()) ::
          :ok | {:warning, [{pos_integer(), DateTime.t()}]} | {:error, term()}
  def verify_timestamps(path, opts \\ []) do
    with {:ok, events} <- Serializer.decode_file(path, opts) do
      out_of_order =
        events
        |> Enum.with_index(1)
        |> Enum.chunk_every(2, 1, :discard)
        |> Enum.filter(fn [{e1, _}, {e2, _}] ->
          ts1 = Map.get(e1, :timestamp)
          ts2 = Map.get(e2, :timestamp)

          # Only compare if both have valid DateTime timestamps
          is_struct(ts1, DateTime) && is_struct(ts2, DateTime) &&
            DateTime.compare(ts1, ts2) == :gt
        end)
        |> Enum.map(fn [{_, _}, {e, idx}] ->
          {idx, Map.get(e, :timestamp)}
        end)

      if Enum.empty?(out_of_order) do
        :ok
      else
        {:warning, out_of_order}
      end
    end
  end

  @doc """
  Verifies all event types in the file are known (can be decoded).

  Returns an error with the first unknown type encountered.

  ## Options

  - `:registry` - Custom event type registry module

  ## Examples

      iex> Core.Events.Consistency.verify_types("events.jsonl")
      :ok

      iex> Core.Events.Consistency.verify_types("bad_types.jsonl")
      {:error, {:unknown_type, "MyApp.Events.DeletedEvent"}}
  """
  @spec verify_types(Path.t(), keyword()) :: :ok | {:error, {:unknown_type, String.t()}}
  def verify_types(path, opts \\ []) do
    path
    |> File.stream!()
    |> Stream.map(&String.trim/1)
    |> Stream.reject(&(&1 == ""))
    |> Stream.map(&Jason.decode/1)
    |> Enum.reduce_while(:ok, fn
      {:ok, %{"_type" => type}}, :ok ->
        case resolve_module(type, opts) do
          {:ok, _module} -> {:cont, :ok}
          {:error, _} -> {:halt, {:error, {:unknown_type, type}}}
        end

      {:ok, _}, :ok ->
        {:halt, {:error, {:unknown_type, "<missing _type>"}}}

      {:error, _}, :ok ->
        # JSON decode error - not a type issue
        {:cont, :ok}
    end)
  rescue
    e in File.Error -> {:error, {:file_error, e.reason}}
  end

  @doc """
  Verifies file checksum matches expected value.

  Useful for verifying file integrity after transfer or storage.

  ## Options

  - `:algorithm` - Hash algorithm (`:sha256`, `:sha`, `:md5`). Default: `:sha256`

  ## Examples

      iex> checksum = Core.Events.Consistency.compute_checksum("events.jsonl")
      iex> Core.Events.Consistency.verify_checksum("events.jsonl", checksum)
      :ok

      iex> Core.Events.Consistency.verify_checksum("events.jsonl", "wrong")
      {:error, :checksum_mismatch}
  """
  @spec verify_checksum(Path.t(), String.t(), keyword()) :: :ok | {:error, :checksum_mismatch}
  def verify_checksum(path, expected_checksum, opts \\ []) do
    actual = compute_checksum(path, opts)

    if actual == expected_checksum do
      :ok
    else
      {:error, :checksum_mismatch}
    end
  end

  @doc """
  Computes a checksum for the event file.

  ## Options

  - `:algorithm` - Hash algorithm (`:sha256`, `:sha`, `:md5`). Default: `:sha256`

  ## Examples

      iex> checksum = Core.Events.Consistency.compute_checksum("events.jsonl")
      iex> String.length(checksum) == 64
      true
  """
  @spec compute_checksum(Path.t(), keyword()) :: String.t()
  def compute_checksum(path, opts \\ []) do
    algorithm = Keyword.get(opts, :algorithm, :sha256)

    hash_state = :crypto.hash_init(algorithm)

    final_state =
      path
      |> File.stream!(65_536)
      |> Enum.reduce(hash_state, fn chunk, state ->
        :crypto.hash_update(state, chunk)
      end)

    :crypto.hash_final(final_state)
    |> Base.encode16(case: :lower)
  end

  @doc """
  Runs all consistency checks on an event file.

  Returns a summary of all checks performed.

  ## Examples

      iex> Core.Events.Consistency.verify_all("events.jsonl")
      %{
        sequence: :ok,
        timestamps: :ok,
        types: :ok,
        event_count: 1234
      }
  """
  @spec verify_all(Path.t(), keyword()) :: map()
  def verify_all(path, opts \\ []) do
    %{
      sequence: verify_sequence(path, opts),
      timestamps: verify_timestamps(path, opts),
      types: verify_types(path, opts),
      event_count: count_events(path)
    }
  end

  @doc """
  Counts the number of events in a file.

  ## Examples

      iex> Core.Events.Consistency.count_events("events.jsonl")
      1234
  """
  @spec count_events(Path.t()) :: non_neg_integer()
  def count_events(path) do
    path
    |> File.stream!()
    |> Stream.map(&String.trim/1)
    |> Stream.reject(&(&1 == ""))
    |> Enum.count()
  rescue
    _ -> 0
  end

  @doc """
  Gets the last sequence number in the file.

  Returns 0 if no sequences are present.
  """
  @spec last_sequence(Path.t(), keyword()) :: non_neg_integer()
  def last_sequence(path, opts \\ []) do
    case Serializer.decode_file(path, opts) do
      {:ok, events} ->
        events
        |> Enum.map(&get_sequence/1)
        |> Enum.max(fn -> 0 end)

      {:error, _} ->
        0
    end
  end

  # ─────────────────────────────────────────────────────────────
  # Private Functions
  # ─────────────────────────────────────────────────────────────

  defp check_sequence_start(seqs, first, start_from) do
    if start_from != nil and first != start_from do
      {:error, {:missing_start, expected: start_from, found: first}}
    else
      check_sequence_continuity(seqs, first)
    end
  end

  defp get_sequence(event) do
    Map.get(event, :__seq__) || 0
  end

  defp check_sequence_continuity([], _expected), do: :ok

  defp check_sequence_continuity([seq | rest], expected) do
    if seq == expected do
      check_sequence_continuity(rest, expected + 1)
    else
      {:error, {:gap_at, expected}}
    end
  end

  defp resolve_module(type_string, opts) do
    registry = Keyword.get(opts, :registry)

    if registry && function_exported?(registry, :module_for_type, 1) do
      case registry.module_for_type(type_string) do
        {:ok, module} -> {:ok, module}
        :error -> resolve_module_direct(type_string)
      end
    else
      resolve_module_direct(type_string)
    end
  end

  defp resolve_module_direct(type_string) do
    parts = String.split(type_string, ".")

    case safe_module_concat(parts) do
      {:ok, module} ->
        if function_exported?(module, :__struct__, 0) do
          {:ok, module}
        else
          {:error, {:unknown_type, type_string}}
        end

      :error ->
        {:error, {:unknown_type, type_string}}
    end
  end

  defp safe_module_concat(parts) do
    atoms =
      Enum.reduce_while(parts, [], fn part, acc ->
        try do
          {:cont, [String.to_existing_atom(part) | acc]}
        rescue
          ArgumentError -> {:halt, :error}
        end
      end)

    case atoms do
      :error -> :error
      atom_list -> {:ok, Module.concat(Enum.reverse(atom_list))}
    end
  end
end
