defmodule Core.StateSnapshot do
  @moduledoc """
  State snapshots for faster recovery.

  Periodically saves application state to disk so that full event
  replay isn't necessary on startup. Recovery loads the latest
  snapshot and only replays events since that point.

  ## Format

  Snapshots are stored as binary Erlang terms with a checksum for
  integrity verification:

      snapshot_<sequence>.bin

  ## Usage

      # Create a snapshot
      snapshot = Core.StateSnapshot.create(my_state, current_sequence)

      # Save to disk
      :ok = Core.StateSnapshot.save(snapshot, "/path/to/snapshots")

      # Load latest on startup
      {:ok, snapshot} = Core.StateSnapshot.load_latest("/path/to/snapshots")

      # Verify integrity
      true = Core.StateSnapshot.verify(snapshot)

  ## Snapshot Interval

  Recommended to snapshot every 10,000-50,000 events, depending on:
  - State size
  - Acceptable recovery time
  - Storage constraints
  """

  @enforce_keys [:state, :sequence, :checksum, :timestamp]
  defstruct [:state, :sequence, :checksum, :timestamp, :metadata]

  @type t :: %__MODULE__{
          state: any(),
          sequence: pos_integer(),
          checksum: String.t(),
          timestamp: DateTime.t(),
          metadata: map() | nil
        }

  @doc """
  Creates a snapshot of current state.

  ## Parameters

  - `state` - Application state to snapshot
  - `sequence` - Event sequence number at time of snapshot

  ## Options

  - `:metadata` - Optional metadata map to store with snapshot

  ## Examples

      iex> snapshot = Core.StateSnapshot.create(%{balance: 5000}, 1234)
      iex> snapshot.sequence
      1234
  """
  @spec create(any(), pos_integer(), keyword()) :: t()
  def create(state, sequence, opts \\ []) do
    serialized = :erlang.term_to_binary(state)
    checksum = compute_checksum(serialized)

    %__MODULE__{
      state: state,
      sequence: sequence,
      checksum: checksum,
      timestamp: DateTime.utc_now(),
      metadata: Keyword.get(opts, :metadata)
    }
  end

  @doc """
  Saves a snapshot to disk.

  Creates the directory if it doesn't exist. Snapshot files are named
  `snapshot_<sequence>.bin`.

  ## Examples

      iex> snapshot = Core.StateSnapshot.create(state, 1234)
      iex> Core.StateSnapshot.save(snapshot, "/path/to/snapshots")
      :ok
  """
  @spec save(t(), Path.t()) :: :ok | {:error, term()}
  def save(%__MODULE__{} = snapshot, dir) do
    File.mkdir_p!(dir)

    filename = "snapshot_#{snapshot.sequence}.bin"
    path = Path.join(dir, filename)

    data = :erlang.term_to_binary(snapshot)

    case File.write(path, data) do
      :ok -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  @doc """
  Loads a specific snapshot file.

  ## Examples

      iex> {:ok, snapshot} = Core.StateSnapshot.load("/path/to/snapshot_1234.bin")
      iex> snapshot.sequence
      1234
  """
  @spec load(Path.t()) :: {:ok, t()} | {:error, term()}
  def load(path) do
    with {:ok, data} <- File.read(path) do
      # :safe prevents atom creation and arbitrary module instantiation
      snapshot = :erlang.binary_to_term(data, [:safe])

      if verify(snapshot) do
        {:ok, snapshot}
      else
        {:error, :checksum_mismatch}
      end
    end
  rescue
    ArgumentError -> {:error, :invalid_snapshot_format}
  end

  @doc """
  Loads the most recent snapshot from a directory.

  Snapshots are sorted by sequence number (extracted from filename)
  and the highest is returned.

  ## Examples

      iex> {:ok, snapshot} = Core.StateSnapshot.load_latest("/path/to/snapshots")
      iex> snapshot.sequence
      5000

      iex> Core.StateSnapshot.load_latest("/empty/dir")
      {:error, :no_snapshot}
  """
  @spec load_latest(Path.t()) :: {:ok, t()} | {:error, :no_snapshot | term()}
  def load_latest(dir) do
    case File.ls(dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&snapshot_file?/1)
        |> Enum.sort_by(&extract_sequence/1, :desc)
        |> List.first()
        |> case do
          nil -> {:error, :no_snapshot}
          file -> load(Path.join(dir, file))
        end

      {:error, :enoent} ->
        {:error, :no_snapshot}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Lists all snapshots in a directory, sorted by sequence (newest first).

  ## Examples

      iex> Core.StateSnapshot.list("/path/to/snapshots")
      [
        %{sequence: 5000, path: "/path/to/snapshots/snapshot_5000.bin", timestamp: ~U[...]},
        %{sequence: 4000, path: "/path/to/snapshots/snapshot_4000.bin", timestamp: ~U[...]}
      ]
  """
  @spec list(Path.t()) :: [map()]
  def list(dir) do
    case File.ls(dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&snapshot_file?/1)
        |> Enum.map(fn file ->
          path = Path.join(dir, file)

          %{
            sequence: extract_sequence(file),
            path: path,
            size: file_size(path),
            modified: file_modified(path)
          }
        end)
        |> Enum.sort_by(& &1.sequence, :desc)

      {:error, _} ->
        []
    end
  end

  @doc """
  Verifies a snapshot's integrity using its checksum.

  ## Examples

      iex> snapshot = Core.StateSnapshot.create(state, 1234)
      iex> Core.StateSnapshot.verify(snapshot)
      true
  """
  @spec verify(t()) :: boolean()
  def verify(%__MODULE__{state: state, checksum: checksum}) do
    serialized = :erlang.term_to_binary(state)
    compute_checksum(serialized) == checksum
  end

  @doc """
  Deletes a snapshot file.

  ## Examples

      iex> Core.StateSnapshot.delete("/path/to/snapshots/snapshot_1234.bin")
      :ok
  """
  @spec delete(Path.t()) :: :ok | {:error, term()}
  def delete(path) do
    File.rm(path)
  end

  @doc """
  Cleans up old snapshots, keeping only the most recent N.

  ## Parameters

  - `dir` - Directory containing snapshots
  - `keep_count` - Number of recent snapshots to keep

  ## Examples

      iex> Core.StateSnapshot.cleanup("/path/to/snapshots", 5)
      {:ok, 3}  # Deleted 3 old snapshots
  """
  @spec cleanup(Path.t(), pos_integer()) :: {:ok, non_neg_integer()} | {:error, term()}
  def cleanup(dir, keep_count) when keep_count > 0 do
    snapshots = list(dir)
    to_delete = Enum.drop(snapshots, keep_count)

    deleted_count =
      Enum.reduce(to_delete, 0, fn snapshot, count ->
        case delete(snapshot.path) do
          :ok -> count + 1
          {:error, _} -> count
        end
      end)

    {:ok, deleted_count}
  end

  # ─────────────────────────────────────────────────────────────
  # Private Functions
  # ─────────────────────────────────────────────────────────────

  defp snapshot_file?(filename) do
    String.starts_with?(filename, "snapshot_") and String.ends_with?(filename, ".bin")
  end

  defp compute_checksum(data) do
    :crypto.hash(:sha256, data)
    |> Base.encode16(case: :lower)
  end

  defp extract_sequence(filename) do
    case Regex.run(~r/snapshot_(\d+)\.bin/, filename) do
      [_, seq] -> String.to_integer(seq)
      _ -> 0
    end
  end

  defp file_size(path) do
    case File.stat(path) do
      {:ok, %{size: size}} -> size
      _ -> 0
    end
  end

  defp file_modified(path) do
    case File.stat(path) do
      {:ok, %{mtime: mtime}} ->
        mtime
        |> :calendar.datetime_to_gregorian_seconds()
        |> Kernel.-(:calendar.datetime_to_gregorian_seconds({{1970, 1, 1}, {0, 0, 0}}))
        |> DateTime.from_unix!()

      _ ->
        nil
    end
  end
end
