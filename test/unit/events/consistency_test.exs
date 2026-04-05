defmodule Core.Events.ConsistencyTest do
  use ExUnit.Case, async: true

  alias Core.Events.{Consistency, Serializer}

  @moduletag :tmp_dir

  defmodule TestEvent do
    defstruct [:id, :__seq__, :timestamp, version: 1]
  end

  setup %{tmp_dir: tmp_dir} do
    events_path = Path.join(tmp_dir, "events.jsonl")
    {:ok, events_path: events_path}
  end

  defp write_events(path, events) do
    content =
      Enum.map_join(events, fn event ->
        {:ok, line} = Serializer.encode_line(event)
        line
      end)

    File.write!(path, content)
  end

  describe "verify_sequence/2" do
    test "returns :ok for consecutive sequences", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", __seq__: 1, timestamp: ~U[2026-02-11 10:00:00Z]},
        %TestEvent{id: "2", __seq__: 2, timestamp: ~U[2026-02-11 10:01:00Z]},
        %TestEvent{id: "3", __seq__: 3, timestamp: ~U[2026-02-11 10:02:00Z]}
      ]

      write_events(events_path, events)

      assert :ok = Consistency.verify_sequence(events_path)
    end

    test "returns error for gap in sequence", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", __seq__: 1, timestamp: ~U[2026-02-11 10:00:00Z]},
        %TestEvent{id: "2", __seq__: 2, timestamp: ~U[2026-02-11 10:01:00Z]},
        %TestEvent{id: "4", __seq__: 4, timestamp: ~U[2026-02-11 10:02:00Z]}
      ]

      write_events(events_path, events)

      assert {:error, {:gap_at, 3}} = Consistency.verify_sequence(events_path)
    end

    test "returns :ok for events without sequences (legacy)", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", timestamp: ~U[2026-02-11 10:00:00Z]},
        %TestEvent{id: "2", timestamp: ~U[2026-02-11 10:01:00Z]}
      ]

      write_events(events_path, events)

      assert :ok = Consistency.verify_sequence(events_path)
    end

    test "returns :ok for empty file", %{events_path: events_path} do
      File.write!(events_path, "")

      assert :ok = Consistency.verify_sequence(events_path)
    end
  end

  describe "verify_timestamps/2" do
    test "returns :ok for ordered timestamps", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", timestamp: ~U[2026-02-11 10:00:00Z]},
        %TestEvent{id: "2", timestamp: ~U[2026-02-11 10:01:00Z]},
        %TestEvent{id: "3", timestamp: ~U[2026-02-11 10:02:00Z]}
      ]

      write_events(events_path, events)

      assert :ok = Consistency.verify_timestamps(events_path)
    end

    test "returns warning for out-of-order timestamps", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", timestamp: ~U[2026-02-11 10:00:00Z]},
        %TestEvent{id: "2", timestamp: ~U[2026-02-11 10:05:00Z]},
        %TestEvent{id: "3", timestamp: ~U[2026-02-11 10:03:00Z]}
      ]

      write_events(events_path, events)

      {:warning, issues} = Consistency.verify_timestamps(events_path)

      assert length(issues) == 1
      assert {3, _timestamp} = hd(issues)
    end

    test "returns :ok for equal timestamps", %{events_path: events_path} do
      ts = ~U[2026-02-11 10:00:00Z]

      events = [
        %TestEvent{id: "1", timestamp: ts},
        %TestEvent{id: "2", timestamp: ts},
        %TestEvent{id: "3", timestamp: ts}
      ]

      write_events(events_path, events)

      assert :ok = Consistency.verify_timestamps(events_path)
    end
  end

  describe "verify_types/2" do
    test "returns :ok for known event types", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", timestamp: ~U[2026-02-11 10:00:00Z]},
        %TestEvent{id: "2", timestamp: ~U[2026-02-11 10:01:00Z]}
      ]

      write_events(events_path, events)

      assert :ok = Consistency.verify_types(events_path)
    end

    test "returns error for unknown event type", %{events_path: events_path} do
      # Write raw JSON with unknown type
      content = ~s({"_type":"NonExistent.Module.Event","_v":1,"id":"1"}\n)
      File.write!(events_path, content)

      {:error, {:unknown_type, type}} = Consistency.verify_types(events_path)
      assert type == "NonExistent.Module.Event"
    end

    test "returns error for missing _type", %{events_path: events_path} do
      content = ~s({"_v":1,"id":"1"}\n)
      File.write!(events_path, content)

      {:error, {:unknown_type, type}} = Consistency.verify_types(events_path)
      assert type == "<missing _type>"
    end
  end

  describe "compute_checksum/2" do
    test "computes sha256 checksum by default", %{events_path: events_path} do
      File.write!(events_path, "test content")

      checksum = Consistency.compute_checksum(events_path)

      # SHA256 produces 64 hex characters
      assert String.length(checksum) == 64
      assert String.match?(checksum, ~r/^[0-9a-f]+$/)
    end

    test "same content produces same checksum", %{tmp_dir: tmp_dir} do
      path1 = Path.join(tmp_dir, "file1.jsonl")
      path2 = Path.join(tmp_dir, "file2.jsonl")

      File.write!(path1, "identical content")
      File.write!(path2, "identical content")

      assert Consistency.compute_checksum(path1) == Consistency.compute_checksum(path2)
    end

    test "different content produces different checksum", %{tmp_dir: tmp_dir} do
      path1 = Path.join(tmp_dir, "file1.jsonl")
      path2 = Path.join(tmp_dir, "file2.jsonl")

      File.write!(path1, "content one")
      File.write!(path2, "content two")

      refute Consistency.compute_checksum(path1) == Consistency.compute_checksum(path2)
    end
  end

  describe "verify_checksum/3" do
    test "returns :ok for matching checksum", %{events_path: events_path} do
      File.write!(events_path, "test content")

      checksum = Consistency.compute_checksum(events_path)

      assert :ok = Consistency.verify_checksum(events_path, checksum)
    end

    test "returns error for mismatched checksum", %{events_path: events_path} do
      File.write!(events_path, "test content")

      assert {:error, :checksum_mismatch} =
               Consistency.verify_checksum(events_path, "wrong_checksum")
    end
  end

  describe "count_events/1" do
    test "counts events in file", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", timestamp: ~U[2026-02-11 10:00:00Z]},
        %TestEvent{id: "2", timestamp: ~U[2026-02-11 10:01:00Z]},
        %TestEvent{id: "3", timestamp: ~U[2026-02-11 10:02:00Z]}
      ]

      write_events(events_path, events)

      assert Consistency.count_events(events_path) == 3
    end

    test "returns 0 for empty file", %{events_path: events_path} do
      File.write!(events_path, "")

      assert Consistency.count_events(events_path) == 0
    end

    test "returns 0 for non-existent file", %{tmp_dir: tmp_dir} do
      missing = Path.join(tmp_dir, "missing.jsonl")

      assert Consistency.count_events(missing) == 0
    end
  end

  describe "verify_all/2" do
    test "runs all checks and returns summary", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", __seq__: 1, timestamp: ~U[2026-02-11 10:00:00Z]},
        %TestEvent{id: "2", __seq__: 2, timestamp: ~U[2026-02-11 10:01:00Z]}
      ]

      write_events(events_path, events)

      result = Consistency.verify_all(events_path)

      assert result.sequence == :ok
      assert result.timestamps == :ok
      assert result.types == :ok
      assert result.event_count == 2
    end
  end

  describe "last_sequence/2" do
    test "returns highest sequence number", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", __seq__: 1, timestamp: ~U[2026-02-11 10:00:00Z]},
        %TestEvent{id: "2", __seq__: 5, timestamp: ~U[2026-02-11 10:01:00Z]},
        %TestEvent{id: "3", __seq__: 3, timestamp: ~U[2026-02-11 10:02:00Z]}
      ]

      write_events(events_path, events)

      assert Consistency.last_sequence(events_path) == 5
    end

    test "returns 0 for empty file", %{events_path: events_path} do
      File.write!(events_path, "")

      assert Consistency.last_sequence(events_path) == 0
    end
  end
end
