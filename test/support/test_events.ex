defmodule Core.Test.Events do
  @moduledoc """
  Test event structs for unit testing.
  """

  defmodule UserCreated do
    @moduledoc false
    defstruct [:user_id, :name, :email, :timestamp, version: 1]
  end

  defmodule CreditsReserved do
    @moduledoc false
    defstruct [:pubkey_hash, :reference, :amount, :expires_at, :timestamp, version: 1]
  end

  defmodule CreditsReleased do
    @moduledoc false
    defstruct [:pubkey_hash, :reference, :amount, :reason, :timestamp, version: 1]
  end

  defmodule OrderCreated do
    @moduledoc false
    defstruct [:order_id, :pubkey_hash, :side, :amount, :price, :fee, :timestamp, version: 1]
  end

  defmodule DepositConfirmed do
    @moduledoc false
    defstruct [:payment_hash, :pubkey_hash, :amount, :channel, :timestamp, version: 1]
  end

  defmodule PriceUpdated do
    @moduledoc false
    defstruct [:pair, :price, :source, :timestamp, version: 1]
  end
end
