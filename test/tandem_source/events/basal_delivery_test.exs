defmodule TandemSource.Events.BasalDeliveryTest do
  use ExUnit.Case, async: true
  use ExUnitProperties

  alias TandemSource.Events.BasalDelivery
  alias TandemSource.Test.Events

  @zone Events.zone()

  defp basal!(wall, milli, number) do
    {:ok, basal} = BasalDelivery.decode(Events.basal(wall, milli, %{number: number}), @zone)
    basal
  end

  test "milliunits become exact units: 1190 is 1.19, never 1.1900000000000002" do
    assert {:ok, basal} =
             BasalDelivery.decode(Events.basal(~N[2026-12-14 07:02:12], 1_190), @zone)

    assert Decimal.equal?(basal.rate_u_per_h, Decimal.new("1.19"))
    assert Decimal.to_string(basal.rate_u_per_h) == "1.19"
    assert basal.source == :algorithm
    # 07:02:12 in Toronto in December is 12:02:12Z
    assert basal.started_at == ~U[2026-12-14 12:02:12Z]
  end

  test "every rate the pump reports is kept as a Decimal" do
    event =
      Events.basal(~N[2026-12-14 07:00:00], 1_200, %{
        props: %{
          "profileBasalRate" => 900,
          "tempRate" => 500,
          "algorithmRate" => 1_200,
          "commandedRateSource" => 4
        }
      })

    assert {:ok, basal} = BasalDelivery.decode(event, @zone)
    assert Decimal.equal?(basal.profile_rate_u_per_h, Decimal.new("0.9"))
    assert Decimal.equal?(basal.temp_rate_u_per_h, Decimal.new("0.5"))
    assert Decimal.equal?(basal.algorithm_rate_u_per_h, Decimal.new("1.2"))
    assert basal.source == :temp_rate_and_algorithm
  end

  test "each source code maps, and an unknown one is refused" do
    expected = %{
      0 => :suspended,
      1 => :profile,
      2 => :temp_rate,
      3 => :algorithm,
      4 => :temp_rate_and_algorithm
    }

    for {code, source} <- expected do
      event = Events.basal(~N[2026-12-14 07:00:00], 0, %{props: %{"commandedRateSource" => code}})
      assert {:ok, %BasalDelivery{source: ^source}} = BasalDelivery.decode(event, @zone)
    end

    event = Events.basal(~N[2026-12-14 07:00:00], 0, %{props: %{"commandedRateSource" => 9}})
    assert {:error, {:unknown_source, 9}} = BasalDelivery.decode(event, @zone)
  end

  test "a suspended pump is a real zero rate, not a missing one" do
    event = Events.basal(~N[2026-12-14 07:00:00], 0, %{props: %{"commandedRateSource" => 0}})
    assert {:ok, basal} = BasalDelivery.decode(event, @zone)
    assert Decimal.equal?(basal.rate_u_per_h, 0)
    assert basal.source == :suspended
  end

  test "a missing, mistyped or negative rate is refused, naming the field" do
    base = Events.basal(~N[2026-12-14 07:00:00], 1_000)

    for field <- [
          "commandedRate",
          "profileBasalRate",
          "tempRate",
          "algorithmRate",
          "commandedRateSource"
        ] do
      assert {:error, {:missing, ^field}} =
               BasalDelivery.decode(
                 update_in(base, ["eventProperties"], &Map.delete(&1, field)),
                 @zone
               )

      assert {:error, {:bad_field, ^field}} =
               BasalDelivery.decode(put_in(base, ["eventProperties", field], 1.5), @zone)
    end

    assert {:error, {:bad_field, "commandedRate"}} =
             BasalDelivery.decode(put_in(base, ["eventProperties", "commandedRate"], -1), @zone)
  end

  test "a pumpDateTime that carries a zone is refused: that field is wall-clock" do
    event =
      Map.put(
        Events.basal(~N[2026-12-14 07:00:00], 1_000),
        "pumpDateTime",
        "2026-12-14T07:00:00Z"
      )

    assert {:error, :bad_timestamp} = BasalDelivery.decode(event, @zone)
  end

  test "the estimatedDateTime field is never read" do
    event = Events.basal(~N[2026-12-14 07:00:00], 1_000)
    lie = Map.put(event, "estimatedDateTime", "1999-01-01T00:00:00Z")
    assert BasalDelivery.decode(event, @zone) == BasalDelivery.decode(lie, @zone)
  end

  describe "with_durations/2" do
    test "a rate lasts until the next one starts; the last is unknown unless the end is given" do
      events = [
        basal!(~N[2026-12-14 07:00:00], 1_000, 1),
        basal!(~N[2026-12-14 07:05:00], 1_100, 2),
        basal!(~N[2026-12-14 07:11:00], 900, 3)
      ]

      assert [300, 360, nil] =
               events |> BasalDelivery.with_durations() |> Enum.map(& &1.duration_s)

      until = ~U[2026-12-14 12:20:00Z]

      assert [300, 360, 540] =
               events |> BasalDelivery.with_durations(until) |> Enum.map(& &1.duration_s)
    end

    test "it sorts first, so the input order does not matter" do
      a = basal!(~N[2026-12-14 07:00:00], 1_000, 1)
      b = basal!(~N[2026-12-14 07:05:00], 1_100, 2)

      assert BasalDelivery.with_durations([b, a]) == BasalDelivery.with_durations([a, b])
    end

    test "an end before the last event gives a zero, never a negative" do
      a = basal!(~N[2026-12-14 07:00:00], 1_000, 1)
      assert [%{duration_s: 0}] = BasalDelivery.with_durations([a], ~U[2026-12-14 11:00:00Z])
    end

    test "none is none" do
      assert BasalDelivery.with_durations([]) == []
    end
  end

  property "durations are non-negative, sum to the span, and no rate is changed" do
    check all(
            offsets <-
              StreamData.uniq_list_of(StreamData.integer(0..86_000),
                min_length: 1,
                max_length: 30
              ),
            rates <- StreamData.list_of(StreamData.integer(0..5_000), length: 30)
          ) do
      base = ~N[2026-12-14 00:00:00]

      events =
        offsets
        |> Enum.zip(rates)
        |> Enum.with_index()
        |> Enum.map(fn {{offset, rate}, index} ->
          base |> NaiveDateTime.add(offset, :second) |> basal!(rate, index)
        end)

      timed = BasalDelivery.with_durations(events)
      known = Enum.reject(timed, &is_nil(&1.duration_s))

      assert Enum.all?(known, &(&1.duration_s >= 0))

      assert Enum.sort(Enum.map(timed, & &1.rate_u_per_h), Decimal) ==
               Enum.sort(Enum.map(events, & &1.rate_u_per_h), Decimal)

      if length(timed) > 1 do
        span = DateTime.diff(List.last(timed).started_at, hd(timed).started_at)
        assert Enum.sum(Enum.map(known, & &1.duration_s)) == span
      end
    end
  end
end
