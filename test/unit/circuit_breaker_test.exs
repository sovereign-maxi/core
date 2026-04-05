defmodule Core.CircuitBreakerTest do
  use ExUnit.Case, async: false

  alias Core.CircuitBreaker

  # Start registry once for all tests
  setup_all do
    registry_name = Core.CircuitBreaker.Registry

    case Process.whereis(registry_name) do
      nil ->
        {:ok, pid} = Registry.start_link(keys: :unique, name: registry_name)
        # Keep the registry alive
        Process.unlink(pid)

      _pid ->
        :ok
    end

    :ok
  end

  setup do
    service = :"test_service_#{:erlang.unique_integer([:positive])}"
    {:ok, service: service}
  end

  describe "start_link/1" do
    test "starts circuit breaker with default options", %{service: service} do
      {:ok, pid} = CircuitBreaker.start_link(service: service)

      assert Process.alive?(pid)
      assert CircuitBreaker.get_state(service) == :closed

      GenServer.stop(pid)
    end

    test "starts with custom thresholds", %{service: service} do
      {:ok, pid} =
        CircuitBreaker.start_link(
          service: service,
          failure_threshold: 3,
          success_threshold: 2,
          timeout_ms: 10_000
        )

      status = CircuitBreaker.status(service)

      assert status.failure_threshold == 3
      assert status.success_threshold == 2
      assert status.timeout_ms == 10_000

      GenServer.stop(pid)
    end
  end

  describe "call/2 in closed state" do
    test "passes successful calls through", %{service: service} do
      {:ok, pid} = CircuitBreaker.start_link(service: service)

      result = CircuitBreaker.call(service, fn -> {:ok, "success"} end)

      assert result == {:ok, "success"}
      assert CircuitBreaker.get_state(service) == :closed

      GenServer.stop(pid)
    end

    test "passes errors through while closed", %{service: service} do
      {:ok, pid} = CircuitBreaker.start_link(service: service, failure_threshold: 5)

      result = CircuitBreaker.call(service, fn -> {:error, :some_error} end)

      assert result == {:error, :some_error}
      assert CircuitBreaker.get_state(service) == :closed

      GenServer.stop(pid)
    end

    test "opens circuit after reaching failure threshold", %{service: service} do
      {:ok, pid} = CircuitBreaker.start_link(service: service, failure_threshold: 3)

      # Cause 3 failures
      for _ <- 1..3 do
        CircuitBreaker.call(service, fn -> {:error, :fail} end)
      end

      assert CircuitBreaker.get_state(service) == :open

      GenServer.stop(pid)
    end

    test "resets failure count on success", %{service: service} do
      {:ok, pid} = CircuitBreaker.start_link(service: service, failure_threshold: 3)

      # 2 failures
      CircuitBreaker.call(service, fn -> {:error, :fail} end)
      CircuitBreaker.call(service, fn -> {:error, :fail} end)

      # 1 success resets count
      CircuitBreaker.call(service, fn -> {:ok, "success"} end)

      # 2 more failures shouldn't open circuit
      CircuitBreaker.call(service, fn -> {:error, :fail} end)
      CircuitBreaker.call(service, fn -> {:error, :fail} end)

      assert CircuitBreaker.get_state(service) == :closed

      GenServer.stop(pid)
    end
  end

  describe "call/2 in open state" do
    test "returns :circuit_open without calling function", %{service: service} do
      {:ok, pid} =
        CircuitBreaker.start_link(service: service, failure_threshold: 1, timeout_ms: 60_000)

      # Open the circuit
      CircuitBreaker.call(service, fn -> {:error, :fail} end)
      assert CircuitBreaker.get_state(service) == :open

      # Track if function was called
      test_pid = self()

      result =
        CircuitBreaker.call(service, fn ->
          send(test_pid, :function_called)
          {:ok, "should not be called"}
        end)

      assert result == {:error, :circuit_open}
      refute_receive :function_called

      GenServer.stop(pid)
    end
  end

  describe "call/2 in half_open state" do
    test "transitions to closed after success threshold", %{service: service} do
      {:ok, pid} =
        CircuitBreaker.start_link(
          service: service,
          failure_threshold: 1,
          success_threshold: 2,
          timeout_ms: 1
        )

      # Open the circuit
      CircuitBreaker.call(service, fn -> {:error, :fail} end)

      # Wait for timeout
      Process.sleep(10)

      # 2 successes should close
      CircuitBreaker.call(service, fn -> {:ok, "success"} end)
      CircuitBreaker.call(service, fn -> {:ok, "success"} end)

      assert CircuitBreaker.get_state(service) == :closed

      GenServer.stop(pid)
    end

    test "re-opens on failure in half_open", %{service: service} do
      {:ok, pid} =
        CircuitBreaker.start_link(
          service: service,
          failure_threshold: 1,
          success_threshold: 2,
          timeout_ms: 1
        )

      # Open the circuit
      CircuitBreaker.call(service, fn -> {:error, :fail} end)

      # Wait for timeout to enter half-open
      Process.sleep(10)

      # Failure in half-open should re-open
      CircuitBreaker.call(service, fn -> {:error, :another_fail} end)

      assert CircuitBreaker.get_state(service) == :open

      GenServer.stop(pid)
    end
  end

  describe "status/1" do
    test "returns detailed status", %{service: service} do
      {:ok, pid} = CircuitBreaker.start_link(service: service)

      CircuitBreaker.call(service, fn -> {:error, :test_error} end)

      status = CircuitBreaker.status(service)

      assert status.service == service
      assert status.state == :closed
      assert status.failures == 1
      assert status.last_error == :test_error

      GenServer.stop(pid)
    end
  end

  describe "reset/1" do
    test "manually resets circuit to closed", %{service: service} do
      {:ok, pid} = CircuitBreaker.start_link(service: service, failure_threshold: 1)

      # Open the circuit
      CircuitBreaker.call(service, fn -> {:error, :fail} end)
      assert CircuitBreaker.get_state(service) == :open

      # Manual reset
      :ok = CircuitBreaker.reset(service)
      Process.sleep(10)

      assert CircuitBreaker.get_state(service) == :closed

      GenServer.stop(pid)
    end
  end

  describe "trip/1" do
    test "manually trips circuit to open", %{service: service} do
      {:ok, pid} = CircuitBreaker.start_link(service: service)

      assert CircuitBreaker.get_state(service) == :closed

      :ok = CircuitBreaker.trip(service)
      Process.sleep(10)

      assert CircuitBreaker.get_state(service) == :open

      GenServer.stop(pid)
    end
  end

  describe "exception handling" do
    test "treats exceptions as failures", %{service: service} do
      {:ok, pid} = CircuitBreaker.start_link(service: service, failure_threshold: 1)

      result =
        CircuitBreaker.call(service, fn ->
          raise "boom"
        end)

      assert {:error, {:exception, "boom"}} = result
      assert CircuitBreaker.get_state(service) == :open

      GenServer.stop(pid)
    end
  end
end
