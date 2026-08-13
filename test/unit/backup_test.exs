defmodule Core.BackupTest do
  use ExUnit.Case, async: true

  alias Core.Backup

  @moduletag :tmp_dir

  setup %{tmp_dir: tmp_dir} do
    events_path = Path.join(tmp_dir, "events.jsonl")
    backup_dir = Path.join(tmp_dir, "backups")

    # Create sample events file
    content = """
    {"_type":"Test.Event","_v":1,"id":"1"}
    {"_type":"Test.Event","_v":1,"id":"2"}
    {"_type":"Test.Event","_v":1,"id":"3"}
    """

    File.write!(events_path, content)

    {:ok, events_path: events_path, backup_dir: backup_dir}
  end

  describe "backup_events/2" do
    test "creates compressed backup", %{events_path: events_path, backup_dir: backup_dir} do
      {:ok, backup_path} = Backup.backup_events(events_path, backup_dir)

      assert File.exists?(backup_path)
      assert String.ends_with?(backup_path, ".jsonl.gz")

      # Verify it's actually compressed
      compressed = File.read!(backup_path)
      decompressed = :zlib.gunzip(compressed)
      assert String.contains?(decompressed, "Test.Event")
    end

    test "creates backup directory if needed", %{events_path: events_path, backup_dir: backup_dir} do
      nested_dir = Path.join(backup_dir, "nested/deep")

      {:ok, backup_path} = Backup.backup_events(events_path, nested_dir)

      assert File.exists?(backup_path)
    end

    test "returns error for non-existent source", %{backup_dir: backup_dir} do
      {:error, :enoent} = Backup.backup_events("/non/existent/file.jsonl", backup_dir)
    end
  end

  describe "backup_events_with_prefix/3" do
    test "creates backup with custom prefix", %{events_path: events_path, backup_dir: backup_dir} do
      {:ok, backup_path} = Backup.backup_events_with_prefix(events_path, backup_dir, "daily")

      filename = Path.basename(backup_path)
      assert String.starts_with?(filename, "daily_")
    end
  end

  describe "restore_events/2" do
    test "restores from compressed backup", %{events_path: events_path, backup_dir: backup_dir} do
      # Create backup
      {:ok, backup_path} = Backup.backup_events(events_path, backup_dir)

      # Delete original
      File.rm!(events_path)
      refute File.exists?(events_path)

      # Restore
      :ok = Backup.restore_events(backup_path, events_path)

      assert File.exists?(events_path)
      content = File.read!(events_path)
      assert String.contains?(content, "Test.Event")
    end

    test "creates parent directory for restored file", %{
      events_path: events_path,
      backup_dir: backup_dir
    } do
      {:ok, backup_path} = Backup.backup_events(events_path, backup_dir)

      restore_path = Path.join(backup_dir, "restored/dir/events.jsonl")
      :ok = Backup.restore_events(backup_path, restore_path)

      assert File.exists?(restore_path)
    end

    test "returns error for invalid gzip", %{backup_dir: backup_dir, tmp_dir: tmp_dir} do
      invalid_backup = Path.join(tmp_dir, "invalid.jsonl.gz")
      File.write!(invalid_backup, "not gzipped content")

      restore_path = Path.join(backup_dir, "restored.jsonl")

      assert {:error, :invalid_gzip} = Backup.restore_events(invalid_backup, restore_path)
    end

    test "restore refuses backups over the size cap", %{backup_dir: backup_dir, tmp_dir: tmp_dir} do
      big = Path.join(tmp_dir, "big.jsonl.gz")

      # Sparse 101 MB file — over the 100 MB read cap
      {:ok, fd} = File.open(big, [:write])
      :ok = :file.pwrite(fd, 101 * 1024 * 1024, "x")
      File.close(fd)

      restore_path = Path.join(backup_dir, "restored.jsonl")

      assert {:error, {:file_too_large, _size}} = Backup.restore_events(big, restore_path)
      refute File.exists?(restore_path)
    end
  end

  describe "list_backups/1" do
    test "lists backups sorted by timestamp descending", %{
      events_path: events_path,
      backup_dir: backup_dir
    } do
      # Create multiple backups with slight delay
      {:ok, _} = Backup.backup_events(events_path, backup_dir)
      Process.sleep(10)
      {:ok, _} = Backup.backup_events(events_path, backup_dir)
      Process.sleep(10)
      {:ok, _} = Backup.backup_events(events_path, backup_dir)

      backups = Backup.list_backups(backup_dir)

      assert length(backups) == 3

      # Check sorted by timestamp descending
      timestamps = Enum.map(backups, & &1.timestamp) |> Enum.reject(&is_nil/1)

      if length(timestamps) >= 2 do
        [first, second | _] = timestamps
        assert DateTime.compare(first, second) in [:gt, :eq]
      end
    end

    test "returns empty list for empty directory", %{backup_dir: backup_dir} do
      File.mkdir_p!(backup_dir)
      assert Backup.list_backups(backup_dir) == []
    end

    test "returns empty list for non-existent directory" do
      assert Backup.list_backups("/non/existent/dir") == []
    end

    test "ignores files without a parseable timestamp", %{backup_dir: backup_dir} do
      File.mkdir_p!(backup_dir)
      File.write!(Path.join(backup_dir, "manual-dump.jsonl.gz"), :zlib.gzip("x"))

      assert Backup.list_backups(backup_dir) == []
    end

    test "includes metadata for each backup", %{events_path: events_path, backup_dir: backup_dir} do
      {:ok, backup_path} = Backup.backup_events(events_path, backup_dir)

      [backup] = Backup.list_backups(backup_dir)

      assert backup.path == backup_path
      assert backup.size > 0
      assert backup.compressed == true
    end
  end

  describe "backup_info/1" do
    test "returns detailed backup information", %{
      events_path: events_path,
      backup_dir: backup_dir
    } do
      {:ok, backup_path} = Backup.backup_events(events_path, backup_dir)

      {:ok, info} = Backup.backup_info(backup_path)

      assert info.path == backup_path
      assert info.size > 0
      assert info.uncompressed_size > info.size
      assert info.compression_ratio < 1.0
      assert info.event_count == 3
    end
  end

  describe "cleanup_old_backups/2" do
    test "keeps only N most recent backups", %{events_path: events_path, backup_dir: backup_dir} do
      # Create 5 backups
      for _ <- 1..5 do
        {:ok, _} = Backup.backup_events(events_path, backup_dir)
        Process.sleep(10)
      end

      assert length(Backup.list_backups(backup_dir)) == 5

      :ok = Backup.cleanup_old_backups(backup_dir, 2)

      assert length(Backup.list_backups(backup_dir)) == 2
    end
  end

  describe "cleanup_by_age/2" do
    test "removes backups older than specified days", %{
      events_path: events_path,
      backup_dir: backup_dir
    } do
      {:ok, _} = Backup.backup_events(events_path, backup_dir)

      # All recent backups should be kept
      :ok = Backup.cleanup_by_age(backup_dir, 1)

      assert length(Backup.list_backups(backup_dir)) == 1
    end
  end

  describe "verify/1" do
    test "returns :ok for valid backup", %{events_path: events_path, backup_dir: backup_dir} do
      {:ok, backup_path} = Backup.backup_events(events_path, backup_dir)

      assert :ok = Backup.verify(backup_path)
    end

    test "returns error for invalid backup", %{tmp_dir: tmp_dir} do
      invalid = Path.join(tmp_dir, "invalid.jsonl.gz")
      File.write!(invalid, "not gzipped")

      assert {:error, :invalid_gzip} = Backup.verify(invalid)
    end
  end

  describe "backup_full/3" do
    test "backs up events and snapshots together", %{
      events_path: events_path,
      backup_dir: backup_dir,
      tmp_dir: tmp_dir
    } do
      # Create a snapshots directory with a snapshot
      snapshots_dir = Path.join(tmp_dir, "snapshots")
      File.mkdir_p!(snapshots_dir)

      snapshot_path = Path.join(snapshots_dir, "snapshot_100.bin")
      File.write!(snapshot_path, "snapshot data")

      {:ok, result} = Backup.backup_full(events_path, snapshots_dir, backup_dir)

      assert Map.has_key?(result, :events)
      assert Map.has_key?(result, :snapshots)
      assert Map.has_key?(result, :timestamp)

      assert File.exists?(result.events)
      assert length(result.snapshots) == 1
    end
  end
end
