defmodule TandemSource do
  @moduledoc """
  A client and a decoder for Tandem Source, the cloud that holds a Tandem t:slim X2
  insulin pump's data.

  There are two halves, and either works without the other:

    * **The client.** `TandemSource.Session` signs in and holds the token.
      `TandemSource.Api` reads the pump list and the pump's event log.
    * **The decoder.** `TandemSource.Events.CgmReading` and
      `TandemSource.Events.BasalDelivery` turn the log's JSON events into typed
      structs with real UTC instants. `decode_events/3` runs them over a whole
      response.

  The decoder is pure. It takes a map and a zone name and returns a struct or
  a typed reason, so it can run on a saved response with no network and no
  account.

  Tandem publishes no API. This is built from what its web app does, and can
  stop working without notice. Read the README's "What this is, and is not" before
  you point it at an account you care about.
  """

  alias TandemSource.Events.{BasalDelivery, CgmReading}

  @decoders %{CgmReading.code() => CgmReading, BasalDelivery.code() => BasalDelivery}

  @type decoded :: CgmReading.t() | BasalDelivery.t()
  @type report :: %{
          decoded: [decoded()],
          errors: [{{integer(), integer()} | nil, term()}],
          skipped: %{optional(integer()) => non_neg_integer()}
        }

  @doc "The event codes this package decodes."
  @spec decodable_codes() :: [integer()]
  def decodable_codes, do: @decoders |> Map.keys() |> Enum.sort()

  @doc """
  Decodes every event in a `pump_logs` response that this package knows.

  Returns a report of three parts, so nothing disappears silently:

    * `:decoded`: the typed events, in the order they were given
    * `:errors`: `{sequence, reason}` for each event of a known code that could not
      be decoded. A bad event never hides the good ones around it
    * `:skipped`: a count per event code this package does not decode

  `zone` is the IANA zone name of the pump owner's wall clock. See
  `TandemSource.Time`.
  """
  @spec decode_events(map(), String.t()) :: report()
  def decode_events(%{"events" => events}, zone) when is_list(events) and is_binary(zone) do
    initial = %{decoded: [], errors: [], skipped: %{}}

    report =
      Enum.reduce(events, initial, fn event, acc ->
        code = event["eventCode"]

        case Map.fetch(@decoders, code) do
          {:ok, module} ->
            case module.decode(event, zone) do
              {:ok, decoded} -> %{acc | decoded: [decoded | acc.decoded]}
              {:error, reason} -> %{acc | errors: [{sequence(event), reason} | acc.errors]}
            end

          :error ->
            %{acc | skipped: Map.update(acc.skipped, code, 1, &(&1 + 1))}
        end
      end)

    %{report | decoded: Enum.reverse(report.decoded), errors: Enum.reverse(report.errors)}
  end

  defp sequence(%{"sequenceGroup" => group, "sequenceNumber" => number}), do: {group, number}
  defp sequence(_event), do: nil
end
