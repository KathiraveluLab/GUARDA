defmodule Guarda.Provider.HttpTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Guarda.Provider.Http

  setup do
    previous_level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: previous_level) end)
    :ok
  end

  describe "init_provider/1" do
    test "logs only non-sensitive fields" do
      config = %{
        base_url: "http://localhost:8080",
        headers: [{"Authorization", "Bearer secret-token"}]
      }

      log =
        capture_log(fn ->
          assert {:ok, ^config} = Http.init_provider(config)
        end)

      assert log =~ "http://localhost:8080"
      refute log =~ "secret-token"
    end

    test "returns an error when a base url is missing" do
      assert {:error, :missing_base_url} = Http.init_provider(%{})
      assert {:error, :missing_base_url} = Http.init_provider(%{base_url: ""})
    end

    test "the provider does not start without base url" do
      assert {:error, :missing_base_url} = Guarda.ProviderSupervisor.start_provider(Http, %{})
    end
  end
end
