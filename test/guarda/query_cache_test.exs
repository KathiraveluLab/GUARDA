defmodule Guarda.QueryCacheTest do
  # The cache is a single named GenServer with a global ETS table,
  # so these tests cannot run concurrently with each other.
  use ExUnit.Case, async: false

  alias Guarda.QueryCache

  @table :guarda_query_cache
  @config %{hostname: "db-a.example", username: "reader", password: "secret-a"}

  setup do
    QueryCache.clear()
    sync()
    :ok
  end

  # Writes go through GenServer.cast/2, which returns before the cache
  # process has handled the message. A synchronous call to the same
  # process is only answered after every earlier message, so it acts as
  # a barrier that makes the casts visible.
  defp sync, do: :sys.get_state(QueryCache)

  defp result(n), do: %{status: 200, source: "test", data: %{rows: [[n]]}}

  describe "get/4 and put/6" do
    test "returns :miss for a query that was never cached" do
      assert QueryCache.get("postgres", @config, "SELECT 1", []) == :miss
    end

    test "returns the stored result for the same provider, query and params" do
      QueryCache.put("postgres", @config, "SELECT 1", [], result(1))
      sync()

      assert QueryCache.get("postgres", @config, "SELECT 1", []) == {:ok, result(1)}
    end

    test "treats a different provider, query or params as a different entry" do
      QueryCache.put("postgres", @config, "SELECT $1", [1], result(1))
      sync()

      assert QueryCache.get("mysql", @config, "SELECT $1", [1]) == :miss
      assert QueryCache.get("postgres", @config, "SELECT $2", [1]) == :miss
      assert QueryCache.get("postgres", @config, "SELECT $1", [2]) == :miss
    end

    test "a later put for the same key replaces the earlier result" do
      QueryCache.put("postgres", @config, "SELECT 1", [], result(1))
      QueryCache.put("postgres", @config, "SELECT 1", [], result(2))
      sync()

      assert QueryCache.get("postgres", @config, "SELECT 1", []) == {:ok, result(2)}
    end
  end

  describe "config is part of the key" do
    test "the same query against another host is a miss" do
      QueryCache.put("postgres", @config, "SELECT * FROM patients", [], result(1))
      sync()

      other_host = %{@config | hostname: "db-b.example"}
      assert QueryCache.get("postgres", other_host, "SELECT * FROM patients", []) == :miss
    end

    test "the same query with other credentials is a miss" do
      QueryCache.put("postgres", @config, "SELECT * FROM patients", [], result(1))
      sync()

      wrong_password = %{@config | password: "guess"}
      assert QueryCache.get("postgres", wrong_password, "SELECT * FROM patients", []) == :miss
    end

    test "credentials do not appear in the ETS table" do
      QueryCache.put("postgres", @config, "SELECT 1", [], result(1))
      sync()

      [{key, _entry}] = :ets.tab2list(@table)
      refute :erlang.term_to_binary(key) =~ "secret-a"
    end
  end

  describe "expiry" do
    test "an entry past its TTL is a miss and is removed from the table" do
      QueryCache.put("postgres", @config, "SELECT 1", [], result(1), ttl_ms: 1)
      sync()
      Process.sleep(5)

      assert QueryCache.get("postgres", @config, "SELECT 1", []) == :miss
      sync()
      assert :ets.info(@table, :size) == 0
    end

    test "the periodic cleanup removes expired entries but keeps live ones" do
      QueryCache.put("postgres", @config, "expired", [], result(1), ttl_ms: 1)
      QueryCache.put("postgres", @config, "live", [], result(2))
      sync()
      Process.sleep(5)

      send(QueryCache, :cleanup)
      sync()

      assert :ets.info(@table, :size) == 1
      assert QueryCache.get("postgres", @config, "live", []) == {:ok, result(2)}
    end
  end

  describe "invalidate/1 and clear/0" do
    test "invalidate/1 removes only the given provider's entries" do
      QueryCache.put("postgres", @config, "SELECT 1", [], result(1))
      QueryCache.put("mysql", @config, "SELECT 1", [], result(2))
      sync()

      QueryCache.invalidate("postgres")
      sync()

      assert QueryCache.get("postgres", @config, "SELECT 1", []) == :miss
      assert QueryCache.get("mysql", @config, "SELECT 1", []) == {:ok, result(2)}
    end

    test "clear/0 removes every entry" do
      QueryCache.put("postgres", @config, "SELECT 1", [], result(1))
      QueryCache.put("mysql", @config, "SELECT 1", [], result(2))
      sync()

      QueryCache.clear()
      sync()

      assert :ets.info(@table, :size) == 0
    end
  end

  describe "stats/0" do
    test "reports the number of entries and the configured limits" do
      QueryCache.put("postgres", @config, "SELECT 1", [], result(1))
      QueryCache.put("postgres", @config, "SELECT 2", [], result(2))
      sync()

      assert QueryCache.stats() == %{entries: 2, max_size: 1_000, ttl_ms: 60_000}
    end
  end

  describe "eviction" do
    test "going over 1000 entries evicts the 100 least recently used" do
      for n <- 1..1_000, do: QueryCache.put("postgres", @config, "SELECT #{n}", [], result(n))
      sync()

      # last_accessed has millisecond resolution: wait so that reading
      # entry 1 makes it strictly newer than the other 999.
      Process.sleep(2)
      assert {:ok, _} = QueryCache.get("postgres", @config, "SELECT 1", [])
      sync()

      QueryCache.put("postgres", @config, "SELECT 1001", [], result(1001))
      sync()

      assert :ets.info(@table, :size) == 901
      assert QueryCache.get("postgres", @config, "SELECT 1", []) == {:ok, result(1)}
      assert QueryCache.get("postgres", @config, "SELECT 1001", []) == {:ok, result(1001)}
    end
  end
end
