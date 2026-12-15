defmodule TandemSource.CookieJar do
  @moduledoc """
  The cookies the Tandem login carries from one request to the next.

  `Req` keeps no cookies, and the login is a chain of redirects that depends on
  them: the landing page and the login POST set cookies, and the authorize step
  needs them. This is the smallest jar that does that correctly. A cookie with a
  `Domain` goes to that domain and its subdomains. A cookie without one goes only
  to the host that set it, so a cookie from the sign-in page never reaches the
  token service.

  Nothing here is stored beyond the login's own run: the jar is a value, and it
  is dropped when the login ends. Names and values are never logged or returned
  in an error.
  """

  defstruct cookies: %{}

  @type t :: %__MODULE__{cookies: %{{String.t(), boolean(), String.t()} => String.t()}}

  @spec new() :: t()
  def new, do: %__MODULE__{}

  @doc "Stores every `Set-Cookie` header a response from `host` carried."
  @spec store(t(), String.t(), [String.t()]) :: t()
  def store(%__MODULE__{} = jar, host, set_cookie_headers) when is_list(set_cookie_headers) do
    Enum.reduce(set_cookie_headers, jar, &store_one(&2, host, &1))
  end

  @doc "The `Cookie` header value for a request to `host`, or `nil` when no cookie applies."
  @spec header(t(), String.t()) :: String.t() | nil
  def header(%__MODULE__{cookies: cookies}, host) do
    pairs =
      for {{domain, host_only?, name}, value} <- cookies, matches?(host, domain, host_only?) do
        name <> "=" <> value
      end

    case Enum.sort(pairs) do
      [] -> nil
      sorted -> Enum.join(sorted, "; ")
    end
  end

  defp store_one(jar, host, header) do
    [pair | attributes] = String.split(header, ";")

    case String.split(pair, "=", parts: 2) do
      [name, value] ->
        attrs = parse_attributes(attributes)
        {domain, host_only?} = domain(attrs, host)
        key = {domain, host_only?, String.trim(name)}

        if expired?(attrs) or value == "" do
          %{jar | cookies: Map.delete(jar.cookies, key)}
        else
          %{jar | cookies: Map.put(jar.cookies, key, String.trim(value))}
        end

      _ ->
        jar
    end
  end

  defp parse_attributes(attributes) do
    Map.new(attributes, fn attribute ->
      case String.split(attribute, "=", parts: 2) do
        [key, value] -> {key |> String.trim() |> String.downcase(), String.trim(value)}
        [key] -> {key |> String.trim() |> String.downcase(), ""}
      end
    end)
  end

  defp domain(%{"domain" => domain}, _host) when domain != "",
    do: {domain |> String.trim_leading(".") |> String.downcase(), false}

  defp domain(_attrs, host), do: {String.downcase(host), true}

  defp expired?(%{"max-age" => value}) do
    case Integer.parse(value) do
      {seconds, ""} -> seconds <= 0
      _ -> false
    end
  end

  defp expired?(_attrs), do: false

  defp matches?(host, domain, true), do: String.downcase(host) == domain

  defp matches?(host, domain, false) do
    host = String.downcase(host)
    host == domain or String.ends_with?(host, "." <> domain)
  end
end
