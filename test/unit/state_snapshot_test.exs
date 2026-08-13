defmodule Core.StateSnapshotTest do
  use ExUnit.Case, async: true

  alias Core.StateSnapshot

  @moduletag :tmp_dir

  describe "create/3" do
    test "creates snapshot with checksum" do
      state = %{balance: 5000, reservations: %{}}
      snapshot = StateSnapshot.create(state, 1234)

      assert snapshot.state == state
      assert snapshot.sequence == 1234
      assert is_binary(snapshot.checksum)
      assert String.length(snapshot.checksum) == 64
      assert %DateTime{} = snapshot.timestamp
    end

    test "includes optional metadata" do
      state = %{data: "test"}
      snapshot = StateSnapshot.create(state, 100, metadata: %{source: "manual"})

      assert snapshot.metadata == %{source: "manual"}
    end
  end

  describe "save/2 and load/1" do
    test "round-trips snapshot to disk", %{tmp_dir: tmp_dir} do
      state = %{users: %{"alice" => 1000, "bob" => 2000}}
      snapshot = StateSnapshot.create(state, 500)

      :ok = StateSnapshot.save(snapshot, tmp_dir)

      expected_path = Path.join(tmp_dir, "snapshot_500.bin")
      assert File.exists?(expected_path)

      {:ok, loaded} = StateSnapshot.load(expected_path)

      assert loaded.state == state
      assert loaded.sequence == 500
      assert loaded.checksum == snapshot.checksum
    end

    test "returns error for corrupted snapshot", %{tmp_dir: tmp_dir} do
      path = Path.join(tmp_dir, "corrupted.bin")
      File.write!(path, "not a valid erlang term")

      assert {:error, :invalid_snapshot_format} = StateSnapshot.load(path)
    end

    test "detects checksum mismatch", %{tmp_dir: tmp_dir} do
      state = %{data: "test"}
      snapshot = StateSnapshot.create(state, 100)

      # Manually corrupt the snapshot by modifying state
      corrupted = %{snapshot | state: %{data: "modified"}}
      data = :erlang.term_to_binary(corrupted)
      path = Path.join(tmp_dir, "snapshot_100.bin")
      File.write!(path, data)

      assert {:error, :checksum_mismatch} = StateSnapshot.load(path)
    end
  end

  describe "load_latest/1" do
    test "loads most recent snapshot by sequence", %{tmp_dir: tmp_dir} do
      # Create multiple snapshots
      for seq <- [100, 300, 200] do
        snapshot = StateSnapshot.create(%{seq: seq}, seq)
        StateSnapshot.save(snapshot, tmp_dir)
      end

      {:ok, latest} = StateSnapshot.load_latest(tmp_dir)

      assert latest.sequence == 300
      assert latest.state == %{seq: 300}
    end

    test "returns error when no snapshots exist", %{tmp_dir: tmp_dir} do
      assert {:error, :no_snapshot} = StateSnapshot.load_latest(tmp_dir)
    end

    test "returns error for non-existent directory" do
      assert {:error, :no_snapshot} = StateSnapshot.load_latest("/non/existent/path")
    end

    test "falls back to older valid snapshot when newest is corrupt", %{tmp_dir: tmp_dir} do
      :ok = StateSnapshot.save(StateSnapshot.create(%{v: 1}, 100), tmp_dir)
      :ok = StateSnapshot.save(StateSnapshot.create(%{v: 2}, 200), tmp_dir)

      # Corrupt the newest snapshot
      File.write!(Path.join(tmp_dir, "snapshot_200.bin"), "garbage")

      assert {:ok, loaded} = StateSnapshot.load_latest(tmp_dir)
      assert loaded.sequence == 100
      assert loaded.state == %{v: 1}
    end

    test "returns :no_snapshot when every snapshot is corrupt", %{tmp_dir: tmp_dir} do
      :ok = StateSnapshot.save(StateSnapshot.create(%{v: 1}, 100), tmp_dir)
      File.write!(Path.join(tmp_dir, "snapshot_100.bin"), "garbage")

      assert {:error, :no_snapshot} = StateSnapshot.load_latest(tmp_dir)
    end

    test "save leaves no tmp files behind", %{tmp_dir: tmp_dir} do
      :ok = StateSnapshot.save(StateSnapshot.create(%{v: 1}, 100), tmp_dir)

      assert File.ls!(tmp_dir) == ["snapshot_100.bin"]
    end
  end

  describe "list/1" do
    test "lists snapshots sorted by sequence descending", %{tmp_dir: tmp_dir} do
      for seq <- [100, 300, 200] do
        snapshot = StateSnapshot.create(%{}, seq)
        StateSnapshot.save(snapshot, tmp_dir)
      end

      snapshots = StateSnapshot.list(tmp_dir)

      assert length(snapshots) == 3
      assert Enum.at(snapshots, 0).sequence == 300
      assert Enum.at(snapshots, 1).sequence == 200
      assert Enum.at(snapshots, 2).sequence == 100
    end

    test "returns empty list for empty directory", %{tmp_dir: tmp_dir} do
      assert StateSnapshot.list(tmp_dir) == []
    end

    test "includes file metadata", %{tmp_dir: tmp_dir} do
      snapshot = StateSnapshot.create(%{test: true}, 100)
      StateSnapshot.save(snapshot, tmp_dir)

      [info] = StateSnapshot.list(tmp_dir)

      assert info.sequence == 100
      assert info.path == Path.join(tmp_dir, "snapshot_100.bin")
      assert info.size > 0
    end
  end

  describe "verify/1" do
    test "returns true for valid snapshot" do
      snapshot = StateSnapshot.create(%{valid: true}, 100)
      assert StateSnapshot.verify(snapshot) == true
    end

    test "returns false for tampered snapshot" do
      snapshot = StateSnapshot.create(%{original: true}, 100)
      tampered = %{snapshot | state: %{modified: true}}

      assert StateSnapshot.verify(tampered) == false
    end
  end

  describe "delete/1" do
    test "removes snapshot file", %{tmp_dir: tmp_dir} do
      snapshot = StateSnapshot.create(%{}, 100)
      StateSnapshot.save(snapshot, tmp_dir)

      path = Path.join(tmp_dir, "snapshot_100.bin")
      assert File.exists?(path)

      :ok = StateSnapshot.delete(path)
      refute File.exists?(path)
    end
  end

  describe "cleanup/2" do
    test "keeps only N most recent snapshots", %{tmp_dir: tmp_dir} do
      for seq <- 1..10 do
        snapshot = StateSnapshot.create(%{}, seq)
        StateSnapshot.save(snapshot, tmp_dir)
      end

      assert length(StateSnapshot.list(tmp_dir)) == 10

      {:ok, deleted_count} = StateSnapshot.cleanup(tmp_dir, 3)

      assert deleted_count == 7
      assert length(StateSnapshot.list(tmp_dir)) == 3

      # Should keep sequences 8, 9, 10
      remaining = StateSnapshot.list(tmp_dir) |> Enum.map(& &1.sequence) |> Enum.sort()
      assert remaining == [8, 9, 10]
    end

    test "handles case when fewer snapshots than keep_count", %{tmp_dir: tmp_dir} do
      for seq <- 1..2 do
        snapshot = StateSnapshot.create(%{}, seq)
        StateSnapshot.save(snapshot, tmp_dir)
      end

      {:ok, deleted_count} = StateSnapshot.cleanup(tmp_dir, 5)

      assert deleted_count == 0
      assert length(StateSnapshot.list(tmp_dir)) == 2
    end
  end
end
