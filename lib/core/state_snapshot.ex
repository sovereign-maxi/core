defmodule Core.StateSnapshot do
  @moduledoc """
  State snapshots for faster recovery.

  ## Format

  Snapshots are stored as binary Erlang terms with a checksum for
  integrity verification:

      snapshot_<sequence>.bin
  """

  @enforce_keys [:state, :sequence, :checksum, :timestamp]
  defstruct [:state, :sequence, :checksum, :timestamp, :metadata]

  require Logger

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
  """
  @spec save(t(), Path.t()) :: :ok | {:error, term()}
  def save(%__MODULE__{} = snapshot, dir) do
    File.mkdir_p!(dir)

    filename = "snapshot_#{snapshot.sequence}.bin"
    path = Path.join(dir, filename)
    tmp_path = path <> ".tmp"

    data = :erlang.term_to_binary(snapshot)

    # Write-then-rename: a crash mid-write must not leave a torn
    # snapshot behind for load_latest/1 to find.
    case File.write(tmp_path, data) do
      :ok ->
        case File.rename(tmp_path, path) do
          :ok ->
            :ok

          {:error, reason} ->
            File.rm(tmp_path)
            {:error, {:rename_failed, reason}}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc "Loads a specific snapshot file."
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
  """
  @spec load_latest(Path.t()) :: {:ok, t()} | {:error, :no_snapshot | term()}
  def load_latest(dir) do
    case File.ls(dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&snapshot_file?/1)
        |> Enum.sort_by(&extract_sequence/1, :desc)
        |> Enum.map(&Path.join(dir, &1))
        |> first_valid_snapshot()

      {:error, :enoent} ->
        {:error, :no_snapshot}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp first_valid_snapshot(paths) do
    Enum.find_value(paths, {:error, :no_snapshot}, fn path ->
      case load(path) do
        {:ok, snapshot} ->
          {:ok, snapshot}

        {:error, reason} ->
          # Corrupt snapshot — fall back to the next-oldest valid one
          # rather than failing the boot.
          Logger.warning("StateSnapshot: skipping corrupt snapshot #{path}: #{inspect(reason)}")

          nil
      end
    end)
  end

  @doc "Lists all snapshots in a directory, sorted by sequence (newest first)."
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

  @doc "Verifies a snapshot's integrity using its checksum."
  @spec verify(t()) :: boolean()
  def verify(%__MODULE__{state: state, checksum: checksum}) do
    serialized = :erlang.term_to_binary(state)
    compute_checksum(serialized) == checksum
  end

  @doc "Deletes a snapshot file."
  @spec delete(Path.t()) :: :ok | {:error, term()}
  def delete(path) do
    File.rm(path)
  end

  @doc """
  Cleans up old snapshots, keeping only the most recent N.

  ## Parameters

  - `dir` - Directory containing snapshots
  - `keep_count` - Number of recent snapshots to keep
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
