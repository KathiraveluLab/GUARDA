defmodule Guarda.Provider.MongoTest do
  use ExUnit.Case, async: true

  import Guarda.Provider.Mongo, only: [find_args: 2]
  import ExUnit.CaptureLog

  @filter %{"species" => "cow"}

  test "reads string keys, as in a JSON body, like atom keys" do
    json = %{"collection" => "animals", "filter" => @filter, "limit" => 5}
    assert find_args(json, %{}) == {"animals", @filter, 5}

    atoms = %{collection: "animals", filter: @filter, limit: 5}
    assert find_args(atoms, %{}) == {"animals", @filter, 5}
  end

  test "each key is optional" do
    assert find_args(%{}, %{}) == {"records", %{}, 1000}
    assert find_args(%{"collection" => "animals"}, %{}) == {"animals", %{}, 1000}
    assert find_args(%{"filter" => @filter}, %{}) == {"records", @filter, 1000}
  end

  test "the limit of the query wins over the limit of the provider" do
    assert {_, _, 5} = find_args(%{"limit" => 5}, %{query_limit: 20})
    assert {_, _, 20} = find_args(%{"limit" => nil}, %{query_limit: 20})
    assert {_, _, 20} = find_args(%{}, %{query_limit: 20})
  end

  test "keys are case-sensitive and unknown keys are ignored" do
    assert find_args(%{"Collection" => "animals", "skip" => 1}, %{}) == {"records", %{}, 1000}
  end

  setup do
    previous_level = Logger.level()
    Logger.configure(level: :info)
    on_exit(fn -> Logger.configure(level: previous_level) end)
    :ok
  end

  test "does not log the password in the url" do
    log =
      capture_log(fn ->
        {:ok, pid} =
          Guarda.ProviderSupervisor.start_provider(Guarda.Provider.Mongo, %{
            url: "mongodb://myuser:SECRET123@localhost:27999/testdb"
          })

        Guarda.ProviderSupervisor.stop_provider(pid)
      end)

    assert log =~ "Initializing MongoDB Provider actor for: localhost:27999"
    refute log =~ "SECRET123"

    log =
      capture_log(fn ->
        {:ok, pid} =
          Guarda.ProviderSupervisor.start_provider(Guarda.Provider.Mongo, %{
            url: "mongodb://localhost:27999/testdb"
          })

        Guarda.ProviderSupervisor.stop_provider(pid)
      end)

    assert log =~ "Initializing MongoDB Provider actor for: localhost:27999"

    log =
      capture_log(fn ->
        {:ok, pid} = Guarda.ProviderSupervisor.start_provider(Guarda.Provider.Mongo, %{})
        Guarda.ProviderSupervisor.stop_provider(pid)
      end)

    assert log =~ "Initializing MongoDB Provider actor for: localhost:27017"

    log =
      capture_log(fn ->
        {:ok, pid} =
          Guarda.ProviderSupervisor.start_provider(Guarda.Provider.Mongo, %{
            url: "mongodb://user:SECRET123@localhost:27998,localhost:27999/testdb"
          })

        Guarda.ProviderSupervisor.stop_provider(pid)
      end)

    assert log =~ "Initializing MongoDB Provider actor for: localhost:27998"
    refute log =~ "SECRET123"
  end
end
