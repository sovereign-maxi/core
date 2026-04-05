defmodule Core.Precision do
  @moduledoc """
  Decimal precision rules for the platform.

  All amounts are in SATOSHIS (integer precision).
  All prices are in USD with 2 decimal places.

  ## Units

  | Context | Unit | Precision | Example |
  |---------|------|-----------|---------|
  | Credits/Balance | Satoshis | Integer (0 decimals) | `5000` |
  | Prices | USD | 2 decimals | `104523.50` |
  | Exchange rates | Ratio | 8 decimals | `0.00001234` |
  | Fees (rate) | Percentage | 4 decimals | `0.0010` (0.1%) |

  ## Examples

      iex> Core.Precision.sats(5000)
      Decimal.new(5000)

      iex> Core.Precision.usd("104523.50")
      Decimal.new("104523.50")

      iex> Core.Precision.btc_to_sats(Decimal.new("0.001"))
      Decimal.new(100000)
  """

  @sats_per_btc 100_000_000
  @piconero_per_xmr 1_000_000_000_000
  @price_precision 2
  @rate_precision 8
  @fee_precision 4

  # ─────────────────────────────────────────────────────────────
  # Amount Operations (satoshis)
  # ─────────────────────────────────────────────────────────────

  @doc """
  Creates a satoshi amount. Must be non-negative integer.

  ## Examples

      iex> Core.Precision.sats(5000)
      Decimal.new(5000)

      iex> Core.Precision.sats("5000")
      Decimal.new(5000)

      iex> Core.Precision.sats("5000.7")
      Decimal.new(5000)
  """
  @spec sats(integer() | String.t()) :: Decimal.t()
  def sats(amount) when is_integer(amount) and amount >= 0 do
    Decimal.new(amount)
  end

  def sats(amount) when is_integer(amount) do
    raise ArgumentError, "satoshi amount must be non-negative, got: #{amount}"
  end

  def sats(amount) when is_binary(amount) do
    amount
    |> Decimal.new()
    |> Decimal.round(0, :floor)
    |> validate_non_negative!()
  end

  @doc """
  Converts BTC to satoshis.

  ## Examples

      iex> Core.Precision.btc_to_sats(Decimal.new("0.001"))
      Decimal.new(100000)

      iex> Core.Precision.btc_to_sats(0.001)
      Decimal.new(100000)
  """
  @spec btc_to_sats(Decimal.t() | float()) :: Decimal.t()
  def btc_to_sats(btc) when is_float(btc) do
    btc_to_sats(Decimal.from_float(btc))
  end

  def btc_to_sats(%Decimal{} = btc) do
    btc
    |> Decimal.mult(@sats_per_btc)
    |> Decimal.round(0, :floor)
  end

  @doc """
  Converts satoshis to BTC.

  ## Examples

      iex> Core.Precision.sats_to_btc(Decimal.new(100000))
      Decimal.new("0.001")
  """
  @spec sats_to_btc(Decimal.t()) :: Decimal.t()
  def sats_to_btc(%Decimal{} = sats) do
    Decimal.div(sats, @sats_per_btc)
  end

  # ─────────────────────────────────────────────────────────────
  # Monero Operations (piconero)
  # ─────────────────────────────────────────────────────────────

  @doc """
  Converts XMR to piconero (atomic units).

  ## Examples

      iex> Core.Precision.xmr_to_piconero(Decimal.new("1.5"))
      Decimal.new(1500000000000)
  """
  @spec xmr_to_piconero(Decimal.t() | float()) :: Decimal.t()
  def xmr_to_piconero(xmr) when is_float(xmr) do
    xmr_to_piconero(Decimal.from_float(xmr))
  end

  def xmr_to_piconero(%Decimal{} = xmr) do
    xmr
    |> Decimal.mult(@piconero_per_xmr)
    |> Decimal.round(0, :floor)
  end

  @doc """
  Converts piconero to XMR.

  ## Examples

      iex> Core.Precision.piconero_to_xmr(Decimal.new(1500000000000))
      Decimal.new("1.5")
  """
  @spec piconero_to_xmr(Decimal.t()) :: Decimal.t()
  def piconero_to_xmr(%Decimal{} = piconero) do
    Decimal.div(piconero, @piconero_per_xmr)
  end

  @doc "Returns the number of piconero per XMR (1,000,000,000,000)."
  @spec piconero_per_xmr() :: pos_integer()
  def piconero_per_xmr, do: @piconero_per_xmr

  # ─────────────────────────────────────────────────────────────
  # Price Operations
  # ─────────────────────────────────────────────────────────────

  @doc """
  Creates a USD price with standard precision (2 decimals).

  ## Examples

      iex> Core.Precision.usd("104523.50")
      Decimal.new("104523.50")

      iex> Core.Precision.usd(104523.5)
      Decimal.new("104523.50")

      iex> Core.Precision.usd("104523.555")
      Decimal.new("104523.56")
  """
  @spec usd(String.t() | float()) :: Decimal.t()
  def usd(price) when is_binary(price) do
    price
    |> Decimal.new()
    |> Decimal.round(@price_precision)
  end

  def usd(price) when is_float(price) do
    price
    |> Decimal.from_float()
    |> Decimal.round(@price_precision)
  end

  @doc """
  Creates an exchange rate with standard precision (8 decimals).

  ## Examples

      iex> Core.Precision.rate("0.00001234")
      Decimal.new("0.00001234")
  """
  @spec rate(String.t() | float()) :: Decimal.t()
  def rate(value) when is_binary(value) do
    value
    |> Decimal.new()
    |> Decimal.round(@rate_precision)
  end

  def rate(value) when is_float(value) do
    value
    |> Decimal.from_float()
    |> Decimal.round(@rate_precision)
  end

  @doc """
  Creates a fee rate with standard precision (4 decimals).

  ## Examples

      iex> Core.Precision.fee_rate("0.001")
      Decimal.new("0.0010")
  """
  @spec fee_rate(String.t() | float()) :: Decimal.t()
  def fee_rate(value) when is_binary(value) do
    value
    |> Decimal.new()
    |> Decimal.round(@fee_precision)
  end

  def fee_rate(value) when is_float(value) do
    value
    |> Decimal.from_float()
    |> Decimal.round(@fee_precision)
  end

  # ─────────────────────────────────────────────────────────────
  # Fee Calculations
  # ─────────────────────────────────────────────────────────────

  @doc """
  Calculates fee amount, rounding UP (platform favored).

  ## Examples

      iex> Core.Precision.calculate_fee(Decimal.new(5000), Decimal.new("0.001"))
      Decimal.new(5)

      iex> Core.Precision.calculate_fee(Decimal.new(5001), Decimal.new("0.001"))
      Decimal.new(6)
  """
  @spec calculate_fee(Decimal.t(), Decimal.t()) :: Decimal.t()
  def calculate_fee(amount, rate) do
    amount
    |> Decimal.mult(rate)
    |> Decimal.round(0, :ceiling)
  end

  @doc """
  Calculates fee amount, rounding DOWN (user favored).

  ## Examples

      iex> Core.Precision.calculate_fee_floor(Decimal.new(5001), Decimal.new("0.001"))
      Decimal.new(5)
  """
  @spec calculate_fee_floor(Decimal.t(), Decimal.t()) :: Decimal.t()
  def calculate_fee_floor(amount, rate) do
    amount
    |> Decimal.mult(rate)
    |> Decimal.round(0, :floor)
  end

  # ─────────────────────────────────────────────────────────────
  # Comparisons
  # ─────────────────────────────────────────────────────────────

  @doc """
  Checks if amount is positive.

  ## Examples

      iex> Core.Precision.positive?(Decimal.new(100))
      true

      iex> Core.Precision.positive?(Decimal.new(0))
      false

      iex> Core.Precision.positive?(Decimal.new(-1))
      false
  """
  @spec positive?(Decimal.t()) :: boolean()
  def positive?(%Decimal{} = d) do
    Decimal.compare(d, Decimal.new(0)) == :gt
  end

  @doc """
  Checks if amount is non-negative (>= 0).

  ## Examples

      iex> Core.Precision.non_negative?(Decimal.new(100))
      true

      iex> Core.Precision.non_negative?(Decimal.new(0))
      true

      iex> Core.Precision.non_negative?(Decimal.new(-1))
      false
  """
  @spec non_negative?(Decimal.t()) :: boolean()
  def non_negative?(%Decimal{} = d) do
    Decimal.compare(d, Decimal.new(0)) in [:gt, :eq]
  end

  @doc """
  Checks if a >= b.

  ## Examples

      iex> Core.Precision.gte?(Decimal.new(100), Decimal.new(50))
      true

      iex> Core.Precision.gte?(Decimal.new(100), Decimal.new(100))
      true

      iex> Core.Precision.gte?(Decimal.new(50), Decimal.new(100))
      false
  """
  @spec gte?(Decimal.t(), Decimal.t()) :: boolean()
  def gte?(a, b) do
    Decimal.compare(a, b) in [:gt, :eq]
  end

  @doc """
  Checks if a <= b.

  ## Examples

      iex> Core.Precision.lte?(Decimal.new(50), Decimal.new(100))
      true

      iex> Core.Precision.lte?(Decimal.new(100), Decimal.new(100))
      true

      iex> Core.Precision.lte?(Decimal.new(100), Decimal.new(50))
      false
  """
  @spec lte?(Decimal.t(), Decimal.t()) :: boolean()
  def lte?(a, b) do
    Decimal.compare(a, b) in [:lt, :eq]
  end

  @doc """
  Returns the larger of two decimals.

  ## Examples

      iex> Core.Precision.decimal_max(Decimal.new(100), Decimal.new(50))
      Decimal.new(100)
  """
  @spec decimal_max(Decimal.t(), Decimal.t()) :: Decimal.t()
  def decimal_max(a, b) do
    if Decimal.compare(a, b) == :gt, do: a, else: b
  end

  @doc """
  Returns the smaller of two decimals.

  ## Examples

      iex> Core.Precision.decimal_min(Decimal.new(100), Decimal.new(50))
      Decimal.new(50)
  """
  @spec decimal_min(Decimal.t(), Decimal.t()) :: Decimal.t()
  def decimal_min(a, b) do
    if Decimal.compare(a, b) == :lt, do: a, else: b
  end

  @doc """
  Clamps a value between min and max.

  ## Examples

      iex> Core.Precision.clamp(Decimal.new(150), Decimal.new(0), Decimal.new(100))
      Decimal.new(100)

      iex> Core.Precision.clamp(Decimal.new(-50), Decimal.new(0), Decimal.new(100))
      Decimal.new(0)

      iex> Core.Precision.clamp(Decimal.new(50), Decimal.new(0), Decimal.new(100))
      Decimal.new(50)
  """
  @spec clamp(Decimal.t(), Decimal.t(), Decimal.t()) :: Decimal.t()
  def clamp(value, min_val, max_val) do
    value
    |> decimal_max(min_val)
    |> decimal_min(max_val)
  end

  # ─────────────────────────────────────────────────────────────
  # Arithmetic Helpers
  # ─────────────────────────────────────────────────────────────

  @doc """
  Adds two decimals.

  ## Examples

      iex> Core.Precision.add(Decimal.new(100), Decimal.new(50))
      Decimal.new(150)
  """
  @spec add(Decimal.t(), Decimal.t()) :: Decimal.t()
  def add(a, b), do: Decimal.add(a, b)

  @doc """
  Subtracts b from a.

  ## Examples

      iex> Core.Precision.sub(Decimal.new(100), Decimal.new(50))
      Decimal.new(50)
  """
  @spec sub(Decimal.t(), Decimal.t()) :: Decimal.t()
  def sub(a, b), do: Decimal.sub(a, b)

  @doc """
  Multiplies two decimals.

  ## Examples

      iex> Core.Precision.mult(Decimal.new(100), Decimal.new(2))
      Decimal.new(200)
  """
  @spec mult(Decimal.t(), Decimal.t()) :: Decimal.t()
  def mult(a, b), do: Decimal.mult(a, b)

  @doc """
  Divides a by b with specified precision.

  ## Examples

      iex> Core.Precision.div(Decimal.new(100), Decimal.new(3), 2)
      Decimal.new("33.33")
  """
  @spec div(Decimal.t(), Decimal.t(), non_neg_integer()) :: Decimal.t()
  def div(a, b, precision \\ @rate_precision) do
    if Decimal.equal?(b, Decimal.new(0)) do
      raise ArgumentError, "division by zero"
    end

    Decimal.div(a, b)
    |> Decimal.round(precision)
  end

  @doc """
  Returns the absolute value.

  ## Examples

      iex> Core.Precision.abs(Decimal.new(-100))
      Decimal.new(100)
  """
  @spec abs(Decimal.t()) :: Decimal.t()
  def abs(%Decimal{} = d), do: Decimal.abs(d)

  @doc """
  Negates a decimal.

  ## Examples

      iex> Core.Precision.negate(Decimal.new(100))
      Decimal.new(-100)
  """
  @spec negate(Decimal.t()) :: Decimal.t()
  def negate(%Decimal{} = d), do: Decimal.negate(d)

  # ─────────────────────────────────────────────────────────────
  # Constants
  # ─────────────────────────────────────────────────────────────

  @doc "Returns zero as a Decimal."
  @spec zero() :: Decimal.t()
  def zero, do: Decimal.new(0)

  @doc "Returns the number of satoshis per BTC (100,000,000)."
  @spec sats_per_btc() :: pos_integer()
  def sats_per_btc, do: @sats_per_btc

  # ─────────────────────────────────────────────────────────────
  # Validation
  # ─────────────────────────────────────────────────────────────

  defp validate_non_negative!(%Decimal{} = d) do
    if Decimal.compare(d, Decimal.new(0)) == :lt do
      raise ArgumentError, "Amount cannot be negative: #{d}"
    end

    d
  end
end
