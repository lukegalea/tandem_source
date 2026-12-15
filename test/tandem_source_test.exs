defmodule TandemSourceTest do
  use ExUnit.Case, async: true

  alias TandemSource.Events.{BasalDelivery, CgmReading}
  alias TandemSource.Test.Events

  @zone Events.zone()

  test "decode_events/2 reports decoded, errors and skipped, and a bad event never hides a good one" do
    logs = %{
      "events" => [
        Events.cgm(~N[2026-12-09 01:00:00], 100, %{number: 1}),
        Events.cgm(~N[2026-12-09 01:05:00], 101, %{number: 2, props: %{"glucoseValueStatus" => 9}}),
        Events.basal(~N[2026-12-09 01:00:30], 1_000, %{number: 3}),
        %{
          "eventCode" => 20,
          "sequenceGroup" => 1,
          "sequenceNumber" => 4,
          "eventProperties" => %{}
        },
        %{
          "eventCode" => 20,
          "sequenceGroup" => 1,
          "sequenceNumber" => 5,
          "eventProperties" => %{}
        },
        %{
          "eventCode" => 229,
          "sequenceGroup" => 1,
          "sequenceNumber" => 6,
          "eventProperties" => %{}
        },
        Events.cgm(~N[2026-12-09 01:10:00], 103, %{number: 7})
      ],
      "clockChanges" => []
    }

    report = TandemSource.decode_events(logs, @zone)

    assert [%CgmReading{glucose_mg_dl: 100}, %BasalDelivery{}, %CgmReading{glucose_mg_dl: 103}] =
             report.decoded

    assert report.errors == [{{1, 2}, {:unknown_status, 9}}]
    assert report.skipped == %{20 => 2, 229 => 1}
  end

  test "an empty log decodes to an empty report" do
    assert %{decoded: [], errors: [], skipped: skipped} =
             TandemSource.decode_events(%{"events" => [], "clockChanges" => []}, @zone)

    assert skipped == %{}
  end

  test "decodable_codes/0 lists exactly the codes with a decoder" do
    assert TandemSource.decodable_codes() == [279, 399]
  end
end
