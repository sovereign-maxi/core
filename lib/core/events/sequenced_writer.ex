defmodule Core.Events.SequencedWriter do
  @moduledoc """
  Writes events with sequence numbers for ordering.

  A GenServer that maintains a monotonically increasing sequence number
  for events written to a JSONL file. This enables event ordering and
  partial replay from specific sequence points.

  ## Usage

  Start as part of your supervision tree:

      children = [
        {Core.Events.SequencedWriter, path: "events.jsonl", name: :my_writer}
      ]

  Then write events:

      {:ok, seq} = Core.Events.SequencedWriter.write(:my_writer, event)

  ## Sequence Numbers

  Each event is assigned a unique, monotonically increasing sequence number
  starting from 1. The sequence is recovered on startup by counting existing
  lines in the event file.

  ## Options

  - `:path` - Path to the JSONL file (required)
  - `:name` - Name to register the GenServer under (required)
  """

  use GenServer

  alias Core.Events.Serializer

  defstruct [:path, :next_seq, :file]

  # ─────────────────────────────────────────────────────────────
  # Client API
  # ─────────────────────────────────────────────────────────────

  @doc """
  Starts the sequenced writer.

  ## Options

  - `:path` - Path to the JSONL file (required)
  - `:name` - Name to register under (required)
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) do
    path = Keyword.fetch!(opts, :path)
    name = Keyword.fetch!(opts, :name)
    GenServer.start_link(__MODULE__, path, name: name)
  end

  @doc """
  Writes an event with an assigned sequence number.

  Returns the sequence number assigned to the event.

  ## Examples

      iex> {:ok, seq} = Core.Events.SequencedWriter.write(:writer, event)
      iex> is_integer(seq) and seq > 0
      true
  """
  @spec write(GenServer.server(), struct()) :: {:ok, pos_integer()} | {:error, term()}
  def write(writer, event) do
    GenServer.call(writer, {:write, event})
  end

  @doc """
  Writes multiple events atomically with sequential sequence numbers.

  All events are written in a single operation, or none are written
  if an error occurs.

  ## Examples

      iex> {:ok, seqs} = Core.Events.SequencedWriter.write_batch(:writer, [event1, event2])
      iex> length(seqs) == 2
      true
  """
  @spec write_batch(GenServer.server(), [struct()]) :: {:ok, [pos_integer()]} | {:error, term()}
  def write_batch(writer, events) when is_list(events) do
    GenServer.call(writer, {:write_batch, events})
  end

  @doc """
  Gets the current (next to be assigned) sequence number.

  ## Examples

      iex> seq = Core.Events.SequencedWriter.get_sequence(:writer)
      iex> is_integer(seq)
      true
  """
  @spec get_sequence(GenServer.server()) :: pos_integer()
  def get_sequence(writer) do
    GenServer.call(writer, :get_sequence)
  end

  @doc """
  Gets the last written sequence number (current - 1).

  Returns 0 if no events have been written.
  """
  @spec last_sequence(GenServer.server()) :: non_neg_integer()
  def last_sequence(writer) do
    get_sequence(writer) - 1
  end

  @doc """
  Syncs the file to disk, ensuring all writes are durable.
  """
  @spec sync(GenServer.server()) :: :ok | {:error, term()}
  def sync(writer) do
    GenServer.call(writer, :sync)
  end

  # ─────────────────────────────────────────────────────────────
  # Server Callbacks
  # ─────────────────────────────────────────────────────────────

  @impl true
  def init(path) do
    # Ensure directory exists
    path |> Path.dirname() |> File.mkdir_p!()

    # Count existing lines to determine next sequence
    next_seq = count_lines(path) + 1

    # Open file for appending
    {:ok, file} = File.open(path, [:append, :utf8])

    state = %__MODULE__{
      path: path,
      next_seq: next_seq,
      file: file
    }

    {:ok, state}
  end

  @impl true
  def handle_call({:write, event}, _from, state) do
    seq = state.next_seq

    case encode_and_write(event, seq, state.file) do
      :ok ->
        {:reply, {:ok, seq}, %{state | next_seq: seq + 1}}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call({:write_batch, events}, _from, state) do
    {lines, seqs} =
      events
      |> Enum.with_index(state.next_seq)
      |> Enum.map_reduce([], fn {event, seq}, acc ->
        case encode_event(event, seq) do
          {:ok, line} -> {line, [seq | acc]}
          {:error, _} = err -> throw(err)
        end
      end)

    content = Enum.join(lines)

    :ok = IO.write(state.file, content)
    seqs = Enum.reverse(seqs)
    next_seq = state.next_seq + length(events)
    {:reply, {:ok, seqs}, %{state | next_seq: next_seq}}
  catch
    {:error, reason} ->
      {:reply, {:error, reason}, state}
  end

  @impl true
  def handle_call(:get_sequence, _from, state) do
    {:reply, state.next_seq, state}
  end

  @impl true
  def handle_call(:sync, _from, state) do
    result = :file.sync(state.file)
    {:reply, result, state}
  end

  @impl true
  def terminate(_reason, state) do
    if state.file do
      File.close(state.file)
    end

    :ok
  end

  # ─────────────────────────────────────────────────────────────
  # Private Functions
  # ─────────────────────────────────────────────────────────────

  defp count_lines(path) do
    case File.read(path) do
      {:ok, content} ->
        content
        # Handle both Unix (\n) and Windows (\r\n) line endings
        |> String.split(~r/\r?\n/)
        |> Enum.count(&(&1 != ""))

      {:error, :enoent} ->
        0

      {:error, _reason} ->
        # If we can't read the file for other reasons, start at 0
        0
    end
  end

  defp encode_and_write(event, seq, file) do
    case encode_event(event, seq) do
      {:ok, line} ->
        IO.write(file, line)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp encode_event(event, seq) do
    # Add sequence to event as metadata field
    event_with_seq =
      if is_map(event) do
        Map.put(event, :__seq__, seq)
      else
        event
      end

    Serializer.encode_line(event_with_seq)
  end
end
