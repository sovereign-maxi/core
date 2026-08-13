defmodule Core.IdempotencyTest do
  use ExUnit.Case, async: true

  alias Core.Idempotency

  describe "key/2" do
    test "generates key from single component" do
      assert Idempotency.key("deposit", payment_hash: "abc123") == "deposit:abc123"
    end

    test "generates key from multiple components" do
      key = Idempotency.key("reserve", pubkey_hash: "user1", reference: "bet_1")
      assert key == "reserve:user1:bet_1"
    end

    test "generates key with three components" do
      key = Idempotency.key("withdraw", pubkey_hash: "user1", idempotency_key: "req_123")
      # Components are sorted by key name: idempotency_key < pubkey_hash
      assert key == "withdraw:req_123:user1"
    end

    test "converts non-string values to strings" do
      key = Idempotency.key("order", id: 12_345, amount: 5000)
      assert key == "order:5000:12345"
    end

    test "is independent of keyword ordering" do
      a = Idempotency.key("reserve", pubkey_hash: "user1", reference: "bet_1")
      b = Idempotency.key("reserve", reference: "bet_1", pubkey_hash: "user1")
      assert a == b
    end
  end

  describe "content_key/5" do
    test "generates content-based key" do
      timestamp = ~U[2024-01-01 12:00:30Z]
      key = Idempotency.content_key("chat", "user1", "hello world", timestamp)

      assert String.starts_with?(key, "chat:user1:")
      # Should contain content hash and time bucket
      parts = String.split(key, ":")
      assert length(parts) == 4
    end

    test "same content + user + bucket produces same key" do
      timestamp1 = ~U[2024-01-01 12:00:30Z]
      timestamp2 = ~U[2024-01-01 12:00:45Z]

      key1 = Idempotency.content_key("chat", "user1", "hello", timestamp1)
      key2 = Idempotency.content_key("chat", "user1", "hello", timestamp2)

      assert key1 == key2
    end

    test "different content produces different key" do
      timestamp = ~U[2024-01-01 12:00:30Z]

      key1 = Idempotency.content_key("chat", "user1", "hello", timestamp)
      key2 = Idempotency.content_key("chat", "user1", "world", timestamp)

      assert key1 != key2
    end

    test "different users produce different keys" do
      timestamp = ~U[2024-01-01 12:00:30Z]

      key1 = Idempotency.content_key("chat", "user1", "hello", timestamp)
      key2 = Idempotency.content_key("chat", "user2", "hello", timestamp)

      assert key1 != key2
    end

    test "different time buckets produce different keys" do
      timestamp1 = ~U[2024-01-01 12:00:30Z]
      timestamp2 = ~U[2024-01-01 12:01:30Z]

      key1 = Idempotency.content_key("chat", "user1", "hello", timestamp1)
      key2 = Idempotency.content_key("chat", "user1", "hello", timestamp2)

      assert key1 != key2
    end

    test "custom bucket size" do
      # 5-second buckets
      timestamp1 = ~U[2024-01-01 12:00:02Z]
      timestamp2 = ~U[2024-01-01 12:00:07Z]

      key1 = Idempotency.content_key("chat", "user1", "hello", timestamp1, 5)
      key2 = Idempotency.content_key("chat", "user1", "hello", timestamp2, 5)

      assert key1 != key2
    end
  end

  describe "timestamp_key/2" do
    test "generates timestamp-based key" do
      timestamp = ~U[2024-01-01 12:00:00.123456Z]
      key = Idempotency.timestamp_key("event", timestamp)

      assert String.starts_with?(key, "event:")
      # Should contain microsecond unix timestamp
      [_prefix, ts] = String.split(key, ":")
      assert String.to_integer(ts) > 0
    end

    test "different timestamps produce different keys" do
      timestamp1 = ~U[2024-01-01 12:00:00.000001Z]
      timestamp2 = ~U[2024-01-01 12:00:00.000002Z]

      key1 = Idempotency.timestamp_key("event", timestamp1)
      key2 = Idempotency.timestamp_key("event", timestamp2)

      assert key1 != key2
    end
  end

  describe "key_for/2" do
    test "uses custom key function when provided" do
      event = %{__struct__: TestEvent, payment_hash: "abc123", timestamp: DateTime.utc_now()}

      custom_fn = fn %{payment_hash: hash} -> "custom:#{hash}" end

      key = Idempotency.key_for(event, custom_fn)
      assert key == "custom:abc123"
    end

    test "falls back to module + timestamp when no custom function" do
      event = %{__struct__: MyApp.Events.TestEvent, timestamp: ~U[2024-01-01 12:00:00Z]}

      key = Idempotency.key_for(event)
      assert String.starts_with?(key, "TestEvent:")
    end

    test "falls back to module + timestamp when custom returns nil" do
      event = %{__struct__: MyApp.Events.TestEvent, timestamp: ~U[2024-01-01 12:00:00Z]}

      custom_fn = fn _event -> nil end

      key = Idempotency.key_for(event, custom_fn)
      assert String.starts_with?(key, "TestEvent:")
    end

    test "generates random key when no timestamp" do
      event = %{__struct__: MyApp.Events.TestEvent}

      key = Idempotency.key_for(event)
      assert String.starts_with?(key, "TestEvent:")

      # Second call should produce different key (random)
      key2 = Idempotency.key_for(event)
      assert key != key2
    end
  end
end
