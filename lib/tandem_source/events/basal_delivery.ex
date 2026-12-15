defmodule TandemSource.Events.BasalDelivery do
  @moduledoc """
  A change in the rate of background (basal) insulin, from event code `279`.

  The pump logs one of these each time its commanded rate changes, which on a
  control-algorithm pump is roughly every five minutes.

  ## Fields

    * `:rate_u_per_h` is the commanded rate in units per hour, a `Decimal`:
      Tandem sends milliunits per hour as an integer, and `Decimal` keeps `1.19`
      exactly `1.19`.
    * `:source` is what set the rate: `:suspended`, `:profile`, `:temp_rate`,
      `:algorithm` or `:temp_rate_and_algorithm`.
    * `:profile_rate_u_per_h`, `:temp_rate_u_per_h` and `:algorithm_rate_u_per_h`
      are the other rates the pump reported, as `Decimal`s.
    * `:started_at` is a real UTC instant, from the event's own pump wall clock
      (`pumpDateTime`) and the zone you pass to `decode/2`.
    * `:sequence` is `{sequenceGroup, sequenceNumber}`, Tandem's own event id.

  A rate does not say how long it lasted. That is the gap to the next event, so
  `with_durations/2` fills it in; the last event's duration is unknown and is
  left `nil` rather than guessed.

  ## What is refused

  A missing or mistyped field (`{:missing, field}`, `{:bad_field, field}`), an
  unknown source (`{:unknown_source, n}`), a negative rate (`{:bad_field, field}`)
  and any time error from `TandemSource.Time.local_to_utc/2`.
  """

  alias TandemSource.Time

  @enforce_keys [:rate_u_per_h, :source, :started_at, :sequence]
  defstruct [
    :rate_u_per_h,
    :source,
    :started_at,
    :sequence,
    :profile_rate_u_per_h,
    :temp_rate_u_per_h,
    :algorithm_rate_u_per_h,
    :duration_s
  ]

  @type source :: :suspended | :profile | :temp_rate | :algorithm | :temp_rate_and_algorithm
  @type t :: %__MODULE__{
          rate_u_per_h: Decimal.t(),
          source: source(),
          started_at: DateTime.t(),
          sequence: {integer(), integer()},
          profile_rate_u_per_h: Decimal.t() | nil,
          temp_rate_u_per_h: Decimal.t() | nil,
          algorithm_rate_u_per_h: Decimal.t() | nil,
          duration_s: non_neg_integer() | nil
        }

  @code 279

  @sources %{
    0 => :suspended,
    1 => :profile,
    2 => :temp_rate,
    3 => :algorithm,
    4 => :temp_rate_and_algorithm
  }

  @doc "The event code this module decodes."
  @spec code() :: 279
  def code, do: @code

  @doc """
  Decodes one event. `zone` is the IANA zone name of the pump owner's wall clock.
  """
  @spec decode(map(), String.t()) :: {:ok, t()} | {:error, term()}
  def decode(%{"eventCode" => @code, "eventProperties" => %{} = props} = event, zone) do
    with {:ok, rate} <- milliunits(props, "commandedRate"),
         {:ok, profile} <- milliunits(props, "profileBasalRate"),
         {:ok, temp} <- milliunits(props, "tempRate"),
         {:ok, algorithm} <- milliunits(props, "algorithmRate"),
         {:ok, source_code} <- integer(props, "commandedRateSource"),
         {:ok, source} <- source(source_code),
         {:ok, sequence} <- sequence(event),
         {:ok, naive} <- Time.parse_pump_time(event["pumpDateTime"]),
         {:ok, started_at, _how} <- Time.local_to_utc(naive, zone) do
      {:ok,
       %__MODULE__{
         rate_u_per_h: rate,
         source: source,
         started_at: started_at,
         sequence: sequence,
         profile_rate_u_per_h: profile,
         temp_rate_u_per_h: temp,
         algorithm_rate_u_per_h: algorithm
       }}
    end
  end

  def decode(%{"eventCode" => @code}, _zone), do: {:error, {:missing, "eventProperties"}}
  def decode(_event, _zone), do: {:error, :wrong_event_code}

  @doc """
  Sets `:duration_s` on each event to the seconds until the next one starts.

  Sorts by `:started_at` (then sequence). The last event keeps `nil`, or, when
  `until` is given, runs to that instant: pass the end of the period you know the
  data covers, and never a guess. An event whose successor starts at the same
  instant has duration `0`.
  """
  @spec with_durations([t()], DateTime.t() | nil) :: [t()]
  def with_durations(events, until \\ nil) do
    sorted = Enum.sort_by(events, &{DateTime.to_unix(&1.started_at, :microsecond), &1.sequence})

    sorted
    |> Enum.zip(Enum.drop(sorted, 1) ++ [nil])
    |> Enum.map(fn
      {event, nil} ->
        %{event | duration_s: until && max(DateTime.diff(until, event.started_at), 0)}

      {event, next} ->
        %{event | duration_s: DateTime.diff(next.started_at, event.started_at)}
    end)
  end

  defp milliunits(props, field) do
    case Map.fetch(props, field) do
      {:ok, value} when is_integer(value) and value >= 0 ->
        {:ok, value |> Decimal.new() |> Decimal.div(1000)}

      {:ok, _other} ->
        {:error, {:bad_field, field}}

      :error ->
        {:error, {:missing, field}}
    end
  end

  defp source(code) do
    case Map.fetch(@sources, code) do
      {:ok, source} -> {:ok, source}
      :error -> {:error, {:unknown_source, code}}
    end
  end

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
