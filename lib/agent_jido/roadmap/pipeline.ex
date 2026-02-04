defmodule AgentJido.Roadmap.Pipeline do
  @moduledoc """
  Orchestrates roadmap item stage transitions.

  Flow: inbox -> expanding -> ready -> in_progress -> verifying -> done
  """

  alias AgentJido.Roadmap
  alias AgentJido.Roadmap.{RoadmapItem, PubSub, RoadmapAgent, VerificationAgent}
  alias AgentJido.Forge
  alias AgentJido.Forge.Resources.Session, as: ForgeSession

  require Ash.Query
  require Logger

  @doc """
  Captures a new idea into the inbox.

  Options:
    - `auto_pipeline: true` — automatically runs the full pipeline
      (expand → approve → start implementation → verify → complete)
  """
  def capture(raw_idea, opts \\ []) do
    auto = Keyword.get(opts, :auto_pipeline, false)
    attrs = if auto, do: %{raw_idea: raw_idea, metadata: %{"auto_pipeline" => true}}, else: %{raw_idea: raw_idea}

    case Ash.create(RoadmapItem, attrs, action: :capture, domain: Roadmap) do
      {:ok, item} ->
        PubSub.broadcast_board({:item_created, item})
        generate_title_async(item)

        if auto do
          expand(item.id)
        end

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

            if expanded_item.metadata["auto_pipeline"] do
              auto_advance(expanded_item.id)
            end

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
  Revokes approval of a ready item, clearing approved_at.
  """
  def unapprove(item_id) do
    with {:ok, item} <- load_item(item_id),
         :ok <- validate_stage(item, :ready),
         {:ok, item} <- Ash.update(item, %{}, action: :unapprove, domain: Roadmap) do
      PubSub.broadcast_board({:item_updated, item})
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
  Moves an item to an arbitrary stage. Used for manual drag-and-drop reordering.
  """
  def move_to_stage(item_id, stage) when stage in [:inbox, :expanding, :ready, :in_progress, :verifying, :done] do
    with {:ok, item} <- load_item(item_id),
         {:ok, item} <-
           Ash.update(item, %{stage: stage},
             action: :move_to_stage,
             domain: Roadmap
           ) do
      PubSub.broadcast_board({:item_updated, item})
      PubSub.broadcast_item(item.id, {:stage_changed, stage})
      {:ok, item}
    end
  end

  def move_to_stage(_item_id, _stage), do: {:error, :invalid_stage}

  @doc """
  Deletes a roadmap item at any stage.
  """
  def delete(item_id) do
    with {:ok, item} <- load_item(item_id),
         {:ok, _} <- Ash.destroy(item, domain: Roadmap, return_destroyed?: true) do
      PubSub.broadcast_board({:item_deleted, item})
      :ok
    end
  end

  @doc """
  Toggles the paused state of an item. Paused items won't be picked up
  for expansion, implementation, or verification.
  """
  def toggle_pause(item_id) do
    with {:ok, item} <- load_item(item_id) do
      paused = item.metadata["paused"] == true
      new_metadata = Map.put(item.metadata || %{}, "paused", !paused)

      case Ash.update(item, %{metadata: new_metadata},
             action: :update_metadata,
             domain: Roadmap
           ) do
        {:ok, item} ->
          PubSub.broadcast_board({:item_updated, item})
          PubSub.broadcast_item(item.id, {:paused_toggled, !paused})
          {:ok, item}

        {:error, reason} ->
          {:error, reason}
      end
    end
  end

  @doc """
  Runs automated verification of a roadmap item using LLM evaluation.

  Retrieves the Forge session output, evaluates each acceptance criterion,
  auto-toggles passing criteria, and either completes the item or leaves
  it in :verifying for human review.

  Returns `{:ok, :completed}` if all criteria pass, `{:ok, :needs_review}`
  if some fail, or `{:error, reason}` on failure.
  """
  def verify_with_agent(item_id) do
    with {:ok, item} <- load_item(item_id),
         {:ok, item} <- transition_to_verifying(item),
         {:ok, output} <- fetch_session_output(item.forge_session_id),
         {:ok, results} <- VerificationAgent.verify(item.acceptance_criteria, output) do
      apply_verification_results(item, results)
    else
      {:error, :empty_output} ->
        Logger.warning("No session output for item #{item_id}, leaving in verifying")
        {:ok, :needs_review}

      {:error, reason} ->
        Logger.warning("Verification failed for item #{item_id}: #{inspect(reason)}")
        {:error, reason}
    end
  end

  @doc """
  Rejects a failed item, moving it back to :ready for re-implementation.
  """
  def reject(item_id) do
    with {:ok, item} <- load_item(item_id),
         :ok <- validate_stage(item, :verifying),
         {:ok, item} <-
           Ash.update(item, %{forge_session_id: nil},
             action: :complete_expansion,
             domain: Roadmap
           ) do
      PubSub.broadcast_board({:item_updated, item})
      PubSub.broadcast_item(item.id, {:stage_changed, :ready})
      {:ok, item}
    end
  end

  @doc """
  Loads a single roadmap item by ID.
  """
  def get_item(id) do
    load_item(id)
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

  defp auto_advance(item_id) do
    with {:ok, item} <- approve(item_id),
         {:ok, _item} <- start_implementation(item.id) do
      Logger.info("Auto-pipeline: item #{item_id} advanced to in_progress")
    else
      {:error, reason} ->
        Logger.warning("Auto-pipeline: failed to advance item #{item_id}: #{inspect(reason)}")
    end
  end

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

  defp transition_to_verifying(item) do
    case item.stage do
      :in_progress -> begin_verification(item.id)
      :verifying -> {:ok, item}
      other -> {:error, {:invalid_stage, expected: :in_progress, actual: other}}
    end
  end

  defp fetch_session_output(nil), do: {:error, :no_session}

  defp fetch_session_output(session_id) do
    ForgeSession
    |> Ash.Query.filter(name == ^session_id)
    |> Ash.read_one(domain: AgentJido.Forge.Domain)
    |> case do
      {:ok, %{output_buffer: output}} when is_binary(output) and output != "" ->
        {:ok, output}

      {:ok, _} ->
        {:error, :empty_output}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp apply_verification_results(item, results) do
    # Toggle all passing criteria
    passing = Enum.filter(results, & &1.passed)

    Enum.each(passing, fn %{index: idx} ->
      # Only toggle if not already checked
      criterion = Enum.at(item.acceptance_criteria, idx)

      if criterion && criterion["checked"] != true do
        toggle_criterion(item.id, idx)
      end
    end)

    failing = Enum.reject(results, & &1.passed)

    if Enum.empty?(failing) do
      # All criteria passed — complete the item
      complete(item.id)
      {:ok, :completed}
    else
      # Some criteria failed — leave in verifying, broadcast reasoning
      reasons =
        Enum.map(failing, fn %{index: idx, reasoning: reason} ->
          criterion = Enum.at(item.acceptance_criteria, idx)
          %{criterion: criterion["text"], index: idx, reasoning: reason}
        end)

      PubSub.broadcast_item(item.id, {:verification_incomplete, reasons})

      Logger.info(
        "Item #{item.id} verification incomplete: #{length(failing)}/#{length(results)} criteria failed"
      )

      {:ok, :needs_review}
    end
  end

  defp generate_title_async(item) do
    Task.start(fn ->
      model = Application.get_env(:agent_jido, :roadmap_model, "anthropic:claude-haiku-4-5")

      messages = [
        %{role: "user", content: """
        Your task: summarize the following idea into a short title for a kanban card.

        Rules:
        - Output ONLY the title, no explanation, no code, no markdown
        - Maximum 8 words
        - Do NOT implement the idea, just title it
        - Example input: "add a button that lets users export data to CSV"
        - Example output: Export Data to CSV Button

        Idea: #{item.raw_idea}

        Title:
        """}
      ]

      with {:ok, response} <- ReqLLM.generate_text(model, messages, max_tokens: 30),
           text when is_binary(text) <- ReqLLM.Response.text(response),
           title <- text |> String.split("\n") |> List.first() |> String.trim() |> String.trim("\""),
           true <- String.length(title) > 0 and String.length(title) < 80,
           {:ok, updated} <- Ash.update(item, %{title: title}, action: :set_title, domain: Roadmap) do
        PubSub.broadcast_board({:item_updated, updated})
      else
        error ->
          Logger.debug("Title generation skipped: #{inspect(error)}")
      end
    end)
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
