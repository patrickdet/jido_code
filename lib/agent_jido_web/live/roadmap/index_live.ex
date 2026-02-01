defmodule AgentJidoWeb.Roadmap.IndexLive do
  use AgentJidoWeb, :live_view

  alias AgentJido.Roadmap.{Pipeline, PubSub}
  import AgentJidoWeb.Roadmap.Components

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      PubSub.subscribe_board()
    end

    stages = [:inbox, :expanding, :ready, :in_progress, :verifying, :done]

    socket =
      socket
      |> assign(:page_title, "Roadmap")
      |> assign(:new_idea, "")
      |> assign(:stages, stages)
      |> load_board()

    {:ok, socket}
  end

  @impl true
  def handle_event("capture", %{"idea" => idea}, socket) do
    idea = String.trim(idea)

    if idea == "" do
      {:noreply, socket}
    else
      case Pipeline.capture(idea) do
        {:ok, _item} ->
          {:noreply,
           socket
           |> assign(:new_idea, "")
           |> load_board()}

        {:error, reason} ->
          {:noreply, put_flash(socket, :error, "Failed to capture: #{inspect(reason)}")}
      end
    end
  end

  def handle_event("update_idea", %{"idea" => idea}, socket) do
    {:noreply, assign(socket, :new_idea, idea)}
  end

  def handle_event("expand", %{"id" => id}, socket) do
    case Pipeline.expand(id) do
      {:ok, _item} ->
        {:noreply, load_board(socket)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to expand: #{inspect(reason)}")}
    end
  end

  def handle_event("approve", %{"id" => id}, socket) do
    case Pipeline.approve(id) do
      {:ok, _item} ->
        {:noreply, load_board(socket)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to approve: #{inspect(reason)}")}
    end
  end

  def handle_event("start_implementation", %{"id" => id}, socket) do
    case Pipeline.start_implementation(id) do
      {:ok, _item} ->
        {:noreply, load_board(socket)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to start: #{inspect(reason)}")}
    end
  end

  def handle_event("begin_verification", %{"id" => id}, socket) do
    case Pipeline.begin_verification(id) do
      {:ok, _item} ->
        {:noreply, load_board(socket)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed: #{inspect(reason)}")}
    end
  end

  def handle_event("complete", %{"id" => id}, socket) do
    case Pipeline.complete(id) do
      {:ok, _item} ->
        {:noreply, load_board(socket)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed: #{inspect(reason)}")}
    end
  end

  @impl true
  def handle_info({:item_created, _item}, socket) do
    {:noreply, load_board(socket)}
  end

  def handle_info({:item_updated, _item}, socket) do
    {:noreply, load_board(socket)}
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{}}>
      <div class="max-w-7xl mx-auto py-6 px-4">
        <div class="flex justify-between items-center mb-6">
          <h1 class="text-2xl font-bold">Roadmap</h1>
        </div>

        <form phx-submit="capture" class="flex gap-2 mb-6">
          <input
            type="text"
            name="idea"
            value={@new_idea}
            phx-change="update_idea"
            class="input input-bordered flex-1"
            placeholder="Capture an idea..."
            autocomplete="off"
          />
          <button type="submit" class="btn btn-primary" disabled={@new_idea == ""}>
            Capture
          </button>
        </form>

        <div class="flex gap-3 overflow-x-auto pb-4">
          <.column :for={stage <- @stages} stage={stage} items={Map.get(@board, stage, [])}>
            <div :for={item <- Map.get(@board, stage, [])} id={"card-#{item.id}"}>
              <div class="bg-base-100 rounded-lg p-3 shadow-sm hover:shadow-md transition-shadow">
                <div class="flex items-start justify-between gap-2 mb-1">
                  <.link navigate={~p"/roadmap/#{item.id}"} class="font-medium text-sm hover:underline line-clamp-2">
                    {item.title || truncate(item.raw_idea, 60)}
                  </.link>
                  <.complexity_badge :if={item.complexity} complexity={item.complexity} />
                </div>
                <p :if={item.summary} class="text-xs opacity-60 line-clamp-2 mb-2">
                  {item.summary}
                </p>
                <.criteria_progress :if={item.acceptance_criteria != []} criteria={item.acceptance_criteria} />
                <.card_actions item={item} />
              </div>
            </div>
            <div :if={Map.get(@board, stage, []) == []} class="text-center text-xs opacity-40 py-4">
              No items
            </div>
          </.column>
        </div>
      </div>
    </Layouts.app>
    """
  end

  attr :item, :map, required: true

  defp card_actions(assigns) do
    ~H"""
    <div class="mt-2">
      <%= case @item.stage do %>
        <% :inbox -> %>
          <button
            phx-click="expand"
            phx-value-id={@item.id}
            class="btn btn-xs btn-primary"
          >
            Expand
          </button>
        <% :expanding -> %>
          <span class="loading loading-spinner loading-xs"></span>
          <span class="text-xs opacity-60 ml-1">Expanding...</span>
        <% :ready -> %>
          <div class="flex gap-1">
            <button
              phx-click="approve"
              phx-value-id={@item.id}
              class="btn btn-xs btn-success"
            >
              Approve
            </button>
            <button
              phx-click="start_implementation"
              phx-value-id={@item.id}
              class="btn btn-xs btn-primary"
            >
              Start
            </button>
          </div>
        <% :in_progress -> %>
          <.link navigate={~p"/roadmap/#{@item.id}"} class="btn btn-xs btn-ghost">
            View Session
          </.link>
        <% :verifying -> %>
          <button
            phx-click="complete"
            phx-value-id={@item.id}
            class="btn btn-xs btn-success"
          >
            Complete
          </button>
        <% :done -> %>
          <span class="text-xs text-success">Done</span>
        <% _ -> %>
      <% end %>
    </div>
    """
  end

  defp load_board(socket) do
    case Pipeline.load_board() do
      {:ok, board} ->
        assign(socket, :board, board)

      {:error, _reason} ->
        assign(socket, :board, %{
          inbox: [],
          expanding: [],
          ready: [],
          in_progress: [],
          verifying: [],
          done: []
        })
    end
  end

  defp truncate(nil, _), do: ""
  defp truncate(str, max) when byte_size(str) <= max, do: str
  defp truncate(str, max), do: String.slice(str, 0, max) <> "..."
end
