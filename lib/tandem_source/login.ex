defmodule TandemSource.Login do
  @moduledoc """
  The Tandem Source sign-in, as one run with no state.

  Tandem publishes no API for this. The flow below is what its own web app does,
  as the open-source `tconnectsync` project reproduces it, so it can change
  without notice. If it does, `run/1` returns a typed error naming the step that
  broke, and nothing else.

    1. `GET` the sign-in page (cookies).
    2. `POST` the credentials to the login API (cookies).
    3. `GET` the authorize endpoint with a PKCE challenge. It answers with a
       redirect whose `Location` carries the authorization `code`. The redirect
       is read, never followed: nothing is fetched from the callback.
    4. `POST` the code and the PKCE verifier to the token endpoint.
    5. Verify the `id_token` against the issuer's published key (signature,
       issuer, expiry) and read `pumperId` from it. The audience is not checked,
       because Tandem has issued tokens with a different one before, and the
       signature and issuer already bind the token to Tandem.

  The login is never retried here. Tandem's account service can lock an account
  that fails repeatedly, so a failure is returned once, typed. `TandemSource.Session`
  is the layer that refuses to try again for a cool-down.

  An error is `{:login_failed, step}` or `{:login_failed, step, status}`: the step
  and the HTTP status only. A body, a header, a cookie, the credentials and the
  token are never copied into one.

  Only the US region is implemented. Tandem serves Canada from the US backend.
  """

  alias TandemSource.CookieJar

  @login_page "https://sso.tandemdiabetes.com/"
  @login_api "https://tdcservices.tandemdiabetes.com/accounts/api/login"
  @authorize "https://tdcservices.tandemdiabetes.com/accounts/api/connect/authorize"
  @token "https://tdcservices.tandemdiabetes.com/accounts/api/connect/token"
  @jwks "https://tdcservices.tandemdiabetes.com/accounts/api/.well-known/openid-configuration/jwks"
  @issuer "https://tdcservices.tandemdiabetes.com/accounts/api"
  @client_id "0oa4wnbvtladeyVZX4h7"
  @redirect_uri "https://sso.tandemdiabetes.com/auth/callback"
  @scope "openid profile email"
  @max_redirects 5

  # Tandem's WAF rejects clients that do not look like a browser.
  @user_agent "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36"

  @type credentials :: %{
          required(:email) => String.t(),
          required(:password) => String.t(),
          optional(:req_options) => keyword()
        }
  @type session :: %{
          access_token: String.t(),
          expires_at: DateTime.t(),
          pumper_id: String.t()
        }
  @type error :: {:login_failed, atom()} | {:login_failed, atom(), pos_integer()}

  @spec run(credentials()) :: {:ok, session()} | {:error, error()}
  def run(%{email: email, password: password} = credentials) do
    opts = Map.get(credentials, :req_options, [])
    verifier = 64 |> :crypto.strong_rand_bytes() |> Base.url_encode64(padding: false)
    challenge = :sha256 |> :crypto.hash(verifier) |> Base.url_encode64(padding: false)

    with {:ok, _body, jar} <- send_request(:landing, :get, @login_page, CookieJar.new(), opts),
         {:ok, jar} <- post_credentials(email, password, jar, opts),
         {:ok, code, jar} <- authorize(challenge, jar, opts),
         {:ok, tokens} <- exchange(code, verifier, jar, opts),
         {:ok, claims} <- verify(tokens["id_token"], opts),
         {:ok, access_token} <- fetch_string(tokens, "access_token"),
         {:ok, pumper_id} <- fetch_string(claims, "pumperId") do
      {:ok,
       %{
         access_token: access_token,
         expires_at: DateTime.add(DateTime.utc_now(), expires_in(tokens), :second),
         pumper_id: pumper_id
       }}
    end
  end

  # --- steps -----------------------------------------------------------------

  defp post_credentials(email, password, jar, opts) do
    body = {:json, %{"username" => email, "password" => password}}

    case send_request(:login_post, :post, @login_api, jar, opts,
           body: body,
           referer: @login_page
         ) do
      {:ok, %{"status" => "SUCCESS"}, jar} -> {:ok, jar}
      {:ok, _other, _jar} -> {:error, {:login_failed, :login_post}}
      {:error, _} = error -> error
    end
  end

  defp authorize(challenge, jar, opts) do
    query =
      URI.encode_query(%{
        "client_id" => @client_id,
        "response_type" => "code",
        "scope" => @scope,
        "redirect_uri" => @redirect_uri,
        "code_challenge" => challenge,
        "code_challenge_method" => "S256"
      })

    follow(@authorize <> "?" <> query, jar, opts, @max_redirects)
  end

  # Reads redirects until a Location carries the code. The callback is never fetched.
  defp follow(_url, _jar, _opts, 0), do: {:error, {:login_failed, :authorize}}

  defp follow(url, jar, opts, remaining) do
    case request(:get, url, jar, opts, referer: @login_page) do
      {:ok, %{status: status} = response, jar} when status in 300..399 ->
        with [location | _] <- Req.Response.get_header(response, "location"),
             location = url |> URI.merge(location) |> to_string(),
             {:ok, code} <- code_in(location) do
          {:ok, code, jar}
        else
          :no_code -> follow(next_location(response, url), jar, opts, remaining - 1)
          _ -> {:error, {:login_failed, :authorize}}
        end

      {:ok, %{status: status}, _jar} ->
        {:error, {:login_failed, :authorize, status}}

      {:error, _} ->
        {:error, {:login_failed, :authorize}}
    end
  end

  defp next_location(response, url) do
    [location | _] = Req.Response.get_header(response, "location")
    url |> URI.merge(location) |> to_string()
  end

  defp code_in(location) do
    case location |> URI.parse() |> Map.get(:query) |> decode_query() do
      %{"code" => code} when code != "" -> {:ok, code}
      _ -> :no_code
    end
  end

  defp decode_query(nil), do: %{}
  defp decode_query(query), do: URI.decode_query(query)

  defp exchange(code, verifier, jar, opts) do
    form = %{
      "grant_type" => "authorization_code",
      "client_id" => @client_id,
      "code" => code,
      "redirect_uri" => @redirect_uri,
      "code_verifier" => verifier
    }

    case send_request(:token, :post, @token, jar, opts, body: {:form, form}) do
      {:ok, %{"access_token" => _, "id_token" => _} = tokens, _jar} -> {:ok, tokens}
      {:ok, _other, _jar} -> {:error, {:login_failed, :token}}
      {:error, _} = error -> error
    end
  end

  defp verify(id_token, opts) when is_binary(id_token) do
    with {:ok, %{"keys" => keys}, _jar} <-
           send_request(:jwks, :get, @jwks, CookieJar.new(), opts),
         {:ok, key} <- key_for(id_token, keys),
         {true, %JOSE.JWT{fields: claims}, _jws} <-
           JOSE.JWT.verify_strict(JOSE.JWK.from_map(key), ["RS256"], id_token),
         :ok <- check_claims(claims) do
      {:ok, claims}
    else
      {:error, _} = error -> error
      _ -> {:error, {:login_failed, :id_token}}
    end
  rescue
    _ -> {:error, {:login_failed, :id_token}}
  end

  defp verify(_missing, _opts), do: {:error, {:login_failed, :id_token}}

  defp key_for(id_token, keys) do
    %{"kid" => kid} = id_token |> JOSE.JWS.peek_protected() |> JOSE.decode()

    case Enum.find(keys, &(&1["kid"] == kid)) do
      nil -> {:error, {:login_failed, :id_token}}
      key -> {:ok, key}
    end
  end

  defp check_claims(%{"iss" => @issuer, "exp" => exp}) when is_integer(exp) do
    if exp > System.os_time(:second), do: :ok, else: {:error, {:login_failed, :id_token}}
  end

  defp check_claims(_claims), do: {:error, {:login_failed, :id_token}}

  defp fetch_string(map, key) do
    case Map.get(map, key) do
      value when is_binary(value) and value != "" -> {:ok, value}
      _ -> {:error, {:login_failed, :token}}
    end
  end

  defp expires_in(%{"expires_in" => seconds}) when is_integer(seconds) and seconds > 0,
    do: seconds

  defp expires_in(_tokens), do: 300

  # --- HTTP ------------------------------------------------------------------

  # One request, the body decoded, the jar updated. A non-2xx is the step's typed error.
  defp send_request(step, method, url, jar, opts, extra \\ []) do
    case request(method, url, jar, opts, extra) do
      {:ok, %{status: status, body: body}, jar} when status in 200..299 -> {:ok, body, jar}
      {:ok, %{status: status}, _jar} -> {:error, {:login_failed, step, status}}
      {:error, _reason} -> {:error, {:login_failed, step}}
    end
  end

  defp request(method, url, jar, opts, extra) do
    host = URI.parse(url).host

    headers =
      [{"user-agent", @user_agent}, {"accept", "application/json, text/html"}] ++
        referer(extra) ++ cookie(jar, host)

    req_opts =
      [method: method, url: url, headers: headers, redirect: false, retry: false] ++
        body(extra) ++ opts

    case Req.request(req_opts) do
      {:ok, response} ->
        cookies = Req.Response.get_header(response, "set-cookie")
        {:ok, response, CookieJar.store(jar, host, cookies)}

      {:error, _exception} ->
        # An exception can carry the request, so it is dropped, not returned.
        {:error, :transport}
    end
  end

  defp referer(extra) do
    case Keyword.get(extra, :referer) do
      nil -> []
      url -> [{"referer", url}]
    end
  end

  defp cookie(jar, host) do
    case CookieJar.header(jar, host) do
      nil -> []
      value -> [{"cookie", value}]
    end
  end

  defp body(extra) do
    case Keyword.get(extra, :body) do
      {:json, map} -> [json: map]
      {:form, map} -> [form: map]
      nil -> []
    end
  end
end
