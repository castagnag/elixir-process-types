defmodule ProcessTypes.Web.WorkerTest do
  # Not async: the worker is registered, and the atom count of the VM is measured.
  use ExUnit.Case, async: false

  alias ProcessTypes.Web
  alias ProcessTypes.Web.Worker

  @accepted "$self_interface :a\nsend(self(), :a)\n"

  # A program with 2000 variables and 2000 atoms that no other check has used.
  defp fresh do
    tag = "w#{System.unique_integer([:positive])}"
    Enum.map_join(1..2000, "\n", &"x#{tag}_#{&1} = :#{tag}_#{&1}") <> "\n" <> @accepted
  end

  defp peer, do: :sys.get_state(Worker).peer

  defp atoms(peer), do: :peer.call(peer, :erlang, :system_info, [:atom_count])

  defp new_peer(old, tries \\ 100) do
    case peer() do
      ^old when tries > 0 ->
        Process.sleep(20)
        new_peer(old, tries - 1)

      new ->
        new
    end
  end

  test "the worker answers as the checker of this node, with consolidated protocols" do
    start_supervised!(Worker)
    source = File.read!("examples/server_decorated.exs")
    assert JSON.decode!(Worker.check(source)) == JSON.decode!(JSON.encode!(Web.check(source)))

    assert :peer.call(peer(), Protocol, :consolidated?, [Enumerable]) ==
             Protocol.consolidated?(Enumerable)
  end

  test "the plug sends the checks to the worker when it runs" do
    start_supervised!(Worker)
    before = atoms(peer())
    conn = Plug.Test.conn(:post, "/check", JSON.encode!(%{source: fresh()}))

    conn =
      Web.call(Plug.Conn.put_req_header(conn, "content-type", "application/json"), Web.init([]))

    assert %{"ok" => true} = JSON.decode!(conn.resp_body)
    assert atoms(peer()) >= before + 4000
  end

  test "the atoms of the programs stay in the worker" do
    start_supervised!(Worker)
    assert JSON.decode!(Worker.check(@accepted))["ok"]
    before = :erlang.system_info(:atom_count)
    assert JSON.decode!(Worker.check(fresh()))["ok"]
    assert :erlang.system_info(:atom_count) == before
  end

  test "a worker with too many atoms is replaced, and the old one serves its checks" do
    start_supervised!({Worker, max_atoms: 0})
    old = peer()
    assert JSON.decode!(Worker.check(@accepted))["ok"]
    new = peer()
    assert new != old
    assert Process.alive?(old)
    assert JSON.decode!(Worker.check(@accepted))["ok"]
  end

  test "a worker that stops is replaced, and its checks say so" do
    start_supervised!(Worker)
    old = peer()
    slow = Task.async(fn -> Worker.check(File.read!("examples/server.exs")) end)
    Process.sleep(100)
    :peer.cast(old, :erlang, :halt, [])
    assert %{"error" => "the checker failed: its node stopped"} = JSON.decode!(Task.await(slow))
    assert new_peer(old) != old
    assert JSON.decode!(Worker.check(@accepted))["ok"]
  end

  test "the worker stops its node when it stops" do
    pid = start_supervised!(Worker)
    node = peer()
    ref = Process.monitor(node)
    stop_supervised!(Worker)
    refute Process.alive?(pid)
    assert_receive {:DOWN, ^ref, :process, ^node, _}, 5000
  end
end
