defmodule AgentJidoWeb.Roadmap.Components do
  @moduledoc """
  Shared UI components for the Roadmap feature.
  """
  use Phoenix.Component

  @stages [:inbox, :expanding, :ready, :in_progress, :verifying, :done]

  @doc """
  Renders a kanban column for a given stage.
  """
  attr :stage, :atom, required: true
  attr :items, :list, required: true
  slot :inner_block

  def column(assigns) do
    assigns = assign(assigns, label: stage_label(assigns.stage), color: stage_color(assigns.stage))

    ~H"""
    <div class="min-w-0">
      <div class={"rounded-t-lg px-3 py-2 text-sm font-semibold #{@color}"}>
        {@label}
        <span class="opacity-60 ml-1">({length(@items)})</span>
      </div>
      <div
        id={"drop-#{@stage}"}
        phx-hook="KanbanDrop"
        data-stage={@stage}
        class="bg-base-200 rounded-b-lg p-2 space-y-2 min-h-[200px] transition-colors"
      >
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end

  @doc """
  Renders a complexity badge.
  """
  attr :complexity, :atom, required: true

  def complexity_badge(assigns) do
    {bg, text} = complexity_colors(assigns.complexity)
    assigns = assign(assigns, bg: bg, text: text)

    ~H"""
    <span class={"badge badge-sm #{@bg} #{@text}"}>
      {@complexity}
    </span>
    """
  end

  @doc """
  Renders a stage badge.
  """
  attr :stage, :atom, required: true

  def stage_badge(assigns) do
    assigns = assign(assigns, color: stage_color(assigns.stage), label: stage_label(assigns.stage))

    ~H"""
    <span class={"badge #{@color}"}>
      {@label}
    </span>
    """
  end

  @doc """
  Renders a horizontal stage stepper.
  """
  attr :current_stage, :atom, required: true

  def stage_stepper(assigns) do
    assigns = assign(assigns, stages: @stages)

    ~H"""
    <ul class="steps steps-horizontal w-full">
      <li :for={stage <- @stages} class={"step #{if stage_index(stage) <= stage_index(@current_stage), do: "step-primary", else: ""}"}>
        <span class="text-xs">{stage_label(stage)}</span>
      </li>
    </ul>
    """
  end

  @doc """
  Renders acceptance criteria progress bar.
  """
  attr :criteria, :list, required: true

  def criteria_progress(assigns) do
    total = length(assigns.criteria)
    checked = Enum.count(assigns.criteria, fn c -> c["checked"] == true end)
    pct = if total > 0, do: round(checked / total * 100), else: 0
    assigns = assign(assigns, total: total, checked: checked, pct: pct)

    ~H"""
    <div class="flex items-center gap-2 text-xs opacity-60">
      <progress class="progress progress-primary w-16 h-1.5" value={@pct} max="100"></progress>
      <span>{@checked}/{@total}</span>
    </div>
    """
  end

  @doc """
  Renders an interactive acceptance criteria checklist.
  """
  attr :criteria, :list, required: true
  attr :item_id, :string, required: true
  attr :editable, :boolean, default: false

  def criteria_checklist(assigns) do
    ~H"""
    <div class="space-y-2">
      <div :for={{criterion, index} <- Enum.with_index(@criteria)} class="flex items-start gap-2">
        <input
          :if={@editable}
          type="checkbox"
          class="checkbox checkbox-sm checkbox-primary mt-0.5"
          checked={criterion["checked"]}
          phx-click="toggle_criterion"
          phx-value-index={index}
          phx-value-item-id={@item_id}
        />
        <span :if={!@editable} class={["text-sm", criterion["checked"] && "line-through opacity-60"]}>
          {if criterion["checked"], do: "\u2611", else: "\u2610"}
        </span>
        <span class={["text-sm", criterion["checked"] && "line-through opacity-60"]}>
          {criterion["text"]}
        </span>
      </div>
    </div>
    """
  end

  # Helpers

  defp stage_label(:inbox), do: "Inbox"
  defp stage_label(:expanding), do: "Expanding"
  defp stage_label(:ready), do: "Ready"
  defp stage_label(:in_progress), do: "In Progress"
  defp stage_label(:verifying), do: "Verifying"
  defp stage_label(:done), do: "Done"

  defp stage_color(:inbox), do: "bg-base-300 text-base-content"
  defp stage_color(:expanding), do: "bg-info/20 text-info"
  defp stage_color(:ready), do: "bg-success/20 text-success"
  defp stage_color(:in_progress), do: "bg-warning/20 text-warning"
  defp stage_color(:verifying), do: "bg-secondary/20 text-secondary"
  defp stage_color(:done), do: "bg-primary/20 text-primary"

  defp complexity_colors(:trivial), do: {"bg-success/20", "text-success"}
  defp complexity_colors(:simple), do: {"bg-info/20", "text-info"}
  defp complexity_colors(:moderate), do: {"bg-warning/20", "text-warning"}
  defp complexity_colors(:complex), do: {"bg-error/20", "text-error"}
  defp complexity_colors(_), do: {"bg-base-300", "text-base-content"}

  defp stage_index(:inbox), do: 0
  defp stage_index(:expanding), do: 1
  defp stage_index(:ready), do: 2
  defp stage_index(:in_progress), do: 3
  defp stage_index(:verifying), do: 4
  defp stage_index(:done), do: 5
end
