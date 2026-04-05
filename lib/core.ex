defmodule Core do
  @moduledoc """
  Core infrastructure package for stateless event-driven applications.

  This package provides cross-cutting concerns for event-driven architectures:

  - **Events.Serializer** - JSONL event serialization/deserialization
  - **Events.Migrator** - Event version migration
  - **Events.Loader** - Load and stream events from files
  - **Precision** - Decimal precision rules for financial calculations
  - **Idempotency** - Idempotency key generation
  - **IdempotencyStore** - Track processed operations to prevent duplicates
  - **Monitor.System** - BEAM VM system metrics collection
  - **Monitor.Alert** - Alert rule evaluation and state machine
  - **Monitor.Health** - Health check behaviour and aggregation
  - **Monitor.Events** - Monitoring event structs

  ## Event Pattern

  All packages use a consistent event handler pattern:

      @spec handle(input_event, context) :: {:ok, [output_event]} | {:error, reason, [output_event]}

  Events are pure data structures (structs) that are:
  - Serializable to JSONL
  - Versioned for schema evolution
  - Immutable once created

  ## Usage

      # Serialize events
      {:ok, json} = Core.Events.Serializer.encode(event)
      {:ok, event} = Core.Events.Serializer.decode(json)

      # Load from file
      {:ok, events} = Core.Events.Loader.load("events.jsonl")

      # Financial precision
      amount = Core.Precision.sats(5000)
      fee = Core.Precision.calculate_fee(amount, rate)

      # Idempotency
      key = Core.Idempotency.key("deposit", payment_hash: hash)
      case Core.Idempotency.Store.check_and_mark(store, key) do
        :ok -> process_event(event)
        {:already_processed, _} -> :skip
      end
  """
end
