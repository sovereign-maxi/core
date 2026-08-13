defmodule Core.Events.ReplayerTest do
  use ExUnit.Case, async: true

  alias Core.Events.{Replayer, SequencedWriter, Serializer}

  @moduletag :tmp_dir

  defmodule TestEvent do
    defstruct [:id, :value, :__seq__, version: 1]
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

  describe "replay/4" do
    test "replays events to build state", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", value: 10, __seq__: 1},
        %TestEvent{id: "2", value: 20, __seq__: 2},
        %TestEvent{id: "3", value: 30, __seq__: 3}
      ]

      write_events(events_path, events)

      reducer = fn event, acc ->
        Map.put(acc, event.id, event.value)
      end

      {:ok, state} = Replayer.replay(events_path, reducer, %{})

      assert state == %{"1" => 10, "2" => 20, "3" => 30}
    end

    test "sorts events by sequence", %{events_path: events_path} do
      # Write events out of order
      events = [
        %TestEvent{id: "3", value: 30, __seq__: 3},
        %TestEvent{id: "1", value: 10, __seq__: 1},
        %TestEvent{id: "2", value: 20, __seq__: 2}
      ]

      write_events(events_path, events)

      # Reducer that tracks order
      reducer = fn event, acc ->
        acc ++ [event.id]
      end

      {:ok, order} = Replayer.replay(events_path, reducer, [])

      # Should be applied in sequence order
      assert order == ["1", "2", "3"]
    end

    test "returns initial state for empty file", %{events_path: events_path} do
      File.write!(events_path, "")

      {:ok, state} = Replayer.replay(events_path, fn _, acc -> acc end, %{initial: true})

      assert state == %{initial: true}
    end

    test "returns error for non-existent file", %{tmp_dir: tmp_dir} do
      non_existent = Path.join(tmp_dir, "missing.jsonl")

      result = Replayer.replay(non_existent, fn _, acc -> acc end, %{})

      assert {:error, {:file_error, :enoent}} = result
    end
  end

  describe "replay_from/5" do
    test "replays only events from sequence onwards", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", value: 10, __seq__: 1},
        %TestEvent{id: "2", value: 20, __seq__: 2},
        %TestEvent{id: "3", value: 30, __seq__: 3},
        %TestEvent{id: "4", value: 40, __seq__: 4}
      ]

      write_events(events_path, events)

      reducer = fn event, acc ->
        Map.put(acc, event.id, event.value)
      end

      # Start from sequence 3 with pre-existing state
      initial = %{"1" => 10, "2" => 20}
      {:ok, state} = Replayer.replay_from(events_path, 3, reducer, initial)

      assert state == %{"1" => 10, "2" => 20, "3" => 30, "4" => 40}
    end

    test "returns initial state if from_seq is beyond all events", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", value: 10, __seq__: 1},
        %TestEvent{id: "2", value: 20, __seq__: 2}
      ]

      write_events(events_path, events)

      initial = %{preserved: true}
      {:ok, state} = Replayer.replay_from(events_path, 100, fn _, acc -> acc end, initial)

      assert state == %{preserved: true}
    end
  end

  describe "replay_stream/4" do
    test "replays events via streaming", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", value: 10, __seq__: 1},
        %TestEvent{id: "2", value: 20, __seq__: 2},
        %TestEvent{id: "3", value: 30, __seq__: 3}
      ]

      write_events(events_path, events)

      reducer = fn event, acc ->
        Map.put(acc, event.id, event.value)
      end

      {:ok, state, count} = Replayer.replay_stream(events_path, reducer, %{})

      assert state == %{"1" => 10, "2" => 20, "3" => 30}
      assert count == 3
    end

    test "returns count of processed events", %{events_path: events_path} do
      events =
        for i <- 1..100 do
          %TestEvent{id: "#{i}", value: i, __seq__: i}
        end

      write_events(events_path, events)

      {:ok, _state, count} = Replayer.replay_stream(events_path, fn _, acc -> acc end, %{})

      assert count == 100
    end
  end

  describe "replay_range/6" do
    test "replays events within sequence range", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", value: 10, __seq__: 1},
        %TestEvent{id: "2", value: 20, __seq__: 2},
        %TestEvent{id: "3", value: 30, __seq__: 3},
        %TestEvent{id: "4", value: 40, __seq__: 4},
        %TestEvent{id: "5", value: 50, __seq__: 5}
      ]

      write_events(events_path, events)

      reducer = fn event, acc ->
        acc ++ [event.id]
      end

      {:ok, ids} = Replayer.replay_range(events_path, 2, 4, reducer, [])

      assert ids == ["2", "3", "4"]
    end

    test "handles single event range", %{events_path: events_path} do
      events = [
        %TestEvent{id: "1", value: 10, __seq__: 1},
        %TestEvent{id: "2", value: 20, __seq__: 2},
        %TestEvent{id: "3", value: 30, __seq__: 3}
      ]

      write_events(events_path, events)

      reducer = fn event, acc ->
        acc ++ [event.id]
      end

      {:ok, ids} = Replayer.replay_range(events_path, 2, 2, reducer, [])

      assert ids == ["2"]
    end
  end

  # Regression for sequence-stamped partial replay: PlainEvent has NO
  # __seq__ struct field, so the sequence only survives decode via the
  # serializer's metadata preservation.
  defmodule PlainEvent do
    defstruct [:id, :value, version: 1]
  end

  describe "replay_from with SequencedWriter-stamped events" do
    test "applies only events at or after from_seq", %{tmp_dir: tmp_dir} do
      events_path = Path.join(tmp_dir, "stamped.jsonl")
      writer = :"stamped_writer_#{System.unique_integer([:positive])}"

      {:ok, writer_pid} = SequencedWriter.start_link(path: events_path, name: writer)

      {:ok, 1} = SequencedWriter.write(writer, %PlainEvent{id: "1", value: 10})
      {:ok, 2} = SequencedWriter.write(writer, %PlainEvent{id: "2", value: 20})
      {:ok, 3} = SequencedWriter.write(writer, %PlainEvent{id: "3", value: 30})
      GenServer.stop(writer_pid)

      reducer = fn event, acc -> Map.put(acc, event.id, event.value) end

      initial = %{"1" => 10, "2" => 20}
      {:ok, state} = Replayer.replay_from(events_path, 3, reducer, initial)

      assert state == %{"1" => 10, "2" => 20, "3" => 30}
    end
  end
end
