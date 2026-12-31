defmodule Guarda.Provider.Http do
  use GenServer
  @behaviour Guarda.Provider

  require Logger

  # Client API

  def start_link(config) do
    logical_name =
      cond do
        is_map(config) -> Map.get(config, :logical_name)
        is_list(config) -> Keyword.get(config, :logical_name)
        true -> nil
      end

    case logical_name do
      nil ->
        GenServer.start_link(__MODULE__, config)

      name ->
        meta = %{module: __MODULE__, started_at: DateTime.utc_now()}

        GenServer.start_link(__MODULE__, config,
          name: {:via, Registry, {Guarda.ProviderRegistry, name, meta}}
        )
    end
  end

  def execute(pid, endpoint_path) do
    GenServer.call(pid, {:execute_query, endpoint_path})
  end

  # Server Callbacks

  @impl true
  def init(config) do
    case init_provider(config) do
      {:ok, state} -> {:ok, state}
      {:error, reason} -> {:stop, reason}
    end
  end

  @impl true
  def handle_call({:execute_query, endpoint_path}, _from, state) do
    case execute_query(endpoint_path, state) do
      {:ok, result} -> {:reply, {:ok, result}, state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def terminate(_reason, state) do
    terminate_provider(state)
  end

  # Provider Behaviour Implementation

  @impl Guarda.Provider
  def init_provider(config) do
    # For HTTP, the config contains base_url, authentication headers, etc.
    # Log only non-sensitive fields so credentials never end up in the logs.
    Logger.info("Initializing HTTP Provider actor for base_url: #{inspect(config[:base_url])}")

    case config[:base_url] do
      url when is_binary(url) and url != "" -> {:ok, config}
      _ -> {:error, :missing_base_url}
    end
  end

  @impl Guarda.Provider
  def execute_query(endpoint_path, state) do
    base_url = Map.get(state, :base_url, "http://localhost")
    target_url = "#{base_url}#{endpoint_path}"
    Logger.info("Executing federated HTTP GET on: #{target_url}")

    headers = Map.get(state, :headers, [])

    case Req.get(target_url, headers: headers) do
      {:ok, %{status: status} = response} when status in 200..299 ->
        {:ok, %{status: response.status, source: "http", data: response.body}}

      {:ok, %{status: status}} ->
        {:error, {:http_status, status}}

      {:error, exception} ->
        Logger.error("HTTP request failed: #{inspect(exception)}")
        {:error, exception}
    end
  end

  @impl Guarda.Provider
  def terminate_provider(_state) do
    Logger.info("Terminating HTTP Provider actor")
    :ok
  end
end
