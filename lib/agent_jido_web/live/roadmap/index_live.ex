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
      |> assign(:selected_item, nil)
      |> assign(:auto_pipeline, false)
      |> load_board()

    {:ok, socket}
  end

  @impl true
  def handle_event("capture", %{"idea" => idea}, socket) do
    idea = String.trim(idea)

    if idea == "" do
      {:noreply, socket}
    else
      case Pipeline.capture(idea, auto_pipeline: socket.assigns.auto_pipeline) do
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

  def handle_event("toggle_auto_pipeline", _params, socket) do
    {:noreply, assign(socket, :auto_pipeline, !socket.assigns.auto_pipeline)}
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
      {:ok, item} ->
        {:noreply, socket |> maybe_update_selected(item) |> load_board()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to approve: #{inspect(reason)}")}
    end
  end

  def handle_event("unapprove", %{"id" => id}, socket) do
    case Pipeline.unapprove(id) do
      {:ok, item} ->
        {:noreply, socket |> maybe_update_selected(item) |> load_board()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to unapprove: #{inspect(reason)}")}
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

  def handle_event("delete", %{"id" => id}, socket) do
    case Pipeline.delete(id) do
      :ok ->
        {:noreply, load_board(socket)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to delete: #{inspect(reason)}")}
    end
  end

  def handle_event("move_to_stage", %{"id" => id, "stage" => stage}, socket) do
    stage = String.to_existing_atom(stage)

    case Pipeline.move_to_stage(id, stage) do
      {:ok, item} ->
        socket = load_board(socket)

        socket =
          cond do
            stage == :verifying && !item.forge_session_id ->
              put_flash(socket, :info, "This item has no implementation session. Verification cannot run automatically.")

            stage == :done && Enum.any?(item.acceptance_criteria, &(&1["checked"] != true)) ->
              put_flash(socket, :info, "Not all acceptance criteria are checked.")

            true ->
              socket
          end

        {:noreply, socket}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed to move: #{inspect(reason)}")}
    end
  end

  def handle_event("show_item", %{"id" => id}, socket) do
    case Pipeline.get_item(id) do
      {:ok, item} ->
        {:noreply, assign(socket, :selected_item, item)}

      {:error, _} ->
        {:noreply, socket}
    end
  end

  def handle_event("close_modal", _params, socket) do
    {:noreply, assign(socket, :selected_item, nil)}
  end

  def handle_event("toggle_criterion", %{"index" => index_str, "item-id" => item_id}, socket) do
    index = String.to_integer(index_str)

    case Pipeline.toggle_criterion(item_id, index) do
      {:ok, updated_item} ->
        {:noreply,
         socket
         |> assign(:selected_item, updated_item)
         |> load_board()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Failed: #{inspect(reason)}")}
    end
  end

  def handle_event("toggle_pause", %{"id" => id}, socket) do
    case Pipeline.toggle_pause(id) do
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

  def handle_info({:item_deleted, _item}, socket) do
    {:noreply, load_board(socket)}
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{}}>
      <div class="w-full py-6 px-4">
        <div class="flex justify-between items-center mb-6">
          <h1 class="text-2xl font-bold">Roadmap</h1>
        </div>

        <form phx-submit="capture" class="flex items-center gap-2 mb-6">
          <label class="flex items-center gap-1.5 cursor-pointer shrink-0">
            <input
              type="checkbox"
              class="toggle toggle-sm toggle-primary"
              checked={@auto_pipeline}
              phx-click="toggle_auto_pipeline"
            />
            <span class="text-xs font-medium">Full Auto</span>
          </label>
          <input
            type="text"
            name="idea"
            class="input input-bordered flex-1"
            placeholder={if @auto_pipeline, do: "Capture an idea (auto-pipeline enabled)...", else: "Capture an idea..."}
            autocomplete="off"
          />
          <button type="submit" class="btn btn-primary">
            Capture
          </button>
        </form>

        <div class="grid grid-cols-6 gap-3 pb-4">
          <.column :for={stage <- @stages} stage={stage} items={Map.get(@board, stage, [])}>
            <div
              :for={item <- Map.get(@board, stage, [])}
              id={"card-#{item.id}"}
              phx-hook="KanbanDrag"
              data-item-id={item.id}
              draggable="true"
              class="cursor-grab active:cursor-grabbing"
            >
              <div class={"bg-base-100 rounded-lg p-2 shadow-sm hover:shadow-md transition-shadow #{if item.metadata["paused"], do: "opacity-50"}"}>
                <div class="flex items-center justify-end gap-1">
                  <.complexity_badge :if={item.complexity} complexity={item.complexity} />
                  <button phx-click="show_item" phx-value-id={item.id} class="btn btn-ghost btn-xs px-1" title="View details">&#x2197;</button>
                  <button phx-click="toggle_pause" phx-value-id={item.id} class="btn btn-ghost btn-xs px-1" title={if item.metadata["paused"], do: "Resume", else: "Pause"}>{if item.metadata["paused"], do: "\u25B6", else: "\u23F8"}</button>
                  <button phx-click="delete" phx-value-id={item.id} data-confirm="Delete this item?" class="btn btn-ghost btn-xs px-1 text-error" title="Delete">✕</button>
                </div>
                <span
                  phx-click="show_item"
                  phx-value-id={item.id}
                  class="font-medium text-sm hover:underline line-clamp-2 cursor-pointer block"
                >
                  {item.title || truncate(item.raw_idea, 60)}
                </span>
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

      <.modal
        :if={@selected_item}
        id="item-detail-modal"
        title={@selected_item.title || @selected_item.raw_idea}
        size="triple_large"
        show
        on_cancel={JS.push("close_modal")}
      >
        <div class="space-y-4">
          <div class="flex items-center gap-2">
            <.stage_badge stage={@selected_item.stage} />
            <.complexity_badge :if={@selected_item.complexity} complexity={@selected_item.complexity} />
            <span :if={@selected_item.metadata["paused"]} class="badge badge-warning badge-sm">Paused</span>
          </div>

          <div :if={@selected_item.summary}>
            <h3 class="text-sm font-semibold mb-1 opacity-70">Summary</h3>
            <p class="text-sm">{@selected_item.summary}</p>
          </div>

          <div :if={@selected_item.raw_idea && @selected_item.title}>
            <h3 class="text-sm font-semibold mb-1 opacity-70">Original Idea</h3>
            <p class="text-sm opacity-80">{@selected_item.raw_idea}</p>
          </div>

          <div :if={@selected_item.acceptance_criteria != []}>
            <h3 class="text-sm font-semibold mb-1 opacity-70">Acceptance Criteria</h3>
            <.criteria_checklist
              criteria={@selected_item.acceptance_criteria}
              item_id={@selected_item.id}
              editable={@selected_item.stage == :verifying}
            />
          </div>

          <div class="flex gap-2 pt-2 border-t border-base-300">
            <.link navigate={~p"/roadmap/#{@selected_item.id}"} class="btn btn-sm btn-primary">
              Full View
            </.link>
            <.card_actions item={@selected_item} />
          </div>
        </div>
      </.modal>
    </Layouts.app>
    """
  end

  attr :item, :map, required: true

  defp card_actions(assigns) do
    ~H"""
    <div>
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
            <%= if @item.approved_at do %>
              <button phx-click="unapprove" phx-value-id={@item.id} class="btn btn-xs btn-outline btn-error">Reject</button>
            <% else %>
              <button phx-click="approve" phx-value-id={@item.id} class="btn btn-xs btn-success">Approve</button>
            <% end %>
            <button phx-click="start_implementation" phx-value-id={@item.id} data-confirm={unless @item.approved_at, do: "This item hasn't been approved yet. Start implementation anyway?"} class="btn btn-xs btn-primary">Start</button>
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

  defp maybe_update_selected(socket, item) do
    case socket.assigns.selected_item do
      %{id: id} when id == item.id -> assign(socket, :selected_item, item)
      _ -> socket
    end
  end

  defp truncate(nil, _), do: ""
  defp truncate(str, max) when byte_size(str) <= max, do: str
  defp truncate(str, max), do: String.slice(str, 0, max) <> "..."
end
