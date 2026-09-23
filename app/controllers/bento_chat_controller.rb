class BentoChatController < ApplicationController
  layout "console"

  # The daemon's phone client posts JSON with no CSRF token; this single route
  # matches that API surface. Auth is still enforced via authenticate_user!
  # (session cookie), and create() additionally rejects any non-JSON body with
  # 415, so a form-encoded cross-site POST can never reach the engine. A token
  # check keyed off the console layout's csrf_meta_tags would be the stricter
  # alternative; the 415 gate is kept so curl/daemon clients stay uncomplicated.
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

    return render_unsupported_media_type unless json_request?

    text = user_text
    return render(json: { "error" => { "message" => "missing user message" } }, status: :bad_request) if text.blank?

    # Persist the user message first so recall stays durable if the engine dies.
    user_message = BentoMessage.create!(business: Current.business, user: current_user, role: "user", content: text)

    # Bounded window: the last 20 verbatim user/assistant rows (oldest first),
    # excluding the row we just saved, then the current user message last.
    history = BentoHistory.call(excluding_id: user_message.id)

    payload = LmStudio::RequestBuilder.build(
      {
        model: params[:model].presence || "bento-mvp",
        messages: history + [ { "role" => "user", "content" => text } ],
        max_tokens: params[:max_tokens],
        temperature: params[:temperature]
      },
      system_block: BentoSystemBlock.build(recall: BentoRecall.call)
    )

    reply = LmStudio::Registry.adapter_for(:lm_studio).chat(payload)

    if reply.success?
      assistant = persist_assistant(reply)
      SpeakJob.perform_later(assistant.content) if assistant && ENV["TTS_ENABLED"].present?
    end

    render_upstream(reply)
  end

  private

  def json_request?
    request.media_type == "application/json"
  end

  def render_unsupported_media_type
    render json: { "error" => { "message" => "content-type must be application/json" } },
           status: :unsupported_media_type
  end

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
