defmodule TandemSource.Events.CgmReading do
  @moduledoc """
  One continuous-glucose-monitor reading, from event code `399` (the G7 sensor).

  `decode/2` turns the event Tandem Source returns into this struct, or says
  exactly why it cannot. It never guesses and never invents a reading.

  ## What a reading is

    * `:glucose_mg_dl` is the value to **use**: an integer. A reading Tandem marks
      "special low" or "special high", or whose value is outside 40..400, is the
      sentinel `39` or `401`, as Tandem's own web app and Nightscout show them. The
      sensor's actual value is in `:raw_mg_dl`.
    * `:status` is `:precise`, `:special_high` or `:special_low`.
    * `:measured_at` is a real UTC instant, from the sensor's own timestamp
      (`egvTimeStamp`), not from the moment the pump logged the event. A backfilled
      reading therefore lands where it was measured.
    * `:data_type` is the set of `cgmDataType` flags, such as `[:fmr]` for a live
      reading and `[:backfill]` for one the pump filled in later.
    * `:sequence` is `{sequenceGroup, sequenceNumber}`, Tandem's own event id.

  ## What is refused

  `{:error, reason}` for a missing or mistyped field (`{:missing, field}`,
  `{:bad_field, field}`), an unknown status (`{:unknown_status, n}`), a status
  of "do not show" (`:not_displayable`: the pump chose to show no number, so none is
  invented), and any time error from `TandemSource.Time.local_to_utc/2`.
  """

  alias TandemSource.Time

  @enforce_keys [:glucose_mg_dl, :raw_mg_dl, :status, :measured_at, :sequence]
  defstruct [:glucose_mg_dl, :raw_mg_dl, :status, :measured_at, :sequence, data_type: []]

  @type status :: :precise | :special_high | :special_low
  @type t :: %__MODULE__{
          glucose_mg_dl: pos_integer(),
          raw_mg_dl: integer(),
          status: status(),
          measured_at: DateTime.t(),
          sequence: {integer(), integer()},
          data_type: [atom()]
        }

  @code 399
  @limit_low 40
  @limit_high 400
  @value_low 39
  @value_high 401

  @data_types %{0 => :fmr, 1 => :backfill, 2 => :imm, 3 => :calibration, 4 => :none}

  @doc "The event code this module decodes."
  @spec code() :: 399
  def code, do: @code

  @doc """
  Decodes one event. `zone` is the IANA zone name of the pump owner's wall clock,
  for example `"America/Toronto"`.
  """
  @spec decode(map(), String.t()) :: {:ok, t()} | {:error, term()}
  def decode(%{"eventCode" => @code, "eventProperties" => %{} = props} = event, zone) do
    with {:ok, seconds} <- integer(props, "egvTimeStamp"),
         {:ok, raw} <- integer(props, "currentGlucoseDisplayValue"),
         {:ok, status_code} <- integer(props, "glucoseValueStatus"),
         {:ok, status} <- status(status_code),
         {:ok, sequence} <- sequence(event),
         {:ok, measured_at, _how} <-
           seconds |> Time.from_tandem_seconds() |> Time.local_to_utc(zone) do
      {:ok,
       %__MODULE__{
         glucose_mg_dl: value(raw, status),
         raw_mg_dl: raw,
         status: status,
         measured_at: measured_at,
         sequence: sequence,
         data_type: data_type(props["cgmDataType"])
       }}
    end
  end

  def decode(%{"eventCode" => @code}, _zone), do: {:error, {:missing, "eventProperties"}}
  def decode(_event, _zone), do: {:error, :wrong_event_code}

  # Mirrors Tandem's own web app: an out-of-range or special reading is a sentinel.
  defp value(_raw, :special_high), do: @value_high
  defp value(_raw, :special_low), do: @value_low
  defp value(raw, :precise) when raw < @limit_low, do: @value_low
  defp value(raw, :precise) when raw > @limit_high, do: @value_high
  defp value(raw, :precise), do: raw

  defp status(0), do: {:ok, :precise}
  defp status(1), do: {:ok, :special_high}
  defp status(2), do: {:ok, :special_low}
  defp status(6), do: {:error, :not_displayable}
  defp status(other), do: {:error, {:unknown_status, other}}

  defp data_type(flags) when is_list(flags),
    do: flags |> Enum.map(&Map.get(@data_types, &1, :unknown)) |> Enum.sort()

  defp data_type(flag) when is_integer(flag), do: [Map.get(@data_types, flag, :unknown)]
  defp data_type(_other), do: []

  defp sequence(%{"sequenceGroup" => group, "sequenceNumber" => number})
       when is_integer(group) and is_integer(number),
       do: {:ok, {group, number}}

  defp sequence(_event), do: {:error, {:missing, "sequenceNumber"}}

  defp integer(props, field) do
    case Map.fetch(props, field) do
      {:ok, value} when is_integer(value) -> {:ok, value}
      {:ok, _other} -> {:error, {:bad_field, field}}
      :error -> {:error, {:missing, field}}
    end
  end
end
