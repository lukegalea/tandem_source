defmodule TandemSource.Test.Events do
  @moduledoc false
  # Synthetic events shaped like Tandem Source's pump-logs answer. No real data.

  @zone "America/Toronto"
  def zone, do: @zone

  @doc "Seconds after Tandem's epoch for a pump wall-clock value."
  def tandem_seconds(%NaiveDateTime{} = naive),
    do: NaiveDateTime.diff(naive, TandemSource.Time.tandem_epoch(), :second)

  def cgm(wall, glucose, overrides \\ %{}) do
    naive = to_naive(wall)

    props =
      Map.merge(
        %{
          "algorithmState" => 32,
          "cgmDataType" => [0],
          "currentGlucoseDisplayValue" => glucose,
          "egvInfoBitmask" => [],
          "egvTimeStamp" => tandem_seconds(naive),
          "glucoseValueStatus" => 0,
          "interval" => 5,
          "rate" => 0,
          "reservedD15" => 0,
          "rssi" => -60
        },
        Map.get(overrides, :props, %{})
      )

    event(399, naive, props, overrides)
  end

  def basal(wall, milliunits, overrides \\ %{}) do
    naive = to_naive(wall)

    props =
      Map.merge(
        %{
          "algorithmRate" => milliunits,
          "commandedRate" => milliunits,
          "commandedRateSource" => 3,
          "profileBasalRate" => 1_000,
          "reservedA2" => 0,
          "spareA3" => 0,
          "tempRate" => 0
        },
        Map.get(overrides, :props, %{})
      )

    event(279, naive, props, overrides)
  end

  defp event(code, naive, props, overrides) do
    %{
      "deviceAssignmentId" => "9a8b7c6d-1111-4222-8333-444455556666",
      "eventCode" => code,
      "eventProperties" => props,
      "pumpDateTime" => NaiveDateTime.to_iso8601(naive),
      # Tandem's own field: the wall clock with a Z that does NOT make it UTC.
      "estimatedDateTime" => NaiveDateTime.to_iso8601(naive) <> "Z",
      "sequenceGroup" => Map.get(overrides, :group, 1),
      "sequenceNumber" => Map.get(overrides, :number, :erlang.phash2(naive, 1_000_000))
    }
  end

  defp to_naive(%NaiveDateTime{} = naive), do: naive
  defp to_naive(string) when is_binary(string), do: NaiveDateTime.from_iso8601!(string)
end
