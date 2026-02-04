defmodule AgentJido.Roadmap.VerificationAgent do
  @moduledoc """
  LLM-based agent that evaluates Forge session output against acceptance criteria.

  Takes a list of acceptance criteria and session output, asks an LLM to evaluate
  whether each criterion was met, and returns pass/fail with reasoning per criterion.
  """

  require Logger

  @doc """
  Evaluates session output against acceptance criteria.

  ## Parameters
    - `criteria` - list of `%{"text" => "...", "checked" => bool}` maps
    - `session_output` - string of session output from Forge

  ## Returns
    `{:ok, [%{index: 0, passed: true, reasoning: "..."}]}` or `{:error, reason}`
  """
  def verify(criteria, session_output) when is_list(criteria) and is_binary(session_output) do
    messages = [
      %{role: "system", content: system_prompt()},
      %{role: "user", content: build_prompt(criteria, session_output)}
    ]

    case call_llm(messages) do
      {:ok, response} ->
        parse_response(response, length(criteria))

      {:error, reason} ->
        Logger.error("VerificationAgent LLM call failed: #{inspect(reason)}")
        {:error, reason}
    end
  end

  def verify([], _session_output), do: {:ok, []}
  def verify(_criteria, ""), do: {:error, :empty_output}

  defp system_prompt do
    """
    You are a software verification assistant. You evaluate whether implementation output
    satisfies acceptance criteria.

    Given a list of acceptance criteria and the output from an implementation session,
    determine whether each criterion has been met.

    Respond ONLY with valid JSON in this exact format:
    {
      "results": [
        {"index": 0, "passed": true, "reasoning": "Brief explanation of why this passed or failed"},
        {"index": 1, "passed": false, "reasoning": "Brief explanation"}
      ]
    }

    Rules:
    - Evaluate each criterion independently
    - Be strict: if the output doesn't clearly demonstrate a criterion is met, mark it as failed
    - Keep reasoning concise (1-2 sentences)
    - The index must match the criterion's position in the input list (0-based)
    - Do not include any text outside the JSON object
    """
  end

  defp build_prompt(criteria, session_output) do
    criteria_text =
      criteria
      |> Enum.with_index()
      |> Enum.map(fn {criterion, idx} ->
        "#{idx}. #{criterion["text"]}"
      end)
      |> Enum.join("\n")

    """
    ## Acceptance Criteria
    #{criteria_text}

    ## Implementation Output
    #{session_output}
    """
  end

  defp call_llm(messages) do
    model = Application.get_env(:agent_jido, :verification_model, "anthropic:claude-haiku-4-5")

    case ReqLLM.generate_text(model, messages, max_tokens: 1024) do
      {:ok, response} ->
        {:ok, ReqLLM.Response.text(response)}

      {:error, reason} ->
        {:error, reason}
    end
  rescue
    e ->
      Logger.error("Verification LLM call failed: #{inspect(e)}")
      {:error, {:llm_error, Exception.message(e)}}
  end

  defp parse_response(content, expected_count) when is_binary(content) do
    cleaned =
      content
      |> String.replace(~r/^```json\s*/m, "")
      |> String.replace(~r/^```\s*/m, "")
      |> String.trim()

    case Jason.decode(cleaned) do
      {:ok, %{"results" => results}} when is_list(results) ->
        parsed =
          Enum.map(results, fn result ->
            %{
              index: result["index"],
              passed: result["passed"] == true,
              reasoning: result["reasoning"] || ""
            }
          end)

        if length(parsed) == expected_count do
          {:ok, parsed}
        else
          Logger.warning(
            "Verification returned #{length(parsed)} results, expected #{expected_count}"
          )

          {:ok, parsed}
        end

      {:ok, _other} ->
        Logger.warning("Unexpected verification response format: #{content}")
        {:error, :invalid_format}

      {:error, _} ->
        Logger.warning("Failed to parse verification response as JSON: #{content}")
        {:error, :invalid_json}
    end
  end

  defp parse_response(_, _), do: {:error, :invalid_response}
end
