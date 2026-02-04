defmodule AgentJidoWeb.Roadmap.ShowLive do
  use AgentJidoWeb, :live_view

  alias AgentJido.Roadmap
  alias AgentJido.Roadmap.{RoadmapItem, Pipeline, PubSub}
  alias AgentJido.Forge
  alias AgentJido.Forge.PubSub, as: ForgePubSub

  import AgentJidoWeb.Roadmap.Components

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    case Ash.get(RoadmapItem, id, domain: Roadmap) do
      {:ok, item} ->
        if connected?(socket) do
          PubSub.subscribe_item(item.id)

          if item.forge_session_id do
            ForgePubSub.subscribe_session(item.forge_session_id)
          end
        end

        {:ok,
         socket
         |> assign(:page_title, item.title || "Roadmap Item")
         |> assign(:item, item)
         |> assign(:not_found, false)
         |> assign(:editing, false)
         |> assign(:edit_title, item.title || "")
         |> assign(:edit_summary, item.summary || "")
         |> assign(:edit_criteria, criteria_texts(item))
         |> assign(:forge_status, load_forge_status(item))
         |> assign(:session_output, load_session_output(item))
         |> stream(:forge_output, [])}

      {:error, _} ->
        {:ok,
         socket
         |> assign(:page_title, "Not Found")
         |> assign(:not_found, true)
         |> assign(:item, nil)}
    end
  end

  @impl true
  def handle_event("expand", _, socket) do
    case Pipeline.expand(socket.assigns.item.id) do
      {:ok, _} -> {:noreply, socket}
      {:error, reason} -> {:noreply, put_flash(socket, :error, "Expand failed: #{inspect(reason)}")}
    end
  end

  def handle_event("toggle_edit", _, socket) do
    {:noreply, assign(socket, :editing, !socket.assigns.editing)}
  end

  def handle_event("save_edits", params, socket) do
    criteria =
      (params["criteria"] || %{})
      |> Enum.sort_by(fn {k, _v} -> String.to_integer(k) end)
      |> Enum.map(fn {_k, text} -> text end)
      |> Enum.reject(&(String.trim(&1) == ""))
      |> Enum.map(fn text -> %{"text" => String.trim(text), "checked" => false} end)

    edits = %{
      title: params["title"],
      summary: params["summary"],
      acceptance_criteria: criteria
    }

    case Pipeline.approve(socket.assigns.item.id, edits) do
      {:ok, item} ->
        {:noreply,
         socket
         |> assign(:item, item)
         |> assign(:editing, false)
         |> assign(:edit_title, item.title || "")
         |> assign(:edit_summary, item.summary || "")
         |> assign(:edit_criteria, criteria_texts(item))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Save failed: #{inspect(reason)}")}
    end
  end

  def handle_event("add_criterion", _, socket) do
    {:noreply, assign(socket, :edit_criteria, socket.assigns.edit_criteria ++ [""])}
  end

  def handle_event("remove_criterion", %{"index" => index_str}, socket) do
    index = String.to_integer(index_str)
    criteria = List.delete_at(socket.assigns.edit_criteria, index)
    {:noreply, assign(socket, :edit_criteria, criteria)}
  end

  def handle_event("approve", _, socket) do
    case Pipeline.approve(socket.assigns.item.id) do
      {:ok, item} -> {:noreply, assign(socket, :item, item)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, "Approve failed: #{inspect(reason)}")}
    end
  end

  def handle_event("unapprove", _, socket) do
    case Pipeline.unapprove(socket.assigns.item.id) do
      {:ok, item} -> {:noreply, assign(socket, :item, item)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, "Unapprove failed: #{inspect(reason)}")}
    end
  end

  def handle_event("start_implementation", _, socket) do
    case Pipeline.start_implementation(socket.assigns.item.id) do
      {:ok, item} ->
        if item.forge_session_id do
          ForgePubSub.subscribe_session(item.forge_session_id)
        end

        {:noreply,
         socket
         |> assign(:item, item)
         |> assign(:forge_status, load_forge_status(item))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, "Start failed: #{inspect(reason)}")}
    end
  end

  def handle_event("begin_verification", _, socket) do
    case Pipeline.begin_verification(socket.assigns.item.id) do
      {:ok, item} -> {:noreply, assign(socket, :item, item)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, "Failed: #{inspect(reason)}")}
    end
  end

  def handle_event("toggle_criterion", %{"index" => index_str, "item-id" => _item_id}, socket) do
    index = String.to_integer(index_str)

    case Pipeline.toggle_criterion(socket.assigns.item.id, index) do
      {:ok, item} -> {:noreply, assign(socket, :item, item)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, "Failed: #{inspect(reason)}")}
    end
  end

  def handle_event("complete", _, socket) do
    case Pipeline.complete(socket.assigns.item.id) do
      {:ok, item} -> {:noreply, assign(socket, :item, item)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, "Failed: #{inspect(reason)}")}
    end
  end

  @impl true
  def handle_info({:stage_changed, _stage}, socket) do
    {:noreply, reload_item(socket)}
  end

  def handle_info({:criteria_updated, item}, socket) do
    {:noreply, assign(socket, :item, item)}
  end

  def handle_info({:approved, item}, socket) do
    {:noreply, assign(socket, :item, item)}
  end

  # Forge PubSub messages
  def handle_info({:output, %{chunk: chunk, seq: seq}}, socket) do
    lines = String.split(chunk, "\n", trim: true)

    socket =
      Enum.with_index(lines)
      |> Enum.reduce(socket, fn {line, idx}, acc ->
        stream_insert(acc, :forge_output, %{
          id: "line-#{seq}-#{idx}-#{System.unique_integer()}",
          text: line
        })
      end)

    {:noreply, socket}
  end

  def handle_info({:status, status}, socket) do
    {:noreply, assign(socket, :forge_status, status)}
  end

  def handle_info({:stopped, _reason}, socket) do
    {:noreply, reload_item(socket)}
  end

  def handle_info(_msg, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} current_scope={%{}}>
      <div class="max-w-4xl mx-auto py-6 px-4">
        <%= if @not_found do %>
          <div class="text-center py-12">
            <h1 class="text-xl font-bold mb-4">Item Not Found</h1>
            <.link navigate={~p"/roadmap"} class="btn btn-primary">Back to Roadmap</.link>
          </div>
        <% else %>
          <.link navigate={~p"/roadmap"} class="text-sm opacity-60 hover:opacity-100 mb-2 inline-block">
            &larr; Back to Roadmap
          </.link>

          <div class="mb-6">
            <.stage_stepper current_stage={@item.stage} />
          </div>

          <div class="space-y-6">
            <%!-- Header --%>
            <div class="flex justify-between items-start">
              <div class="flex-1">
                <h1 class="text-2xl font-bold mb-1">
                  {@item.title || @item.raw_idea}
                </h1>
                <div class="flex gap-2 items-center">
                  <.stage_badge stage={@item.stage} />
                  <.complexity_badge :if={@item.complexity} complexity={@item.complexity} />
                </div>
              </div>
              <.item_actions item={@item} editing={@editing} />
            </div>

            <%!-- Raw idea --%>
            <div :if={@item.title} class="bg-base-200 rounded-lg p-4">
              <div class="text-sm font-semibold mb-1 opacity-60">Original Idea</div>
              <p class="text-sm">{@item.raw_idea}</p>
            </div>

            <%!-- Edit form --%>
            <div :if={@editing && @item.stage in [:ready, :verifying]} class="bg-base-200 rounded-lg p-4">
              <form phx-submit="save_edits" class="space-y-4">
                <div>
                  <label class="label text-sm font-semibold">Title</label>
                  <input type="text" name="title" value={@edit_title} class="input input-bordered w-full" />
                </div>
                <div>
                  <label class="label text-sm font-semibold">Summary</label>
                  <textarea name="summary" rows="4" class="textarea textarea-bordered w-full">{@edit_summary}</textarea>
                </div>
                <div>
                  <label class="label text-sm font-semibold">Acceptance Criteria</label>
                  <div class="space-y-2">
                    <div :for={{criterion, index} <- Enum.with_index(@edit_criteria)} class="flex gap-2 items-center">
                      <input
                        type="text"
                        name={"criteria[#{index}]"}
                        value={criterion}
                        class="input input-bordered input-sm flex-1"
                        placeholder="Criterion..."
                      />
                      <button type="button" phx-click="remove_criterion" phx-value-index={index} class="btn btn-ghost btn-xs text-error">✕</button>
                    </div>
                  </div>
                  <button type="button" phx-click="add_criterion" class="btn btn-ghost btn-xs mt-2">+ Add criterion</button>
                </div>
                <div class="flex gap-2">
                  <button type="submit" class="btn btn-primary btn-sm">Save</button>
                  <button type="button" phx-click="toggle_edit" class="btn btn-ghost btn-sm">Cancel</button>
                </div>
              </form>
            </div>

            <%!-- Summary (non-edit mode) --%>
            <div :if={!@editing && @item.summary} class="prose max-w-none">
              <p>{@item.summary}</p>
            </div>

            <%!-- Acceptance Criteria --%>
            <div :if={@item.acceptance_criteria != []} class="bg-base-200 rounded-lg p-4">
              <div class="text-sm font-semibold mb-3">Acceptance Criteria</div>
              <.criteria_checklist
                criteria={@item.acceptance_criteria}
                item_id={@item.id}
                editable={@item.stage == :verifying}
              />
            </div>

            <%!-- Session Output (persisted, for verifying/done) --%>
            <div :if={@item.stage in [:verifying, :done] && @session_output} class="bg-base-300 rounded-lg overflow-hidden">
              <div class="px-4 py-2 bg-base-200 border-b border-base-100">
                <span class="font-bold text-sm">Session Output</span>
              </div>
              <div class="h-80 overflow-y-auto p-4 font-mono text-sm bg-neutral text-neutral-content whitespace-pre-wrap">
                {@session_output}
              </div>
            </div>

            <%!-- Forge Session Output (live stream, for in_progress) --%>
            <div :if={@item.stage == :in_progress && @item.forge_session_id} class="bg-base-300 rounded-lg overflow-hidden">
              <div class="px-4 py-2 bg-base-200 border-b border-base-100 flex justify-between items-center">
                <span class="font-bold text-sm">Forge Session: {@item.forge_session_id}</span>
                <span :if={@forge_status} class="text-xs opacity-60">{inspect(@forge_status[:state])}</span>
              </div>
              <div
                id="forge-output"
                phx-update="stream"
                phx-hook=".ForgeTerminal"
                class="h-80 overflow-y-auto p-4 font-mono text-sm bg-neutral text-neutral-content"
              >
                <div :for={{id, line} <- @streams.forge_output} id={id} class="whitespace-pre-wrap">
                  {line.text}
                </div>
              </div>

              <script :type={Phoenix.LiveView.ColocatedHook} name=".ForgeTerminal">
                export default {
                  mounted() { this.scrollToBottom(); },
                  updated() { this.scrollToBottom(); },
                  scrollToBottom() { this.el.scrollTop = this.el.scrollHeight; }
                }
              </script>
            </div>

            <%!-- Timestamps --%>
            <div class="bg-base-200 rounded-lg p-4">
              <div class="text-sm font-semibold mb-2 opacity-60">Timeline</div>
              <div class="grid grid-cols-2 gap-2 text-sm">
                <div>Created: {format_dt(@item.inserted_at)}</div>
                <div :if={@item.expanded_at}>Expanded: {format_dt(@item.expanded_at)}</div>
                <div :if={@item.approved_at}>Approved: {format_dt(@item.approved_at)}</div>
                <div :if={@item.started_at}>Started: {format_dt(@item.started_at)}</div>
                <div :if={@item.completed_at}>Completed: {format_dt(@item.completed_at)}</div>
              </div>
            </div>
          </div>
        <% end %>
      </div>
    </Layouts.app>
    """
  end

  attr :item, :map, required: true
  attr :editing, :boolean, required: true

  defp item_actions(assigns) do
    ~H"""
    <div class="flex gap-2">
      <%= case @item.stage do %>
        <% :inbox -> %>
          <button phx-click="expand" class="btn btn-primary btn-sm">Expand</button>
        <% :ready -> %>
          <button :if={!@editing} phx-click="toggle_edit" class="btn btn-ghost btn-sm">Edit</button>
          <%= if @item.approved_at do %>
            <button phx-click="unapprove" class="btn btn-outline btn-error btn-sm">Reject</button>
          <% else %>
            <button phx-click="approve" class="btn btn-success btn-sm">Approve</button>
          <% end %>
          <button phx-click="start_implementation" data-confirm={unless @item.approved_at, do: "This item hasn't been approved yet. Start implementation anyway?"} class="btn btn-primary btn-sm">Start</button>
        <% :in_progress -> %>
          <button phx-click="begin_verification" class="btn btn-secondary btn-sm">Verify</button>
        <% :verifying -> %>
          <button :if={!@editing} phx-click="toggle_edit" class="btn btn-ghost btn-sm">Edit</button>
          <button phx-click="complete" class="btn btn-success btn-sm">Complete</button>
        <% _ -> %>
      <% end %>
    </div>
    """
  end

  defp reload_item(socket) do
    case Ash.get(RoadmapItem, socket.assigns.item.id, domain: Roadmap) do
      {:ok, item} ->
        socket
        |> assign(:item, item)
        |> assign(:session_output, load_session_output(item))

      {:error, _} ->
        socket
    end
  end

  defp load_session_output(%{forge_session_id: nil}), do: nil
  defp load_session_output(%{stage: stage}) when stage not in [:verifying, :done], do: nil

  defp load_session_output(%{forge_session_id: session_id}) do
    alias AgentJido.Forge.Resources.Session, as: ForgeSession
    require Ash.Query

    ForgeSession
    |> Ash.Query.filter(name == ^session_id)
    |> Ash.read_one(domain: AgentJido.Forge.Domain)
    |> case do
      {:ok, %{output_buffer: output}} when is_binary(output) and output != "" -> output
      _ -> nil
    end
  end

  defp load_forge_status(%{forge_session_id: nil}), do: nil

  defp load_forge_status(%{forge_session_id: session_id}) do
    try do
      case Forge.status(session_id) do
        {:ok, status} -> status
        _ -> nil
      end
    catch
      :exit, _ -> nil
      _, _ -> nil
    end
  end

  defp format_dt(nil), do: "-"

  defp format_dt(%DateTime{} = dt) do
    Calendar.strftime(dt, "%Y-%m-%d %H:%M:%S")
  end

  defp format_dt(_), do: "-"

  defp criteria_texts(item) do
    (item.acceptance_criteria || [])
    |> Enum.map(fn c -> c["text"] || "" end)
  end
end
