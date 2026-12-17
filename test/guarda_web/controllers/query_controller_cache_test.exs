defmodule GuardaWeb.QueryControllerCacheTest do
  # Uses the global QueryCache and API key table, so not async.
  use GuardaWeb.ConnCase, async: false

  # A stand-in remote data source for the HTTP provider. It counts every
  # request it receives so tests can tell a cache hit from a real fetch.
  defmodule Source do
    import Plug.Conn

    def init(counter), do: counter

    def call(conn, counter) do
      :counters.add(counter, 1, 1)

      case {conn.request_path, get_req_header(conn, "authorization")} do
        {"/a/patients", _} -> send_resp(conn, 200, "rows from source A")
        {"/b/patients", _} -> send_resp(conn, 200, "rows from source B")
        {"/private/patients", ["Bearer right-token"]} -> send_resp(conn, 200, "private rows")
        {"/private/patients", _} -> send_resp(conn, 401, "unauthorized")
        _ -> send_resp(conn, 404, "not found")
      end
    end
  end

  setup do
    counter = :counters.new(1, [])

    server =
      start_supervised!(
        {Bandit, plug: {Source, counter}, ip: {127, 0, 0, 1}, port: 0, startup_log: false}
      )

    {:ok, {_ip, port}} = ThousandIsland.listener_info(server)

    api_key = "test_cache_#{System.unique_integer([:positive])}"
    :ok = Guarda.APIKeys.register_key(api_key, %{"user_id" => "cache_test"})
    on_exit(fn -> Guarda.APIKeys.revoke_key(api_key) end)

    Guarda.QueryCache.clear()
    sync_cache()

    {:ok, base_url: "http://127.0.0.1:#{port}", api_key: api_key, counter: counter}
  end

  # The controller stores results with GenServer.cast/2. Wait until the
  # cache process has handled it, otherwise the next request could miss
  # only because the write has not landed yet.
  defp sync_cache, do: :sys.get_state(Guarda.QueryCache)

  defp run_query(api_key, body) do
    conn =
      build_conn()
      |> put_req_header("x-api-key", api_key)
      |> put_req_header("content-type", "application/json")
      |> post(~p"/api/query", Jason.encode!(body))

    sync_cache()
    conn
  end

  defp http_query(config, extra \\ %{}) do
    Map.merge(%{"provider" => "http", "config" => config, "query" => "/patients"}, extra)
  end

  defp source_hits(counter), do: :counters.get(counter, 1)

  describe "caching of successful queries" do
    test "a repeated identical query is served from cache without contacting the source",
         ctx do
      body = http_query(%{"base_url" => ctx.base_url <> "/a"})

      first = run_query(ctx.api_key, body)
      assert get_resp_header(first, "x-cache") == ["MISS"]
      assert json_response(first, 200)["cached"] == false

      second = run_query(ctx.api_key, body)
      assert get_resp_header(second, "x-cache") == ["HIT"]
      assert json_response(second, 200)["cached"] == true
      assert json_response(second, 200)["data"] == json_response(first, 200)["data"]

      assert source_hits(ctx.counter) == 1
    end

    test "\"cache\": false always contacts the source and stores nothing", ctx do
      body = http_query(%{"base_url" => ctx.base_url <> "/a"}, %{"cache" => false})

      first = run_query(ctx.api_key, body)
      second = run_query(ctx.api_key, body)

      for conn <- [first, second] do
        assert json_response(conn, 200)["data"]["data"] == "rows from source A"
        assert get_resp_header(conn, "x-cache") == []
      end

      assert source_hits(ctx.counter) == 2
      assert Guarda.QueryCache.stats().entries == 0
    end
  end

  describe "caching of failed queries" do
    test "a query that fails is not cached", ctx do
      # Nothing listens on port 1, so the Postgres provider returns an error.
      # The short queue settings make the pool give up quickly.
      body = %{
        "provider" => "postgres",
        "config" => %{
          "hostname" => "127.0.0.1",
          "port" => 1,
          "database" => "none",
          "queue_target" => 10,
          "queue_interval" => 10
        },
        "query" => "SELECT 1"
      }

      first = run_query(ctx.api_key, body)
      assert json_response(first, 422)["status"] == "error"
      assert Guarda.QueryCache.stats().entries == 0

      second = run_query(ctx.api_key, body)
      assert json_response(second, 422)["status"] == "error"
    end
  end

  describe "cache isolation between sources" do
    test "the same query against a different source is not served from cache", ctx do
      first = run_query(ctx.api_key, http_query(%{"base_url" => ctx.base_url <> "/a"}))
      assert json_response(first, 200)["data"]["data"] == "rows from source A"

      second = run_query(ctx.api_key, http_query(%{"base_url" => ctx.base_url <> "/b"}))

      assert get_resp_header(second, "x-cache") == ["MISS"]
      assert json_response(second, 200)["data"]["data"] == "rows from source B"
      assert source_hits(ctx.counter) == 2
    end

    test "wrong credentials are not served another caller's cached rows", ctx do
      good = %{
        "base_url" => ctx.base_url <> "/private",
        "headers" => %{"authorization" => "Bearer right-token"}
      }

      bad = %{
        "base_url" => ctx.base_url <> "/private",
        "headers" => %{"authorization" => "Bearer wrong"}
      }

      first = run_query(ctx.api_key, http_query(good))
      assert json_response(first, 200)["data"]["data"] == "private rows"

      second = run_query(ctx.api_key, http_query(bad))

      assert get_resp_header(second, "x-cache") == ["MISS"]
      refute second.resp_body =~ "private rows"
      assert source_hits(ctx.counter) == 2
    end
  end
end
