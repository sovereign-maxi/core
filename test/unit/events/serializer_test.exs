defmodule Core.Events.SerializerTest do
  use ExUnit.Case, async: true

  alias Core.Events.Serializer
  alias Core.Test.Events.{CreditsReserved, OrderCreated, UserCreated}

  describe "encode/1" do
    test "encodes simple event struct" do
      user_id = Faker.UUID.v4()
      name = Faker.Person.name()
      email = Faker.Internet.email()

      event = %UserCreated{
        user_id: user_id,
        name: name,
        email: email,
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      assert {:ok, json} = Serializer.encode(event)
      assert is_binary(json)

      decoded = Jason.decode!(json)
      assert decoded["_type"] == "Core.Test.Events.UserCreated"
      assert decoded["_v"] == 1
      assert decoded["user_id"] == user_id
      assert decoded["name"] == name
      assert decoded["timestamp"] == "2024-01-15T10:30:00Z"
    end

    test "encodes Decimal as string" do
      pubkey_hash = Faker.String.base64(32)
      reference = "bet_#{Faker.random_between(1, 10_000)}"
      amount = Faker.random_between(1000, 100_000)

      event = %CreditsReserved{
        pubkey_hash: pubkey_hash,
        reference: reference,
        amount: Decimal.new(amount),
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      assert {:ok, json} = Serializer.encode(event)
      decoded = Jason.decode!(json)

      assert decoded["amount"] == to_string(amount)
    end

    test "encodes atoms as strings" do
      event = %OrderCreated{
        order_id: "order_1",
        pubkey_hash: "user_1",
        side: :long,
        amount: Decimal.new("1000"),
        price: Decimal.new("50000"),
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      assert {:ok, json} = Serializer.encode(event)
      decoded = Jason.decode!(json)

      assert decoded["side"] == "long"
    end

    test "encodes nil as null" do
      event = %CreditsReserved{
        pubkey_hash: "abc123",
        reference: "bet_1",
        amount: Decimal.new("5000"),
        expires_at: nil,
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      assert {:ok, json} = Serializer.encode(event)
      decoded = Jason.decode!(json)

      assert decoded["expires_at"] == nil
    end
  end

  describe "encode_line/1" do
    test "appends newline to encoded JSON" do
      event = %UserCreated{
        user_id: "user_123",
        name: "Alice",
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      assert {:ok, line} = Serializer.encode_line(event)
      assert String.ends_with?(line, "\n")
      assert String.contains?(line, "user_123")
    end
  end

  describe "encode!/1" do
    test "returns encoded JSON on success" do
      event = %UserCreated{
        user_id: "user_123",
        name: "Alice",
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      json = Serializer.encode!(event)
      assert is_binary(json)
      assert String.contains?(json, "user_123")
    end
  end

  describe "decode/1" do
    test "decodes JSON back to event struct" do
      original = %UserCreated{
        user_id: "user_123",
        name: "Alice",
        email: "alice@example.com",
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      {:ok, json} = Serializer.encode(original)
      {:ok, decoded} = Serializer.decode(json)

      assert decoded.__struct__ == UserCreated
      assert decoded.user_id == "user_123"
      assert decoded.name == "Alice"
      assert decoded.version == 1
    end

    test "decodes DateTime fields" do
      original = %UserCreated{
        user_id: "user_123",
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      {:ok, json} = Serializer.encode(original)
      {:ok, decoded} = Serializer.decode(json)

      assert decoded.timestamp == ~U[2024-01-15 10:30:00Z]
    end

    test "decodes Decimal fields" do
      original = %CreditsReserved{
        pubkey_hash: "abc123",
        reference: "bet_1",
        amount: Decimal.new("5000"),
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      {:ok, json} = Serializer.encode(original)
      {:ok, decoded} = Serializer.decode(json)

      assert Decimal.equal?(decoded.amount, Decimal.new("5000"))
    end

    test "decodes atom fields" do
      original = %OrderCreated{
        order_id: "order_1",
        pubkey_hash: "user_1",
        side: :long,
        amount: Decimal.new("1000"),
        price: Decimal.new("50000"),
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      {:ok, json} = Serializer.encode(original)
      {:ok, decoded} = Serializer.decode(json)

      assert decoded.side == :long
    end

    test "returns error for missing _type" do
      json = ~s({"name": "test"})
      assert {:error, :missing_type} = Serializer.decode(json)
    end

    test "returns error for unknown event type" do
      json = ~s({"_type": "NonExistent.Event", "_v": 1})
      assert {:error, {:unknown_event_type, "NonExistent.Event"}} = Serializer.decode(json)
    end

    test "returns error for invalid JSON" do
      assert {:error, _} = Serializer.decode("not json")
    end
  end

  describe "decode!/1" do
    test "returns decoded event on success" do
      original = %UserCreated{
        user_id: "user_123",
        name: "Alice",
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      {:ok, json} = Serializer.encode(original)
      decoded = Serializer.decode!(json)

      assert decoded.user_id == "user_123"
    end

    test "raises on decode error" do
      assert_raise RuntimeError, ~r/Decoding failed/, fn ->
        Serializer.decode!("not json")
      end
    end
  end

  describe "decode_file/2" do
    setup do
      tmp_dir = System.tmp_dir!()
      path = Path.join(tmp_dir, "test_events_#{:rand.uniform(1_000_000)}.jsonl")
      on_exit(fn -> File.rm(path) end)
      {:ok, path: path}
    end

    test "decodes JSONL file to list of events", %{path: path} do
      events = [
        %UserCreated{user_id: "1", name: "Alice", timestamp: ~U[2024-01-15 10:30:00Z], version: 1},
        %UserCreated{user_id: "2", name: "Bob", timestamp: ~U[2024-01-15 10:31:00Z], version: 1}
      ]

      content =
        Enum.map_join(events, fn e ->
          {:ok, line} = Serializer.encode_line(e)
          line
        end)

      File.write!(path, content)

      assert {:ok, decoded} = Serializer.decode_file(path)
      assert length(decoded) == 2
      assert Enum.at(decoded, 0).name == "Alice"
      assert Enum.at(decoded, 1).name == "Bob"
    end

    test "skips empty lines", %{path: path} do
      event = %UserCreated{
        user_id: "1",
        name: "Alice",
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      {:ok, line} = Serializer.encode_line(event)

      content = "\n\n#{line}\n\n#{line}\n\n"
      File.write!(path, content)

      assert {:ok, decoded} = Serializer.decode_file(path)
      assert length(decoded) == 2
    end

    test "skips invalid lines by default", %{path: path} do
      event = %UserCreated{
        user_id: "1",
        name: "Alice",
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      {:ok, line} = Serializer.encode_line(event)

      content = "invalid json\n#{line}also invalid\n"
      File.write!(path, content)

      assert {:ok, decoded} = Serializer.decode_file(path)
      assert length(decoded) == 1
    end

    test "logs a warning when skipping invalid lines", %{path: path} do
      event = %UserCreated{
        user_id: "1",
        name: "Alice",
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      {:ok, line} = Serializer.encode_line(event)
      File.write!(path, "invalid json\n#{line}also invalid\n")

      log =
        ExUnit.CaptureLog.capture_log(fn ->
          assert {:ok, decoded} = Serializer.decode_file(path)
          assert length(decoded) == 1
        end)

      assert log =~ "skipped 2 malformed line(s)"
    end

    test "on_error :halt returns an error tuple instead of raising", %{path: path} do
      File.write!(path, "not json\n")

      assert {:error, _reason} = Serializer.decode_file(path, on_error: :halt)
    end

    test "preserves __seq__ metadata through decode" do
      json =
        ~s({"_type":"Core.Test.Events.UserCreated","_v":1,"user_id":"1","name":"A","__seq__":9})

      assert {:ok, event} = Serializer.decode(json)
      assert Map.get(event, :__seq__) == 9
    end

    test "converts float values in decimal fields" do
      json = ~s({"_type":"Core.Test.Events.CreditsReserved","_v":1,"amount":123.45})

      assert {:ok, event} = Serializer.decode(json)
      assert %Decimal{} = event.amount
      assert Decimal.equal?(event.amount, Decimal.from_float(123.45))
    end

    test "returns error for missing file" do
      assert {:error, {:file_error, :enoent}} = Serializer.decode_file("/nonexistent/file.jsonl")
    end
  end

  describe "stream_file/2" do
    setup do
      tmp_dir = System.tmp_dir!()
      path = Path.join(tmp_dir, "test_stream_#{:rand.uniform(1_000_000)}.jsonl")
      on_exit(fn -> File.rm(path) end)
      {:ok, path: path}
    end

    test "streams events from file", %{path: path} do
      events = [
        %UserCreated{user_id: "1", name: "Alice", timestamp: ~U[2024-01-15 10:30:00Z], version: 1},
        %UserCreated{user_id: "2", name: "Bob", timestamp: ~U[2024-01-15 10:31:00Z], version: 1}
      ]

      content =
        Enum.map_join(events, fn e ->
          {:ok, line} = Serializer.encode_line(e)
          line
        end)

      File.write!(path, content)

      results = Serializer.stream_file(path) |> Enum.to_list()

      assert length(results) == 2
      assert match?([{:ok, _}, {:ok, _}], results)
    end

    test "returns errors in stream for invalid lines", %{path: path} do
      event = %UserCreated{
        user_id: "1",
        name: "Alice",
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      {:ok, line} = Serializer.encode_line(event)

      content = "invalid\n#{line}"
      File.write!(path, content)

      results = Serializer.stream_file(path) |> Enum.to_list()

      assert length(results) == 2
      assert match?({:error, _}, Enum.at(results, 0))
      assert match?({:ok, _}, Enum.at(results, 1))
    end
  end

  describe "roundtrip" do
    test "preserves all field types through encode/decode cycle" do
      original = %CreditsReserved{
        pubkey_hash: "abc123",
        reference: "bet_1",
        amount: Decimal.new("5000.50"),
        expires_at: ~U[2024-01-16 10:30:00Z],
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      {:ok, json} = Serializer.encode(original)
      {:ok, decoded} = Serializer.decode(json)

      assert decoded.pubkey_hash == original.pubkey_hash
      assert decoded.reference == original.reference
      assert Decimal.equal?(decoded.amount, original.amount)
      assert decoded.expires_at == original.expires_at
      assert decoded.timestamp == original.timestamp
      assert decoded.version == original.version
    end
  end
end
