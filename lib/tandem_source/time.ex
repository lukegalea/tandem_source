defmodule TandemSource.Time do
  @moduledoc """
  Pump clocks, and how to read them.

  A Tandem pump keeps a wall clock and has no idea what zone it is in. Every
  timestamp Tandem Source returns for an event, `pumpDateTime` and the seconds
  inside `eventProperties`, is that wall clock, with no zone. Tandem's
  `estimatedDateTime` is the **same wall-clock value with a `Z` appended**. It
  looks like UTC and is not: for a pump in Toronto in winter it is five hours
  early. This module never reads it.

  To get a real instant you need the zone the pump's owner lives in. It is a
  setting of the caller, never guessed. `local_to_utc/2` turns a wall-clock
  value and an IANA zone name into UTC, and says so when the wall clock is
  ambiguous or never happened.

  A zone name needs a time-zone database. Elixir's default one knows only
  `Etc/UTC`. Configure one (`config :elixir, :time_zone_database,
  Tz.TimeZoneDatabase`) before decoding, or every conversion answers
  `{:error, :no_time_zone_database}`.

  Tandem counts seconds from 2008-01-01 00:00:00. That date is the epoch of the
  `egvTimeStamp` field, and `from_tandem_seconds/1` adds the seconds to it.
  """

  @tandem_epoch ~N[2008-01-01 00:00:00]

  @type convert_error ::
          :nonexistent_local_time | :unknown_time_zone | :no_time_zone_database

  @doc "Tandem's epoch, as a naive wall-clock time."
  @spec tandem_epoch() :: NaiveDateTime.t()
  def tandem_epoch, do: @tandem_epoch

  @doc """
  The wall-clock value `seconds` after Tandem's epoch. No zone is attached: the
  seconds are pump-local wall-clock time.
  """
  @spec from_tandem_seconds(integer()) :: NaiveDateTime.t()
  def from_tandem_seconds(seconds) when is_integer(seconds),
    do: NaiveDateTime.add(@tandem_epoch, seconds, :second)

  @doc """
  Parses a pump wall-clock string such as `"2026-12-09T00:03:32"`.

  A string that carries a zone (`Z` or an offset) is refused. Tandem's pump
  fields never carry one, and one that does is the `estimatedDateTime` trap this
  module's documentation describes, so it is treated as a malformed field, never
  as UTC.
  """
  @spec parse_pump_time(term()) :: {:ok, NaiveDateTime.t()} | {:error, :bad_timestamp}
  def parse_pump_time(value) when is_binary(value) do
    if value =~ ~r/(Z|[+-]\d{2}:?\d{2})\z/ do
      {:error, :bad_timestamp}
    else
      case NaiveDateTime.from_iso8601(value) do
        {:ok, naive} -> {:ok, naive}
        {:error, _} -> {:error, :bad_timestamp}
      end
    end
  end

  def parse_pump_time(_value), do: {:error, :bad_timestamp}

  @doc """
  The UTC instant a wall-clock value means in `zone`.

  Returns `{:ok, utc, :unique}` for a normal time, and `{:ok, utc, :ambiguous}`
  for a time that happens twice when the clocks go back, resolved to the **first**
  of the two. A time that never happens, because the clocks jumped forward over
  it, is `{:error, :nonexistent_local_time}`: no reading is invented for it.
  """
  @spec local_to_utc(NaiveDateTime.t(), String.t()) ::
          {:ok, DateTime.t(), :unique | :ambiguous} | {:error, convert_error()}
  def local_to_utc(%NaiveDateTime{} = naive, zone) when is_binary(zone) do
    case DateTime.from_naive(naive, zone) do
      {:ok, local} -> {:ok, to_utc(local), :unique}
      {:ambiguous, first, _second} -> {:ok, to_utc(first), :ambiguous}
      {:gap, _before, _after} -> {:error, :nonexistent_local_time}
      {:error, :utc_only_time_zone_database} -> {:error, :no_time_zone_database}
      {:error, :time_zone_not_found} -> {:error, :unknown_time_zone}
      {:error, _other} -> {:error, :unknown_time_zone}
    end
  end

  defp to_utc(%DateTime{} = local), do: DateTime.shift_zone!(local, "Etc/UTC")
end
