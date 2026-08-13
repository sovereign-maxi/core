defmodule Core.Events.SequencedWriterTest do
  use ExUnit.Case, async: true

  alias Core.Events.SequencedWriter

  @moduletag :tmp_dir

  defmodule TestEvent do
    defstruct [:id, :data, version: 1]
  end

  setup %{tmp_dir: tmp_dir} do
    events_path = Path.join(tmp_dir, "events.jsonl")
    {:ok, events_path: events_path}
  end

  describe "start_link/1" do
    test "starts with empty file", %{events_path: events_path} do
      name = :"writer_#{:erlang.unique_integer()}"
      {:ok, pid} = SequencedWriter.start_link(path: events_path, name: name)

      assert Process.alive?(pid)
      assert SequencedWriter.get_sequence(name) == 1

      GenServer.stop(pid)
    end

    test "recovers sequence from existing file", %{events_path: events_path} do
      # Write some existing events
      File.write!(events_path, """
      {"_type":"Test","data":"one"}
      {"_type":"Test","data":"two"}
      {"_type":"Test","data":"three"}
      """)

      name = :"writer_#{:erlang.unique_integer()}"
      {:ok, pid} = SequencedWriter.start_link(path: events_path, name: name)

      # Should start at 4 (3 existing + 1)
      assert SequencedWriter.get_sequence(name) == 4

      GenServer.stop(pid)
    end

    test "creates directory if not exists", %{tmp_dir: tmp_dir} do
      nested_path = Path.join([tmp_dir, "nested", "dir", "events.jsonl"])
      name = :"writer_#{:erlang.unique_integer()}"

      {:ok, pid} = SequencedWriter.start_link(path: nested_path, name: name)
      assert Process.alive?(pid)

      GenServer.stop(pid)
    end
  end

  describe "write/2" do
    test "writes event with sequence number", %{events_path: events_path} do
      name = :"writer_#{:erlang.unique_integer()}"
      {:ok, pid} = SequencedWriter.start_link(path: events_path, name: name)

      event = %TestEvent{id: "1", data: "test"}
      {:ok, seq} = SequencedWriter.write(name, event)

      assert seq == 1
      assert SequencedWriter.get_sequence(name) == 2

      # Verify file contains the event
      content = File.read!(events_path)
      assert String.contains?(content, "\"__seq__\":1")
      assert String.contains?(content, "\"id\":\"1\"")

      GenServer.stop(pid)
    end

    test "increments sequence for each write", %{events_path: events_path} do
      name = :"writer_#{:erlang.unique_integer()}"
      {:ok, pid} = SequencedWriter.start_link(path: events_path, name: name)

      {:ok, seq1} = SequencedWriter.write(name, %TestEvent{id: "1", data: "first"})
      {:ok, seq2} = SequencedWriter.write(name, %TestEvent{id: "2", data: "second"})
      {:ok, seq3} = SequencedWriter.write(name, %TestEvent{id: "3", data: "third"})

      assert seq1 == 1
      assert seq2 == 2
      assert seq3 == 3

      GenServer.stop(pid)
    end
  end

  describe "write_batch/2" do
    test "writes multiple events atomically", %{events_path: events_path} do
      name = :"writer_#{:erlang.unique_integer()}"
      {:ok, pid} = SequencedWriter.start_link(path: events_path, name: name)

      events = [
        %TestEvent{id: "1", data: "first"},
        %TestEvent{id: "2", data: "second"},
        %TestEvent{id: "3", data: "third"}
      ]

      {:ok, seqs} = SequencedWriter.write_batch(name, events)

      assert seqs == [1, 2, 3]
      assert SequencedWriter.get_sequence(name) == 4

      # Verify all events in file
      content = File.read!(events_path)
      assert String.contains?(content, "\"__seq__\":1")
      assert String.contains?(content, "\"__seq__\":2")
      assert String.contains?(content, "\"__seq__\":3")

      GenServer.stop(pid)
    end

    test "handles empty batch", %{events_path: events_path} do
      name = :"writer_#{:erlang.unique_integer()}"
      {:ok, pid} = SequencedWriter.start_link(path: events_path, name: name)

      {:ok, seqs} = SequencedWriter.write_batch(name, [])

      assert seqs == []
      assert SequencedWriter.get_sequence(name) == 1

      GenServer.stop(pid)
    end
  end

  describe "get_sequence/1" do
    test "returns current sequence number", %{events_path: events_path} do
      name = :"writer_#{:erlang.unique_integer()}"
      {:ok, pid} = SequencedWriter.start_link(path: events_path, name: name)

      assert SequencedWriter.get_sequence(name) == 1

      SequencedWriter.write(name, %TestEvent{id: "1", data: "test"})
      assert SequencedWriter.get_sequence(name) == 2

      GenServer.stop(pid)
    end
  end

  describe "last_sequence/1" do
    test "returns 0 when no events written", %{events_path: events_path} do
      name = :"writer_#{:erlang.unique_integer()}"
      {:ok, pid} = SequencedWriter.start_link(path: events_path, name: name)

      assert SequencedWriter.last_sequence(name) == 0

      GenServer.stop(pid)
    end

    test "returns last written sequence", %{events_path: events_path} do
      name = :"writer_#{:erlang.unique_integer()}"
      {:ok, pid} = SequencedWriter.start_link(path: events_path, name: name)

      SequencedWriter.write(name, %TestEvent{id: "1", data: "test"})
      assert SequencedWriter.last_sequence(name) == 1

      SequencedWriter.write(name, %TestEvent{id: "2", data: "test2"})
      assert SequencedWriter.last_sequence(name) == 2

      GenServer.stop(pid)
    end
  end

  describe "sync/1" do
    test "syncs file to disk", %{events_path: events_path} do
      name = :"writer_#{:erlang.unique_integer()}"
      {:ok, pid} = SequencedWriter.start_link(path: events_path, name: name)

      SequencedWriter.write(name, %TestEvent{id: "1", data: "test"})
      assert :ok = SequencedWriter.sync(name)

      GenServer.stop(pid)
    end
  end

  describe "sequence recovery failure" do
    test "refuses to start when the event file is unreadable", %{tmp_dir: tmp_dir} do
      # A directory as the events path makes File.read fail with :eisdir.
      # Restarting numbering at 1 here would append duplicate sequence
      # numbers to an existing log — the failure must be loud.
      dir_as_file = Path.join(tmp_dir, "a_directory")
      File.mkdir_p!(dir_as_file)

      Process.flag(:trap_exit, true)

      assert {:error, {%RuntimeError{message: msg}, _stack}} =
               SequencedWriter.start_link(
                 path: dir_as_file,
                 name: :"writer_#{:erlang.unique_integer()}"
               )

      assert msg =~ "cannot read"
    end
  end
end
