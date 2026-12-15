defmodule TandemSource.Api do
  @moduledoc """
  Tandem Source's read endpoints, over a `TandemSource.Session`.

  Two reads, both `GET`:

    * `pumper/2` returns the account and the pumps on it. A pump carries
      `assignmentId` (the id the log endpoint takes), `maxDateOfEvents` (its newest
      upload, in the pump's wall clock) and `lastUploadDate`.
    * `pump_logs/4` returns decoded pump events for one assignment and one date
      window: `%{"events" => [...], "clockChanges" => [...]}`. Tandem caps a window
      at about four weeks, so `pump_logs_between/5` pages a longer range.

  Each function takes the session as its first argument and returns
  `{:ok, body}` or `{:error, reason}`:

    * `:not_configured`, `:login_cooling_down`, `{:login_failed, ...}` from the
      session, with nothing sent to the API;
    * `{:http, status}` for a non-2xx answer (a `401` triggers one fresh login and
      one retry, once);
    * `:rate_limited` for a `429`, with the wait in `{:rate_limited, ms}` when
      Tandem sent one;
    * `:transport` when the request itself failed.

  A body, a header or a token is never part of an error.

  The origin and referer headers Tandem's firewall demands are set here. Without
  them it answers `403`.
  """

  alias TandemSource.Session

  @base_url "https://source.tandemdiabetes.com"
  @user_agent "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36"
  @max_window_days 27

  @type result :: {:ok, map()} | {:error, term()}
  @type opts :: [session: GenServer.server(), req_options: keyword()]

  @doc "The pumper's profile and the pumps on the account."
  @spec pumper(String.t(), opts()) :: result()
  def pumper(pumper_id, opts \\ []) when is_binary(pumper_id),
    do: get("/api/reports/bff/pumper/" <> URI.encode(pumper_id), [], opts)

  @doc """
  Decoded events for one assignment and one window.

  `from` and `to` are `Date`s, read as whole days in the pump's wall clock:
  the request covers `from` 00:00:00 to `to` 23:59:59. A window of more than #{@max_window_days}
  days is refused (`{:error, :window_too_long}`); use `pump_logs_between/5`.

  `event_codes` restricts the answer to those codes.
  """
  @spec pump_logs(String.t(), String.t(), Date.t(), Date.t(), [integer()], opts()) :: result()
  def pump_logs(assignment_id, pumper_id, %Date{} = from, %Date{} = to, event_codes, opts \\ [])
      when is_binary(assignment_id) and is_binary(pumper_id) and is_list(event_codes) do
    if Date.diff(to, from) > @max_window_days do
      {:error, :window_too_long}
    else
      query =
        [
          {"pumperId", pumper_id},
          {"startDate", Date.to_iso8601(from) <> "T00:00:00Z"},
          {"endDate", Date.to_iso8601(to) <> "T23:59:59Z"},
          {"eventCodes", Enum.map_join(event_codes, ",", &Integer.to_string/1)}
        ]

      get("/api/reports/bff/pump-logs/" <> URI.encode(assignment_id), query, opts)
    end
  end

  @doc """
  Events for any range, fetched a window at a time and merged.

  Events repeated at a window edge are kept once, by `{sequenceGroup,
  sequenceNumber}`. Stops at the first error and returns it.
  """
  @spec pump_logs_between(String.t(), String.t(), Date.t(), Date.t(), [integer()], opts()) ::
          result()
  def pump_logs_between(assignment_id, pumper_id, from, to, event_codes, opts \\ []) do
    from
    |> windows(to)
    |> Enum.reduce_while({:ok, %{"events" => [], "clockChanges" => []}}, fn {first, last},
                                                                            {:ok, acc} ->
      case pump_logs(assignment_id, pumper_id, first, last, event_codes, opts) do
        {:ok, body} -> {:cont, {:ok, merge(acc, body)}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  @doc false
  @spec windows(Date.t(), Date.t()) :: [{Date.t(), Date.t()}]
  def windows(%Date{} = from, %Date{} = to) do
    if Date.compare(from, to) == :gt do
      []
    else
      Stream.unfold(from, fn
        nil ->
          nil

        first ->
          last = Enum.min([Date.add(first, @max_window_days), to], Date)
          next = if Date.compare(last, to) == :lt, do: Date.add(last, 1)
          {{first, last}, next}
      end)
      |> Enum.to_list()
    end
  end

  defp merge(acc, body) do
    %{
      "events" => dedupe(acc["events"] ++ (body["events"] || [])),
      "clockChanges" => dedupe(acc["clockChanges"] ++ (body["clockChanges"] || []))
    }
  end

  defp dedupe(events),
    do: Enum.uniq_by(events, &{&1["sequenceGroup"], &1["sequenceNumber"], &1["eventCode"]})

  # --- HTTP --------------------------------------------------------------------

  defp get(path, query, opts, attempt \\ 0) do
    session = Keyword.get(opts, :session, Session)

    with {:ok, %{access_token: token}} <- Session.token(session) do
      case request(path, query, token, opts) do
        {:ok, %{status: status, body: body}} when status in 200..299 and is_map(body) ->
          {:ok, body}

        {:ok, %{status: 401}} when attempt == 0 ->
          # An expired or revoked token: forget it, log in once more, try once more.
          Session.reset(session)
          get(path, query, opts, 1)

        {:ok, %{status: 429} = response} ->
          {:error, rate_limited(response)}

        {:ok, %{status: status}} when status in 200..299 ->
          {:error, {:http, :unexpected_body}}

        {:ok, %{status: status}} ->
          {:error, {:http, status}}

        {:error, _exception} ->
          # An exception can carry the request, and so the token: drop it.
          {:error, :transport}
      end
    end
  end

  defp request(path, query, token, opts) do
    url = @base_url <> path <> query_string(query)

    [
      method: :get,
      url: url,
      headers: [
        {"authorization", "Bearer " <> token},
        {"origin", @base_url},
        {"referer", @base_url <> "/"},
        {"user-agent", @user_agent},
        {"accept", "application/json"}
      ],
      redirect: false,
      retry: false
    ]
    |> Keyword.merge(Keyword.get(opts, :req_options, []))
    |> Req.request()
  end

  # `eventCodes` is one value with commas that are not encoded: `eventCodes=399,279`.
  defp query_string([]), do: ""

  defp query_string(query) do
    "?" <>
      Enum.map_join(query, "&", fn
        {"eventCodes" = key, value} -> key <> "=" <> value
        {key, value} -> key <> "=" <> URI.encode_www_form(value)
      end)
  end

  defp rate_limited(response) do
    case Req.Response.get_header(response, "retry-after") do
      [seconds | _] ->
        case Integer.parse(seconds) do
          {n, ""} when n >= 0 -> {:rate_limited, n * 1000}
          _ -> :rate_limited
        end

      _ ->
        :rate_limited
    end
  end
end
