class BentoChatController < ApplicationController
  layout "console"

  # The daemon's phone client posts JSON with no CSRF token; this single
  # endpoint matches that API surface. Auth is still enforced via
  # authenticate_user! (session cookie).
  skip_before_action :verify_authenticity_token, only: :create

  HISTORY_RENDER_LIMIT = 50

  def show
    authorize :bento_chat, :show?

    @theme = current_theme
    # Last ~50 rows, queried inside the middlewares's tenant block and fully
    # materialized so the view never touches a lazy relation outside tenancy.
    @messages = BentoMessage.reorder(created_at: :desc, id: :desc)
                            .limit(HISTORY_RENDER_LIMIT)
                            .to_a
                            .reverse
  end

  def create
    authorize :bento_chat, :create?

    text = user_text
    return render(json: { "error" => { "message" => "missing user message" } }, status: :bad_request) if text.blank?

    # Persist the user message first so recall stays durable if the engine dies.
    BentoMessage.create!(business: Current.business, user: current_user, role: "user", content: text)

    payload = LmStudio::RequestBuilder.build(
      {
        model: params[:model].presence || "bento-mvp",
        messages: [ { "role" => "user", "content" => text } ],
        max_tokens: params[:max_tokens],
        temperature: params[:temperature]
      },
      system_block: BentoSystemBlock.build(recall: BentoRecall.call)
    )

    reply = LmStudio::Registry.adapter_for(:lm_studio).chat(payload)

    persist_assistant(reply) if reply.success?

    render_upstream(reply)
  end

  private

  def current_theme
    Current.business.settings.dig("bento", "ui", "theme").presence || "matrix"
  end

  def user_text
    Array(params[:messages]).reverse.find { |m| m["role"] == "user" && m["content"].present? }&.dig("content")
  end

  def persist_assistant(reply)
    message = reply.body.dig("choices", 0, "message") if reply.body.is_a?(Hash)
    return unless message

    content = message["content"].to_s
    return if content.blank?

    BentoMessage.create!(
      business: Current.business,
      role: "assistant",
      content: content,
      reasoning_content: message["reasoning_content"],
      model: reply.body["model"]
    )
  end

  def render_upstream(reply)
    if reply.body.is_a?(Hash)
      render json: reply.body, status: reply.status
    else
      render plain: reply.body, status: reply.status
    end
  end
end
