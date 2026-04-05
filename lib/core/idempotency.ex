defmodule Core.Idempotency do
  @moduledoc """
  Idempotency key generation for event deduplication.

  Provides functions to generate unique idempotency keys for events
  to prevent duplicate processing.

  ## Key Patterns

  Different event types use different key strategies:

  - **Natural keys** (payment_hash, invoice_id) - Use the naturally unique identifier
  - **Composite keys** (user + reference) - Combine user identifier with operation reference
  - **Content-based keys** - Hash the content + time bucket for deduplication

  ## Examples

      # Natural key
      key = Core.Idempotency.key("deposit", payment_hash: "abc123")
      # => "deposit:abc123"

      # Composite key
      key = Core.Idempotency.key("reserve", pubkey_hash: "user1", reference: "bet_1")
      # => "reserve:user1:bet_1"

      # Content-based key
      key = Core.Idempotency.content_key("chat", "user1", "hello world", ~U[2024-01-01 12:00:00Z])
      # => "chat:user1:2cf24dba:26297400"
  """

  @doc """
  Generates an idempotency key from components.

  ## Examples

      iex> Core.Idempotency.key("deposit", payment_hash: "abc123")
      "deposit:abc123"

      iex> Core.Idempotency.key("reserve", pubkey_hash: "user1", reference: "bet_1")
      "reserve:user1:bet_1"

      iex> Core.Idempotency.key("withdraw", pubkey_hash: "user1", idempotency_key: "req_123")
      "withdraw:user1:req_123"
  """
  @spec key(String.t(), keyword()) :: String.t()
  def key(prefix, components) do
    parts =
      components
      |> Keyword.values()
      |> Enum.map(&to_string/1)

    Enum.join([prefix | parts], ":")
  end

  @doc """
  Generates a content-based idempotency key.

  Useful for deduplicating events where the same content might be
  submitted multiple times within a time window (e.g., chat messages).

  ## Parameters

  - `prefix` - Key prefix (e.g., "chat")
  - `user_id` - User identifier
  - `content` - Content to hash
  - `timestamp` - Event timestamp (used for bucketing)
  - `bucket_seconds` - Time bucket size in seconds (default: 60)

  ## Examples

      iex> Core.Idempotency.content_key("chat", "user1", "hello", ~U[2024-01-01 12:00:30Z])
      "chat:user1:5d41402a:1704110400"
  """
  @spec content_key(String.t(), String.t(), String.t(), DateTime.t(), pos_integer()) :: String.t()
  def content_key(prefix, user_id, content, timestamp, bucket_seconds \\ 60) do
    content_hash =
      :crypto.hash(:sha256, content)
      |> Base.encode16(case: :lower)
      |> String.slice(0, 8)

    bucket = div(DateTime.to_unix(timestamp), bucket_seconds) * bucket_seconds

    "#{prefix}:#{user_id}:#{content_hash}:#{bucket}"
  end

  @doc """
  Generates a timestamp-based idempotency key.

  Uses microsecond precision for uniqueness. This provides weak
  idempotency - mainly for logging and audit trails.

  ## Examples

      iex> key = Core.Idempotency.timestamp_key("event", ~U[2024-01-01 12:00:00.123456Z])
      iex> String.starts_with?(key, "event:")
      true
  """
  @spec timestamp_key(String.t(), DateTime.t()) :: String.t()
  def timestamp_key(prefix, timestamp) do
    unix_us = DateTime.to_unix(timestamp, :microsecond)
    "#{prefix}:#{unix_us}"
  end

  @doc """
  Extracts the idempotency key from an event struct.

  Uses the event's module to determine the key strategy.
  Falls back to timestamp-based key if no specific strategy.

  Apps should override this with their own implementation
  that knows about their event types.

  ## Examples

      iex> event = %MyApp.Events.DepositConfirmed{payment_hash: "abc123", timestamp: DateTime.utc_now()}
      iex> Core.Idempotency.key_for(event, &MyApp.Idempotency.key_for/1)
      "deposit:abc123"
  """
  @spec key_for(struct(), (struct() -> String.t() | nil) | nil) :: String.t()
  def key_for(event, custom_key_fn \\ nil)

  def key_for(%{__struct__: module, timestamp: timestamp} = event, custom_key_fn) do
    custom_result = custom_key_fn && custom_key_fn.(event)

    if custom_result do
      custom_result
    else
      # Default: module name + timestamp
      module_name = module |> Module.split() |> List.last()
      timestamp_key(module_name, timestamp)
    end
  end

  def key_for(%{__struct__: module} = _event, _custom_key_fn) do
    # No timestamp, generate random suffix
    module_name = module |> Module.split() |> List.last()
    random = :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
    "#{module_name}:#{random}"
  end
end
