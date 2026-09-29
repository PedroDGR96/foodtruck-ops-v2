require "digest"

class BentoChatController < ApplicationController
  layout "console"

  # The daemon's phone client posts JSON with no CSRF token; this single route
  # matches that API surface. Auth is still enforced via authenticate_user!
  # (session cookie), and create() additionally rejects any non-JSON body with
  # 415, so a form-encoded cross-site POST can never reach the engine. A token
  # check keyed off the console layout's csrf_meta_tags would be the stricter
  # alternative; the 415 gate is kept so curl/daemon clients stay uncomplicated.
  skip_before_action :verify_authenticity_token, only: %i[create transcribe]

  HISTORY_RENDER_LIMIT = 50
  HISTORY_FETCH_LIMIT = 250
  HISTORY_JSON_LIMIT = 60
  DOWNLOAD_CHUNK_BYTES = 64.kilobytes
  TRANSCRIPTION_LIMIT_BYTES = 10.megabytes
  LOOK_MIN_INTERVAL_SECONDS = 30
  LOOK_DEFAULT_INTERVAL_SECONDS = 60
  CHAT_MODES = %w[smart fast].freeze
  DEFAULT_CHAT_MODE = "smart"

  def show
    authorize :bento_chat, :show?

    @theme = current_theme
    @speech_enabled = speech_enabled?
    @stt_enabled = SpeechToText::Registry.enabled?
    @hostname = console_hostname
    @session = console_session
    @status_line = BentoStatus.line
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
    @messages = BentoMessage.where(created_at: ..Time.current)
                            .reorder(created_at: :desc, id: :desc)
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
                       .where(created_at: ..Time.current)
                       .reorder(created_at: :desc, id: :desc)
                       .limit(HISTORY_JSON_LIMIT)
                       .to_a
                       .reverse
                       .map do |message|
      {
        id: message.id,
        role: message.role,
        content: message.content,
        reasoning_content: message.reasoning_content,
        generation_status: message.generation_status,
        generation_error: message.generation_error.to_s[0, 300],
        created_at: message.created_at
      }
    end

    render json: rows
  end

  # Runtime snapshot the console bar is built from; the terminal command
  # /status prints this too. Same facts Bento receives in its prompt-time
  # status block.
  def status
    authorize :bento_chat, :status?
    render json: BentoStatus.summary
  end

  # Read-only orientation payload: the "onde estou" facts plus the tool
  # manifest, so the console (and any verifier) can see where Bento believes
  # she is without asking her.
  def world
    authorize :bento_chat, :status?
    render json: BentoWorld.facts.merge("manifest" => BentoTool.manifest, "now" => Time.current.utc.iso8601)
  end

  def create
    authorize :bento_chat, :create?

    return render_unsupported_media_type unless json_request?

    Current.chat_mode = normalized_chat_mode
    text = user_text
    return render(json: { "error" => { "message" => "missing user message" } }, status: :bad_request) if text.blank?

    image = resolve_uploaded_image
    return if performed?

    # Persist the user message first so recall stays durable if the engine dies.
    # An attached image keeps the row text-only (marker prefix) so
    # recall/history/digest keep working; the full image travels only in the
    # engine payload.
    content_to_store = image ? "[imagem: #{image.name}]\n#{text}" : text
    user_message = BentoMessage.create!(
      business: Current.business,
      user: current_user,
      role: "user",
      content: content_to_store,
      generation_status: BentoMessage::GENERATION_QUEUED
    )

    # Bounded window: the last 20 verbatim user/assistant rows (oldest first),
    # excluding the row we just saved, then the current user message last.
    # A covert account starts clean: no shared conversation thread is spliced,
    # only its own archive (recall) remains reachable.
    history = covert_mode? ? [] : BentoHistory.call(excluding_id: user_message.id)

      # Volatile: the clock/status line, plus the one world fact that changes within
      # a conversation (the time of day). Both used to sit at the END of the system
      # block, which is precisely where they broke llama.cpp prefix caching and
      # pushed the entire message history outside the reusable prefix. Injected as
      # trailing content on the final user message by LmStudio::RequestBuilder.
      # See lib/lm_studio/request_builder.rb.
      #
      # The RUNTIME_SEPARATOR banner travels with it: the model still needs to be
      # told what the line is, and dropping the label would be a silent prompt
      # regression.
      # RECALL TRAVELS HERE, NOT IN THE SYSTEM BLOCK.
      #
      # The recall digest is the one block that changes on every single turn,
      # because it now samples the newest messages. Left inside the system block
      # it invalidates llama.cpp's prompt prefix every turn, and the entire
      # conversation history falls outside the reusable prefix. Measured on the
      # engine: 4,523 tokens (97.5%) reused while recall sat frozen, and 0
      # reused on the turn after a correct recall changes it.
      #
      # It belongs with the clock and the status line: volatile, per-request,
      # appended to the final user message. It keeps its own separator so she
      # still knows which block she is reading.
      recall = testing_profile? ? nil : BentoRecall.call
      recall_block = recall.present? ? "#{BentoSystemBlock::RECALL_SEPARATOR}#{recall}" : nil
      # The covert builder takes the SAME digest under the name `recall:`, but
      # renders it as the ARCHIVE. That is deliberate: covert mode is a separate
      # thread and the archive is how the past stays reachable. Dropping the
      # kwarg did not relocate the archive, it deleted it -- caught by the
      # existing "archive still reachable" example.
      archive = recall

      # A pending one-shot notice rides here too -- at the END, where she reads
      # what is current. It is removed by BentoNotice once she has actually
      # replied, not when it is rendered, so a 502 cannot silently eat it.
      notice = BentoNotice.pending? ? "===== AVISO =====\n#{BentoNotice.peek}" : nil

      status_line = [ BentoSystemBlock::RUNTIME_SEPARATOR + BentoStatus.line,
                     BentoWorld.clock,
                     recall_block,
                     notice ].compact.join("\n").presence

    if testing_profile?
      system_block = BentoTestingSystem.build
    else
      long_term = BentoLongTermMemory.recent_summary if covert_mode? && Current.business_id
      system_block = if covert_mode?
                       BentoCoderSystem.build(recall: archive, long_term: long_term)
      else
                       BentoSystemBlock.build(memory_mode: BentoMemoryMode.current)
      end

      system_block += "\n\n#{BentoCoderDirective.content}" if covert_mode?
      system_block += "\n\n#{files_context}"
      system_block += BentoWorld.block(mode: normalized_chat_mode)
    end


    # SYSTEM-BLOCK STABILITY INSTRUMENTATION.
    #
    # The cacheable-prefix fix moved the clock out of the cached block, which
    # turned a GUARANTEED break every turn into a CONDITIONAL one. Big Pickle
    # is right that the condition is unmeasured: the block still contains
    # BentoSelfNotes.read_all (which BENTO HERSELF writes via @belief /
    # @self_save), files_context (a digest of the on-disk file set), and
    # BentoWorld.block. Any belief she records, any file created or removed,
    # and the prefix is invalidated -- with nothing anywhere saying so.
    #
    # So: hash the system block on every request and log whether it matches the
    # previous one. Turns the cache from "measured once, under ideal
    # conditions" into something visible per turn. If the hit rate collapses in
    # real use, the fix is wrong in practice and this is what will have shown
    # it -- not a 40-second reply someone eventually blames on "the cache".
    #
    # Only the digest is logged. Never the block itself: it carries her soul,
    # her memory, and the tenant's conversation.
    log_system_block_stability(system_block)

    payload = LmStudio::RequestBuilder.build(
      {
        model: image ? LmStudio::DEFAULT_MODEL : (params[:model].presence || "bento-mvp"),
        messages: history + [ { "role" => "user", "content" => engine_input(image, text) } ],
        max_tokens: max_tokens_param,
        temperature: params[:temperature]
      },
      system_block: system_block,
      trailing_system: status_line
    )

    # Generation runs asynchronously so the browser socket can never die under
    # a long model call (and a busy 27B 502 can be retried by the worker).
    # The user row stays `queued` and the frontend reconciles /messages after
    # the 202 the same way it would after a slow synchronous reply.
    BentoPromptJob.perform_later(Current.business_id, user_message.id,
                                 "chat_mode" => Current.chat_mode, "payload" => payload)

    render json: { "id" => user_message.id, "status" => user_message.generation_status },
           status: :accepted
  rescue ActiveRecord::RecordInvalid => e
    render json: { "error" => { "message" => e.record&.errors&.full_messages&.to_sentence.presence || "invalid record" } },
           status: :unprocessable_entity
  rescue ActiveStorage::FileNotFoundError, ActiveStorage::IntegrityError
    render json: { "error" => { "message" => "imagem indisponível no disco" } }, status: :not_found
  end

  def transcribe
    authorize :bento_chat, :transcribe?
    return render(json: { "error" => { "message" => "STT disabled" } }, status: :not_found) unless SpeechToText::Registry.enabled?
    return render(json: { "error" => { "message" => "audio content type required" } }, status: :unsupported_media_type) unless audio_content_type?
    return render(json: { "error" => { "message" => "audio too large" } }, status: :payload_too_large) if request.content_length.to_i > TRANSCRIPTION_LIMIT_BYTES

    audio = request.body.read(TRANSCRIPTION_LIMIT_BYTES + 1).to_s
    return render(json: { "error" => { "message" => "audio too large" } }, status: :payload_too_large) if audio.bytesize > TRANSCRIPTION_LIMIT_BYTES
    return render(json: { "error" => { "message" => "empty audio" } }, status: :bad_request) if audio.empty?

    reply = SpeechToText::Registry.adapter_for(:whisper).transcribe(audio, content_type: request.media_type)
    unless reply.success?
      return render(json: { "error" => { "message" => "STT upstream error" } }, status: :bad_gateway)
    end

    text = reply.body.is_a?(Hash) ? reply.body["text"].to_s : reply.body.to_s
    return render(json: { "error" => { "message" => "STT returned empty text" } }, status: :bad_gateway) if text.blank?

    render json: { "text" => text }
  end

  def look
    authorize :bento_chat, :look?
    return render(json: { "error" => { "message" => "look requests must be JSON" } }, status: :unsupported_media_type) unless json_request?
    return render(json: { "error" => { "message" => "unsupported look event" } }, status: :unprocessable_entity) unless params[:event].to_s == "look_requested"

    interval = params[:interval_seconds].blank? ? LOOK_DEFAULT_INTERVAL_SECONDS : Integer(params[:interval_seconds], exception: false)
    unless interval && interval.between?(LOOK_MIN_INTERVAL_SECONDS, 3600)
      return render(json: { "error" => { "message" => "look interval must be between 30 and 3600 seconds" } }, status: :unprocessable_entity)
    end

    render json: {
      "event" => "look_requested",
      "request_id" => SecureRandom.uuid,
      "consent_required" => true,
      "interval_seconds" => interval
    }
  end

  # of the browser's installed TTS voices (several Linux builds expose none).
  def speech
    authorize :bento_chat, :speech?

    text = params[:text].to_s[0, 2000].strip
    return head(:no_content) if text.blank?

    wav = BentoTts.synthesize(text, voice: BentoTts.voice_for(current_user&.email))
    return head(:service_unavailable) if wav.nil?

    send_data wav, type: "audio/wav", disposition: "inline"
  end

  # File-sharing tool for the console: list (or search, via `/share *termo*`)
  # what was shared with Bento. Search matches the shared name and the note;
  # a blank/absent term falls back to the full newest-first list.
  def files
    authorize :bento_chat, :files?

    relation = params[:q].to_s.strip.presence ? BentoFile.by_term(params[:q]) : BentoFile.all
    rows = relation.reorder(created_at: :desc, id: :desc)
                   .limit(50)
                   .to_a

    render json: rows.map do |file|
      {
        id: file.id, name: file.name, note: file.note,
        content_type: file.content_type, byte_size: file.byte_size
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

    content_type = uploaded.content_type if uploaded.respond_to?(:content_type)
    unless BentoFile.accepted_content_type?(content_type)
      return render(json: { "error" => { "message" => "tipo de arquivo não aceito" } },
                    status: :unsupported_media_type)
    end

    file = BentoFile.create_with_upload!(
      business: Current.business,
      uploaded: uploaded,
      name: params[:name],
      note: params[:note],
      user: current_user
    )

    render json: { id: file.id, name: file.name, byte_size: file.byte_size }
  rescue ActiveRecord::RecordInvalid => e
    render json: { "error" => { "message" => e.record&.errors&.full_messages&.to_sentence.presence || "arquivo inválido" } },
           status: :unprocessable_entity
  end

  def download
    authorize :bento_chat, :download?

    file = BentoFile.find(params[:id])
    attachment = file.blob
    return head(:not_found) unless attachment&.attached?

    blob = attachment.blob
    response.headers["Content-Disposition"] = ActionDispatch::Http::ContentDisposition.format(
      disposition: "attachment",
      filename: file.name
    )
    response.headers["Content-Type"] = blob.content_type.presence || "application/octet-stream"
    self.response_body = blob_stream(blob)
  end

  # Memory-mode toggle surface for the console (/memoria command). The mode is
  # a config-level file shared by every tenant, exactly like the soul/memory
  # blocks. Served with the session-cookie CSRF gate (console-only command).
  def memory_mode
    authorize :bento_chat, :memory_mode?

    render json: { mode: BentoMemoryMode.current }
  end

  def set_memory_mode
    authorize :bento_chat, :memory_mode?

    mode = params[:mode].to_s
    unless BentoMemoryMode::MODES.include?(mode)
      return render(json: { "error" => { "message" => "modo inválido: use static, living ou hybrid" } },
                    status: :unprocessable_entity)
    end

    BentoMemoryMode.set!(mode)
    render json: { mode: BentoMemoryMode.current }
  rescue SystemCallError
    render json: { "error" => { "message" => "impossível gravar o modo — verifique permissões do arquivo" } },
           status: :service_unavailable
  end

  private

  # Resolve the optional image_id into a tenant-scoped image BentoFile within
  # the vision size cap. Renders the error response (404/413) and returns nil
  # when anything is off; create() aborts via performed?.
  def resolve_uploaded_image
    return nil if params[:image_id].blank?

    file = BentoFile.find_by(id: params[:image_id])
    unless file&.image?
      render json: { "error" => { "message" => "imagem não encontrada" } }, status: :not_found
      return nil
    end
    unless file.blob.attached?
      render json: { "error" => { "message" => "imagem indisponível" } }, status: :not_found
      return nil
    end
    if [ file.byte_size.to_i, file.blob.blob.byte_size.to_i ].max > BentoFile::VISION_MAX_BYTES
      render json: { "error" => { "message" => "imagem grande demais (máx. 2MB)" } }, status: :payload_too_large
      return nil
    end
    file
  end

  # `max_tokens` is client-supplied, and the engine is a *reasoning* model: it
  # spends budget on `reasoning_content` before emitting any visible `content`.
  # A small budget therefore returns a perfectly successful response whose
  # `content` is empty — which reaches the console as "Bento went quiet". So the
  # value is coerced and clamped here instead of being passed through raw.
  # Raised 2026-09-28. She reasons before answering, and reasoning is paid for
  # out of the same allowance as the answer. At 1_600 she reached the ceiling —
  # p50 reply was 281 tokens but the observed max was exactly 1_600 — and shipped
  # answers chopped mid-sentence. `max_tokens` is a ceiling, not a cost: at a
  # p50 of 281 she still writes 281 under a 16k budget. The clamp sits above the
  # default so a client asking for the default is not silently clipped.
  MIN_MAX_TOKENS = 1_024
  MAX_MAX_TOKENS = 24_000
  DEFAULT_MAX_TOKENS = 16_000

  def max_tokens_param
    raw = params[:max_tokens]
    return DEFAULT_MAX_TOKENS if raw.blank?

    value = Integer(raw.to_s.strip, exception: false)
    return DEFAULT_MAX_TOKENS if value.nil?

    value.clamp(MIN_MAX_TOKENS, MAX_MAX_TOKENS)
  end

  # Content handed to the engine: plain text, or a multimodal array carrying
  # the base64 image (blobs are capped at 2MB, so this stays in memory).
  def engine_input(image, text)
    return text unless image

    bytes = Base64.strict_encode64(image.blob.open { |file| file.read })
    [
      { type: "text", text: text },
      { type: "image_url", image_url: { url: "data:#{image.content_type};base64,#{bytes}" } }
    ]
  end

  def blob_stream(blob)
    Enumerator.new do |chunks|
      blob.service.open(blob.key, checksum: blob.checksum) do |file|
        while (chunk = file.read(DOWNLOAD_CHUNK_BYTES))
          chunks << chunk
        end
      end
    end
  end

  # Digest-of-digest, per the pattern BentoStatus already uses for its probe
  # cache. Short, stable across processes, and it never reveals content.
  def log_system_block_stability(system_block)
    digest = Digest::SHA256.hexdigest(system_block.to_s)[0, 16]
    previous = self.class.last_system_block_digest
    changed = previous.present? && previous != digest
    self.class.last_system_block_digest = digest
    if previous.blank?
      Rails.logger.info("bento_prefix: system block established digest=#{digest} chars=#{system_block.to_s.bytesize}")
    elsif changed
      Rails.logger.warn("bento_prefix: system block CHANGED digest=#{digest} chars=#{system_block.to_s.bytesize} (previous #{previous}) -- cache will miss this turn")
    end
  end

  def self.last_system_block_digest
    @last_system_block_digest
  end

  def self.last_system_block_digest=(value)
    @last_system_block_digest = value
  end

  def files_context
    template = Rails.root.join("config/bento/files-tool.txt").read(encoding: "UTF-8")
    template.gsub("<lista>", BentoFilesDigest.call)
  end

  def json_request?
    request.media_type == "application/json"
  end

  def audio_content_type?
    request.media_type.to_s.start_with?("audio/")
  end

  def normalized_chat_mode
    mode = params[:mode].to_s.strip.downcase
    CHAT_MODES.include?(mode) ? mode : DEFAULT_CHAT_MODE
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

  def testing_profile?
    current_user.email.to_s.split("@").first.to_s.casecmp?("testing")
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
end
