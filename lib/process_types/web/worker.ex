defmodule ProcessTypes.Web.Worker do
  @moduledoc """
  Runs the checks of the playground in another Erlang node, and replaces that node
  before its atom table is full.

  Every program creates atoms (its identifiers and literals), which the BEAM never
  collects. The checks therefore run in a peer node (`:peer`, connected through its
  standard input and output, without distribution), where `ProcessTypes.Web.Runner`
  applies its limits. Only the source and the answer in JSON, two binaries, pass between
  the nodes, so the atom table of the server does not grow.

  When the peer has more than `max_atoms` atoms (option; by default half the limit of the
  VM), new checks go to a fresh peer, and the old one is stopped after `@drain`
  milliseconds, longer than any check (`ProcessTypes.Web.Runner`). A peer that dies (atom
  table full, killed by the system) is replaced; its checks answer that it stopped.
  """

  use GenServer

  @drain 100_000
  @call_timeout 120_000

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc """
  Checks `source` in the peer, with the options of `ProcessTypes.Web.check/2`. Answers
  the JSON of `ProcessTypes.Web.check/2`.
  """
  def check(source, opts \\ []) do
    {peer, max_atoms} = GenServer.call(__MODULE__, :peer, @call_timeout)

    try do
      :peer.call(peer, ProcessTypes.Web, :check_json, [source, opts], @call_timeout)
    catch
      :exit, {:timeout, _} -> error("the checker failed: its node does not answer")
      :exit, _ -> error("the checker failed: its node stopped")
    else
      {json, atoms} ->
        if atoms > max_atoms, do: GenServer.cast(__MODULE__, {:retire, peer})
        json
    end
  end

  defp error(message), do: JSON.encode!(%{error: message})

  # Peers are linked, so that they stop with this process.
  @impl true
  def init(opts) do
    Process.flag(:trap_exit, true)
    max_atoms = Keyword.get(opts, :max_atoms, div(:erlang.system_info(:atom_limit), 2))
    {:ok, %{peer: start_peer(), max_atoms: max_atoms}}
  end

  @impl true
  def handle_call(:peer, _from, state), do: {:reply, {state.peer, state.max_atoms}, state}

  @impl true
  def handle_cast({:retire, peer}, %{peer: peer} = state) do
    Process.send_after(self(), {:stop, peer}, @drain)
    {:noreply, %{state | peer: start_peer()}}
  end

  def handle_cast({:retire, _retired}, state), do: {:noreply, state}

  @impl true
  def handle_info({:stop, peer}, state) do
    try do
      :peer.stop(peer)
    catch
      # it has stopped already
      :exit, _ -> :ok
    end

    {:noreply, state}
  end

  def handle_info({:EXIT, peer, _reason}, %{peer: peer} = state) do
    {:noreply, %{state | peer: start_peer()}}
  end

  def handle_info({:EXIT, _retired, _reason}, state), do: {:noreply, state}

  # The peer gets the code path of this node: the directories of the project and of
  # Elixir, those of Erlang/OTP being already there. They are added by :code.add_pathsa/1,
  # in reverse since it prepends them one by one, and not by -pa, which does not keep
  # their order: the protocols of Elixir would then be loaded unconsolidated. A crash of
  # the peer writes no dump. The modules are loaded before the first check.
  defp start_peer do
    root = :code.root_dir()
    paths = Enum.reject(:code.get_path(), &List.starts_with?(&1, root))
    env = [{~c"ERL_CRASH_DUMP_BYTES", ~c"0"}]
    {:ok, peer, _node} = :peer.start_link(%{connection: :standard_io, env: env})
    :ok = :peer.call(peer, :code, :add_pathsa, [Enum.reverse(paths)])
    {:ok, _} = :peer.call(peer, Application, :ensure_all_started, [:process_types])
    modules = Application.spec(:process_types, :modules)
    :ok = :peer.call(peer, :code, :ensure_modules_loaded, [modules])
    peer
  end
end
