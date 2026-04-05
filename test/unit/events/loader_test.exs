defmodule Core.Events.LoaderTest do
  use ExUnit.Case, async: true

  alias Core.Events.{Loader, Serializer}
  alias Core.Test.Events.UserCreated

  # Test migration registry
  defmodule TestMigrations do
    @behaviour Core.Events.Migrator.Registry

    @impl true
    def current_version(Core.Test.Events.UserCreated), do: 2
    def current_version(_), do: 1

    @impl true
    def migrate(%Core.Test.Events.UserCreated{} = e, 1, 2) do
      %{e | name: String.upcase(e.name || "")}
    end

    def migrate(event, _from, _to), do: event
  end

  setup do
    tmp_dir = System.tmp_dir!()
    path = Path.join(tmp_dir, "test_loader_#{Faker.UUID.v4()}.jsonl")
    on_exit(fn -> File.rm(path) end)
    {:ok, path: path}
  end

  defp write_events(path, events) do
    content =
      Enum.map_join(events, fn e ->
        {:ok, line} = Serializer.encode_line(e)
        line
      end)

    File.write!(path, content)
  end

  describe "load/2" do
    test "loads events from file", %{path: path} do
      name1 = Faker.Person.name()
      name2 = Faker.Person.name()

      events = [
        %UserCreated{
          user_id: Faker.UUID.v4(),
          name: name1,
          timestamp: ~U[2024-01-15 10:30:00Z],
          version: 1
        },
        %UserCreated{
          user_id: Faker.UUID.v4(),
          name: name2,
          timestamp: ~U[2024-01-15 10:31:00Z],
          version: 1
        }
      ]

      write_events(path, events)

      assert {:ok, loaded} = Loader.load(path)
      assert length(loaded) == 2
      assert Enum.at(loaded, 0).name == name1
    end

    test "returns error for missing file" do
      assert {:error, {:file_error, :enoent}} = Loader.load("/nonexistent/file.jsonl")
    end
  end

  describe "stream/2" do
    test "streams events from file", %{path: path} do
      events = [
        %UserCreated{user_id: "1", name: "Alice", timestamp: ~U[2024-01-15 10:30:00Z], version: 1},
        %UserCreated{user_id: "2", name: "Bob", timestamp: ~U[2024-01-15 10:31:00Z], version: 1}
      ]

      write_events(path, events)

      results =
        path
        |> Loader.stream()
        |> Enum.to_list()

      assert length(results) == 2
      assert match?([{:ok, _}, {:ok, _}], results)
    end
  end

  describe "count/1" do
    test "counts events in file", %{path: path} do
      events = [
        %UserCreated{user_id: "1", name: "Alice", timestamp: ~U[2024-01-15 10:30:00Z], version: 1},
        %UserCreated{user_id: "2", name: "Bob", timestamp: ~U[2024-01-15 10:31:00Z], version: 1},
        %UserCreated{user_id: "3", name: "Charlie", timestamp: ~U[2024-01-15 10:32:00Z], version: 1}
      ]

      write_events(path, events)

      assert {:ok, 3} = Loader.count(path)
    end

    test "returns 0 for empty file", %{path: path} do
      File.write!(path, "")
      assert {:ok, 0} = Loader.count(path)
    end

    test "returns error for missing file" do
      assert {:error, {:file_error, :enoent}} = Loader.count("/nonexistent/file.jsonl")
    end
  end

  describe "load_filtered/3" do
    test "loads only matching events", %{path: path} do
      events = [
        %UserCreated{user_id: "1", name: "Alice", timestamp: ~U[2024-01-15 10:30:00Z], version: 1},
        %UserCreated{user_id: "2", name: "Bob", timestamp: ~U[2024-01-15 10:31:00Z], version: 1}
      ]

      write_events(path, events)

      filter = fn data -> data["user_id"] == "1" end

      assert {:ok, loaded} = Loader.load_filtered(path, filter)
      assert length(loaded) == 1
      assert Enum.at(loaded, 0).name == "Alice"
    end

    test "returns empty list when nothing matches", %{path: path} do
      events = [
        %UserCreated{user_id: "1", name: "Alice", timestamp: ~U[2024-01-15 10:30:00Z], version: 1}
      ]

      write_events(path, events)

      filter = fn data -> data["user_id"] == "nonexistent" end

      assert {:ok, []} = Loader.load_filtered(path, filter)
    end

    test "returns error for missing file" do
      filter = fn _ -> true end
      assert {:error, {:file_error, :enoent}} = Loader.load_filtered("/nonexistent.jsonl", filter)
    end
  end

  describe "load_and_migrate/3" do
    test "loads and migrates events", %{path: path} do
      events = [
        %UserCreated{user_id: "1", name: "alice", timestamp: ~U[2024-01-15 10:30:00Z], version: 1},
        %UserCreated{user_id: "2", name: "bob", timestamp: ~U[2024-01-15 10:31:00Z], version: 1}
      ]

      write_events(path, events)

      assert {:ok, loaded} = Loader.load_and_migrate(path, TestMigrations)
      assert length(loaded) == 2
      # Names should be uppercased by migration
      assert Enum.at(loaded, 0).name == "ALICE"
      assert Enum.at(loaded, 1).name == "BOB"
      assert Enum.all?(loaded, &(&1.version == 2))
    end
  end

  describe "stream_and_migrate/3" do
    test "streams and migrates events", %{path: path} do
      events = [
        %UserCreated{user_id: "1", name: "alice", timestamp: ~U[2024-01-15 10:30:00Z], version: 1}
      ]

      write_events(path, events)

      results =
        path
        |> Loader.stream_and_migrate(TestMigrations)
        |> Enum.to_list()

      assert length(results) == 1
      assert {:ok, event} = Enum.at(results, 0)
      assert event.name == "ALICE"
      assert event.version == 2
    end
  end
end
