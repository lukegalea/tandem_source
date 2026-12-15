defmodule TandemSource.Events.CgmReadingTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias TandemSource.Events.CgmReading
  alias TandemSource.Test.Events

  @zone Events.zone()

  test "a precise reading decodes, with its time taken from the sensor's own clock" do
    assert {:ok, reading} = CgmReading.decode(Events.cgm(~N[2026-12-09 00:03:32], 112), @zone)

    assert %CgmReading{glucose_mg_dl: 112, raw_mg_dl: 112, status: :precise} = reading
    # 00:03:32 in Toronto in December is 05:03:32Z
    assert reading.measured_at == ~U[2026-12-09 05:03:32Z]
    assert reading.data_type == [:fmr]
  end

  test "the time is egvTimeStamp, not pumpDateTime: a backfilled reading lands where it was measured" do
    measured = ~N[2026-12-09 03:00:00]
    logged = ~N[2026-12-09 09:41:12]

    event =
      Events.cgm(logged, 120, %{
        props: %{"egvTimeStamp" => Events.tandem_seconds(measured), "cgmDataType" => [1]}
      })

    assert {:ok, reading} = CgmReading.decode(event, @zone)
    assert reading.measured_at == ~U[2026-12-09 08:00:00Z]
    assert reading.data_type == [:backfill]
  end

  test "the estimatedDateTime field is never read: changing it changes nothing" do
    event = Events.cgm(~N[2026-12-09 00:03:32], 112)
    lie = Map.put(event, "estimatedDateTime", "2030-01-01T00:00:00Z")

    assert CgmReading.decode(event, @zone) == CgmReading.decode(lie, @zone)
  end

  test "special readings and out-of-range values become the sentinels, and the raw value is kept" do
    cases = [
      {%{"glucoseValueStatus" => 1}, 250, 401},
      {%{"glucoseValueStatus" => 2}, 70, 39},
      {%{}, 39, 39},
      {%{}, 20, 39},
      {%{}, 40, 40},
      {%{}, 400, 400},
      {%{}, 401, 401},
      {%{}, 500, 401}
    ]

    for {props, raw, expected} <- cases do
      assert {:ok, reading} =
               CgmReading.decode(Events.cgm(~N[2026-12-09 01:00:00], raw, %{props: props}), @zone)

      assert reading.glucose_mg_dl == expected, "raw #{raw} with #{inspect(props)}"
      assert reading.raw_mg_dl == raw
    end
  end

  test "a status of 'do not show' yields no number, and an unknown status is refused" do
    assert {:error, :not_displayable} =
             CgmReading.decode(
               Events.cgm(~N[2026-12-09 01:00:00], 0, %{props: %{"glucoseValueStatus" => 6}}),
               @zone
             )

    assert {:error, {:unknown_status, 9}} =
             CgmReading.decode(
               Events.cgm(~N[2026-12-09 01:00:00], 100, %{props: %{"glucoseValueStatus" => 9}}),
               @zone
             )
  end

  test "a missing or mistyped field is named, never guessed" do
    base = Events.cgm(~N[2026-12-09 01:00:00], 100)

    for field <- ["egvTimeStamp", "currentGlucoseDisplayValue", "glucoseValueStatus"] do
      missing = update_in(base, ["eventProperties"], &Map.delete(&1, field))
      assert {:error, {:missing, ^field}} = CgmReading.decode(missing, @zone)

      wrong = put_in(base, ["eventProperties", field], "112")
      assert {:error, {:bad_field, ^field}} = CgmReading.decode(wrong, @zone)
    end

    assert {:error, {:missing, "sequenceNumber"}} =
             CgmReading.decode(Map.delete(base, "sequenceNumber"), @zone)

    assert {:error, {:missing, "eventProperties"}} =
             CgmReading.decode(Map.delete(base, "eventProperties"), @zone)
  end

  test "another event code is not this decoder's" do
    assert {:error, :wrong_event_code} =
             CgmReading.decode(Events.basal(~N[2026-12-09 01:00:00], 1_000), @zone)

    assert {:error, :wrong_event_code} = CgmReading.decode(%{}, @zone)
  end

  test "a reading from an hour that never happened is refused, not invented" do
    event = Events.cgm(~N[2026-03-08 02:30:00], 100)
    assert {:error, :nonexistent_local_time} = CgmReading.decode(event, @zone)
  end

  test "the sequence is Tandem's own event id" do
    event = Events.cgm(~N[2026-12-09 01:00:00], 100, %{group: 7, number: 4242})
    assert {:ok, %CgmReading{sequence: {7, 4242}}} = CgmReading.decode(event, @zone)
  end

  property "the value to use is an integer in 39..401, equal to the raw value only inside 40..400" do
    check all(
            raw <- StreamData.integer(-50..700),
            status <- StreamData.member_of([0, 1, 2])
          ) do
      event =
        Events.cgm(~N[2026-12-09 12:00:00], raw, %{props: %{"glucoseValueStatus" => status}})

      assert {:ok, reading} = CgmReading.decode(event, @zone)

      assert is_integer(reading.glucose_mg_dl)
      assert reading.glucose_mg_dl in 39..401
      assert reading.raw_mg_dl == raw

      if status == 0 and raw in 40..400, do: assert(reading.glucose_mg_dl == raw)
      if status == 1, do: assert(reading.glucose_mg_dl == 401)
      if status == 2, do: assert(reading.glucose_mg_dl == 39)
    end
  end
end
