defmodule Core.StateRecoveryTest do
  use ExUnit.Case, async: true

  alias Core.Events.Serializer
  alias Core.{StateRecovery, StateSnapshot}

  @moduletag :tmp_dir

  defmodule TestEvent do
    defstruct [:id, :value, :__seq__, :timestamp, version: 1]
  end

  setup %{tmp_dir: tmp_dir} do
    events_path = Path.join(tmp_dir, "events.jsonl")
    snapshots_dir = Path.join(tmp_dir, "snapshots")
    File.mkdir_p!(snapshots_dir)

    {:ok, events_path: events_path, snapshots_dir: snapshots_dir}
  end

  defp write_events(path, events) do
    content =
      Enum.map_join(events, fn event ->
        {:ok, line} = Serializer.encode_line(event)
        line
      end)

    File.write!(path, content)
  end

  defp create_snapshot(state, sequence, snapshots_dir) do
    snapshot = StateSnapshot.create(state, sequence)
    StateSnapshot.save(snapshot, snapshots_dir)
    snapshot
  end

  describe "recover/5" do
    test "recovers from snapshot + replay", %{
      events_path: events_path,
      snapshots_dir: snapshots_dir
    } do
      # Create events
      events = [
        %TestEvent{id: "1", value: 10, __seq__: 1, timestamp: ~U[2026-02-11 10:00:00Z]},
        %TestEvent{id: "2", value: 20, __seq__: 2, timestamp: ~U[2026-02-11 10:01:00Z]},
        %TestEvent{id: "3", value: 30, __seq__: 3, timestamp: ~U[2026-02-11 10:02:00Z]},
        %TestEvent{id: "4", value: 40, __seq__: 4, timestamp: ~U[2026-02-11 10:03:00Z]},
        %TestEvent{id: "5", value: 50, __seq__: 5, timestamp: ~U[2026-02-11 10:04:00Z]}
      ]

      write_events(events_path, events)

      # Create snapshot at sequence 2
      snapshot_state = %{"1" => 10, "2" => 20}
      create_snapshot(snapshot_state, 2, snapshots_dir)

      # Reducer
      reducer = fn event, acc ->
        Map.put(acc, event.id, event.value)
      end

      {:ok, state, sequence} = StateRecovery.recover(events_path, snapshots_dir, reducer, %{})

      # Should have all 5 events applied
      assert state == %{"1" => 10, "2" => 20, "3" => 30, "4" => 40, "5" => 50}
      assert sequence == 5
    end

    test "falls back to full replay when no snapshot", %{
      events_path: events_path,
      snapshots_dir: snapshots_dir
    } do
      events = [
        %TestEvent{id: "1", value: 10, __seq__: 1, timestamp: ~U[2026-02-11 10:00:00Z]},
        %TestEvent{id: "2", value: 20, __seq__: 2, timestamp: ~U[2026-02-11 10:01:00Z]}
      ]

      write_events(events_path, events)

      reducer = fn event, acc ->
        Map.put(acc, event.id, event.value)
      end

      {:ok, state, sequence} = StateRecovery.recover(events_path, snapshots_dir, reducer, %{})

      assert state == %{"1" => 10, "2" => 20}
      assert sequence == 2
    end

    test "uses default state when no events", %{
      events_path: events_path,
      snapshots_dir: snapshots_dir
    } do
      default = %{initial: true}

      {:ok, state, sequence} =
        StateRecovery.recover(events_path, snapshots_dir, fn _, acc -> acc end, default)

      assert state == default
      assert sequence == 0
    end
  end

  describe "recover_full/4" do
    test "replays all events without snapshot", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", value: 10, __seq__: 1, timestamp: ~U[2026-02-11 10:00:00Z]},
        %TestEvent{id: "2", value: 20, __seq__: 2, timestamp: ~U[2026-02-11 10:01:00Z]},
        %TestEvent{id: "3", value: 30, __seq__: 3, timestamp: ~U[2026-02-11 10:02:00Z]}
      ]

      write_events(events_path, events)

      reducer = fn event, acc -> [event.id | acc] end

      {:ok, state, sequence} = StateRecovery.recover_full(events_path, reducer, [])

      assert Enum.reverse(state) == ["1", "2", "3"]
      assert sequence == 3
    end
  end

  describe "verify_recoverable/3" do
    test "returns :ok for valid setup", %{events_path: events_path, snapshots_dir: snapshots_dir} do
      events = [%TestEvent{id: "1", value: 10, timestamp: ~U[2026-02-11 10:00:00Z]}]
      write_events(events_path, events)

      assert :ok = StateRecovery.verify_recoverable(events_path, snapshots_dir)
    end

    test "returns :ok for non-existent events file", %{
      events_path: events_path,
      snapshots_dir: snapshots_dir
    } do
      # Fresh start is valid
      assert :ok = StateRecovery.verify_recoverable(events_path, snapshots_dir)
    end

    test "returns error for unknown event types", %{
      events_path: events_path,
      snapshots_dir: snapshots_dir
    } do
      content = ~s({"_type":"Unknown.Event.Type","_v":1,"id":"1"}\n)
      File.write!(events_path, content)

      {:error, {:unknown_type, _}} = StateRecovery.verify_recoverable(events_path, snapshots_dir)
    end
  end

  describe "status/2" do
    test "returns recovery status information", %{
      events_path: events_path,
      snapshots_dir: snapshots_dir
    } do
      events = [
        %TestEvent{id: "1", __seq__: 1, timestamp: ~U[2026-02-11 10:00:00Z]},
        %TestEvent{id: "2", __seq__: 2, timestamp: ~U[2026-02-11 10:01:00Z]},
        %TestEvent{id: "3", __seq__: 3, timestamp: ~U[2026-02-11 10:02:00Z]},
        %TestEvent{id: "4", __seq__: 4, timestamp: ~U[2026-02-11 10:03:00Z]},
        %TestEvent{id: "5", __seq__: 5, timestamp: ~U[2026-02-11 10:04:00Z]}
      ]

      write_events(events_path, events)
      create_snapshot(%{}, 3, snapshots_dir)

      status = StateRecovery.status(events_path, snapshots_dir)

      assert status.event_count == 5
      assert status.snapshot_sequence == 3
      assert status.events_to_replay == 2
      assert status.snapshot_count == 1
      assert length(status.snapshots) == 1
    end

    test "returns zero values when no data", %{
      events_path: events_path,
      snapshots_dir: snapshots_dir
    } do
      status = StateRecovery.status(events_path, snapshots_dir)

      assert status.event_count == 0
      assert status.snapshot_sequence == 0
      assert status.events_to_replay == 0
      assert status.snapshot_count == 0
    end
  end
end
