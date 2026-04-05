defmodule Core.Events.Telemetry do
  @moduledoc """
  Standard telemetry emission for events.

  Emits telemetry events that can be attached to metrics systems.
  Each package's events map to specific telemetry event names.

  ## Telemetry Event Names

  | Package | Event Pattern |
  |---------|---------------|
  | oracle | `[:oracle, :price, :*]` |
  | crypto | `[:crypto, :auth, :*]` |
  | breez | `[:breez, :payment, :*]` |
  | social | `[:social, :chat, :*]` |
  | credits | `[:credits, :reserve, :*]` |

  ## Usage

      # Emit telemetry for an event
      Core.Events.Telemetry.emit(event)

      # Attach handlers in your app
      Core.Events.Telemetry.attach_handlers(
        handler_id: "my_metrics",
        events: [
          [:credits, :reserve, :success],
          [:credits, :reserve, :failed]
        ],
        handler: &MyApp.Metrics.handle_event/4
      )
  """

  require Logger

  @doc """
  Emits telemetry for an event struct.

  Maps event types to telemetry event names and extracts
  measurements and metadata from the event fields.

  ## Examples

      iex> event = %Credits.Events.CreditsReserved{amount: Decimal.new("5000"), ...}
      iex> Core.Events.Telemetry.emit(event)
      :ok
  """
  @spec emit(any()) :: :ok
  def emit(%{__struct__: module} = event) do
    case telemetry_info(module) do
      {event_name, measurements_fn, metadata_fn} ->
        try do
          measurements = measurements_fn.(event)
          metadata = metadata_fn.(event)
          :telemetry.execute(event_name, measurements, metadata)
        rescue
          _ -> :ok
        catch
          _, _ -> :ok
        end

      nil ->
        :ok
    end

    :ok
  end

  def emit(_), do: :ok

  @doc """
  Attaches telemetry handlers for events.

  ## Options

  - `:handler_id` - Unique identifier for this handler (required)
  - `:events` - List of telemetry event names to handle (required)
  - `:handler` - Handler function `(event_name, measurements, metadata, config) -> :ok` (required)
  - `:config` - Optional config passed to handler (default: %{})

  ## Examples

      Core.Events.Telemetry.attach_handlers(
        handler_id: "my_app_metrics",
        events: [
          [:credits, :reserve, :success],
          [:credits, :deposit, :credited]
        ],
        handler: &MyApp.Metrics.handle_event/4,
        config: %{reporter: MyApp.Reporter}
      )
  """
  @spec attach_handlers(keyword()) :: :ok | {:error, :already_exists}
  def attach_handlers(opts) do
    handler_id = Keyword.fetch!(opts, :handler_id)
    events = Keyword.fetch!(opts, :events)
    handler = Keyword.fetch!(opts, :handler)
    config = Keyword.get(opts, :config, %{})

    :telemetry.attach_many(handler_id, events, handler, config)
  end

  @doc """
  Detaches a telemetry handler by ID.
  """
  @spec detach_handler(String.t() | atom()) :: :ok | {:error, :not_found}
  def detach_handler(handler_id) do
    :telemetry.detach(handler_id)
  end

  @doc """
  Lists all registered telemetry handlers.
  """
  @spec list_handlers() :: [map()]
  def list_handlers do
    :telemetry.list_handlers([])
  end

  # ─────────────────────────────────────────────────────────────
  # Event Mappings
  # ─────────────────────────────────────────────────────────────

  # Returns {telemetry_event_name, measurements_fn, metadata_fn} or nil
  # Uses string suffix matching to support both real modules and test mocks

  defp telemetry_info(module) do
    module_name = Atom.to_string(module)

    credits_telemetry(module_name) ||
      oracle_telemetry(module_name) ||
      oracle_stream_telemetry(module_name) ||
      crypto_telemetry(module_name) ||
      breez_telemetry(module_name) ||
      social_telemetry(module_name) ||
      core_monitor_telemetry(module_name)
  end

  defp credits_telemetry(module_name) do
    cond do
      String.ends_with?(module_name, "Credits.Events.CreditsReserved") ->
        {
          [:credits, :reserve, :success],
          fn e -> %{amount: decimal_to_float(Map.get(e, :amount))} end,
          fn e -> %{pubkey_hash: Map.get(e, :pubkey_hash), reference: Map.get(e, :reference)} end
        }

      String.ends_with?(module_name, "Credits.Events.ReservationFailed") ->
        {
          [:credits, :reserve, :failed],
          fn _e -> %{count: 1} end,
          fn e -> %{pubkey_hash: Map.get(e, :pubkey_hash), reason: Map.get(e, :reason)} end
        }

      String.ends_with?(module_name, "Credits.Events.CreditsReleased") ->
        {
          [:credits, :release, :success],
          fn e -> %{amount: decimal_to_float(Map.get(e, :amount))} end,
          fn e ->
            %{
              pubkey_hash: Map.get(e, :pubkey_hash),
              reference: Map.get(e, :reference),
              reason: Map.get(e, :reason)
            }
          end
        }

      String.ends_with?(module_name, "Credits.Events.CreditsConfirmed") ->
        {
          [:credits, :confirm, :success],
          fn e -> %{amount: decimal_to_float(Map.get(e, :final_amount))} end,
          fn e -> %{pubkey_hash: Map.get(e, :pubkey_hash), reference: Map.get(e, :reference)} end
        }

      String.ends_with?(module_name, "Credits.Events.BalanceCredited") ->
        {
          [:credits, :deposit, :credited],
          fn e -> %{amount: decimal_to_float(Map.get(e, :amount))} end,
          fn e -> %{pubkey_hash: Map.get(e, :pubkey_hash), reason: Map.get(e, :reason)} end
        }

      String.ends_with?(module_name, "Credits.Events.WithdrawalProcessed") ->
        {
          [:credits, :withdrawal, :processed],
          fn e ->
            %{
              amount: decimal_to_float(Map.get(e, :amount)),
              net_amount: decimal_to_float(Map.get(e, :net_amount))
            }
          end,
          fn e -> %{pubkey_hash: Map.get(e, :pubkey_hash)} end
        }

      String.ends_with?(module_name, "Credits.Events.WithdrawalFailed") ->
        {
          [:credits, :withdrawal, :failed],
          fn _e -> %{count: 1} end,
          fn e -> %{pubkey_hash: Map.get(e, :pubkey_hash), reason: Map.get(e, :reason)} end
        }

      true ->
        nil
    end
  end

  defp oracle_telemetry(module_name) do
    cond do
      String.ends_with?(module_name, "Oracle.Events.PriceUpdated") ->
        {
          [:oracle, :price, :aggregated],
          fn e ->
            %{
              price: decimal_to_float(Map.get(e, :price)),
              source_count: length(Map.get(e, :sources) || [])
            }
          end,
          fn e -> %{pair: Map.get(e, :pair)} end
        }

      String.ends_with?(module_name, "Oracle.Events.PriceStale") ->
        {
          [:oracle, :price, :stale],
          fn e -> %{threshold_seconds: Map.get(e, :threshold_seconds)} end,
          fn e -> %{pair: Map.get(e, :pair)} end
        }

      String.ends_with?(module_name, "Oracle.Events.SourceFailed") ->
        {
          [:oracle, :source, :failed],
          fn _e -> %{count: 1} end,
          fn e ->
            %{
              source: Map.get(e, :source),
              pair: Map.get(e, :pair),
              reason: inspect(Map.get(e, :reason))
            }
          end
        }

      String.ends_with?(module_name, "Oracle.Events.SourceOutlier") ->
        {
          [:oracle, :source, :outlier],
          fn e -> %{deviation_percent: Map.get(e, :deviation_percent)} end,
          fn e -> %{source: Map.get(e, :source), pair: Map.get(e, :pair)} end
        }

      String.ends_with?(module_name, "Oracle.Events.DerivedPriceUpdated") ->
        {
          [:oracle, :derived, :calculated],
          fn e -> %{price: decimal_to_float(Map.get(e, :price))} end,
          fn e -> %{pair: Map.get(e, :pair), formula: Map.get(e, :formula)} end
        }

      true ->
        nil
    end
  end

  defp oracle_stream_telemetry(module_name) do
    cond do
      String.ends_with?(module_name, "Oracle.Events.StreamConnected") ->
        {
          [:oracle, :stream, :connected],
          fn e -> %{channel_count: length(Map.get(e, :channels) || [])} end,
          fn e -> %{source: Map.get(e, :source)} end
        }

      String.ends_with?(module_name, "Oracle.Events.StreamDisconnected") ->
        {
          [:oracle, :stream, :disconnected],
          fn e -> %{attempt: Map.get(e, :attempt, 0)} end,
          fn e -> %{source: Map.get(e, :source), reason: inspect(Map.get(e, :reason))} end
        }

      String.ends_with?(module_name, "Oracle.Events.StreamError") ->
        {
          [:oracle, :stream, :error],
          fn _e -> %{count: 1} end,
          fn e -> %{source: Map.get(e, :source), reason: inspect(Map.get(e, :reason))} end
        }

      String.ends_with?(module_name, "Oracle.Events.StreamHealthChanged") ->
        {
          [:oracle, :stream, :health_changed],
          fn _e -> %{count: 1} end,
          fn e -> %{source: Map.get(e, :source), status: Map.get(e, :status)} end
        }

      true ->
        nil
    end
  end

  defp crypto_telemetry(module_name) do
    cond do
      String.ends_with?(module_name, "Crypto.Events.ChallengeCreated") ->
        {
          [:crypto, :challenge, :created],
          fn _e -> %{count: 1} end,
          fn e -> %{pubkey_hash: Map.get(e, :pubkey_hash)} end
        }

      String.ends_with?(module_name, "Crypto.Events.AuthSucceeded") ->
        {
          [:crypto, :auth, :succeeded],
          fn _e -> %{count: 1} end,
          fn e -> %{pubkey_hash: Map.get(e, :pubkey_hash)} end
        }

      String.ends_with?(module_name, "Crypto.Events.AuthFailed") ->
        {
          [:crypto, :auth, :failed],
          fn _e -> %{count: 1} end,
          fn e -> %{pubkey_hash: Map.get(e, :pubkey_hash), reason: Map.get(e, :reason)} end
        }

      String.ends_with?(module_name, "Crypto.Events.TokenCreated") ->
        {
          [:crypto, :token, :created],
          fn _e -> %{count: 1} end,
          fn e -> %{pubkey_hash: Map.get(e, :pubkey_hash)} end
        }

      String.ends_with?(module_name, "Crypto.Events.TokenVerified") ->
        {
          [:crypto, :token, :verified],
          fn _e -> %{count: 1} end,
          fn e -> %{pubkey_hash: Map.get(e, :pubkey_hash)} end
        }

      String.ends_with?(module_name, "Crypto.Events.TokenInvalid") ->
        {
          [:crypto, :token, :invalid],
          fn _e -> %{count: 1} end,
          fn e -> %{reason: Map.get(e, :reason)} end
        }

      true ->
        nil
    end
  end

  defp breez_telemetry(module_name) do
    cond do
      String.ends_with?(module_name, "Breez.Events.InvoiceCreated") ->
        {
          [:breez, :invoice, :created],
          fn e -> %{amount_sats: Map.get(e, :amount_sats, 0)} end,
          fn e -> %{pubkey_hash: Map.get(e, :pubkey_hash)} end
        }

      String.ends_with?(module_name, "Breez.Events.PaymentSent") ->
        {
          [:breez, :payment, :sent],
          fn e -> %{amount_sats: Map.get(e, :amount_sats, 0)} end,
          fn _e -> %{} end
        }

      String.ends_with?(module_name, "Breez.Events.PaymentFailed") ->
        {
          [:breez, :payment, :failed],
          fn _e -> %{count: 1} end,
          fn e -> %{reason: Map.get(e, :reason)} end
        }

      String.ends_with?(module_name, "Breez.Events.DepositConfirmed") ->
        {
          [:breez, :deposit, :confirmed],
          fn e -> %{amount_sats: Map.get(e, :amount_sats, 0)} end,
          fn e -> %{channel: Map.get(e, :channel)} end
        }

      String.ends_with?(module_name, "Breez.Events.WithdrawalConfirmed") ->
        {
          [:breez, :withdrawal, :confirmed],
          fn e -> %{amount_sats: Map.get(e, :amount_sats, 0)} end,
          fn _e -> %{} end
        }

      true ->
        nil
    end
  end

  defp social_telemetry(module_name) do
    cond do
      String.ends_with?(module_name, "Social.Events.ChatMessageValidated") ->
        {
          [:social, :chat, :validated],
          fn _e -> %{count: 1} end,
          fn e -> %{channel: Map.get(e, :channel)} end
        }

      String.ends_with?(module_name, "Social.Events.ChatMessageRejected") ->
        {
          [:social, :chat, :rejected],
          fn _e -> %{count: 1} end,
          fn e -> %{reason: Map.get(e, :reason)} end
        }

      String.ends_with?(module_name, "Social.Events.FeedItemCreated") ->
        {
          [:social, :feed, :created],
          fn _e -> %{count: 1} end,
          fn e -> %{type: Map.get(e, :type)} end
        }

      String.ends_with?(module_name, "Social.Events.LeaderboardComputed") ->
        {
          [:social, :leaderboard, :computed],
          fn e -> %{entry_count: length(Map.get(e, :entries) || [])} end,
          fn e -> %{period: Map.get(e, :period)} end
        }

      String.ends_with?(module_name, "Social.Events.WhaleAlert") ->
        {
          [:social, :alert, :whale],
          fn e -> %{amount_sats: Map.get(e, :amount_sats, 0)} end,
          fn e -> %{type: Map.get(e, :type), pseudonym: Map.get(e, :pseudonym)} end
        }

      true ->
        nil
    end
  end

  defp core_monitor_telemetry(module_name) do
    cond do
      String.ends_with?(module_name, "Core.Monitor.Events.MetricsCollected") ->
        {
          [:core, :monitor, :metrics_collected],
          fn _e -> %{count: 1} end,
          fn e -> %{node: Map.get(e, :node)} end
        }

      String.ends_with?(module_name, "Core.Monitor.Events.AlertTriggered") ->
        {
          [:core, :monitor, :alert_triggered],
          fn e ->
            %{current_value: Map.get(e, :current_value, 0), threshold: Map.get(e, :threshold, 0)}
          end,
          fn e -> %{alert_name: Map.get(e, :alert_name), severity: Map.get(e, :severity)} end
        }

      String.ends_with?(module_name, "Core.Monitor.Events.AlertResolved") ->
        {
          [:core, :monitor, :alert_resolved],
          fn e -> %{duration_ms: Map.get(e, :duration_ms, 0)} end,
          fn e ->
            %{
              alert_name: Map.get(e, :alert_name),
              previous_severity: Map.get(e, :previous_severity)
            }
          end
        }

      String.ends_with?(module_name, "Core.Monitor.Events.HealthChanged") ->
        {
          [:core, :monitor, :health_changed],
          fn _e -> %{count: 1} end,
          fn e ->
            %{previous_status: Map.get(e, :previous_status), new_status: Map.get(e, :new_status)}
          end
        }

      true ->
        nil
    end
  end

  # ─────────────────────────────────────────────────────────────
  # Helpers
  # ─────────────────────────────────────────────────────────────

  defp decimal_to_float(nil), do: 0.0

  defp decimal_to_float(%Decimal{} = d) do
    Decimal.to_float(d)
  rescue
    _ -> 0.0
  end

  defp decimal_to_float(value) when is_float(value), do: value
  defp decimal_to_float(value) when is_integer(value), do: value * 1.0
  defp decimal_to_float(_), do: 0.0
end
