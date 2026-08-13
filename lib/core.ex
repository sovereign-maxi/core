defmodule Core do
  @moduledoc """
  Shared infrastructure primitives for stateless Elixir applications: precision
  arithmetic, event serialization (JSONL), replay + snapshot recovery, circuit
  breakers, idempotency, backup, and BEAM monitoring. Stateless functions plus
  a handful of GenServers; consumers own persistence and lifecycle.
  """
end
