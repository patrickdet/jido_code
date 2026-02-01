defmodule AgentJido.Roadmap.Pipeline do
  @moduledoc """
  Orchestrates roadmap item stage transitions.

  Flow: inbox -> expanding -> ready -> in_progress -> verifying -> done
  """

  alias AgentJido.Roadmap
  alias AgentJido.Roadmap.{RoadmapItem, PubSub, RoadmapAgent}
  alias AgentJido.Forge

  require Ash.Query

  @doc """
  Captures a new idea into the inbox.
  """
  def capture(raw_idea) do
    case Ash.create(RoadmapItem, %{raw_idea: raw_idea}, action: :capture, domain: Roadmap) do
      {:ok, item} ->
        PubSub.broadcast_board({:item_created, item})
        {:ok, item}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Begins LLM expansion of an inbox item.
  Transitions to :expanding and spawns async task calling RoadmapAgent.
  """
  def expand(item_id) do
    with {:ok, item} <- load_item(item_id),
         :ok <- validate_stage(item, :inbox),
         {:ok, item} <- Ash.update(item, %{}, action: :begin_expansion, domain: Roadmap) do
      PubSub.broadcast_board({:item_updated, item})
      PubSub.broadcast_item(item.id, {:stage_changed, :expanding})

      Task.start(fn ->
        case run_expansion(item) do
          {:ok, expanded_item} ->
            PubSub.broadcast_board({:item_updated, expanded_item})
            PubSub.broadcast_item(expanded_item.id, {:stage_changed, :ready})

          {:error, _reason} ->
            # Revert to inbox on failure
            case Ash.update(item, %{stage: :inbox},
                   action: :begin_expansion,
                   domain: Roadmap
                 ) do
              _ -> :ok
            end
        end
      end)

      {:ok, item}
    end
  end

  @doc """
  User approves an expanded item, optionally editing title/summary/criteria.
  """
  def approve(item_id, edits \\ %{}) do
    with {:ok, item} <- load_item(item_id),
         :ok <- validate_stage(item, :ready),
         {:ok, item} <- Ash.update(item, edits, action: :approve, domain: Roadmap) do
      PubSub.broadcast_board({:item_updated, item})
      PubSub.broadcast_item(item.id, {:approved, item})
      {:ok, item}
    end
  end

  @doc """
  Creates a Forge session for the item and transitions to :in_progress.
  """
  def start_implementation(item_id) do
    with {:ok, item} <- load_item(item_id),
         :ok <- validate_stage(item, :ready),
         {:ok, session_id} <- create_forge_session(item),
         {:ok, item} <-
           Ash.update(item, %{forge_session_id: session_id},
             action: :begin_implementation,
             domain: Roadmap
           ) do
      PubSub.broadcast_board({:item_updated, item})
      PubSub.broadcast_item(item.id, {:stage_changed, :in_progress})
      {:ok, item}
    end
  end

  @doc """
  Transitions to :verifying (typically triggered by Forge session completion).
  """
  def begin_verification(item_id) do
    with {:ok, item} <- load_item(item_id),
         :ok <- validate_stage(item, :in_progress),
         {:ok, item} <- Ash.update(item, %{}, action: :begin_verification, domain: Roadmap) do
      PubSub.broadcast_board({:item_updated, item})
      PubSub.broadcast_item(item.id, {:stage_changed, :verifying})
      {:ok, item}
    end
  end

  @doc """
  Toggles an acceptance criterion checkbox.
  """
  def toggle_criterion(item_id, index) do
    with {:ok, item} <- load_item(item_id),
         {:ok, item} <-
           Ash.update(item, %{},
             action: :toggle_criterion,
             action_arguments: %{index: index},
             domain: Roadmap
           ) do
      PubSub.broadcast_item(item.id, {:criteria_updated, item})
      {:ok, item}
    end
  end

  @doc """
  Marks the item as done.
  """
  def complete(item_id) do
    with {:ok, item} <- load_item(item_id),
         :ok <- validate_stage(item, :verifying),
         {:ok, item} <- Ash.update(item, %{}, action: :mark_done, domain: Roadmap) do
      PubSub.broadcast_board({:item_updated, item})
      PubSub.broadcast_item(item.id, {:stage_changed, :done})
      {:ok, item}
    end
  end

  @doc """
  Loads all items grouped by stage for the kanban board.
  """
  def load_board do
    case Ash.read(RoadmapItem, action: :all_ordered, domain: Roadmap) do
      {:ok, items} ->
        grouped =
          Enum.group_by(items, & &1.stage)
          |> Map.merge(%{
            inbox: [],
            expanding: [],
            ready: [],
            in_progress: [],
            verifying: [],
            done: []
          }, fn _k, v1, _v2 -> v1 end)

        {:ok, grouped}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Private helpers

  defp load_item(id) do
    case Ash.get(RoadmapItem, id, domain: Roadmap) do
      {:ok, item} -> {:ok, item}
      {:error, _} -> {:error, :not_found}
    end
  end

  defp validate_stage(item, expected) do
    if item.stage == expected do
      :ok
    else
      {:error, {:invalid_stage, expected: expected, actual: item.stage}}
    end
  end

  defp run_expansion(item) do
    case RoadmapAgent.expand_idea(item.raw_idea) do
      {:ok, result} ->
        attrs = %{
          title: result["title"] || result[:title],
          summary: result["summary"] || result[:summary],
          acceptance_criteria: normalize_criteria(result["acceptance_criteria"] || result[:acceptance_criteria] || []),
          complexity: normalize_complexity(result["complexity"] || result[:complexity])
        }

        Ash.update(item, attrs, action: :complete_expansion, domain: Roadmap)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp normalize_criteria(criteria) when is_list(criteria) do
    Enum.map(criteria, fn
      %{"text" => text} -> %{"text" => text, "checked" => false}
      %{text: text} -> %{"text" => text, "checked" => false}
      text when is_binary(text) -> %{"text" => text, "checked" => false}
      other -> other
    end)
  end

  defp normalize_criteria(_), do: []

  defp normalize_complexity(c) when c in [:trivial, :simple, :moderate, :complex], do: c
  defp normalize_complexity("trivial"), do: :trivial
  defp normalize_complexity("simple"), do: :simple
  defp normalize_complexity("moderate"), do: :moderate
  defp normalize_complexity("complex"), do: :complex
  defp normalize_complexity(_), do: :moderate

  defp create_forge_session(item) do
    session_id = "roadmap-#{item.id}"

    prompt = build_implementation_prompt(item)

    spec = %{
      runner: :claude_code,
      runner_config: %{
        model: "claude-sonnet-4-20250514",
        prompt_template: prompt
      },
      bootstrap: [],
      env: %{}
    }

    case Forge.start_session(session_id, spec) do
      {:ok, _pid} -> {:ok, session_id}
      {:error, reason} -> {:error, {:forge_start_failed, reason}}
    end
  end

  defp build_implementation_prompt(item) do
    criteria_text =
      (item.acceptance_criteria || [])
      |> Enum.map(fn c -> "- #{c["text"]}" end)
      |> Enum.join("\n")

    """
    ## Task: #{item.title || item.raw_idea}

    #{item.summary || ""}

    ## Acceptance Criteria
    #{criteria_text}

    ## Instructions
    Implement the above task. Follow existing code patterns and conventions.
    Ensure all acceptance criteria are met.
    """
  end
end
