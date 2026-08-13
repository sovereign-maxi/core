defmodule Core.Backup do
  @moduledoc """
  Event log backup and restore operations.

  ## Backup Format

  Backups are gzip-compressed JSONL files named:

      events_<ISO8601_timestamp>.jsonl.gz
  """

  # Maximum compressed file size to load (100 MB)
  @max_backup_read_bytes 100 * 1024 * 1024

  @doc """
  Creates a timestamped, compressed backup of an event log.

  ## Parameters

  - `events_path` - Path to the JSONL event file
  - `backup_dir` - Directory to store backups

  ## Returns

  - `{:ok, backup_path}` - Path to the created backup file
  - `{:error, term()}` - Error creating backup
  """
  @spec backup_events(Path.t(), Path.t()) :: {:ok, Path.t()} | {:error, term()}
  def backup_events(events_path, backup_dir) do
    with :ok <- validate_path(events_path),
         :ok <- validate_path(backup_dir),
         {:ok, content} <- File.read(events_path) do
      File.mkdir_p!(backup_dir)

      timestamp =
        DateTime.utc_now()
        |> DateTime.to_iso8601(:basic)
        |> String.replace(":", "")

      backup_name = "events_#{timestamp}.jsonl.gz"
      backup_path = Path.join(backup_dir, backup_name)

      compressed = :zlib.gzip(content)

      case File.write(backup_path, compressed) do
        :ok -> {:ok, backup_path}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @doc "Creates a backup with a custom prefix."
  @spec backup_events_with_prefix(Path.t(), Path.t(), String.t()) ::
          {:ok, Path.t()} | {:error, term()}
  def backup_events_with_prefix(events_path, backup_dir, prefix) do
    with :ok <- validate_path(events_path),
         :ok <- validate_path(backup_dir),
         {:ok, content} <- File.read(events_path) do
      File.mkdir_p!(backup_dir)

      timestamp =
        DateTime.utc_now()
        |> DateTime.to_iso8601(:basic)
        |> String.replace(":", "")

      backup_name = "#{prefix}_#{timestamp}.jsonl.gz"
      backup_path = Path.join(backup_dir, backup_name)

      compressed = :zlib.gzip(content)

      case File.write(backup_path, compressed) do
        :ok -> {:ok, backup_path}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @doc """
  Restores an event log from a compressed backup.

  **Warning**: This will overwrite the destination file.

  ## Parameters

  - `backup_path` - Path to the compressed backup file
  - `events_path` - Destination path for restored events

  ## Returns

  - `:ok` - Successfully restored
  - `{:error, term()}` - Error restoring
  """
  @spec restore_events(Path.t(), Path.t()) :: :ok | {:error, term()}
  def restore_events(backup_path, events_path) do
    with :ok <- validate_path(backup_path),
         :ok <- validate_path(events_path),
         :ok <- check_file_size(backup_path, @max_backup_read_bytes),
         {:ok, compressed} <- File.read(backup_path) do
      content = :zlib.gunzip(compressed)

      events_path |> Path.dirname() |> File.mkdir_p!()
      atomic_write(events_path, content)
    end
  rescue
    ErlangError -> {:error, :invalid_gzip}
  end

  defp atomic_write(path, content) do
    tmp_path = path <> ".tmp"

    with :ok <- File.write(tmp_path, content) do
      case File.rename(tmp_path, path) do
        :ok ->
          :ok

        {:error, reason} ->
          File.rm(tmp_path)
          {:error, {:rename_failed, reason}}
      end
    end
  end

  @doc """
  Lists all backups in a directory with metadata.

  Returns backups sorted by timestamp, newest first.
  """
  @spec list_backups(Path.t()) :: [map()]
  def list_backups(backup_dir) do
    validate_path!(backup_dir)

    case File.ls(backup_dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&backup_file?/1)
        |> Enum.map(fn file ->
          path = Path.join(backup_dir, file)

          %{
            path: path,
            filename: file,
            timestamp: extract_timestamp(file),
            size: file_size(path),
            compressed: String.ends_with?(file, ".gz")
          }
        end)
        # Files without a parseable timestamp aren't usable backups —
        # and sorting DateTime against nil would crash.
        |> Enum.reject(&is_nil(&1.timestamp))
        |> Enum.sort_by(& &1.timestamp, {:desc, DateTime})

      {:error, :enoent} ->
        []

      {:error, _} ->
        []
    end
  end

  @doc "Gets information about a specific backup."
  @spec backup_info(Path.t()) :: {:ok, map()} | {:error, term()}
  def backup_info(backup_path) do
    with :ok <- validate_path(backup_path),
         :ok <- check_file_size(backup_path, @max_backup_read_bytes),
         {:ok, compressed} <- File.read(backup_path) do
      content = :zlib.gunzip(compressed)

      event_count =
        content
        |> String.split("\n")
        |> Enum.count(&(&1 != ""))

      uncompressed_size = byte_size(content)
      compressed_size = byte_size(compressed)

      compression_ratio =
        if uncompressed_size > 0 do
          Float.round(compressed_size / uncompressed_size, 3)
        else
          0.0
        end

      {:ok,
       %{
         path: backup_path,
         filename: Path.basename(backup_path),
         size: compressed_size,
         uncompressed_size: uncompressed_size,
         compression_ratio: compression_ratio,
         event_count: event_count,
         timestamp: extract_timestamp(Path.basename(backup_path))
       }}
    end
  rescue
    ErlangError -> {:error, :invalid_gzip}
  end

  @doc """
  Removes old backups, keeping only the most recent N.

  ## Parameters

  - `backup_dir` - Directory containing backups
  - `keep_count` - Number of recent backups to keep

  ## Returns

  - `:ok` - Cleanup completed
  - `{:error, term()}` - Error during cleanup
  """
  @spec cleanup_old_backups(Path.t(), pos_integer()) :: :ok | {:error, term()}
  def cleanup_old_backups(backup_dir, keep_count) when keep_count > 0 do
    backups = list_backups(backup_dir)
    to_delete = Enum.drop(backups, keep_count)

    Enum.each(to_delete, fn backup ->
      File.rm(backup.path)
    end)

    :ok
  end

  @doc """
  Removes backups older than a specified age.

  ## Parameters

  - `backup_dir` - Directory containing backups
  - `max_age_days` - Maximum age in days
  """
  @spec cleanup_by_age(Path.t(), pos_integer()) :: :ok
  def cleanup_by_age(backup_dir, max_age_days) when max_age_days > 0 do
    cutoff = DateTime.add(DateTime.utc_now(), -max_age_days * 24 * 60 * 60, :second)

    list_backups(backup_dir)
    |> Enum.filter(fn backup ->
      backup.timestamp && DateTime.compare(backup.timestamp, cutoff) == :lt
    end)
    |> Enum.each(fn backup ->
      File.rm(backup.path)
    end)

    :ok
  end

  @doc "Verifies a backup can be read and decompressed."
  @spec verify(Path.t()) :: :ok | {:error, term()}
  def verify(backup_path) do
    with :ok <- validate_path(backup_path),
         :ok <- check_file_size(backup_path, @max_backup_read_bytes),
         {:ok, compressed} <- File.read(backup_path) do
      _content = :zlib.gunzip(compressed)
      :ok
    end
  rescue
    ErlangError -> {:error, :invalid_gzip}
  end

  @doc """
  Creates a full backup including events and snapshots.

  ## Parameters

  - `events_path` - Path to events file
  - `snapshots_dir` - Directory containing snapshots
  - `backup_dir` - Destination for backup

  ## Returns

  - `{:ok, %{events: path, snapshots: [paths]}}` - Backup paths
  - `{:error, term()}` - Error during backup
  """
  @spec backup_full(Path.t(), Path.t(), Path.t()) :: {:ok, map()} | {:error, term()}
  def backup_full(events_path, snapshots_dir, backup_dir) do
    validate_path!(events_path)
    validate_path!(snapshots_dir)
    validate_path!(backup_dir)
    File.mkdir_p!(backup_dir)

    timestamp =
      DateTime.utc_now()
      |> DateTime.to_iso8601(:basic)
      |> String.replace(":", "")

    # Backup events
    events_backup_path = Path.join(backup_dir, "events_#{timestamp}.jsonl.gz")

    with {:ok, events_content} <- File.read(events_path),
         :ok <- File.write(events_backup_path, :zlib.gzip(events_content)) do
      snapshot_backups = copy_snapshots(snapshots_dir, backup_dir, timestamp)
      {:ok, %{events: events_backup_path, snapshots: snapshot_backups, timestamp: timestamp}}
    end
  end

  defp copy_snapshots(snapshots_dir, backup_dir, timestamp) do
    case File.ls(snapshots_dir) do
      {:ok, files} ->
        files
        |> Enum.filter(&String.starts_with?(&1, "snapshot_"))
        |> Enum.map(fn file ->
          src = Path.join(snapshots_dir, file)
          dst = Path.join(backup_dir, "#{timestamp}_#{file}")
          File.cp!(src, dst)
          dst
        end)

      {:error, :enoent} ->
        []
    end
  end

  defp backup_file?(filename) do
    String.ends_with?(filename, ".jsonl.gz") or String.ends_with?(filename, ".jsonl")
  end

  defp extract_timestamp(filename) do
    # Try to parse timestamp from filename like "events_20260211T100000Z.jsonl.gz"
    case Regex.run(~r/(\d{8}T\d{6}Z?)/, filename) do
      [_, timestamp_str] ->
        parse_basic_iso8601(timestamp_str)

      _ ->
        nil
    end
  end

  defp parse_basic_iso8601(str) do
    # Parse basic ISO8601 format: 20260211T100000Z
    case Regex.run(~r/(\d{4})(\d{2})(\d{2})T(\d{2})(\d{2})(\d{2})Z?/, str) do
      [_, year, month, day, hour, min, sec] ->
        with {:ok, date} <-
               Date.new(
                 String.to_integer(year),
                 String.to_integer(month),
                 String.to_integer(day)
               ),
             {:ok, time} <-
               Time.new(
                 String.to_integer(hour),
                 String.to_integer(min),
                 String.to_integer(sec)
               ),
             {:ok, dt} <- DateTime.new(date, time) do
          dt
        else
          _ -> nil
        end

      _ ->
        nil
    end
  end

  defp file_size(path) do
    case File.stat(path) do
      {:ok, %{size: size}} -> size
      _ -> 0
    end
  end

  defp check_file_size(path, max_bytes) do
    case File.stat(path) do
      {:ok, %{size: size}} when size > max_bytes ->
        {:error, {:file_too_large, size}}

      _other ->
        :ok
    end
  end

  defp validate_path(path) do
    if String.contains?(path, "..") do
      {:error, :path_traversal}
    else
      :ok
    end
  end

  defp validate_path!(path) do
    case validate_path(path) do
      :ok -> :ok
      {:error, reason} -> raise ArgumentError, "invalid path (#{reason}): #{path}"
    end
  end
end
