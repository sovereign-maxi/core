defmodule Core.PrecisionTest do
  use ExUnit.Case, async: true

  alias Core.Precision

  describe "sats/1" do
    test "creates decimal from positive integer" do
      assert Precision.sats(5000) == Decimal.new(5000)
    end

    test "creates decimal from zero" do
      assert Precision.sats(0) == Decimal.new(0)
    end

    test "creates decimal from string" do
      assert Precision.sats("5000") == Decimal.new(5000)
    end

    test "floors decimal strings" do
      assert Precision.sats("5000.7") == Decimal.new(5000)
      assert Precision.sats("5000.9999") == Decimal.new(5000)
    end

    test "raises on negative integer" do
      assert_raise ArgumentError, ~r/must be non-negative/, fn ->
        Precision.sats(-100)
      end
    end

    test "raises on negative string" do
      assert_raise ArgumentError, ~r/cannot be negative/, fn ->
        Precision.sats("-100")
      end
    end
  end

  describe "btc_to_sats/1" do
    test "converts BTC decimal to sats" do
      assert Precision.btc_to_sats(Decimal.new("0.001")) == Decimal.new(100_000)
      assert Precision.btc_to_sats(Decimal.new("1")) == Decimal.new(100_000_000)
      assert Precision.btc_to_sats(Decimal.new("0.00000001")) == Decimal.new(1)
    end

    test "converts BTC float to sats" do
      assert Precision.btc_to_sats(0.001) == Decimal.new(100_000)
      assert Precision.btc_to_sats(1.0) == Decimal.new(100_000_000)
    end

    test "floors fractional sats" do
      # 0.000000015 BTC = 1.5 sats, should floor to 1
      assert Precision.btc_to_sats(Decimal.new("0.000000015")) == Decimal.new(1)
    end
  end

  describe "sats_to_btc/1" do
    test "converts sats to BTC" do
      assert Precision.sats_to_btc(Decimal.new(100_000)) == Decimal.new("0.001")
      assert Precision.sats_to_btc(Decimal.new(100_000_000)) == Decimal.new("1")
      assert Precision.sats_to_btc(Decimal.new(1)) == Decimal.new("0.00000001")
    end
  end

  describe "usd/1" do
    test "creates USD price from string" do
      assert Precision.usd("104523.50") == Decimal.new("104523.50")
    end

    test "creates USD price from float" do
      result = Precision.usd(104_523.5)
      assert Decimal.equal?(result, Decimal.new("104523.50"))
    end

    test "rounds to 2 decimal places" do
      assert Precision.usd("104523.555") == Decimal.new("104523.56")
      assert Precision.usd("104523.554") == Decimal.new("104523.55")
    end
  end

  describe "rate/1" do
    test "creates rate with 8 decimal precision" do
      assert Precision.rate("0.00001234") == Decimal.new("0.00001234")
    end

    test "rounds to 8 decimals" do
      assert Precision.rate("0.123456789012") == Decimal.new("0.12345679")
    end
  end

  describe "fee_rate/1" do
    test "creates fee rate with 4 decimal precision" do
      assert Precision.fee_rate("0.001") == Decimal.new("0.0010")
    end

    test "rounds to 4 decimals" do
      assert Precision.fee_rate("0.00105") == Decimal.new("0.0011")
    end
  end

  describe "calculate_fee/2" do
    test "calculates fee rounding up" do
      amount = Decimal.new(5000)
      rate = Decimal.new("0.001")
      assert Precision.calculate_fee(amount, rate) == Decimal.new(5)
    end

    test "rounds up fractional fees" do
      amount = Decimal.new(5001)
      rate = Decimal.new("0.001")
      # 5001 * 0.001 = 5.001, rounds up to 6
      assert Precision.calculate_fee(amount, rate) == Decimal.new(6)
    end
  end

  describe "calculate_fee_floor/2" do
    test "calculates fee rounding down" do
      amount = Decimal.new(5001)
      rate = Decimal.new("0.001")
      # 5001 * 0.001 = 5.001, floors to 5
      assert Precision.calculate_fee_floor(amount, rate) == Decimal.new(5)
    end
  end

  describe "positive?/1" do
    test "returns true for positive" do
      assert Precision.positive?(Decimal.new(100)) == true
      assert Precision.positive?(Decimal.new(1)) == true
    end

    test "returns false for zero" do
      assert Precision.positive?(Decimal.new(0)) == false
    end

    test "returns false for negative" do
      assert Precision.positive?(Decimal.new(-1)) == false
    end
  end

  describe "non_negative?/1" do
    test "returns true for positive" do
      assert Precision.non_negative?(Decimal.new(100)) == true
    end

    test "returns true for zero" do
      assert Precision.non_negative?(Decimal.new(0)) == true
    end

    test "returns false for negative" do
      assert Precision.non_negative?(Decimal.new(-1)) == false
    end
  end

  describe "gte?/2" do
    test "returns true when a > b" do
      assert Precision.gte?(Decimal.new(100), Decimal.new(50)) == true
    end

    test "returns true when a == b" do
      assert Precision.gte?(Decimal.new(100), Decimal.new(100)) == true
    end

    test "returns false when a < b" do
      assert Precision.gte?(Decimal.new(50), Decimal.new(100)) == false
    end
  end

  describe "lte?/2" do
    test "returns true when a < b" do
      assert Precision.lte?(Decimal.new(50), Decimal.new(100)) == true
    end

    test "returns true when a == b" do
      assert Precision.lte?(Decimal.new(100), Decimal.new(100)) == true
    end

    test "returns false when a > b" do
      assert Precision.lte?(Decimal.new(100), Decimal.new(50)) == false
    end
  end

  describe "decimal_max/2" do
    test "returns larger value" do
      assert Precision.decimal_max(Decimal.new(100), Decimal.new(50)) == Decimal.new(100)
      assert Precision.decimal_max(Decimal.new(50), Decimal.new(100)) == Decimal.new(100)
    end

    test "returns either when equal" do
      result = Precision.decimal_max(Decimal.new(100), Decimal.new(100))
      assert Decimal.equal?(result, Decimal.new(100))
    end
  end

  describe "decimal_min/2" do
    test "returns smaller value" do
      assert Precision.decimal_min(Decimal.new(100), Decimal.new(50)) == Decimal.new(50)
      assert Precision.decimal_min(Decimal.new(50), Decimal.new(100)) == Decimal.new(50)
    end
  end

  describe "clamp/3" do
    test "clamps value above max" do
      result = Precision.clamp(Decimal.new(150), Decimal.new(0), Decimal.new(100))
      assert result == Decimal.new(100)
    end

    test "clamps value below min" do
      result = Precision.clamp(Decimal.new(-50), Decimal.new(0), Decimal.new(100))
      assert result == Decimal.new(0)
    end

    test "returns value when within range" do
      result = Precision.clamp(Decimal.new(50), Decimal.new(0), Decimal.new(100))
      assert result == Decimal.new(50)
    end
  end

  describe "arithmetic helpers" do
    test "add/2" do
      assert Precision.add(Decimal.new(100), Decimal.new(50)) == Decimal.new(150)
    end

    test "sub/2" do
      assert Precision.sub(Decimal.new(100), Decimal.new(50)) == Decimal.new(50)
    end

    test "mult/2" do
      assert Precision.mult(Decimal.new(100), Decimal.new(2)) == Decimal.new(200)
    end

    test "div/3" do
      result = Precision.div(Decimal.new(100), Decimal.new(3), 2)
      assert result == Decimal.new("33.33")
    end

    test "abs/1" do
      assert Precision.abs(Decimal.new(-100)) == Decimal.new(100)
      assert Precision.abs(Decimal.new(100)) == Decimal.new(100)
    end

    test "negate/1" do
      assert Precision.negate(Decimal.new(100)) == Decimal.new(-100)
      assert Precision.negate(Decimal.new(-100)) == Decimal.new(100)
    end
  end

  describe "constants" do
    test "zero/0" do
      assert Precision.zero() == Decimal.new(0)
    end

    test "sats_per_btc/0" do
      assert Precision.sats_per_btc() == 100_000_000
    end
  end
end
