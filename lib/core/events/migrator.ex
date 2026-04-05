defmodule Core.Events.Migrator do
  @moduledoc """
  Event version migration.

  Upgrades old event versions to current schema.

  ## Version Semantics

  - **Patch version (implicit):** Add optional fields with defaults - no version bump
  - **Minor version:** Add required fields, change field types - bump version
  - **Major version:** Rename/remove fields, change semantics - new event type

  ## Usage

  Apps define their own migrations by implementing a migration registry:

      defmodule MyApp.Migrations do
        @behaviour Core.Events.Migrator.Registry

        @impl true
        def current_version(MyApp.Events.OrderCreated), do: 2
        def current_version(_), do: 1

        @impl true
        def migrate(event, from_version, to_version)

        def migrate(%MyApp.Events.OrderCreated{} = e, 1, 2) do
          %{e | fee: Map.get(e, :fee) || Decimal.new(0)}
        end

        def migrate(event, _from, _to), do: event
      end

  Then use with:

      Core.Events.Migrator.migrate(event, MyApp.Migrations)
  """

  @doc """
  Callback to get the current version for an event module.
  """
  @callback current_version(module()) :: pos_integer()

  @doc """
  Callback to migrate an event from one version to another.
  """
  @callback migrate(struct(), from_version :: pos_integer(), to_version :: pos_integer()) ::
              struct()

  defmodule Registry do
    @moduledoc """
    Behaviour for migration registries.
    """

    @callback current_version(module()) :: pos_integer()
    @callback migrate(struct(), pos_integer(), pos_integer()) :: struct()
  end

  @doc """
  Migrates an event to the latest version using the given registry.

  If no registry is provided, returns the event unchanged.

  ## Examples

      iex> Core.Events.Migrator.migrate(event, MyApp.Migrations)
      %MyApp.Events.OrderCreated{version: 2, ...}

      iex> Core.Events.Migrator.migrate(event)
      event  # Unchanged, no registry
  """
  @spec migrate(struct(), module() | nil) :: struct()
  def migrate(event, registry \\ nil)

  def migrate(%{version: version, __struct__: module} = event, registry)
      when not is_nil(registry) do
    current = registry.current_version(module)

    if version < current do
      event
      |> do_migrate(version, current, registry)
      |> Map.put(:version, current)
    else
      event
    end
  end

  def migrate(event, nil), do: event

  @doc """
  Migrates a list of events.

  ## Examples

      iex> Core.Events.Migrator.migrate_all(events, MyApp.Migrations)
      [%Event{version: 2}, ...]
  """
  @spec migrate_all([struct()], module() | nil) :: [struct()]
  def migrate_all(events, registry \\ nil) do
    Enum.map(events, &migrate(&1, registry))
  end

  # Chain migrations: v1 → v2 → v3
  defp do_migrate(event, from, to, registry) when to - from > 1 do
    event
    |> registry.migrate(from, from + 1)
    |> do_migrate(from + 1, to, registry)
  end

  defp do_migrate(event, from, to, registry) do
    registry.migrate(event, from, to)
  end
end
