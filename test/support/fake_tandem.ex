defmodule TandemSource.Test.FakeTandem do
  @moduledoc false
  # Plays Tandem's sign-in and API for tests. Every payload is synthetic. Requests
  # are recorded so a test can assert on what was sent and in what order.

  @issuer "https://tdcservices.tandemdiabetes.com/accounts/api"
  @client_id "0oa4wnbvtladeyVZX4h7"

  def pumper_id, do: "0b4a7fd2-1111-4222-8333-444455556666"
  def assignment_id, do: "9a8b7c6d-1111-4222-8333-444455556666"
  def stub_name, do: __MODULE__

  @doc "Starts a recorder and a signing key. Call from `setup`."
  def start do
    {:ok, calls} = Agent.start_link(fn -> [] end)
    {jwk, jwks} = signing_key()
    :persistent_term.put({__MODULE__, :calls}, calls)
    :persistent_term.put({__MODULE__, :jwk}, jwk)
    :persistent_term.put({__MODULE__, :jwks}, jwks)
    calls
  end

  def calls(agent), do: agent |> Agent.get(& &1) |> Enum.reverse()

  @doc """
  Installs the stub. Options:

    * `:login`: `{:status, n, body}` | `{:ok_body, map}`
    * `:id_token`: `:bad_signature | :expired | :wrong_issuer`
    * `:expires_in`: seconds (default 3600)
    * `:delay`: ms, on the login POST
    * `:api`: `fn conn -> conn end` overriding the API answer (after recording)
    * `:logs`: the `pump-logs` body (default one CGM event)
  """
  def stub(opts \\ []) do
    counter = :counters.new(1, [])

    Req.Test.stub(__MODULE__, fn conn ->
      conn = Plug.Conn.fetch_query_params(conn)
      {:ok, raw, conn} = Plug.Conn.read_body(conn)
      record(conn, raw)
      route(conn, opts, counter)
    end)
  end

  defp route(conn, opts, counter) do
    case {conn.method, conn.host, conn.request_path} do
      {"GET", "sso.tandemdiabetes.com", "/"} ->
        conn
        |> Plug.Conn.prepend_resp_headers([
          {"set-cookie", "shared=s1; Domain=.tandemdiabetes.com; Path=/"},
          {"set-cookie", "sso_only=x; Path=/"}
        ])
        |> Plug.Conn.put_resp_content_type("text/html")
        |> Plug.Conn.resp(200, "<html></html>")

      {"POST", "tdcservices.tandemdiabetes.com", "/accounts/api/login"} ->
        if delay = opts[:delay], do: Process.sleep(delay)
        login_response(conn, opts)

      {"GET", "tdcservices.tandemdiabetes.com", "/accounts/api/connect/authorize"} ->
        conn
        |> Plug.Conn.put_resp_header(
          "location",
          "https://sso.tandemdiabetes.com/auth/callback?code=auth-code-1&state=x"
        )
        |> Plug.Conn.resp(302, "")

      {"POST", "tdcservices.tandemdiabetes.com", "/accounts/api/connect/token"} ->
        n = :counters.get(counter, 1) + 1
        :counters.put(counter, 1, n)

        Req.Test.json(conn, %{
          "access_token" => "access-#{n}",
          "id_token" => id_token(opts[:id_token]),
          "expires_in" => opts[:expires_in] || 3_600
        })

      {"GET", "tdcservices.tandemdiabetes.com",
       "/accounts/api/.well-known/openid-configuration/jwks"} ->
        Req.Test.json(conn, :persistent_term.get({__MODULE__, :jwks}))

      {"GET", "source.tandemdiabetes.com", "/api/reports/bff/pumper/" <> _} ->
        api(conn, opts, %{
          "name" => "Test Patient",
          "pumps" => [
            %{"assignmentId" => assignment_id(), "maxDateOfEvents" => "2026-12-13T23:20:07"}
          ]
        })

      {"GET", "source.tandemdiabetes.com", "/api/reports/bff/pump-logs/" <> _} ->
        api(conn, opts, opts[:logs] || %{"events" => [], "clockChanges" => []})

      other ->
        raise "unexpected request: #{inspect(other)}"
    end
  end

  defp api(conn, opts, body) do
    case opts[:api] do
      nil -> Req.Test.json(conn, body)
      fun -> fun.(conn)
    end
  end

  defp login_response(conn, opts) do
    case opts[:login] do
      {:status, status, body} ->
        conn |> Plug.Conn.put_status(status) |> Req.Test.json(body)

      {:ok_body, body} ->
        Req.Test.json(conn, body)

      nil ->
        conn
        |> Plug.Conn.put_resp_header("set-cookie", "login=l1; Path=/")
        |> Req.Test.json(%{"status" => "SUCCESS", "redirectUrl" => "/"})
    end
  end

  defp record(conn, raw) do
    entry = %{
      method: conn.method,
      host: conn.host,
      path: conn.request_path,
      raw_query: conn.query_string,
      query: conn.query_params,
      form: if(conn.method == "POST", do: URI.decode_query(raw), else: %{}),
      cookie: header(conn, "cookie"),
      authorization: header(conn, "authorization"),
      origin: header(conn, "origin"),
      referer: header(conn, "referer")
    }

    Agent.update(:persistent_term.get({__MODULE__, :calls}), &[entry | &1])
  end

  defp header(conn, name) do
    case Plug.Conn.get_req_header(conn, name) do
      [value | _] -> value
      [] -> nil
    end
  end

  defp signing_key do
    jwk = JOSE.JWK.generate_key({:rsa, 2048})
    {_, public} = jwk |> JOSE.JWK.to_public() |> JOSE.JWK.to_map()

    {jwk,
     %{"keys" => [Map.merge(public, %{"kid" => "test-key", "alg" => "RS256", "use" => "sig"})]}}
  end

  defp id_token(mutation) do
    now = System.os_time(:second)

    claims = %{
      "iss" => if(mutation == :wrong_issuer, do: "https://evil.example.test", else: @issuer),
      "exp" => if(mutation == :expired, do: now - 60, else: now + 3_600),
      "iat" => now,
      "aud" => @client_id,
      "pumperId" => pumper_id(),
      "accountId" => "acct-1"
    }

    jwk =
      if mutation == :bad_signature,
        do: JOSE.JWK.generate_key({:rsa, 2048}),
        else: :persistent_term.get({__MODULE__, :jwk})

    {_, token} =
      jwk |> JOSE.JWT.sign(%{"alg" => "RS256", "kid" => "test-key"}, claims) |> JOSE.JWS.compact()

    token
  end
end
