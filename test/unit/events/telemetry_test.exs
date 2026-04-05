defmodule Core.Events.TelemetryTest do
  use ExUnit.Case, async: true

  alias Core.Events.Telemetry

  defmodule TestEvents do
    defmodule CreditsReserved do
      defstruct [:pubkey_hash, :reference, :amount, :timestamp, version: 1]
    end

    defmodule UnknownEvent do
      defstruct [:data, version: 1]
    end
  end

  # Use a simplified mock approach since we can't rely on external modules
  defmodule Credits.Events.CreditsReserved do
    defstruct [:pubkey_hash, :reference, :amount, :timestamp, version: 1]
  end

  describe "emit/1" do
    test "emits telemetry for known event types" do
      # Attach a handler to capture telemetry
      test_pid = self()
      handler_id = "test_handler_#{:erlang.unique_integer()}"

      :telemetry.attach(
        handler_id,
        [:credits, :reserve, :success],
        fn event_name, measurements, metadata, _config ->
          send(test_pid, {:telemetry, event_name, measurements, metadata})
        end,
        nil
      )

      event = %Credits.Events.CreditsReserved{
        pubkey_hash: "abc123",
        reference: "bet_1",
        amount: Decimal.new("5000"),
        timestamp: DateTime.utc_now()
      }

      assert :ok = Telemetry.emit(event)

      assert_receive {:telemetry, [:credits, :reserve, :success], measurements, metadata}
      assert measurements.amount == 5000.0
      assert metadata.pubkey_hash == "abc123"
      assert metadata.reference == "bet_1"

      :telemetry.detach(handler_id)
    end

    test "returns :ok for unknown event types" do
      event = %TestEvents.UnknownEvent{data: "test"}
      assert :ok = Telemetry.emit(event)
    end

    test "returns :ok for non-struct values" do
      assert :ok = Telemetry.emit(nil)
      assert :ok = Telemetry.emit(%{})
      assert :ok = Telemetry.emit("string")
    end

    test "handles nil decimal values gracefully" do
      event = %Credits.Events.CreditsReserved{
        pubkey_hash: "abc123",
        reference: "bet_1",
        amount: nil,
        timestamp: DateTime.utc_now()
      }

      # Should not raise
      assert :ok = Telemetry.emit(event)
    end
  end

  describe "attach_handlers/1" do
    test "attaches multiple event handlers" do
      handler_id = "multi_handler_#{:erlang.unique_integer()}"

      result =
        Telemetry.attach_handlers(
          handler_id: handler_id,
          events: [
            [:credits, :reserve, :success],
            [:credits, :reserve, :failed]
          ],
          handler: fn _name, _measurements, _metadata, _config -> :ok end,
          config: %{test: true}
        )

      assert result == :ok

      # Cleanup
      Telemetry.detach_handler(handler_id)
    end

    test "returns error when handler already exists" do
      handler_id = "duplicate_handler_#{:erlang.unique_integer()}"

      :ok =
        Telemetry.attach_handlers(
          handler_id: handler_id,
          events: [[:test, :event]],
          handler: fn _, _, _, _ -> :ok end
        )

      result =
        Telemetry.attach_handlers(
          handler_id: handler_id,
          events: [[:test, :event]],
          handler: fn _, _, _, _ -> :ok end
        )

      assert result == {:error, :already_exists}

      Telemetry.detach_handler(handler_id)
    end
  end

  describe "detach_handler/1" do
    test "detaches an existing handler" do
      handler_id = "detach_test_#{:erlang.unique_integer()}"

      :ok =
        Telemetry.attach_handlers(
          handler_id: handler_id,
          events: [[:test, :event]],
          handler: fn _, _, _, _ -> :ok end
        )

      assert :ok = Telemetry.detach_handler(handler_id)
    end

    test "returns error for non-existent handler" do
      result = Telemetry.detach_handler("non_existent_handler")
      assert result == {:error, :not_found}
    end
  end

  describe "list_handlers/0" do
    test "returns list of handlers" do
      handlers = Telemetry.list_handlers()
      assert is_list(handlers)
    end
  end
end
