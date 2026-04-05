defmodule Core.Events.MigratorTest do
  use ExUnit.Case, async: true

  alias Core.Events.Migrator

  # Test event that needs migration
  defmodule TestEvent do
    defstruct [:id, :name, :fee, :timestamp, version: 1]
  end

  # Test migration registry
  defmodule TestMigrations do
    @behaviour Core.Events.Migrator.Registry

    @impl true
    def current_version(Core.Events.MigratorTest.TestEvent), do: 2
    def current_version(_), do: 1

    @impl true
    def migrate(%Core.Events.MigratorTest.TestEvent{} = e, 1, 2) do
      # v1 didn't have fee, default to 0
      %{e | fee: e.fee || Decimal.new(0)}
    end

    def migrate(event, _from, _to), do: event
  end

  # Multi-step migration registry
  defmodule MultiStepMigrations do
    @behaviour Core.Events.Migrator.Registry

    @impl true
    def current_version(Core.Events.MigratorTest.TestEvent), do: 3
    def current_version(_), do: 1

    @impl true
    def migrate(%Core.Events.MigratorTest.TestEvent{} = e, 1, 2) do
      %{e | fee: e.fee || Decimal.new(0)}
    end

    def migrate(%Core.Events.MigratorTest.TestEvent{} = e, 2, 3) do
      %{e | name: String.upcase(e.name || "")}
    end

    def migrate(event, _from, _to), do: event
  end

  describe "migrate/2" do
    test "migrates event from v1 to v2" do
      event = %TestEvent{
        id: "123",
        name: "test",
        fee: nil,
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      migrated = Migrator.migrate(event, TestMigrations)

      assert migrated.version == 2
      assert migrated.fee == Decimal.new(0)
      assert migrated.id == "123"
    end

    test "does not migrate event already at current version" do
      event = %TestEvent{
        id: "123",
        name: "test",
        fee: Decimal.new(100),
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 2
      }

      migrated = Migrator.migrate(event, TestMigrations)

      assert migrated.version == 2
      assert migrated.fee == Decimal.new(100)
    end

    test "returns event unchanged when no registry provided" do
      event = %TestEvent{
        id: "123",
        name: "test",
        version: 1
      }

      result = Migrator.migrate(event)

      assert result == event
    end

    test "chains multiple migrations" do
      event = %TestEvent{
        id: "123",
        name: "test",
        fee: nil,
        timestamp: ~U[2024-01-15 10:30:00Z],
        version: 1
      }

      migrated = Migrator.migrate(event, MultiStepMigrations)

      assert migrated.version == 3
      assert migrated.fee == Decimal.new(0)
      assert migrated.name == "TEST"
    end
  end

  describe "migrate_all/2" do
    test "migrates list of events" do
      events = [
        %TestEvent{id: "1", name: "one", version: 1},
        %TestEvent{id: "2", name: "two", version: 1},
        %TestEvent{id: "3", name: "three", fee: Decimal.new(50), version: 2}
      ]

      migrated = Migrator.migrate_all(events, TestMigrations)

      assert length(migrated) == 3
      assert Enum.at(migrated, 0).version == 2
      assert Enum.at(migrated, 0).fee == Decimal.new(0)
      assert Enum.at(migrated, 1).version == 2
      assert Enum.at(migrated, 2).version == 2
      assert Enum.at(migrated, 2).fee == Decimal.new(50)
    end

    test "returns events unchanged when no registry provided" do
      events = [
        %TestEvent{id: "1", name: "one", version: 1}
      ]

      result = Migrator.migrate_all(events)

      assert result == events
    end
  end
end
