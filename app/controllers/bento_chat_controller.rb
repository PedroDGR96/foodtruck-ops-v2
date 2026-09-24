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
  HISTORY_FETCH_LIMIT = 250
  HISTORY_JSON_LIMIT = 60

  def show
    authorize :bento_chat, :show?

    @theme = current_theme
    @speech_enabled = speech_enabled?
    @hostname = console_hostname
    @session = console_session
    @covert = covert_mode?
    if covert_mode?
      # Covert "coder" console: blank on every visit — Bento keeps full memory
      # on the model side (recall), but nothing readable is on screen. Audio
      # still plays: the reconcile feed stays open, the client only renders
      # nothing.
      @messages = []
      return
    end
    # Rows are fetched inside the middlewares's tenant block and fully
    # materialized so the view never touches a lazy relation outside tenancy.
    # System rows (injected blocks) do not count toward the ~50 rendered lines:
    # skip them first, then keep the newest 50.
    @messages = BentoMessage.reorder(created_at: :desc, id: :desc)
                            .limit(HISTORY_FETCH_LIMIT)
                            .to_a
                            .reverse
                            .reject { |message| message.role == "system" }
                            .last(HISTORY_RENDER_LIMIT)
  end

  # Reconcile source for the console after phone suspension: the browser fetch
  # dies on screen lock while the server keeps generating, so the client
  # re-hydrates from here instead of retrying the POST (which would duplicate
  # rows). Oldest first, no system rows.
  def messages
    authorize :bento_chat, :messages?

    rows = BentoMessage.where.not(role: "system")
                       .reorder(created_at: :desc, id: :desc)
                       .limit(HISTORY_JSON_LIMIT)
                       .to_a
                       .reverse

    render json: rows.map do |message|
      {
        id: message.id,
        role: message.role,
        content: message.content,
        reasoning_content: message.reasoning_content
      }
    end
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
    # A covert account starts clean: no shared conversation thread is spliced,
    # only its own archive (recall) remains reachable.
    history = covert_mode? ? [] : BentoHistory.call(excluding_id: user_message.id)

    recall = BentoRecall.call
    system_block = if covert_mode?
                     BentoCoderSystem.build(recall: recall)
    else
                     BentoSystemBlock.build(recall: recall)
    end
    system_block += "\n\n#{BentoCoderDirective.content}" if covert_mode?
    system_block += "\n\n#{files_context}"

    payload = LmStudio::RequestBuilder.build(
      {
        model: params[:model].presence || "bento-mvp",
        messages: history + [ { "role" => "user", "content" => text } ],
        max_tokens: params[:max_tokens],
        temperature: params[:temperature]
      },
      system_block: system_block
    )

    reply = LmStudio::Registry.adapter_for(:lm_studio).chat(payload)

    if reply.success?
      assistant = persist_assistant(reply)
      SpeakJob.perform_later(assistant.content) if assistant && ENV["TTS_ENABLED"].present?
    end

    render_upstream(reply)
  end

  # Server-side audio for a reply: the console plays the returned WAV in a
  # gesture-unlocked AudioContext, so sound works on every surface regardless
  # of the browser's installed TTS voices (several Linux builds expose none).
  def speech
    authorize :bento_chat, :speech?

    text = params[:text].to_s[0, 2000].strip
    return head(:no_content) if text.blank?

    wav = BentoTts.synthesize(text)
    return head(:service_unavailable) if wav.nil?

    send_data wav, type: "audio/wav", disposition: "inline"
  end

  # File-sharing tool for the console: list what was shared with Bento.
  def files
    authorize :bento_chat, :files?

    rows = BentoFile.reorder(created_at: :desc, id: :desc)
                    .limit(50)
                    .to_a

    render json: rows.map do |file|
      {
        id: file.id,
        name: file.name,
        content_type: file.content_type,
        byte_size: file.byte_size
      }
    end
  end

  # Accept a shared file (multipart). Tenancy is handled by the middleware; the
  # row lands in the current business via the RLS trigger.
  def upload
    authorize :bento_chat, :upload?

    uploaded = params[:file]
    return head(:bad_request) if uploaded.blank?

    if uploaded.respond_to?(:size) && uploaded.size > BentoFile::LIMIT_BYTES
      return head(:payload_too_large)
    end

    file = BentoFile.new(business: Current.business, user: current_user,
                         name: shared_file_name(uploaded), note: params[:note])
    file.attach_upload!(uploaded)
    file.save!

    render json: { id: file.id, name: file.name, byte_size: file.byte_size }
  end

  # Stream a shared file back to the console for download.
  def download
    authorize :bento_chat, :download?

    file = BentoFile.find(params[:id])
    blob = file.blob
    return head(:not_found) unless blob.attached?

    send_data blob.download, filename: file.name,
                             type: blob.content_type.presence || "application/octet-stream"
  end

  private

  def files_context
    template = Rails.root.join("config/bento/files-tool.txt").read(encoding: "UTF-8")
    template.gsub("<lista>", BentoFilesDigest.call)
  end

  def shared_file_name(uploaded)
    params[:name].presence || uploaded.original_filename.to_s
  end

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

  def speech_enabled?
    Current.business.settings.dig("bento", "ui", "speech") != false
  end

  def covert_mode?
    current_user.covert_mode?
  end

  # Derive the terminal's identity from the signed-in user and their business
  # (pedro@bento for the seeded Bento Local), with sensible plain fallbacks.
  def console_hostname
    user = current_user.email.to_s.split("@").first.to_s.downcase
                       .tr("^a-z0-9", "").presence || "user"
    host = Current.business.name.to_s.split.first.to_s.downcase
                  .tr("^a-z0-9", "").presence || "bento"
    "#{user}@#{host}"
  end

  def console_session
    "session/#{current_user.id.to_s.last(4)}"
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
