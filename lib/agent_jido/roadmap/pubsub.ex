defmodule AgentJido.Roadmap.PubSub do
  @moduledoc """
  PubSub helpers for Roadmap board events.

  Topics:
  - `"roadmap:board"` - Global board changes (item created, stage changed)
  - `"roadmap:item:<id>"` - Per-item detail events
  """

  @pubsub AgentJido.PubSub

  def board_topic, do: "roadmap:board"
  def item_topic(id), do: "roadmap:item:#{id}"

  def subscribe_board do
    Phoenix.PubSub.subscribe(@pubsub, board_topic())
  end

  def subscribe_item(id) do
    Phoenix.PubSub.subscribe(@pubsub, item_topic(id))
  end

  def unsubscribe_item(id) do
    Phoenix.PubSub.unsubscribe(@pubsub, item_topic(id))
  end

  def broadcast_board(msg) do
    Phoenix.PubSub.broadcast(@pubsub, board_topic(), msg)
  end

  def broadcast_item(id, msg) do
    Phoenix.PubSub.broadcast(@pubsub, item_topic(id), msg)
  end
end
