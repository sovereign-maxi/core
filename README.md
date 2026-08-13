# Core

Infrastructure package for stateless, event-driven Elixir applications.

Decimal precision, JSONL event serialization, state snapshots, event replay, circuit breakers, idempotency, backup/restore, and BEAM monitoring. Products depend on Core for all cross-cutting infrastructure.

Source: [github.com/sovereign-maxi/core](https://github.com/sovereign-maxi/core)

## Installation

Add `core` to your dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:core, path: "../core"}
  ]
end
```

## Overview

```
┌─────────────────────────────────────────────────────────────────┐
│                             core                                │
│                                                                 │
│  ┌─────────────┐ ┌─────────────┐ ┌─────────────┐ ┌───────────┐  │
│  │Serialization│ │  Versioning │ │ Idempotency │ │ Telemetry │  │
│  │   (JSONL)   │ │ (Migration) │ │   (Dedup)   │ │  (Metrics)│  │
│  └─────────────┘ └─────────────┘ └─────────────┘ └───────────┘  │
│                                                                 │
│  ┌─────────────┐ ┌─────────────┐ ┌─────────────┐ ┌───────────┐  │
│  │   Decimal   │ │   Backup    │ │  Snapshot   │ │  Circuit  │  │
│  │  Precision  │ │   Restore   │ │  Recovery   │ │  Breaker  │  │
│  └─────────────┘ └─────────────┘ └─────────────┘ └───────────┘  │
│                                                                 │
│  Stateless — the consuming app manages persistence and          │
│  lifecycle. SequencedWriter + IdempotencyStore + CircuitBreaker │
│  are the only stateful components (GenServers).                 │
└─────────────────────────────────────────────────────────────────┘
```

## Modules

| Module | Purpose |
|--------|---------|
| `Core.Precision` | Decimal precision for financial calculations — `sats/1`, `btc_to_sats/1`, `sats_to_btc/1`, `xmr_to_piconero/1`, `usd/1`, `calculate_fee/2` |
| `Core.Events.Serializer` | JSONL event serialization — `encode/1`, `decode/2`, `decode_file/2`, `stream_file/2` |
| `Core.Events.Migrator` | Event version migration — `migrate/2`, `migrate_all/2` |
| `Core.Events.Loader` | Load and stream events — `load/2`, `stream/2`, `load_and_migrate/3`, `load_filtered/3` |
| `Core.Events.Replayer` | Replay events to rebuild state — `replay/4`, `replay_from/5`, `replay_stream/4` |
| `Core.Events.Consistency` | Validate event log integrity — `verify_sequence/2`, `verify_timestamps/2`, `verify_checksum/3` |
| `Core.Events.SequencedWriter` | GenServer writing events with sequence numbers — `write/2`, `write_batch/2`, `sync/1` |
| `Core.Events.Telemetry` | Emit telemetry for events — `emit/1`, `attach_handlers/1` |
| `Core.StateSnapshot` | Create/load state snapshots — `create/3`, `save/2`, `load_latest/1`, `verify/1` |
| `Core.StateRecovery` | Recovery from snapshot + replay — `recover/5`, `recover_full/4`, `recover_streaming/5` |
| `Core.Backup` | Backup/restore operations — `backup_events/2`, `restore_events/2`, `cleanup_old_backups/2` |
| `Core.CircuitBreaker` | Circuit breaker for external calls — `call/2`, `get_state/1`, `reset/1`, `trip/1` |
| `Core.Idempotency` | Idempotency key generation — `key/2`, `content_key/5`, `key_for/2` |
| `Core.Idempotency.Store` | GenServer ETS-backed duplicate tracking with TTL — `check_and_mark/3`, `processed?/2` |
| `Core.Monitor.System` | BEAM VM metrics collection — `collect_all/0`, `memory/0`, `scheduler_utilization/1` |
| `Core.Monitor.Alert` | Alert rule evaluation and state machine — `evaluate/2`, `check_transition/4`, `preset/1` |
| `Core.Monitor.Health` | Health check behaviour and aggregation — `check_all/1`, `aggregate/1` |
| `Core.Monitor.Events` | Event structs for monitoring — `MetricsCollected`, `AlertTriggered`, `AlertResolved`, `HealthChanged` |

## Usage

### Precision

All financial calculations use `Decimal` with explicit precision rules:

```elixir
alias Core.Precision

# Satoshis (integer precision)
amount = Precision.sats(5000)
amount = Precision.sats("5000.99")  # Floors to 5000

# USD prices (2 decimal places)
price = Precision.usd("104523.50")

# BTC conversion
sats = Precision.btc_to_sats(Decimal.new("0.001"))  # 100_000
btc = Precision.sats_to_btc(Decimal.new(100_000))   # 0.001

# XMR conversion
piconero = Precision.xmr_to_piconero(Decimal.new("1.5"))

# Fee calculations (rounds up — platform favored)
fee = Precision.calculate_fee(amount, Decimal.new("0.001"))

# Comparisons
Precision.positive?(amount)           # true if > 0
Precision.gte?(amount, other)         # true if amount >= other
```

### Event Serialization

Events are serialized to JSONL (JSON Lines) format:

```elixir
alias Core.Events.Serializer

# Encode
{:ok, json} = Serializer.encode(event)
{:ok, line} = Serializer.encode_line(event)  # Adds newline

# Decode
{:ok, event} = Serializer.decode(json)
{:ok, events} = Serializer.decode_file("events.jsonl")

# Stream large files
Serializer.stream_file("events.jsonl")
|> Stream.filter(&match?({:ok, _}, &1))
|> Stream.each(fn {:ok, event} -> process(event) end)
|> Stream.run()
```

### Sequenced Writing

Write events with sequence numbers for ordering:

```elixir
alias Core.Events.SequencedWriter

# Start writer (add to supervision tree)
{:ok, _} = SequencedWriter.start_link(path: "events.jsonl", name: :writer)

# Write events
{:ok, seq} = SequencedWriter.write(:writer, event)

# Batch write
{:ok, seqs} = SequencedWriter.write_batch(:writer, [event1, event2, event3])
```

### State Recovery

Recover state from snapshots + event replay:

```elixir
alias Core.{StateSnapshot, StateRecovery}

# Create snapshots periodically
snapshot = StateSnapshot.create(my_state, current_sequence)
:ok = StateSnapshot.save(snapshot, "snapshots/")

# Recover on startup
reducer = fn event, state -> MyApp.Reducer.apply(event, state) end

{:ok, state, sequence} = StateRecovery.recover(
  "events.jsonl",
  "snapshots/",
  reducer,
  %MyApp.State{}
)
```

### Circuit Breaker

Protect against cascading failures:

```elixir
alias Core.CircuitBreaker

# Start circuit breaker (add to supervision tree)
{:ok, _} = CircuitBreaker.start_link(service: :exchange_api)

# Make calls through breaker
case CircuitBreaker.call(:exchange_api, fn -> ExchangeAPI.fetch_price() end) do
  {:ok, price} -> handle_price(price)
  {:error, :circuit_open} -> {:error, :service_unavailable}
  {:error, reason} -> handle_error(reason)
end
```

### Backup & Restore

```elixir
alias Core.Backup

# Create compressed backup
{:ok, path} = Backup.backup_events("events.jsonl", "backups/")

# Restore from backup
:ok = Backup.restore_events(path, "events.jsonl")

# Cleanup old backups (keep last 10)
:ok = Backup.cleanup_old_backups("backups/", 10)
```

### Idempotency

Prevent duplicate event processing:

```elixir
alias Core.Idempotency
alias Core.Idempotency.Store

# Start the store (add to supervision tree)
{:ok, _} = Store.start_link(name: :my_store, ttl_ms: :timer.hours(24))

# Check and mark in one atomic operation
case Store.check_and_mark(:my_store, "deposit:abc123", :processed) do
  :ok -> do_process(event)
  {:already_processed, _} -> :ok
end
```

### Telemetry

```elixir
alias Core.Events.Telemetry

# Emit telemetry for events
:ok = Telemetry.emit(event)

# Attach handlers
Telemetry.attach_handlers(
  handler_id: "my_metrics",
  events: [[:credits, :reserve, :success], [:credits, :reserve, :failed]],
  handler: &MyApp.Metrics.handle_event/4
)
```

## Architecture

Core is a **stateless library** — it provides pure functions and GenServer patterns that apps compose. Apps manage their own ETS tables, files, and state. Core provides the building blocks (serialization, recovery, circuit breaking). No global state or singletons.

**Error handling** follows `{:ok, result} | {:error, reason}` throughout. File operations use atomic writes (temp + rename). Snapshot loading uses `:safe` deserialization to prevent atom exhaustion. Module resolution uses existing atoms only to prevent atom table exhaustion from crafted input.

## Development

### Pre-commit Hook

```bash
git config core.hooksPath hooks
```

### Testing

```bash
# Run all tests
mix test

# Unit tests
mix test test/unit/

# Code style
mix credo --strict

# Formatting
mix format --check-formatted

# Dialyzer
mix dialyzer
```

## Dependencies

```elixir
defp deps do
  [
    {:decimal, "~> 3.0"},
    {:jason, "~> 1.4"},
    {:telemetry, "~> 1.2"}
  ]
end
```

## License

MIT. See [LICENSE](LICENSE).
