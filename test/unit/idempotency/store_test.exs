defmodule Core.Idempotency.StoreTest do
  use ExUnit.Case, async: false

  alias Core.Idempotency.Store

  setup do
    # Start a fresh store for each test
    name = :"test_store_#{Faker.random_between(1, 1_000_000)}"
    {:ok, pid} = Store.start_link(name: name, ttl_ms: 1000, cleanup_interval_ms: 100)

    on_exit(fn ->
      try do
        if Process.alive?(pid), do: GenServer.stop(pid, :normal, 100)
      catch
        :exit, _ -> :ok
      end
    end)

    {:ok, store: name}
  end

  describe "check_and_mark/3" do
    test "returns :ok for new key", %{store: store} do
      assert :ok = Store.check_and_mark(store, "key1", :processed)
    end

    test "returns :already_processed for duplicate key", %{store: store} do
      :ok = Store.check_and_mark(store, "key1", :result1)
      assert {:already_processed, :result1} = Store.check_and_mark(store, "key1", :result2)
    end

    test "stores nil result", %{store: store} do
      :ok = Store.check_and_mark(store, "key1")
      assert {:already_processed, nil} = Store.check_and_mark(store, "key1", :new_result)
    end

    test "different keys are independent", %{store: store} do
      :ok = Store.check_and_mark(store, "key1", :result1)
      :ok = Store.check_and_mark(store, "key2", :result2)

      assert {:already_processed, :result1} = Store.check_and_mark(store, "key1")
      assert {:already_processed, :result2} = Store.check_and_mark(store, "key2")
    end
  end

  describe "processed?/2" do
    test "returns false for unknown key", %{store: store} do
      assert Store.processed?(store, "unknown") == false
    end

    test "returns true for known key", %{store: store} do
      :ok = Store.check_and_mark(store, "key1", :result)
      assert Store.processed?(store, "key1") == true
    end
  end

  describe "get/2" do
    test "returns :not_found for unknown key", %{store: store} do
      assert :not_found = Store.get(store, "unknown")
    end

    test "returns stored result for known key", %{store: store} do
      :ok = Store.check_and_mark(store, "key1", %{data: "test"})
      assert {:ok, %{data: "test"}} = Store.get(store, "key1")
    end
  end

  describe "remove/2" do
    test "removes a key", %{store: store} do
      :ok = Store.check_and_mark(store, "key1", :result)
      assert Store.processed?(store, "key1") == true

      :ok = Store.remove(store, "key1")
      assert Store.processed?(store, "key1") == false
    end

    test "allows reprocessing after removal", %{store: store} do
      :ok = Store.check_and_mark(store, "key1", :result1)
      :ok = Store.remove(store, "key1")
      :ok = Store.check_and_mark(store, "key1", :result2)

      assert {:ok, :result2} = Store.get(store, "key1")
    end
  end

  describe "count/1" do
    test "returns 0 for empty store", %{store: store} do
      assert Store.count(store) == 0
    end

    test "returns correct count", %{store: store} do
      :ok = Store.check_and_mark(store, "key1")
      :ok = Store.check_and_mark(store, "key2")
      :ok = Store.check_and_mark(store, "key3")

      assert Store.count(store) == 3
    end
  end

  describe "clear/1" do
    test "removes all keys", %{store: store} do
      :ok = Store.check_and_mark(store, "key1")
      :ok = Store.check_and_mark(store, "key2")
      assert Store.count(store) == 2

      :ok = Store.clear(store)
      assert Store.count(store) == 0
    end
  end

  describe "TTL expiration" do
    test "expired keys are treated as new", %{store: store} do
      # Store has 1000ms TTL
      :ok = Store.check_and_mark(store, "key1", :old_result)

      # Wait for expiration
      Process.sleep(1100)

      # Key should be expired, treated as new
      :ok = Store.check_and_mark(store, "key1", :new_result)
      assert {:ok, :new_result} = Store.get(store, "key1")
    end

    test "processed? returns false for expired keys", %{store: store} do
      :ok = Store.check_and_mark(store, "key1", :result)
      assert Store.processed?(store, "key1") == true

      Process.sleep(1100)

      assert Store.processed?(store, "key1") == false
    end

    test "get returns :not_found for expired keys", %{store: store} do
      :ok = Store.check_and_mark(store, "key1", :result)
      assert {:ok, :result} = Store.get(store, "key1")

      Process.sleep(1100)

      assert :not_found = Store.get(store, "key1")
    end
  end

  describe "cleanup" do
    test "removes expired entries periodically", %{store: store} do
      :ok = Store.check_and_mark(store, "key1", :result)
      assert Store.count(store) == 1

      # Wait for TTL + cleanup interval
      Process.sleep(1200)

      # Cleanup should have run and removed expired entry
      assert Store.count(store) == 0
    end
  end

  describe "concurrent access" do
    test "handles concurrent check_and_mark safely", %{store: store} do
      # Spawn multiple processes trying to mark the same key
      results =
        1..10
        |> Enum.map(fn i ->
          Task.async(fn ->
            Store.check_and_mark(store, "concurrent_key", i)
          end)
        end)
        |> Enum.map(&Task.await/1)

      # Exactly one should succeed with :ok
      ok_count = Enum.count(results, &(&1 == :ok))
      already_processed_count = Enum.count(results, &match?({:already_processed, _}, &1))

      assert ok_count == 1
      assert already_processed_count == 9
    end
  end
end
