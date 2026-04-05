defmodule Core.Monitor.Events do
  @moduledoc """
  Event structs for the Core monitoring subsystem.

  ## Events

  - `MetricsCollected` - BEAM VM metrics snapshot
  - `AlertTriggered` - Alert threshold exceeded
  - `AlertResolved` - Alert condition cleared
  - `HealthChanged` - System health status changed
  """

  # ─────────────────────────────────────────────────────────────
  # MetricsCollected
  # ─────────────────────────────────────────────────────────────

  defmodule MetricsCollected do
    @moduledoc """
    BEAM VM metrics have been collected.

    ## Fields

    - `metrics` - Map of collected system metrics
    - `node` - Node name where metrics were collected
    - `timestamp` - When collection occurred
    - `version` - Event schema version
    """
    @type t :: %__MODULE__{
            metrics: map(),
            node: atom(),
            timestamp: DateTime.t(),
            version: pos_integer()
          }

    defstruct [:metrics, :node, :timestamp, version: 1]
  end

  # ─────────────────────────────────────────────────────────────
  # AlertTriggered
  # ─────────────────────────────────────────────────────────────

  defmodule AlertTriggered do
    @moduledoc """
    An alert threshold has been exceeded.

    ## Fields

    - `alert_name` - Name of the alert rule
    - `severity` - Current severity (:warning or :critical)
    - `previous_severity` - Previous severity before this trigger
    - `metric_path` - Path to the metric that triggered the alert
    - `current_value` - Current value of the metric
    - `threshold` - Threshold that was exceeded
    - `message` - Human-readable alert message
    - `timestamp` - When alert was triggered
    - `version` - Event schema version
    """
    @type t :: %__MODULE__{
            alert_name: atom(),
            severity: :warning | :critical,
            previous_severity: :ok | :warning | :critical,
            metric_path: [atom()],
            current_value: number(),
            threshold: number(),
            message: String.t() | nil,
            timestamp: DateTime.t(),
            version: pos_integer()
          }

    defstruct [
      :alert_name,
      :severity,
      :previous_severity,
      :metric_path,
      :current_value,
      :threshold,
      :message,
      :timestamp,
      version: 1
    ]
  end

  # ─────────────────────────────────────────────────────────────
  # AlertResolved
  # ─────────────────────────────────────────────────────────────

  defmodule AlertResolved do
    @moduledoc """
    An alert condition has been cleared.

    ## Fields

    - `alert_name` - Name of the alert rule
    - `previous_severity` - Severity before resolution
    - `duration_ms` - How long the alert was active
    - `message` - Human-readable resolution message
    - `timestamp` - When alert was resolved
    - `version` - Event schema version
    """
    @type t :: %__MODULE__{
            alert_name: atom(),
            previous_severity: :warning | :critical,
            duration_ms: non_neg_integer() | nil,
            message: String.t() | nil,
            timestamp: DateTime.t(),
            version: pos_integer()
          }

    defstruct [:alert_name, :previous_severity, :duration_ms, :message, :timestamp, version: 1]
  end

  # ─────────────────────────────────────────────────────────────
  # HealthChanged
  # ─────────────────────────────────────────────────────────────

  defmodule HealthChanged do
    @moduledoc """
    System health status has changed.

    ## Fields

    - `previous_status` - Previous health status
    - `new_status` - New health status
    - `checks` - Map of individual check results
    - `message` - Human-readable status message
    - `timestamp` - When health changed
    - `version` - Event schema version
    """
    @type t :: %__MODULE__{
            previous_status: :healthy | :degraded | :unhealthy | nil,
            new_status: :healthy | :degraded | :unhealthy,
            checks: map() | nil,
            message: String.t() | nil,
            timestamp: DateTime.t(),
            version: pos_integer()
          }

    defstruct [:previous_status, :new_status, :checks, :message, :timestamp, version: 1]
  end
end
