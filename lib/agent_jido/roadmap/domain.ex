defmodule AgentJido.Roadmap do
  use Ash.Domain, otp_app: :agent_jido, extensions: [AshAdmin.Domain]

  admin do
    show? true
  end

  resources do
    resource AgentJido.Roadmap.RoadmapItem
  end
end
