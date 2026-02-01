defmodule AgentJido.Roadmap.RoadmapAgent do
  @moduledoc """
  Agent for expanding raw ideas into structured roadmap items.

  Takes a brief idea string and uses an LLM to generate:
  - title: concise descriptive title
  - summary: expanded description
  - acceptance_criteria: list of verifiable criteria
  - complexity: trivial | simple | moderate | complex
  """

  require Logger

  @doc """
  Expands a raw idea into a structured roadmap item.

  Returns `{:ok, map}` with keys: title, summary, acceptance_criteria, complexity.
  """
  def expand_idea(raw_idea) do
    messages = [
      %{
        role: "system",
        content: system_prompt()
      },
      %{
        role: "user",
        content: "Expand this idea into a structured roadmap item:\n\n#{raw_idea}"
      }
    ]

    case call_llm(messages) do
      {:ok, response} ->
        parse_response(response)

      {:error, reason} ->
        Logger.error("RoadmapAgent expansion failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  defp system_prompt do
    """
    You are a software development planning assistant. When given a raw idea,
    expand it into a structured roadmap item.

    Respond ONLY with valid JSON in this exact format:
    {
      "title": "Concise descriptive title (under 80 chars)",
      "summary": "2-4 sentence description of what needs to be built and why",
      "acceptance_criteria": [
        "First verifiable criterion",
        "Second verifiable criterion",
        "Third verifiable criterion"
      ],
      "complexity": "trivial|simple|moderate|complex"
    }

    Complexity guide:
    - trivial: config change, typo fix, simple text update
    - simple: single-file change, straightforward logic
    - moderate: multi-file change, some design decisions needed
    - complex: architectural changes, multiple subsystems affected

    Generate 3-6 acceptance criteria that are specific and testable.
    Do not include any text outside the JSON object.
    """
  end

  defp call_llm(messages) do
    model = Application.get_env(:agent_jido, :roadmap_model, "anthropic:claude-haiku-4-5")

    case ReqLLM.generate_text(model, messages, max_tokens: 1024) do
      {:ok, response} ->
        {:ok, ReqLLM.Response.text(response)}

      {:error, reason} ->
        {:error, reason}
    end
  rescue
    e ->
      Logger.error("LLM call failed: #{inspect(e)}")
      {:error, {:llm_error, Exception.message(e)}}
  end

  defp parse_response(content) when is_binary(content) do
    # Strip any markdown code fences
    cleaned =
      content
      |> String.replace(~r/^```json\s*/m, "")
      |> String.replace(~r/^```\s*/m, "")
      |> String.trim()

    case Jason.decode(cleaned) do
      {:ok, parsed} when is_map(parsed) ->
        {:ok, parsed}

      {:error, _} ->
        Logger.warning("Failed to parse LLM response as JSON: #{content}")
        {:error, :invalid_json}
    end
  end

  defp parse_response(_), do: {:error, :invalid_response}
end
