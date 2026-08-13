defmodule Core.Events.Serializer do
  @moduledoc """
  JSONL event serialization.

  Encodes Elixir event structs to JSON lines.
  Decodes JSON lines back to typed event structs.

  ## Format

  Events are serialized to JSONL (JSON Lines) with one event per line:

      {"_type":"Credits.Events.CreditsReserved","_v":1,"pubkey_hash":"abc123",...}

  ## Serialization Rules

  | Elixir Type | JSON Representation |
  |-------------|---------------------|
  | Module (event type) | `_type` string |
  | Version | `_v` integer |
  | `Decimal` | String |
  | `DateTime` | ISO8601 string |
  | Atom | String |
  | Map | Object |
  | List | Array |
  | `nil` | `null` |

  ## Examples

      iex> event = %MyApp.Events.UserCreated{name: "Alice", version: 1}
      iex> {:ok, json} = Core.Events.Serializer.encode(event)
      iex> String.contains?(json, "MyApp.Events.UserCreated")
      true
  """

  require Logger

  @type_key "_type"
  @version_key "_v"

  # List of known atom fields that should be converted back to atoms on decode
  @atom_fields ~w(
    channel reason side type period formula source pair asset status
    direction order_type order_side position_side market_type
  )a

  # List of known decimal fields
  @decimal_fields ~w(
    amount fee price final_amount change_returned net_amount
    stake_sats entry_price exit_price liquidation_price pnl
    rate balance reserved available
  )a

  # List of known datetime fields
  @datetime_fields ~w(timestamp expires_at created_at updated_at settled_at)a

  # ─────────────────────────────────────────────────────────────
  # Encoding
  # ─────────────────────────────────────────────────────────────

  @doc """
  Encodes an event struct to a JSON string (single line).

  ## Examples

      iex> event = %{__struct__: MyEvent, name: "test", version: 1}
      iex> {:ok, json} = Core.Events.Serializer.encode(event)
      iex> is_binary(json)
      true
  """
  @spec encode(struct()) :: {:ok, String.t()} | {:error, term()}
  def encode(%{__struct__: module} = event) do
    version = Map.get(event, :version, 1)

    data =
      event
      |> Map.from_struct()
      |> Map.delete(:version)
      |> Map.put(@type_key, module_to_string(module))
      |> Map.put(@version_key, version)
      |> transform_values()

    Jason.encode(data)
  end

  @doc """
  Encodes an event to a JSONL line (with newline).

  ## Examples

      iex> event = %{__struct__: MyEvent, name: "test", version: 1}
      iex> {:ok, line} = Core.Events.Serializer.encode_line(event)
      iex> String.ends_with?(line, "\\n")
      true
  """
  @spec encode_line(struct()) :: {:ok, String.t()} | {:error, term()}
  def encode_line(event) do
    case encode(event) do
      {:ok, json} -> {:ok, json <> "\n"}
      error -> error
    end
  end

  @doc """
  Encodes an event, raising on error.
  """
  @spec encode!(struct()) :: String.t()
  def encode!(event) do
    case encode(event) do
      {:ok, json} -> json
      {:error, reason} -> raise "Encoding failed: #{inspect(reason)}"
    end
  end

  defp module_to_string(module) do
    module
    |> Module.split()
    |> Enum.join(".")
  end

  defp transform_values(map) when is_map(map) do
    Map.new(map, fn {k, v} -> {k, transform_value(v)} end)
  end

  defp transform_value(%Decimal{} = d), do: Decimal.to_string(d)
  defp transform_value(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp transform_value(atom) when is_atom(atom) and not is_nil(atom), do: Atom.to_string(atom)

  defp transform_value(%{__struct__: _} = struct),
    do: struct |> Map.from_struct() |> transform_values()

  defp transform_value(map) when is_map(map), do: transform_values(map)
  defp transform_value(list) when is_list(list), do: Enum.map(list, &transform_value/1)
  defp transform_value(other), do: other

  # ─────────────────────────────────────────────────────────────
  # Decoding
  # ─────────────────────────────────────────────────────────────

  @doc """
  Decodes a JSON string to an event struct.

  ## Options

  - `:registry` - Module that implements `module_for_type/1` for custom type resolution
  - `:safe_atoms` - List of additional atoms that are safe to create (default: [])

  ## Examples

      iex> json = ~s({"_type":"MyApp.Events.Test","_v":1,"name":"test"})
      iex> {:ok, event} = Core.Events.Serializer.decode(json)
      iex> event.name
      "test"
  """
  @spec decode(String.t(), keyword()) :: {:ok, struct()} | {:error, term()}
  def decode(json, opts \\ []) do
    with {:ok, data} <- Jason.decode(json),
         {:ok, module} <- get_module(data, opts) do
      build_event(module, data)
    end
  end

  @doc """
  Decodes a JSON string, raising on error.
  """
  @spec decode!(String.t(), keyword()) :: struct()
  def decode!(json, opts \\ []) do
    case decode(json, opts) do
      {:ok, event} -> event
      {:error, reason} -> raise "Decoding failed: #{inspect(reason)}"
    end
  end

  @doc """
  Decodes a JSONL file to a list of events.

  ## Options

  - `:registry` - Module for custom type resolution
  - `:on_error` - `:skip` (default) or `:halt`. With `:skip`, malformed
    lines are dropped and a warning is logged with the count (a torn
    final line after a crash is expected; a corrupt middle is not).
    With `:halt`, decoding stops and `{:error, reason}` is returned.

  ## Examples

      iex> {:ok, events} = Core.Events.Serializer.decode_file("events.jsonl")
      iex> is_list(events)
      true
  """
  @spec decode_file(Path.t(), keyword()) :: {:ok, [struct()]} | {:error, term()}
  def decode_file(path, opts \\ []) do
    on_error = Keyword.get(opts, :on_error, :skip)

    try do
      results =
        path
        |> File.stream!()
        |> Stream.map(&String.trim/1)
        |> Stream.reject(&(&1 == ""))
        |> Stream.map(&decode(&1, opts))

      case on_error do
        :skip ->
          {events, skipped} =
            Enum.reduce(results, {[], 0}, fn
              {:ok, event}, {acc, count} -> {[event | acc], count}
              {:error, _reason}, {acc, count} -> {acc, count + 1}
            end)

          if skipped > 0 do
            Logger.warning(
              "Serializer.decode_file: skipped #{skipped} malformed line(s) in #{path}"
            )
          end

          {:ok, Enum.reverse(events)}

        :halt ->
          results
          |> Enum.reduce_while({:ok, []}, fn
            {:ok, event}, {:ok, acc} -> {:cont, {:ok, [event | acc]}}
            {:error, reason}, _acc -> {:halt, {:error, reason}}
          end)
          |> case do
            {:ok, events} -> {:ok, Enum.reverse(events)}
            {:error, _reason} = err -> err
          end
      end
    rescue
      e in File.Error -> {:error, {:file_error, e.reason}}
    end
  end

  @doc """
  Streams events from a JSONL file.

  Returns a Stream that yields `{:ok, event}` or `{:error, reason}` tuples.
  """
  @spec stream_file(Path.t(), keyword()) :: Enumerable.t()
  def stream_file(path, opts \\ []) do
    path
    |> File.stream!()
    |> Stream.map(&String.trim/1)
    |> Stream.reject(&(&1 == ""))
    |> Stream.map(&decode(&1, opts))
  end

  defp get_module(%{@type_key => type_string}, opts) do
    registry = Keyword.get(opts, :registry)

    if registry && function_exported?(registry, :module_for_type, 1) do
      case registry.module_for_type(type_string) do
        {:ok, module} -> {:ok, module}
        :error -> resolve_module(type_string)
      end
    else
      resolve_module(type_string)
    end
  end

  defp get_module(_, _opts), do: {:error, :missing_type}

  defp resolve_module(type_string) do
    parts = String.split(type_string, ".")

    # Use safe_concat to avoid creating atoms for non-existing modules.
    case safe_module_concat(parts) do
      {:ok, module} ->
        if function_exported?(module, :__struct__, 0) do
          {:ok, module}
        else
          {:error, {:unknown_event_type, type_string}}
        end

      :error ->
        {:error, {:unknown_event_type, type_string}}
    end
  end

  defp safe_module_concat(parts) do
    # Verify all parts exist as atoms before concatenating,
    # preventing atom table exhaustion from crafted _type values.
    atoms =
      Enum.reduce_while(parts, [], fn part, acc ->
        case safe_to_existing_atom(part) do
          nil -> {:halt, :error}
          atom -> {:cont, [atom | acc]}
        end
      end)

    case atoms do
      :error -> :error
      atom_list -> {:ok, Module.concat(Enum.reverse(atom_list))}
    end
  end

  defp build_event(module, data) do
    version = Map.get(data, @version_key, 1)

    # Get struct keys (atoms)
    struct_keys = module.__struct__() |> Map.keys() |> MapSet.new()

    # Transform data back to Elixir types
    fields =
      data
      |> Map.drop([@type_key, @version_key])
      |> Enum.reduce(%{}, fn {key, value}, acc ->
        atom_key = safe_to_existing_atom(key)

        if atom_key && MapSet.member?(struct_keys, atom_key) do
          transformed = transform_from_json(atom_key, value)
          Map.put(acc, atom_key, transformed)
        else
          acc
        end
      end)
      |> Map.put(:version, version)

    event = struct(module, fields)

    # Reattach the sequence marker stamped by SequencedWriter. It is not
    # a struct field, so the key filter above drops it — and without it,
    # partial replay (Replayer.replay_from/4) silently filters out every
    # event (the sequence defaults to 0).
    event =
      case Map.get(data, "__seq__") do
        seq when is_integer(seq) -> Map.put(event, :__seq__, seq)
        _other -> event
      end

    {:ok, event}
  rescue
    ArgumentError -> {:error, :unknown_field}
  end

  defp safe_to_existing_atom(key) when is_binary(key) do
    String.to_existing_atom(key)
  rescue
    ArgumentError -> nil
  end

  defp safe_to_existing_atom(key) when is_atom(key), do: key

  # Type-aware reverse transformation
  defp transform_from_json(key, value) when key in @datetime_fields and is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, dt, _} -> dt
      _ -> value
    end
  end

  defp transform_from_json(key, value) when key in @decimal_fields and is_binary(value) do
    Decimal.new(value)
  rescue
    Decimal.Error -> value
  end

  defp transform_from_json(key, value) when key in @decimal_fields and is_integer(value) do
    Decimal.new(value)
  end

  defp transform_from_json(key, value) when key in @decimal_fields and is_float(value) do
    Decimal.from_float(value)
  end

  defp transform_from_json(key, value) when key in @atom_fields and is_binary(value) do
    safe_to_existing_atom(value) || value
  end

  defp transform_from_json(_key, value), do: value
end
