defmodule AgentJido.Roadmap.RoadmapItem do
  use Ash.Resource,
    otp_app: :agent_jido,
    domain: AgentJido.Roadmap,
    data_layer: AshPostgres.DataLayer

  postgres do
    table "roadmap_items"
    repo AgentJido.Repo
  end

  actions do
    defaults [:read, :destroy]

    create :capture do
      accept [:raw_idea, :metadata]
      change set_attribute(:stage, :inbox)
    end

    update :set_title do
      accept [:title]
    end

    update :begin_expansion do
      accept []
      change set_attribute(:stage, :expanding)
    end

    update :complete_expansion do
      accept [:title, :summary, :acceptance_criteria, :complexity]
      change set_attribute(:stage, :ready)
      change set_attribute(:expanded_at, &DateTime.utc_now/0)
    end

    update :approve do
      accept [:title, :summary, :acceptance_criteria]
      change set_attribute(:approved_at, &DateTime.utc_now/0)
    end

    update :unapprove do
      accept []
      change set_attribute(:approved_at, nil)
    end

    update :begin_implementation do
      accept [:forge_session_id]
      change set_attribute(:stage, :in_progress)
      change set_attribute(:started_at, &DateTime.utc_now/0)
    end

    update :begin_verification do
      accept []
      change set_attribute(:stage, :verifying)
    end

    update :toggle_criterion do
      require_atomic? false

      argument :index, :integer do
        allow_nil? false
      end

      change fn changeset, _context ->
        index = Ash.Changeset.get_argument(changeset, :index)
        criteria = Ash.Changeset.get_attribute(changeset, :acceptance_criteria) || []

        updated =
          List.update_at(criteria, index, fn criterion ->
            Map.update(criterion, "checked", true, &(!&1))
          end)

        Ash.Changeset.change_attribute(changeset, :acceptance_criteria, updated)
      end
    end

    update :update_metadata do
      accept [:metadata]
    end

    update :move_to_stage do
      accept [:stage]
    end

    update :mark_done do
      accept []
      change set_attribute(:stage, :done)
      change set_attribute(:completed_at, &DateTime.utc_now/0)
    end

    read :by_stage do
      argument :stage, :atom do
        constraints one_of: [:inbox, :expanding, :ready, :in_progress, :verifying, :done]
        allow_nil? false
      end

      filter expr(stage == ^arg(:stage))
    end

    read :all_ordered do
      prepare build(sort: [stage: :asc, inserted_at: :asc])
    end
  end

  attributes do
    uuid_v7_primary_key :id

    attribute :raw_idea, :string do
      allow_nil? false
      public? true
    end

    attribute :title, :string do
      public? true
    end

    attribute :summary, :string do
      public? true
    end

    attribute :acceptance_criteria, {:array, :map} do
      default []
      public? true
    end

    attribute :complexity, :atom do
      constraints one_of: [:trivial, :simple, :moderate, :complex]
      public? true
    end

    attribute :stage, :atom do
      constraints one_of: [:inbox, :expanding, :ready, :in_progress, :verifying, :done]
      default :inbox
      allow_nil? false
      public? true
    end

    attribute :forge_session_id, :string do
      public? true
    end

    attribute :metadata, :map do
      default %{}
      public? true
    end

    attribute :expanded_at, :utc_datetime_usec
    attribute :approved_at, :utc_datetime_usec
    attribute :started_at, :utc_datetime_usec
    attribute :completed_at, :utc_datetime_usec

    create_timestamp :inserted_at
    update_timestamp :updated_at
  end
end
