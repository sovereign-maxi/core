defmodule Core.Events.Loader do
  @moduledoc """
  Load and migrate events from JSONL files.

  Combines serialization and migration into a single loading step.

  ## Examples

      # Load without migration
      {:ok, events} = Core.Events.Loader.load("events.jsonl")

      # Load with migration
      {:ok, events} = Core.Events.Loader.load_and_migrate("events.jsonl", MyMigrations)

      # Stream for large files
      Core.Events.Loader.stream("events.jsonl")
      |> Stream.filter(&match?({:ok, _}, &1))
      |> Enum.each(&process_event/1)
  """

  alias Core.Events.{Migrator, Serializer}

  @doc """
  Loads events from a JSONL file.

  ## Options

  - `:registry` - Event type registry for custom module resolution
  - `:on_error` - `:skip` (default) or `:halt`

  ## Examples

      iex> {:ok, events} = Core.Events.Loader.load("events.jsonl")
      iex> is_list(events)
      true
  """
  @spec load(Path.t(), keyword()) :: {:ok, [struct()]} | {:error, term()}
  def load(path, opts \\ []) do
    Serializer.decode_file(path, opts)
  end

  @doc """
  Loads events from file, migrating to current versions.

  ## Options

  - `:registry` - Event type registry for custom module resolution
  - `:migrations` - Migration registry module
  - `:on_error` - `:skip` (default) or `:halt`

  ## Examples

      iex> {:ok, events} = Core.Events.Loader.load_and_migrate("events.jsonl", MyMigrations)
      iex> Enum.all?(events, &(&1.version == current_version))
      true
  """
  @spec load_and_migrate(Path.t(), module(), keyword()) :: {:ok, [struct()]} | {:error, term()}
  def load_and_migrate(path, migrations, opts \\ []) do
    with {:ok, events} <- Serializer.decode_file(path, opts) do
      migrated = Migrator.migrate_all(events, migrations)
      {:ok, migrated}
    end
  end

  @doc """
  Streams events from a JSONL file.

  Returns a Stream of `{:ok, event}` or `{:error, reason}` tuples.

  Useful for processing large files without loading all into memory.

  ## Examples

      Core.Events.Loader.stream("events.jsonl")
      |> Stream.filter(&match?({:ok, _}, &1))
      |> Stream.map(fn {:ok, e} -> e end)
      |> Enum.take(100)
  """
  @spec stream(Path.t(), keyword()) :: Enumerable.t()
  def stream(path, opts \\ []) do
    Serializer.stream_file(path, opts)
  end

  @doc """
  Streams events with migration applied.

  ## Examples

      Core.Events.Loader.stream_and_migrate("events.jsonl", MyMigrations)
      |> Enum.each(&process_event/1)
  """
  @spec stream_and_migrate(Path.t(), module(), keyword()) :: Enumerable.t()
  def stream_and_migrate(path, migrations, opts \\ []) do
    path
    |> stream(opts)
    |> Stream.map(fn
      {:ok, event} -> {:ok, Migrator.migrate(event, migrations)}
      error -> error
    end)
  end

  @doc """
  Counts events in a JSONL file without fully loading them.

  ## Examples

      iex> Core.Events.Loader.count("events.jsonl")
      {:ok, 1523}
  """
  @spec count(Path.t()) :: {:ok, non_neg_integer()} | {:error, term()}
  def count(path) do
    count =
      path
      |> File.stream!()
      |> Stream.map(&String.trim/1)
      |> Stream.reject(&(&1 == ""))
      |> Enum.count()

    {:ok, count}
  rescue
    e in File.Error -> {:error, {:file_error, e.reason}}
  end

  @doc """
  Loads events matching a filter predicate.

  The filter receives raw decoded JSON (as a map) before struct conversion.
  This is useful for filtering by type without loading all events.

  ## Examples

      # Load only CreditsReserved events
      {:ok, events} = Core.Events.Loader.load_filtered("events.jsonl", fn data ->
        data["_type"] == "Credits.Events.CreditsReserved"
      end)
  """
  @spec load_filtered(Path.t(), (map() -> boolean()), keyword()) ::
          {:ok, [struct()]} | {:error, term()}
  def load_filtered(path, filter_fn, opts \\ []) do
    events =
      path
      |> File.stream!()
      |> Stream.map(&String.trim/1)
      |> Stream.reject(&(&1 == ""))
      |> Stream.map(&Jason.decode/1)
      |> Stream.filter(fn
        {:ok, data} -> filter_fn.(data)
        _ -> false
      end)
      |> Stream.map(fn {:ok, data} -> build_from_data(data, opts) end)
      |> Stream.filter(&match?({:ok, _}, &1))
      |> Enum.map(fn {:ok, event} -> event end)

    {:ok, events}
  rescue
    e in File.Error -> {:error, {:file_error, e.reason}}
  end

  defp build_from_data(data, opts) do
    # Re-encode and decode through serializer to get proper struct
    with {:ok, json} <- Jason.encode(data) do
      Serializer.decode(json, opts)
    end
  end
end
