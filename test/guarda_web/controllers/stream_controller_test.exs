defmodule GuardaWeb.StreamControllerTest do
  use GuardaWeb.ConnCase, async: false

  test "reject a batch size that is not a positive number" do
    key = Guarda.APIKeys.generate_key()
    :ok = Guarda.APIKeys.register_key(key, %{"user_id" => "stream_test"})
    on_exit(fn -> Guarda.APIKeys.revoke_key(key) end)

    for bad <- ["abc", "10abc", 0, -5, nil] do
      body = %{
        "provider" => "postgres",
        "config" => %{},
        "query" => "SELECT 1",
        "batch_size" => bad
      }

      conn =
        build_conn()
        |> put_req_header("x-api-key", key)
        |> put_req_header("content-type", "application/json")
        |> post("/api/query/stream", Jason.encode!(body))

      assert json_response(conn, 400)["error"] =~ "batch_size"
    end
  end
end
