defmodule AgentJido.Roadmap.VerificationListener do
  @moduledoc """
  GenServer that listens for Forge session completions and triggers automated
  verification of roadmap items.

  On startup, subscribes to the Roadmap board PubSub and any existing in-progress
  items' Forge sessions. When a session completes, retrieves the output and
  delegates to `Pipeline.verify_with_agent/1`.
  """

  use GenServer

  require Ash.Query
  require Logger

  alias AgentJido.Forge.PubSub, as: ForgePubSub
  alias AgentJido.Roadmap.PubSub, as: RoadmapPubSub
  alias AgentJido.Roadmap.Pipeline

  # --- Client API ---

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  # --- Server Callbacks ---

  @impl true
  def init(_opts) do
    # Subscribe to board-level events so we catch new in_progress items
    RoadmapPubSub.subscribe_board()

    # Find all currently in-progress items and subscribe to their Forge sessions
    session_ids = subscribe_to_active_sessions()

    Logger.info(
      "VerificationListener started, tracking #{length(session_ids)} active session(s)"
    )

    {:ok, %{tracked_sessions: MapSet.new(session_ids)}}
  end

  # --- Forge Session Events ---

  # Session completed execution — the main trigger for verification.
  # After iteration_complete with a non-continuation result, SpriteSession
  # broadcasts {:status, %{state: :ready}} when result was :completed,
  # or {:stopped, :normal} when the process terminates.
  @impl true
  def handle_info({:status, %{session_id: session_id, state: state}}, state_data)
      when state in [:ready, :completed] do
    # Check if this session just finished (not just became ready for more input)
    # We trigger on :ready because :execution_complete with :completed maps to :ready
    # in SpriteSession, and on :completed from Session resource phase.
    handle_session_completion(session_id, state_data)
  end

  def handle_info({:stopped, :normal}, state_data) do
    # Session terminated normally — but we don't know which session from this message alone.
    # The :status message should have already triggered verification.
    {:noreply, state_data}
  end

  # --- Roadmap Board Events ---

  # New item moved to in_progress — subscribe to its Forge session
  def handle_info({:item_updated, item}, state_data) do
    if item.stage == :in_progress and item.forge_session_id &&
         item.forge_session_id not in state_data.tracked_sessions do
      ForgePubSub.subscribe_session(item.forge_session_id)

      Logger.info(
        "VerificationListener now tracking session #{item.forge_session_id} for item #{item.id}"
      )

      tracked = MapSet.put(state_data.tracked_sessions, item.forge_session_id)
      {:noreply, %{state_data | tracked_sessions: tracked}}
    else
      {:noreply, state_data}
    end
  end

  # Catch-all for other PubSub messages we don't care about
  def handle_info(_msg, state_data) do
    {:noreply, state_data}
  end

  # --- Private Helpers ---

  defp subscribe_to_active_sessions do
    case load_in_progress_items() do
      {:ok, items} ->
        items
        |> Enum.filter(& &1.forge_session_id)
        |> Enum.map(fn item ->
          ForgePubSub.subscribe_session(item.forge_session_id)
          item.forge_session_id
        end)

      {:error, reason} ->
        Logger.warning("Failed to load in-progress items: #{inspect(reason)}")
        []
    end
  end

  defp load_in_progress_items do
    AgentJido.Roadmap.RoadmapItem
    |> Ash.Query.filter(stage == :in_progress)
    |> Ash.read(domain: AgentJido.Roadmap)
  end

  defp handle_session_completion(session_id, state_data) do
    if session_id in state_data.tracked_sessions do
      # Look up the roadmap item for this session
      case find_item_by_session(session_id) do
        {:ok, item} when item.stage == :in_progress ->
          Logger.info(
            "Session #{session_id} completed, triggering verification for item #{item.id}"
          )

          # Unsubscribe and stop tracking
          ForgePubSub.unsubscribe_session(session_id)
          tracked = MapSet.delete(state_data.tracked_sessions, session_id)

          # Trigger verification asynchronously to avoid blocking the listener
          Task.start(fn ->
            case Pipeline.verify_with_agent(item.id) do
              {:ok, _result} ->
                Logger.info("Verification completed for item #{item.id}")

              {:error, reason} ->
                Logger.warning("Verification failed for item #{item.id}: #{inspect(reason)}")
            end
          end)

          {:noreply, %{state_data | tracked_sessions: tracked}}

        {:ok, _item} ->
          # Item is no longer in_progress, skip
          {:noreply, state_data}

        {:error, :not_found} ->
          Logger.warning("No roadmap item found for session #{session_id}")
          {:noreply, state_data}
      end
    else
      {:noreply, state_data}
    end
  end

  defp find_item_by_session(session_id) do
    AgentJido.Roadmap.RoadmapItem
    |> Ash.Query.filter(forge_session_id == ^session_id)
    |> Ash.read_one(domain: AgentJido.Roadmap)
    |> case do
      {:ok, nil} -> {:error, :not_found}
      {:ok, item} -> {:ok, item}
      {:error, reason} -> {:error, reason}
    end
  end
end
